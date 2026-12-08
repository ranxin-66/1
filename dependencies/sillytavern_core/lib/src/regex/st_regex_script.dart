/// SillyTavern **Regex** extension scripts.
///
/// ST lets users define find/replace rules that run either on the text sent to
/// the model, on the text displayed back, or both. The on-disk format is a JS
/// regex *literal* (`"/pattern/flags"`) plus a set of scope flags.
///
/// Two things make this non-trivial to port to Dart:
///
/// 1. `findRegex` is a literal, not a plain pattern — flags must be split out.
/// 2. ST's `replaceString` uses JS replacement syntax (`$1`, `$&`, `$$`), while
///    Dart's [String.replaceAllMapped] also uses `$` groups but supports fewer
///    of them. [StRegexScript.apply] bridges the difference.
library;

import 'dart:convert';

/// Where a regex script is allowed to run.
enum RegexPlacement {
  /// Rendered markdown in the transcript.
  mdDisplay(0),

  /// The text the user typed, before it reaches the model.
  userInput(1),

  /// The model's output, after generation.
  aiOutput(2),

  /// Slash-command input.
  slashCommand(3),

  /// World info entry content.
  worldInfo(5),

  /// Reasoning / thinking blocks.
  reasoning(6);

  const RegexPlacement(this.wireValue);

  final int wireValue;

  static RegexPlacement? fromWire(Object? value) {
    final parsed = _int(value, fallback: -1);
    for (final p in RegexPlacement.values) {
      if (p.wireValue == parsed) return p;
    }
    return null;
  }
}

/// Whether the replacement string's `$` sequences are literal or substitutions.
enum RegexSubstituteMode {
  /// `$1` etc. are substitutions. Wire value `0`.
  none(0),

  /// Treat the replacement as a raw string; `$` is literal. Wire value `1`.
  raw(1),

  /// The replacement was escaped by the user; unescape before substituting.
  /// Wire value `2`.
  escaped(2);

  const RegexSubstituteMode(this.wireValue);

  final int wireValue;

  static RegexSubstituteMode fromWire(Object? value) {
    final parsed = _int(value, fallback: 0);
    for (final m in RegexSubstituteMode.values) {
      if (m.wireValue == parsed) return m;
    }
    return RegexSubstituteMode.none;
  }
}

/// A parsed JS-style regex literal.
class StRegexPattern {
  const StRegexPattern({
    required this.pattern,
    this.global = false,
    this.caseInsensitive = false,
    this.multiline = false,
    this.dotAll = false,
    this.unicode = false,
    this.sticky = false,
    this.source,
  });

  /// The bare pattern, without delimiters.
  final String pattern;

  final bool global;
  final bool caseInsensitive;
  final bool multiline;
  final bool dotAll;
  final bool unicode;
  final bool sticky;

  /// The original literal, kept for diagnostics and round-tripping.
  final String? source;

  /// Constructs the equivalent Dart [RegExp].
  ///
  /// `g` is not a RegExp flag in Dart — all matching is driven by
  /// [allMatches] — and `y` (sticky) has no equivalent, so it is dropped and
  /// the caller decides anchoring.
  RegExp toDartRegExp() {
    return RegExp(
      translateJsPatternToDart(pattern),
      caseSensitive: !caseInsensitive,
      multiLine: multiline,
      dotAll: dotAll,
      unicode: unicode,
    );
  }

  /// Parses `"/foo/gi"`. A string with no delimiters is treated as a bare
  /// pattern, which is what some community scripts ship by mistake.
  static StRegexPattern parse(String literal) {
    final trimmed = literal.trim();
    if (trimmed.length >= 2 && trimmed.startsWith('/')) {
      // Scan for the last unescaped `/` — patterns legitimately contain slashes.
      var end = -1;
      for (var i = trimmed.length - 1; i > 0; i--) {
        if (trimmed[i] != '/') continue;
        var backslashes = 0;
        for (var j = i - 1; j > 0 && trimmed[j] == r'\'; j--) {
          backslashes++;
        }
        if (backslashes.isEven) {
          end = i;
          break;
        }
      }
      if (end > 0) {
        final pattern = trimmed.substring(1, end);
        final flags = trimmed.substring(end + 1);
        return StRegexPattern(
          pattern: pattern,
          global: flags.contains('g'),
          caseInsensitive: flags.contains('i'),
          multiline: flags.contains('m'),
          dotAll: flags.contains('s'),
          unicode: flags.contains('u'),
          sticky: flags.contains('y'),
          source: trimmed,
        );
      }
    }
    return StRegexPattern(pattern: trimmed, source: trimmed);
  }

  String toLiteral() {
    final flags = StringBuffer()
      ..write(global ? 'g' : '')
      ..write(caseInsensitive ? 'i' : '')
      ..write(multiline ? 'm' : '')
      ..write(dotAll ? 's' : '')
      ..write(unicode ? 'u' : '');
    return '/$pattern/$flags';
  }
}

/// Rewrites JS-only regex syntax into something Dart's engine accepts.
///
/// The two real incompatibilities community scripts hit:
///  * `\p{...}` / `\P{...}` unicode property escapes — unsupported by Dart.
///  * `(?<name>...)` — supported by Dart 3, so passed through.
///
/// Unsupported constructs are left in place: a `FormatException` at build time
/// is better than silently matching nothing, and [tryCompile] exists for callers
/// that want to pre-validate and quarantine a broken rule.
String translateJsPatternToDart(String pattern) {
  var out = pattern;
  // JS `\p{L}` has no Dart equivalent; the closest portable behaviour is to
  // match a word character. This is a documented lossy downgrade.
  out = out.replaceAllMapped(
    RegExp(r'\\[pP]\{[A-Za-z_]+\}'),
    (m) {
      final isNegated = m.group(0)!.startsWith(r'\P');
      return isNegated ? r'\W' : r'\w';
    },
  );
  // JS allows `\cA`-style control escapes; leave as-is, Dart rejects them and
  // [tryCompile] will surface it.
  return out;
}

/// Returns null when [pattern] compiles, or the error message when it does not.
String? tryCompile(StRegexPattern pattern) {
  try {
    pattern.toDartRegExp();
    return null;
  } on FormatException catch (e) {
    return e.message;
  }
}

/// One regex rule, equivalent to a row in ST's Regex extension panel.
class StRegexScript {
  const StRegexScript({
    required this.id,
    required this.scriptName,
    required this.findRegex,
    this.replaceString = '',
    this.trimStrings = const <String>[],
    this.placements = const <RegexPlacement>[],
    this.disabled = false,
    this.markdownOnly = false,
    this.promptOnly = false,
    this.runOnEdit = true,
    this.substituteMode = RegexSubstituteMode.none,
    this.minDepth,
    this.maxDepth,
  });

  final String id;
  final String scriptName;

  /// The raw `"/pattern/flags"` literal, exactly as stored.
  final String findRegex;

  final String replaceString;

  /// Strings trimmed from both ends of the input before matching.
  final List<String> trimStrings;

  final List<RegexPlacement> placements;
  final bool disabled;

  /// Applies to displayed messages only.
  final bool markdownOnly;

  /// Applies to the prompt only.
  final bool promptOnly;

  final bool runOnEdit;

  final RegexSubstituteMode substituteMode;

  /// Depth window, counted back from the newest message. Null means unbounded.
  final int? minDepth;
  final int? maxDepth;

  bool get enabled => !disabled;

  StRegexPattern get pattern => StRegexPattern.parse(findRegex);

  /// True when this rule should run for [placement].
  bool appliesTo(RegexPlacement placement) {
    if (disabled) return false;
    if (placements.isEmpty) {
      // ST treats an empty placement list as "user input + AI output".
      return placement == RegexPlacement.userInput ||
          placement == RegexPlacement.aiOutput;
    }
    return placements.contains(placement);
  }

  /// Applies this rule to [input].
  ///
  /// [depth] is the message's distance from the end of the chat (0 = newest);
  /// pass null to skip depth filtering.
  String apply(String input, {int? depth}) {
    if (disabled) return input;

    if (depth != null) {
      final min = minDepth;
      final max = maxDepth;
      if (min != null && depth < min) return input;
      if (max != null && depth > max) return input;
    }

    var text = input;
    for (final trim in trimStrings) {
      if (trim.isEmpty) continue;
      text = _trimSequence(text, trim);
    }

    final compiled = pattern;
    final regex = compiled.toDartRegExp();

    if (compiled.global) {
      return text.replaceAllMapped(
        regex,
        (match) => _expandReplacement(replaceString, match),
      );
    }
    final match = regex.firstMatch(text);
    if (match == null) return text;
    final replacement = _expandReplacement(replaceString, match);
    return text.replaceRange(match.start, match.end, replacement);
  }

  static String _trimSequence(String text, String sequence) {
    var out = text;
    while (out.startsWith(sequence)) {
      out = out.substring(sequence.length);
    }
    while (out.endsWith(sequence) && out.length >= sequence.length) {
      out = out.substring(0, out.length - sequence.length);
    }
    return out;
  }

  /// Expands JS replacement syntax (`$1`, `$&`, `$$`, `$<name>`) against [match].
  static String _expandReplacement(String template, Match match) {
    if (!template.contains(r'$')) return template;
    final out = StringBuffer();
    for (var i = 0; i < template.length; i++) {
      final char = template[i];
      if (char != r'$' || i == template.length - 1) {
        out.write(char);
        continue;
      }
      final next = template[i + 1];
      if (next == r'$') {
        out.write(r'$');
        i++;
        continue;
      }
      if (next == '&') {
        out.write(match.group(0) ?? '');
        i++;
        continue;
      }
      // `$1` … `$99`
      if (_isDigit(next)) {
        var digits = next;
        var consumed = 1;
        if (i + 2 < template.length && _isDigit(template[i + 2])) {
          final twoDigit = int.parse('$next${template[i + 2]}');
          if (twoDigit <= match.groupCount) {
            digits = '$next${template[i + 2]}';
            consumed = 2;
          }
        }
        final index = int.parse(digits);
        out.write(index <= match.groupCount ? (match.group(index) ?? '') : '');
        i += consumed;
        continue;
      }
      // `$<name>`
      if (next == '<') {
        final close = template.indexOf('>', i + 2);
        if (close > 0) {
          final name = template.substring(i + 2, close);
          out.write(match is RegExpMatch ? (match.namedGroup(name) ?? '') : '');
          i = close;
          continue;
        }
      }
      out.write(char);
    }
    return out.toString();
  }

  static bool _isDigit(String c) {
    final code = c.codeUnitAt(0);
    return code >= 0x30 && code <= 0x39;
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'scriptName': scriptName,
        'findRegex': findRegex,
        'replaceString': replaceString,
        'trimStrings': trimStrings,
        'placement': placements.map((p) => p.wireValue).toList(growable: false),
        'disabled': disabled,
        'markdownOnly': markdownOnly,
        'promptOnly': promptOnly,
        'runOnEdit': runOnEdit,
        'substituteRegex': substituteMode.wireValue,
        'minDepth': minDepth,
        'maxDepth': maxDepth,
      };

  static StRegexScript fromJson(Map<String, Object?> json) {
    final rawPlacement = json['placement'];
    final placements = <RegexPlacement>[];
    if (rawPlacement is List) {
      for (final item in rawPlacement) {
        final p = RegexPlacement.fromWire(item);
        if (p != null) placements.add(p);
      }
    } else if (rawPlacement != null) {
      final p = RegexPlacement.fromWire(rawPlacement);
      if (p != null) placements.add(p);
    }
    return StRegexScript(
      id: (json['id'] ?? '').toString(),
      scriptName: (json['scriptName'] ?? json['name'] ?? '').toString(),
      findRegex: (json['findRegex'] ?? '').toString(),
      replaceString: (json['replaceString'] ?? '').toString(),
      trimStrings: _strList(json['trimStrings']),
      placements: placements,
      disabled: _bool(json['disabled']),
      markdownOnly: _bool(json['markdownOnly']),
      promptOnly: _bool(json['promptOnly']),
      runOnEdit: _bool(json['runOnEdit'], fallback: true),
      substituteMode: RegexSubstituteMode.fromWire(json['substituteRegex']),
      minDepth: _nullableInt(json['minDepth']),
      maxDepth: _nullableInt(json['maxDepth']),
    );
  }

  /// Parses ST's on-disk regex script file, which is either a bare array of
  /// scripts or `{"scripts": [...]}`.
  static List<StRegexScript> listFromJson(Object? decoded) {
    final list = <StRegexScript>[];
    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) list.add(fromJson(_asMap(item)));
      }
    } else if (decoded is Map) {
      final nested = decoded['scripts'];
      if (nested is List) {
        for (final item in nested) {
          if (item is Map) list.add(fromJson(_asMap(item)));
        }
      } else {
        list.add(fromJson(_asMap(decoded)));
      }
    }
    return list;
  }
}

/// Runs a list of rules in order, the way ST applies them.
///
/// ST semantics: a rule with `promptOnly` only affects the prompt pipeline, a
/// rule with `markdownOnly` only affects what is rendered. [forPrompt] selects
/// which pass is being run.
List<StRegexScript> selectScripts({
  required List<StRegexScript> scripts,
  required RegexPlacement placement,
  required bool forPrompt,
}) {
  return scripts.where((script) {
    if (!script.appliesTo(placement)) return false;
    if (forPrompt) {
      // markdownOnly rules never touch the prompt.
      return !script.markdownOnly || script.promptOnly;
    }
    // Display pass: promptOnly rules never touch what is shown.
    return !script.promptOnly || script.markdownOnly;
  }).toList(growable: false);
}

/// Applies every matching rule to [input] in order.
String applyRegexPass({
  required String input,
  required List<StRegexScript> scripts,
  required RegexPlacement placement,
  required bool forPrompt,
  int? depth,
}) {
  var text = input;
  for (final script in selectScripts(
    scripts: scripts,
    placement: placement,
    forPrompt: forPrompt,
  )) {
    text = script.apply(text, depth: depth);
  }
  return text;
}

// -----------------------------------------------------------------------------

List<String> _strList(Object? value) {
  if (value is List) {
    return value
        .map((e) => e?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }
  return const <String>[];
}

bool _bool(Object? value, {bool fallback = false}) {
  if (value == null) return fallback;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final v = value.toLowerCase().trim();
    if (v == 'true' || v == '1') return true;
    if (v == 'false' || v == '0') return false;
  }
  return fallback;
}

int _int(Object? value, {int fallback = 0}) {
  if (value == null) return fallback;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

int? _nullableInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries) entry.key.toString(): entry.value,
    };
  }
  return <String, Object?>{};
}

/// Convenience for callers holding raw bytes.
List<StRegexScript> decodeRegexScripts(String source) =>
    StRegexScript.listFromJson(jsonDecode(source));
