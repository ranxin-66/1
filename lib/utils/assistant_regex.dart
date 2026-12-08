import 'protected_text.dart';
import '../core/models/assistant.dart';
import '../core/models/assistant_regex.dart';

final Map<String, RegExp?> _compiledPatternCache = <String, RegExp?>{};
const int _maxCompiledPatternCacheSize = 256;

enum AssistantRegexTransformTarget {
  /// Persist-time transform. Changes stored content.
  persist,

  /// Visual-only transform. Only affects what is rendered.
  visual,

  /// Send-time transform. Only affects content sent to the model.
  send,
}

String applyAssistantRegexes(
  String input, {
  required Assistant? assistant,
  required AssistantRegexScope scope,
  required AssistantRegexTransformTarget target,
}) {
  if (input.isEmpty) return input;
  if (assistant == null) return input;
  if (assistant.regexRules.isEmpty) return input;

  var out = input;
  for (final (regex, replacement) in _activeRules(assistant, scope, target)) {
    out = out.replaceAllMapped(
      regex,
      (match) => _expandReplacement(replacement, match),
    );
  }
  return out;
}

ProtectedText applyAssistantRegexesProtected(
  ProtectedText input, {
  required Assistant? assistant,
  required AssistantRegexScope scope,
  required AssistantRegexTransformTarget target,
}) {
  if (input.text.isEmpty || assistant == null || assistant.regexRules.isEmpty) {
    return input;
  }
  var out = input;
  for (final (regex, replacement) in _activeRules(assistant, scope, target)) {
    out = out.replaceAllMapped(
      regex,
      (match) => _expandReplacement(replacement, match),
    );
  }
  return out;
}

Iterable<(RegExp, String)> _activeRules(
  Assistant assistant,
  AssistantRegexScope scope,
  AssistantRegexTransformTarget target,
) sync* {
  for (final rule in assistant.regexRules) {
    if (!rule.enabled) continue;
    if (!rule.scopes.contains(scope)) continue;
    if (rule.visualOnly) {
      if (target != AssistantRegexTransformTarget.visual) continue;
    } else if (rule.replaceOnly) {
      if (target != AssistantRegexTransformTarget.send) continue;
    } else {
      if (target != AssistantRegexTransformTarget.persist) continue;
    }
    final pattern = rule.pattern.trim();
    if (pattern.isEmpty) continue;
    if (!_compiledPatternCache.containsKey(pattern) &&
        _compiledPatternCache.length >= _maxCompiledPatternCacheSize) {
      _compiledPatternCache.clear();
    }
    final regex = _compiledPatternCache.putIfAbsent(
      pattern,
      () => _compileRulePattern(pattern),
    );
    if (regex == null) continue;
    yield (regex, rule.replacement);
  }
}

/// Compiles a rule pattern, accepting both plain patterns and the
/// `/pattern/flags` literals that SillyTavern and other clients store.
///
/// Without this, a rule imported from SillyTavern (`"/\\bfoo\\b/gi"`) is fed to
/// `RegExp` verbatim, fails to compile, and is silently skipped — the rules look
/// imported but never run.
///
/// Supported flags: `i` (case-insensitive), `m` (multiline), `s` (dotAll),
/// `u` (unicode). `g` and `y` are accepted and ignored, because Dart drives
/// matching explicitly rather than through a stateful lastIndex.
///
/// Returns null when the pattern cannot be compiled.
RegExp? _compileRulePattern(String pattern) {
  var source = pattern;
  var caseInsensitive = false;
  var multiLine = false;
  var dotAll = false;
  var unicode = false;

  if (source.length >= 2 && source.startsWith('/')) {
    // Find the last unescaped '/' — the pattern body may contain slashes.
    var end = -1;
    for (var i = source.length - 1; i > 0; i--) {
      if (source[i] != '/') continue;
      var backslashes = 0;
      for (var j = i - 1; j > 0 && source[j] == r'\'; j--) {
        backslashes++;
      }
      if (backslashes.isEven) {
        end = i;
        break;
      }
    }
    if (end > 0) {
      final flags = source.substring(end + 1);
      if (RegExp(r'^[gimsuy]*$').hasMatch(flags)) {
        source = source.substring(1, end);
        caseInsensitive = flags.contains('i');
        multiLine = flags.contains('m');
        dotAll = flags.contains('s');
        unicode = flags.contains('u');
      }
    }
  }

  try {
    return RegExp(
      source,
      caseSensitive: !caseInsensitive,
      multiLine: multiLine,
      dotAll: dotAll,
      unicode: unicode,
    );
  } catch (_) {
    return null;
  }
}

/// Expands replacement string with capture group references ($0, $1, $2, etc.)
String _expandReplacement(String replacement, Match match) {
  // Pattern to match $0, $1, $2, ... $99
  final refPattern = RegExp(r'\$(\d{1,2})');
  return replacement.replaceAllMapped(refPattern, (m) {
    final groupIndex = int.parse(m.group(1)!);
    if (groupIndex <= match.groupCount) {
      return match.group(groupIndex) ?? '';
    }
    // Return original reference if group doesn't exist
    return m.group(0)!;
  });
}
