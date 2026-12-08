/// **酒馆助手 / Tavern Helper** (JS-Slash-Runner) compatibility.
///
/// Tavern Helper is a SillyTavern extension that executes external JavaScript in
/// an isolated iframe. Cards built on it carry two things Kelivo can use even
/// though it cannot run the JavaScript:
///
/// 1. **Variables** — `getVariables` / `replaceVariables` over a namespaced
///    store (`chat`, `message`, `global`, `script:<id>`). Importing those values
///    is what makes a stat-block card work: everything else is templating.
/// 2. **Script blocks** — fenced ```html blocks and `<script>` tags that TH
///    renders into an iframe. Those are UI, never prompt text, so they are
///    detected and stripped rather than fed to the model as garbage.
///
/// Executing the JavaScript itself is out of scope by construction: Kelivo has
/// no JS runtime. Cards that put logic in scripts will import, and the script
/// blocks are reported so the user knows what did not come across.
library;

import 'dart:convert';

/// Namespace a variable lives in, mirroring TH's `{type: …}` option object.
enum TavernHelperScope {
  chat('chat'),
  message('message'),
  global('global'),
  script('script'),

  /// Anything we could not classify; kept so values are never silently dropped.
  unknown('unknown');

  const TavernHelperScope(this.wireName);

  final String wireName;

  static TavernHelperScope fromWire(Object? value) {
    final name = '${value ?? ''}'.toLowerCase().trim();
    for (final scope in TavernHelperScope.values) {
      if (scope.wireName == name) return scope;
    }
    return TavernHelperScope.unknown;
  }
}

/// A variable value plus where it came from.
class TavernHelperVariable {
  const TavernHelperVariable({
    required this.name,
    required this.value,
    this.scope = TavernHelperScope.chat,
    this.scriptId,
  });

  final String name;
  final Object? value;
  final TavernHelperScope scope;

  /// Set when [scope] is [TavernHelperScope.script].
  final String? scriptId;

  @override
  String toString() => '${scope.wireName}:$name';
}

/// A parsed Tavern Helper variable export.
class TavernHelperVariableSet {
  const TavernHelperVariableSet({
    this.variables = const <String, Object?>{},
    this.globalVariables = const <String, Object?>{},
    this.messageVariables = const <int, Map<String, Object?>>{},
    this.scriptVariables = const <String, Map<String, Object?>>{},
    this.notes = const <String>[],
  });

  final Map<String, Object?> variables;
  final Map<String, Object?> globalVariables;

  /// Keyed by message index from the end of the chat (0 = newest).
  final Map<int, Map<String, Object?>> messageVariables;

  /// Keyed by `script_id`.
  final Map<String, Map<String, Object?>> scriptVariables;

  final List<String> notes;

  bool get isEmpty =>
      variables.isEmpty &&
      globalVariables.isEmpty &&
      messageVariables.isEmpty &&
      scriptVariables.isEmpty;

  int get totalCount =>
      variables.length +
      globalVariables.length +
      scriptVariables.length +
      messageVariables.values.fold<int>(0, (sum, entry) => sum + entry.length);

  /// Every variable, flattened, for display in an import report.
  List<TavernHelperVariable> get all => <TavernHelperVariable>[
        for (final entry in variables.entries)
          TavernHelperVariable(name: entry.key, value: entry.value),
        for (final entry in globalVariables.entries)
          TavernHelperVariable(
            name: entry.key,
            value: entry.value,
            scope: TavernHelperScope.global,
          ),
        for (final entry in scriptVariables.entries)
          for (final variable in entry.value.entries)
            TavernHelperVariable(
              name: variable.key,
              value: variable.value,
              scope: TavernHelperScope.script,
              scriptId: entry.key,
            ),
        for (final message in messageVariables.entries)
          for (final variable in message.value.entries)
            TavernHelperVariable(
              name: 'm${message.key}.${variable.key}',
              value: variable.value,
              scope: TavernHelperScope.message,
            ),
      ];
}

/// Parser for Tavern Helper variable payloads.
///
/// Accepts every shape seen in the wild rather than demanding one:
///
/// ```json
/// {"variables": {"hp": 100}}
/// {"chat": {"hp": 100}, "global": {"route": "A"}}
/// {"hp": 100}
/// ```
///
/// Values that are JSON strings are decoded one level, because TH stores nested
/// objects that way when written from `replaceVariables`.
TavernHelperVariableSet parseTavernHelperVariables(String source) {
  Object? decoded;
  try {
    decoded = jsonDecode(source);
  } on FormatException {
    return TavernHelperVariableSet(notes: <String>['不是合法的 JSON']);
  }
  if (decoded is! Map) {
    return TavernHelperVariableSet(notes: <String>['变量导出不是 JSON 对象']);
  }
  return _fromMap(decoded);
}

TavernHelperVariableSet _fromMap(Map<dynamic, dynamic> map) {
  final variables = <String, Object?>{};
  final globals = <String, Object?>{};
  final messages = <int, Map<String, Object?>>{};
  final scripts = <String, Map<String, Object?>>{};
  final notes = <String>[];

  void absorb(Map<dynamic, dynamic> target, Map<String, Object?> into) {
    for (final entry in target.entries) {
      into['${entry.key}'] = _normalizeValue(entry.value);
    }
  }

  for (final entry in map.entries) {
    final key = '${entry.key}';
    final value = entry.value;
    switch (key) {
      case 'variables':
      case 'chat':
      case 'chatVariables':
      case 'chat_variables':
        if (value is Map) absorb(value, variables);
        continue;
      case 'global':
      case 'globals':
      case 'globalVariables':
      case 'global_variables':
        if (value is Map) absorb(value, globals);
        continue;
      case 'message':
      case 'messageVariables':
        if (value is Map) {
          for (final messageEntry in value.entries) {
            final index = int.tryParse('${messageEntry.key}') ?? 0;
            final bag = <String, Object?>{};
            if (messageEntry.value is Map) {
              absorb(messageEntry.value as Map, bag);
            }
            messages[index] = bag;
          }
        }
        continue;
      case 'script':
      case 'scripts':
      case 'scriptVariables':
        if (value is Map) {
          for (final scriptEntry in value.entries) {
            final bag = <String, Object?>{};
            if (scriptEntry.value is Map) {
              absorb(scriptEntry.value as Map, bag);
            }
            scripts['${scriptEntry.key}'] = bag;
          }
        }
        continue;
      case 'message_variables':
        continue;
    }
    // Anything unrecognised at the top level is treated as a chat variable, so a
    // bare `{"hp": 100}` export imports intact.
    if (value is! Map) {
      variables[key] = _normalizeValue(value);
    }
  }

  if (variables.isEmpty &&
      globals.isEmpty &&
      messages.isEmpty &&
      scripts.isEmpty) {
    notes.add('空变量集合');
  }
  return TavernHelperVariableSet(
    variables: variables,
    globalVariables: globals,
    messageVariables: messages,
    scriptVariables: scripts,
    notes: notes,
  );
}

Object? _normalizeValue(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        return jsonDecode(trimmed);
      } on FormatException {
        return value;
      }
    }
    return value;
  }
  return value;
}

// -----------------------------------------------------------------------------
// Script blocks
// -----------------------------------------------------------------------------

/// A block of content that Tavern Helper would execute as UI.
class TavernHelperScriptBlock {
  const TavernHelperScriptBlock({
    required this.kind,
    required this.source,
    required this.start,
    required this.end,
  });

  /// `html-fence` | `json-fence` | `script-tag` | `style-tag`
  final String kind;

  final String source;
  final int start;
  final int end;

  @override
  String toString() => '$kind (${source.length} chars)';
}

/// Finds the blocks TH would turn into an iframe rather than send to the model.
///
/// Prompt assembly must strip these: a rendered status bar is not context, and
/// shipping a few kilobytes of `<div>` into the prompt wastes the budget and
/// confuses the model.
List<TavernHelperScriptBlock> findTavernHelperScriptBlocks(String content) {
  final blocks = <TavernHelperScriptBlock>[];

  // Markdown fences open with an info string (```html) and close with a bare
  // ``` — searching for the opening fence again would run to the end of the
  // document and swallow everything after it.
  void scanFence(String openFence, String closeFence, String kind) {
    var index = 0;
    while (true) {
      final open = content.indexOf(openFence, index);
      if (open < 0) break;
      final close = content.indexOf(closeFence, open + openFence.length);
      if (close < 0) {
        blocks.add(
          TavernHelperScriptBlock(
            kind: kind,
            source: content.substring(open),
            start: open,
            end: content.length,
          ),
        );
        break;
      }
      blocks.add(
        TavernHelperScriptBlock(
          kind: kind,
          source: content.substring(open, close + closeFence.length),
          start: open,
          end: close + closeFence.length,
        ),
      );
      index = close + closeFence.length;
    }
  }

  scanFence('```html', '```', 'html-fence');
  scanFence('```xml', '```', 'html-fence');

  for (final tag in const <String>['script', 'style']) {
    final pattern = RegExp(
      '<$tag[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    );
    for (final match in pattern.allMatches(content)) {
      blocks.add(
        TavernHelperScriptBlock(
          kind: '$tag-tag',
          source: match.group(0)!,
          start: match.start,
          end: match.end,
        ),
      );
    }
  }

  blocks.sort((a, b) => a.start.compareTo(b.start));
  return blocks;
}

/// Removes [blocks] from [content], leaving a short marker instead.
///
/// The marker is deliberately visible so a user reading the assembled prompt can
/// tell that something was removed rather than wondering where the content went.
String stripTavernHelperScriptBlocks(
  String content, {
  List<TavernHelperScriptBlock>? blocks,
  String marker = '<!-- 酒馆助手脚本块已省略 -->',
}) {
  final found = blocks ?? findTavernHelperScriptBlocks(content);
  if (found.isEmpty) return content;
  final buffer = StringBuffer();
  var index = 0;
  for (final block in found) {
    if (block.start < index) continue;
    buffer.write(content.substring(index, block.start));
    buffer.write(marker);
    index = block.end;
  }
  buffer.write(content.substring(index));
  return buffer.toString();
}
