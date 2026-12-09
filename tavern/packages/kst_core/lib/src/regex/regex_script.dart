/// SillyTavern-compatible regex scripts (the "Regex" extension).
///
/// Scripts are applied to specific placements: user input, AI output, slash
/// command output, world-info content and reasoning blocks. Prompt-only scripts
/// rewrite text on its way to the model; markdown-only scripts rewrite text on
/// its way to the screen.
library;

import 'dart:convert';

/// Where a script applies — bit flags matching SillyTavern's `regex_placement`.
class RegexPlacement {
  static const int userInput = 1;
  static const int aiOutput = 2;
  static const int slashCommand = 3;
  static const int worldInfo = 5;
  static const int reasoning = 6;
}

/// One regex script.
class RegexScript {
  RegexScript({
    this.id = '',
    this.scriptName = '',
    this.findRegex = '',
    this.replaceString = '',
    List<String>? trimStrings,
    List<int>? placement,
    this.disabled = false,
    this.markdownOnly = false,
    this.promptOnly = false,
    this.runOnEdit = false,
    this.substituteRegex = 0,
    this.minDepth = null,
    this.maxDepth = null,
  })  : trimStrings = trimStrings ?? <String>[],
        placement = placement ?? <int>[];

  String id;
  String scriptName;

  /// JavaScript-style regex literal, e.g. `/foo/gi` or `foo`.
  String findRegex;
  String replaceString;
  List<String> trimStrings;
  List<int> placement;
  bool disabled;

  /// Apply only when rendering to the screen (not to the prompt).
  bool markdownOnly;

  /// Apply only when building the prompt (not to the screen).
  bool promptOnly;
  bool runOnEdit;

  /// 0 = none, 1 = raw (macros already substituted), 2 = escaped
  int substituteRegex;
  int? minDepth;
  int? maxDepth;

  bool appliesTo(int placementFlag) => placement.contains(placementFlag);

  /// True when this script should run for the given surface.
  bool runsFor(int placementFlag, {required bool isPrompt, required bool isMarkdown}) {
    if (disabled) return false;
    if (!appliesTo(placementFlag)) return false;
    if (promptOnly && !isPrompt) return false;
    if (markdownOnly && !isMarkdown) return false;
    if (promptOnly && markdownOnly) return false;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'scriptName': scriptName,
        'findRegex': findRegex,
        'replaceString': replaceString,
        'trimStrings': trimStrings,
        'placement': placement,
        'disabled': disabled,
        'markdownOnly': markdownOnly,
        'promptOnly': promptOnly,
        'runOnEdit': runOnEdit,
        'substituteRegex': substituteRegex,
        if (minDepth != null) 'minDepth': minDepth,
        if (maxDepth != null) 'maxDepth': maxDepth,
      };

  factory RegexScript.fromJson(Map<String, dynamic> json) => RegexScript(
        id: (json['id'] ?? '').toString(),
        scriptName: (json['scriptName'] ?? json['script_name'] ?? '').toString(),
        findRegex: (json['findRegex'] ?? json['find_regex'] ?? '').toString(),
        replaceString: (json['replaceString'] ?? json['replace_string'] ?? '').toString(),
        trimStrings: (json['trimStrings'] is List)
            ? (json['trimStrings'] as List).map((e) => e.toString()).toList()
            : <String>[],
        placement: (json['placement'] is List)
            ? (json['placement'] as List).map((e) => int.tryParse(e.toString()) ?? 0).toList()
            : <int>[],
        disabled: json['disabled'] == true,
        markdownOnly: json['markdownOnly'] == true,
        promptOnly: json['promptOnly'] == true,
        runOnEdit: json['runOnEdit'] == true,
        substituteRegex: int.tryParse('${json['substituteRegex'] ?? 0}') ?? 0,
        minDepth: json['minDepth'] is num ? (json['minDepth'] as num).toInt() : null,
        maxDepth: json['maxDepth'] is num ? (json['maxDepth'] as num).toInt() : null,
      );
}

/// A parsed `/pattern/flags` regex literal.
class ParsedRegexLiteral {
  const ParsedRegexLiteral(this.pattern, this.flags);
  final String pattern;
  final String flags;

  bool get caseSensitive => !flags.contains('i');
  bool get multiLine => flags.contains('m');
  bool get dotAll => flags.contains('s');
  bool get global => flags.contains('g');
  bool get unicode => flags.contains('u');

  RegExp toRegExp() => RegExp(
        pattern,
        caseSensitive: caseSensitive,
        multiLine: multiLine,
        dotAll: dotAll,
        unicode: unicode,
      );
}

/// Parses `findRegex` into pattern + flags, tolerating bare patterns.
ParsedRegexLiteral parseRegexLiteral(String source) {
  final trimmed = source.trim();
  if (!trimmed.startsWith('/')) return ParsedRegexLiteral(trimmed, 'g');
  // Find the last unescaped '/'.
  var end = -1;
  for (var i = trimmed.length - 1; i > 0; i--) {
    if (trimmed[i] == '/' && trimmed[i - 1] != r'\') {
      end = i;
      break;
    }
  }
  if (end <= 0) return ParsedRegexLiteral(trimmed, 'g');
  final pattern = trimmed.substring(1, end);
  final flags = trimmed.substring(end + 1);
  return ParsedRegexLiteral(pattern, flags.isEmpty ? 'g' : flags);
}

/// Expands `$1`/`$<name>` style backreferences that Dart's RegExp does not
/// support natively, plus `{{match}}` from SillyTavern.
String _expandReplacement(String replacement, Match match) {
  var out = replacement;
  out = out.replaceAllMapped(RegExp(r'\$(\d+)'), (m) {
    final index = int.tryParse(m.group(1) ?? '') ?? 0;
    if (index < 0 || index > match.groupCount) return '';
    return match.group(index) ?? '';
  });
  out = out.replaceAllMapped(RegExp(r'\$\{(\d+)\}'), (m) {
    final index = int.tryParse(m.group(1) ?? '') ?? 0;
    if (index < 0 || index > match.groupCount) return '';
    return match.group(index) ?? '';
  });
  out = out.replaceAll(r'$&', match.group(0) ?? '');
  out = out.replaceAll('{{match}}', match.group(0) ?? '');
  return out;
}

/// Applies one script to [text]. Returns the input unchanged when the regex is
/// invalid (SillyTavern logs and skips in that case).
String applyScript(String text, RegexScript script) {
  if (script.findRegex.trim().isEmpty) return text;
  final literal = parseRegexLiteral(script.findRegex);
  RegExp regex;
  try {
    regex = literal.toRegExp();
  } catch (_) {
    return text;
  }
  var result = text.replaceAllMapped(regex, (match) => _expandReplacement(script.replaceString, match));
  for (final trim in script.trimStrings) {
    if (trim.isEmpty) continue;
    result = result.replaceAll(trim, '');
  }
  return result;
}

/// Applies every applicable script in order.
///
/// [isPrompt] selects prompt-side scripts; [isMarkdown] selects display-side
/// ones. Scripts with neither flag run on both sides.
String applyRegexScripts(
  String text,
  List<RegexScript> scripts, {
  required int placement,
  required bool isPrompt,
  bool isMarkdown = false,
}) {
  var out = text;
  for (final script in scripts) {
    if (!script.runsFor(placement, isPrompt: isPrompt, isMarkdown: isMarkdown)) continue;
    out = applyScript(out, script);
  }
  return out;
}

/// JSON (de)serialization for a whole script collection.
String encodeRegexScripts(List<RegexScript> scripts) =>
    const JsonEncoder.withIndent('  ').convert(scripts.map((s) => s.toJson()).toList());

List<RegexScript> decodeRegexScripts(String source) {
  final decoded = jsonDecode(source);
  if (decoded is! List) return <RegexScript>[];
  return decoded
      .whereType<Map>()
      .map((e) => RegexScript.fromJson(Map<String, dynamic>.from(e)))
      .toList();
}
