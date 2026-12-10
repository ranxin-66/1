/// Scoped SillyTavern STscript engine.
///
/// SillyTavern lets the user type `/setvar mood=happy` (and friends) in the
/// chat box to drive variables, small conditionals and output. Kelivo kept a
/// minimal slash handler instead; this file implements a real, deliberately
/// small subset of STscript so those scripts work without pulling in the whole
/// SillyTavern macro/script stack.
///
/// Scope, on purpose:
///   * variables      `/setvar /getvar /addvar /incvar /decvar /delvar /listvar`
///                    plus the `global` twins (`/setglobalvar` … `/listglobalvar`)
///   * output / flow  `/pass /echo /sys /comment /send`
///   * control flow   `/if … {:else} … {:/if}`, `/while … {:/while}`, `/break`
///   * macros         `{{getvar::x}}`, `{{getglobalvar::x}}`, `{{.}}`/`{{pipe}}`,
///                    and bare `{{x}}` (chat scope first, then global)
///
/// Tolerance rule: anything this engine does not own comes back as
/// `handled: false` so the caller keeps its existing behaviour — a plain chat
/// message that happens to start with `/` is never eaten.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Result of one [StScriptRunner.execute] call.
class StScriptResult {
  const StScriptResult({
    required this.visibleText,
    required this.systemTexts,
    required this.handled,
    this.error,
    this.sendToModel,
  });

  /// Text produced by `/echo`, `/listvar` and bare script text. The caller
  /// renders it as a local note; it is never sent to the model.
  final String visibleText;

  /// Texts collected by `/sys`. The caller decides where the next request
  /// should pick them up.
  final List<String> systemTexts;

  /// True only when the script ran to completion without error. When false the
  /// caller must fall back to its previous handling.
  final bool handled;

  /// Parser/evaluator error, if any. Null for "not my command".
  final String? error;

  /// Payload of the last `/send` command.
  final String? sendToModel;

  bool get hasVisibleText => visibleText.trim().isNotEmpty;

  @override
  String toString() =>
      'StScriptResult(handled: $handled, error: $error, '
      'visible: ${visibleText.length} chars, sys: ${systemTexts.length})';
}

/// Chat-scoped and global STscript variables.
///
/// Chat scope is memory-only and keyed by conversation id; the global scope is
/// persisted as a JSON map in [SharedPreferences], mirroring the pattern used
/// by `StExpressionStore` in `st_expressions.dart`.
class StScriptVariableStore {
  StScriptVariableStore._();

  static final StScriptVariableStore instance = StScriptVariableStore._();

  static const String _kGlobalVars = 'st_global_vars_v1';

  /// Scope key used when no conversation id is available.
  static const String _kAnonymousScope = '__anonymous__';

  final Map<String, Map<String, Object?>> _chatScoped =
      <String, Map<String, Object?>>{};

  final Map<String, List<String>> _pendingSystem =
      <String, List<String>>{};

  Map<String, Object?> _global = <String, Object?>{};

  bool _loaded = false;

  /// Mutable global variable map. Mutate the map (do not replace it) and call
  /// [save] afterwards.
  Map<String, Object?> get globalVariables => _global;

  /// Mutable map of chat-scoped variables for [conversationId].
  Map<String, Object?> chatScope(String? conversationId) {
    final key = (conversationId == null || conversationId.isEmpty)
        ? _kAnonymousScope
        : conversationId;
    return _chatScoped.putIfAbsent(key, () => <String, Object?>{});
  }

  /// Queues a `/sys` text for the next request of [conversationId].
  void addPendingSystemText(String? conversationId, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final key = (conversationId == null || conversationId.isEmpty)
        ? _kAnonymousScope
        : conversationId;
    _pendingSystem.putIfAbsent(key, () => <String>[]).add(trimmed);
  }

  /// Drains the queued `/sys` texts for [conversationId].
  List<String> takePendingSystemTexts(String? conversationId) {
    final key = (conversationId == null || conversationId.isEmpty)
        ? _kAnonymousScope
        : conversationId;
    final pending = _pendingSystem.remove(key);
    if (pending == null || pending.isEmpty) return const <String>[];
    return List<String>.unmodifiable(pending);
  }

  /// Loads the global scope once. Safe to call before every execution.
  Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kGlobalVars);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _global = <String, Object?>{
            for (final entry in decoded.entries)
              entry.key.toString(): entry.value as Object?,
          };
        }
      }
    } catch (error) {
      debugPrint('StScriptVariableStore load failed: $error');
      _global = <String, Object?>{};
    }
    _loaded = true;
  }

  /// Persists the global scope. Failures are swallowed: variables are a
  /// convenience, not chat state that may break a send.
  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kGlobalVars, jsonEncode(_global));
    } catch (error) {
      debugPrint('StScriptVariableStore save failed: $error');
    }
  }

  /// Drops chat-scoped variables for one conversation.
  void clearChatScope(String? conversationId) {
    final key = (conversationId == null || conversationId.isEmpty)
        ? _kAnonymousScope
        : conversationId;
    _chatScoped.remove(key);
    _pendingSystem.remove(key);
  }

  /// Test/debug helper: forgets everything, including the cached global scope.
  void clearAll() {
    _chatScoped.clear();
    _pendingSystem.clear();
    _global = <String, Object?>{};
    _loaded = false;
  }
}

/// Node in the parsed script tree.
abstract class _StNode {
  const _StNode();
}

/// One command line (or one run of bare text).
class _StCommandNode extends _StNode {
  const _StCommandNode(this.text);

  final String text;
}

/// One block marker written as `{:…}`, e.g. `{:else}` or `{:/if}`.
class _StMarkerNode extends _StNode {
  const _StMarkerNode(this.marker);

  /// Normalised marker: `else`, `/if`, `/while`, or `noop`.
  final String marker;
}

/// A split command: name (lower-case, no slash) plus the raw argument string.
class _StCommand {
  const _StCommand(this.name, this.args);

  final String name;
  final String args;
}

/// `name=value` or `name value` pair for the variable commands.
class _StAssignment {
  const _StAssignment(this.name, this.value);

  final String name;
  final String value;
}

/// Brackets of an `/if` block inside the flat node list.
class _StIfBounds {
  const _StIfBounds(this.elseIndex, this.closeIndex);

  /// Index of the matching `{:else}`, or -1 when there is none.
  final int elseIndex;

  /// Index of the matching `{:/if}`, or -1 when unterminated.
  final int closeIndex;
}

/// Runs one STscript text and reports what the caller should do with it.
///
/// A runner instance is meant for a single [execute] call; state is reset at
/// the start of every run, so reusing one is safe but not useful.
class StScriptRunner {
  StScriptRunner({
    this.conversationId,
    StScriptVariableStore? store,
    int maxStatements = 400,
  })  : _store = store ?? StScriptVariableStore.instance,
        _maxStatements = maxStatements;

  /// Upper bound on `/while` iterations of a single loop.
  static const int kMaxWhileIterations = 100;

  /// Commands this engine claims. Everything else returns `handled: false`.
  static const Set<String> kSupportedCommands = <String>{
    'setvar',
    'getvar',
    'addvar',
    'incvar',
    'decvar',
    'delvar',
    'listvar',
    'setglobalvar',
    'getglobalvar',
    'addglobalvar',
    'listglobalvar',
    'pass',
    'echo',
    'sys',
    'comment',
    'send',
    'if',
    'while',
    'break',
  };

  /// Commands that keep their old handling in the chat controller.
  static const Set<String> kHostCommands = <String>{
    'continue',
    'regenerate',
    'send',
    'new',
    'help',
  };

  static const List<String> _symbolOperators = <String>[
    '>=',
    '<=',
    '==',
    '!=',
    '>',
    '<',
  ];

  final String? conversationId;
  final StScriptVariableStore _store;
  final int _maxStatements;

  /// Collected `/echo`, `/listvar` and bare-text output.
  final StringBuffer output = StringBuffer();

  /// Texts collected by `/sys`, in order.
  final List<String> systemTexts = <String>[];

  final List<String> _pipeHistory = <String>[];

  String _pipe = '';
  String? _sendToModel;
  String? _error;
  bool _breakSignal = false;
  bool _globalsDirty = false;
  int _statements = 0;
  int _loopTicks = 0;

  /// Chat-scoped variables for [conversationId].
  Map<String, Object?> get local => _store.chatScope(conversationId);

  /// Global variables, shared across conversations and persisted.
  Map<String, Object?> get global => _store.globalVariables;

  /// Output collected so far, as a single string.
  String get visibleText => output.toString();

  /// Error raised by the last execution, if any.
  String? get error => _error;

  /// Payload of the last `/send`, if any.
  String? get sendToModel => _sendToModel;

  /// Executes [script].
  ///
  /// [deferCommands] lists command names the host answers itself (for example
  /// `send`, which the chat controller already implements); those return
  /// `handled: false` so the host keeps its behaviour.
  Future<StScriptResult> execute(
    String script, {
    Set<String> deferCommands = const <String>{},
  }) async {
    _reset();
    await _store.load();

    if (script.trim().isEmpty) return _finish(handled: false);

    final nodes = _parse(script);
    final firstName = _firstCommandName(nodes);
    if (firstName == null) return _finish(handled: false);
    if (!kSupportedCommands.contains(firstName)) {
      // Not our command: stay silent so the host's own handler runs.
      return _finish(handled: false);
    }
    if (deferCommands.contains(firstName)) {
      return _finish(handled: false);
    }

    try {
      await _runRange(nodes, 0, nodes.length);
    } catch (failure, stackTrace) {
      debugPrint('StScriptRunner failed: $failure');
      debugPrintStack(stackTrace: stackTrace);
      _error = '脚本执行异常：$failure';
    }

    if (_globalsDirty) {
      _globalsDirty = false;
      await _store.save();
    }

    return _finish(handled: _error == null);
  }

  // ── execution ──────────────────────────────────────────────────────────

  void _reset() {
    output.clear();
    systemTexts.clear();
    _pipeHistory.clear();
    _pipe = '';
    _sendToModel = null;
    _error = null;
    _breakSignal = false;
    _globalsDirty = false;
    _statements = 0;
    _loopTicks = 0;
  }

  StScriptResult _finish({required bool handled}) {
    return StScriptResult(
      visibleText: output.toString(),
      systemTexts: List<String>.unmodifiable(systemTexts),
      handled: handled,
      error: _error,
      sendToModel: _sendToModel,
    );
  }

  Future<void> _runRange(List<_StNode> nodes, int start, int end) async {
    var index = start;
    while (index < end) {
      if (_error != null) return;
      if (_breakSignal) return;

      final node = nodes[index];
      if (node is _StMarkerNode) {
        // A marker whose opener was already consumed (or a stray one). Both are
        // harmless: skip it and keep going.
        index++;
        continue;
      }
      final commandNode = node as _StCommandNode;
      _statements++;
      if (_statements > _maxStatements) {
        _error = '脚本语句超出预算';
        return;
      }

      final raw = commandNode.text;
      if (!raw.trim().startsWith('/')) {
        // Bare text inside a script behaves like `/echo`.
        final text = _expand(raw.trim());
        if (text.isNotEmpty) _writeOutput(text);
        index++;
        continue;
      }

      final command = _splitCommand(raw);
      if (command == null) {
        index++;
        continue;
      }

      if (command.name == 'if') {
        final afterIf = await _runIf(nodes, index, end, command.args);
        if (afterIf < 0) return;
        index = afterIf;
        continue;
      }
      if (command.name == 'while') {
        final afterWhile = await _runWhile(nodes, index, end, command.args);
        if (afterWhile < 0) return;
        index = afterWhile;
        continue;
      }
      if (command.name == 'break') {
        _breakSignal = true;
        return;
      }

      _runSimpleCommand(command.name, command.args);
      if (_error != null) return;
      index++;
    }
  }

  /// Runs an `/if` at [index]; returns the index to continue at, or -1 to stop.
  Future<int> _runIf(
    List<_StNode> nodes,
    int index,
    int end,
    String args,
  ) async {
    final condition = _evaluateCondition(args);
    if (condition == null) return -1;

    final bounds = _scanIf(nodes, index + 1, end);
    if (bounds.closeIndex < 0) {
      _error = '/if 缺少 {:/if}';
      return -1;
    }

    if (condition) {
      final thenEnd =
          bounds.elseIndex >= 0 ? bounds.elseIndex : bounds.closeIndex;
      await _runRange(nodes, index + 1, thenEnd);
    } else if (bounds.elseIndex >= 0) {
      await _runRange(nodes, bounds.elseIndex + 1, bounds.closeIndex);
    }

    if (_error != null || _breakSignal) return -1;
    return bounds.closeIndex + 1;
  }

  /// Runs a `/while` at [index]; returns the index to continue at, or -1.
  Future<int> _runWhile(
    List<_StNode> nodes,
    int index,
    int end,
    String args,
  ) async {
    final closeIndex = _scanWhileEnd(nodes, index + 1, end);
    if (closeIndex < 0) {
      _error = '/while 缺少 {:/while}';
      return -1;
    }

    var iterations = 0;
    while (iterations < kMaxWhileIterations) {
      final condition = _evaluateCondition(args);
      if (condition == null) return -1;
      if (!condition) break;

      iterations++;
      _loopTicks++;
      if (_loopTicks > _maxStatements) {
        _error = '循环超出预算';
        return -1;
      }

      await _runRange(nodes, index + 1, closeIndex);
      if (_error != null) return -1;
      if (_breakSignal) {
        _breakSignal = false;
        break;
      }
    }

    return closeIndex + 1;
  }

  /// Synchronous commands: variables, output, flow helpers.
  void _runSimpleCommand(String name, String args) {
    switch (name) {
      case 'setvar':
        _assign(local, args, append: false);
        return;
      case 'addvar':
        _assign(local, args, append: true);
        return;
      case 'setglobalvar':
        _assign(global, args, append: false, persist: true);
        return;
      case 'addglobalvar':
        _assign(global, args, append: true, persist: true);
        return;
      case 'getvar':
        _setPipe(_read(local, _nameArg(args)));
        return;
      case 'getglobalvar':
        _setPipe(_read(global, _nameArg(args)));
        return;
      case 'incvar':
        _step(local, args, 1);
        return;
      case 'decvar':
        _step(local, args, -1);
        return;
      case 'delvar':
        final localKey = _nameArg(args);
        if (localKey.isEmpty) {
          _error = '/delvar 需要变量名';
          return;
        }
        local.remove(localKey);
        return;
      case 'listvar':
        _writeOutput(_listScope(local));
        return;
      case 'listglobalvar':
        _writeOutput(_listScope(global));
        return;
      case 'pass':
        _setPipe(_expand(args));
        return;
      case 'echo':
        final echoText = _expand(args);
        _setPipe(echoText);
        _writeOutput(echoText);
        return;
      case 'sys':
        final sysText = _expand(args).trim();
        if (sysText.isNotEmpty) systemTexts.add(sysText);
        return;
      case 'comment':
        // Never sent anywhere: dropped on the floor by design.
        return;
      case 'send':
        _sendToModel = _expand(args).trim();
        return;
      default:
        _error = '未知命令 /$name';
        return;
    }
  }

  // ── variables ─────────────────────────────────────────────────────────

  void _assign(
    Map<String, Object?> scope,
    String args, {
    required bool append,
    bool persist = false,
  }) {
    final assignment = _splitAssignment(args);
    if (assignment == null || assignment.name.isEmpty) {
      _error = '缺少变量名';
      return;
    }
    final value = _expand(assignment.value);
    if (!append) {
      scope[assignment.name] = value;
    } else {
      final existing = scope[assignment.name];
      if (existing == null) {
        scope[assignment.name] = value;
      } else {
        final left = _tryNum(_stringOf(existing));
        final right = _tryNum(value);
        if (left != null && right != null) {
          scope[assignment.name] = left + right;
        } else {
          scope[assignment.name] = '${_stringOf(existing)}$value';
        }
      }
    }
    if (persist) _globalsDirty = true;
  }

  void _step(
    Map<String, Object?> scope,
    String args,
    int delta, {
    bool persist = false,
  }) {
    final key = _nameArg(args);
    if (key.isEmpty) {
      _error = delta > 0 ? '/incvar 需要变量名' : '/decvar 需要变量名';
      return;
    }
    final current = _tryNum(_stringOf(scope[key])) ?? 0;
    scope[key] = current + delta;
    if (persist) _globalsDirty = true;
  }

  String _read(Map<String, Object?> scope, String key) {
    if (key.isEmpty) {
      _error = '缺少变量名';
      return '';
    }
    return _stringOf(scope[key]);
  }

  String _listScope(Map<String, Object?> scope) {
    if (scope.isEmpty) return '（没有变量）';
    final keys = scope.keys.toList()..sort();
    final buffer = StringBuffer();
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) buffer.write('\n');
      buffer.write('${keys[i]} = ${_stringOf(scope[keys[i]])}');
    }
    return buffer.toString();
  }

  // ── conditions ────────────────────────────────────────────────────────

  bool? _evaluateCondition(String rawArgs) {
    final expanded = _expand(rawArgs).trim();
    if (expanded.isEmpty) {
      _error = '/if 与 /while 需要条件';
      return null;
    }

    final tokens = expanded.split(RegExp(r'\s+'));
    for (var i = 0; i < tokens.length; i++) {
      final operator = _normalizeOperator(tokens[i]);
      if (operator == null) continue;
      final left = tokens.sublist(0, i).join(' ').trim();
      final right = tokens.sublist(i + 1).join(' ').trim();
      if (left.isEmpty || right.isEmpty) {
        _error = '条件不完整：$expanded';
        return null;
      }
      final result = _compare(left, right, operator);
      if (result == null) {
        _error = '无法比较：$expanded';
        return null;
      }
      return result;
    }

    // Operators glued to their operands, e.g. `5>=3`.
    for (final symbol in _symbolOperators) {
      final at = expanded.indexOf(symbol);
      if (at <= 0) continue;
      if (at + symbol.length >= expanded.length) continue;
      final operator = _normalizeOperator(symbol);
      if (operator == null) continue;
      final left = expanded.substring(0, at).trim();
      final right = expanded.substring(at + symbol.length).trim();
      if (left.isEmpty || right.isEmpty) continue;
      final result = _compare(left, right, operator);
      if (result == null) {
        _error = '无法比较：$expanded';
        return null;
      }
      return result;
    }

    _error = '无法识别条件：$expanded';
    return null;
  }

  String? _normalizeOperator(String token) {
    switch (token.toLowerCase()) {
      case 'eq':
      case '==':
        return 'eq';
      case 'neq':
      case 'ne':
      case '!=':
        return 'neq';
      case 'gt':
      case '>':
        return 'gt';
      case 'gte':
      case '>=':
        return 'gte';
      case 'lt':
      case '<':
        return 'lt';
      case 'lte':
      case '<=':
        return 'lte';
      default:
        return null;
    }
  }

  bool? _compare(String left, String right, String operator) {
    final leftNumber = _tryNum(left);
    final rightNumber = _tryNum(right);
    if (leftNumber != null && rightNumber != null) {
      switch (operator) {
        case 'eq':
          return leftNumber == rightNumber;
        case 'neq':
          return leftNumber != rightNumber;
        case 'gt':
          return leftNumber > rightNumber;
        case 'gte':
          return leftNumber >= rightNumber;
        case 'lt':
          return leftNumber < rightNumber;
        case 'lte':
          return leftNumber <= rightNumber;
        default:
          return null;
      }
    }
    final comparison = left.compareTo(right);
    switch (operator) {
      case 'eq':
        return comparison == 0;
      case 'neq':
        return comparison != 0;
      case 'gt':
        return comparison > 0;
      case 'gte':
        return comparison >= 0;
      case 'lt':
        return comparison < 0;
      case 'lte':
        return comparison <= 0;
      default:
        return null;
    }
  }

  // ── block scanning ────────────────────────────────────────────────────

  _StIfBounds _scanIf(List<_StNode> nodes, int from, int end) {
    var depth = 0;
    var elseIndex = -1;
    final limit = end < nodes.length ? end : nodes.length;
    for (var i = from; i < limit; i++) {
      final node = nodes[i];
      if (node is _StCommandNode) {
        final name = _commandName(node.text);
        if (name == 'if' || name == 'while') depth++;
        continue;
      }
      final marker = (node as _StMarkerNode).marker;
      if (marker == '/if' || marker == '/while') {
        if (depth > 0) {
          depth--;
          continue;
        }
        if (marker == '/if') {
          return _StIfBounds(elseIndex, i);
        }
        continue;
      }
      if (marker == 'else' && depth == 0 && elseIndex < 0) {
        elseIndex = i;
      }
    }
    return _StIfBounds(elseIndex, -1);
  }

  int _scanWhileEnd(List<_StNode> nodes, int from, int end) {
    var depth = 0;
    final limit = end < nodes.length ? end : nodes.length;
    for (var i = from; i < limit; i++) {
      final node = nodes[i];
      if (node is _StCommandNode) {
        final name = _commandName(node.text);
        if (name == 'if' || name == 'while') depth++;
        continue;
      }
      final marker = (node as _StMarkerNode).marker;
      if (marker == '/if' || marker == '/while') {
        if (depth > 0) {
          depth--;
          continue;
        }
        if (marker == '/while') return i;
      }
    }
    return -1;
  }

  // ── parsing ───────────────────────────────────────────────────────────

  /// Splits [script] into command nodes and `{:…}` markers.
  ///
  /// Separators are newlines and `|` (outside quotes). `\|`, `\{`, `\}` and
  /// `\\` are literal escapes; any other backslash stays as typed so Windows
  /// paths survive an `/echo`.
  List<_StNode> _parse(String script) {
    final nodes = <_StNode>[];
    final buffer = StringBuffer();
    var inQuotes = false;
    var index = 0;
    final length = script.length;

    void flush() {
      // A stray quote must not swallow the rest of the script.
      inQuotes = false;
      final text = buffer.toString().trim();
      buffer.clear();
      if (text.isEmpty) return;
      nodes.add(_StCommandNode(text));
    }

    while (index < length) {
      final ch = script[index];

      if (ch == '\\' && index + 1 < length) {
        final next = script[index + 1];
        if (next == '|' || next == '{' || next == '}' || next == '\\') {
          buffer.write(next);
          index += 2;
          continue;
        }
        buffer.write(ch);
        index++;
        continue;
      }

      if (ch == '{' && index + 1 < length && script[index + 1] == '{') {
        final macroEnd = script.indexOf('}}', index + 2);
        if (macroEnd < 0) {
          buffer.write(script.substring(index));
          index = length;
          break;
        }
        buffer.write(script.substring(index, macroEnd + 2));
        index = macroEnd + 2;
        continue;
      }

      if (ch == '{' && index + 1 < length && script[index + 1] == ':') {
        final markerEnd = script.indexOf('}', index + 2);
        if (markerEnd < 0) {
          buffer.write(script.substring(index));
          index = length;
          break;
        }
        flush();
        nodes.add(_StMarkerNode(_normalizeMarker(
          script.substring(index + 2, markerEnd),
        )));
        index = markerEnd + 1;
        continue;
      }

      if (ch == '"') {
        inQuotes = !inQuotes;
        buffer.write(ch);
        index++;
        continue;
      }

      if (!inQuotes && (ch == '|' || ch == '\n' || ch == '\r')) {
        flush();
        index++;
        continue;
      }

      buffer.write(ch);
      index++;
    }

    flush();
    return nodes;
  }

  String _normalizeMarker(String inner) {
    final value = inner.trim().toLowerCase();
    switch (value) {
      case 'else':
        return 'else';
      case '/if':
        return '/if';
      case '/while':
        return '/while';
      default:
        return 'noop';
    }
  }

  String? _firstCommandName(List<_StNode> nodes) {
    for (final node in nodes) {
      if (node is _StCommandNode) {
        if (!node.text.trim().startsWith('/')) return null;
        final command = _splitCommand(node.text);
        if (command == null) return null;
        return command.name;
      }
    }
    return null;
  }

  String _commandName(String text) {
    final command = _splitCommand(text);
    return command == null ? '' : command.name;
  }

  _StCommand? _splitCommand(String text) {
    var body = text.trim();
    if (body.isEmpty) return null;
    if (body.startsWith('/')) body = body.substring(1).trimLeft();
    if (body.isEmpty) return null;
    final space = _firstSpaceIndex(body);
    final name = space < 0 ? body : body.substring(0, space);
    if (name.isEmpty) return null;
    final args = space < 0 ? '' : body.substring(space + 1).trim();
    return _StCommand(name.toLowerCase(), args);
  }

  _StAssignment? _splitAssignment(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    final equals = text.indexOf('=');
    if (equals <= 0) {
      final space = _firstSpaceIndex(text);
      if (space < 0) {
        // Bare name with no value: `/setvar x` clears the variable.
        return _StAssignment(_unquote(text), '');
      }
      return _StAssignment(
        _unquote(text.substring(0, space)),
        _unquote(text.substring(space + 1).trim()),
      );
    }
    final name = _unquote(text.substring(0, equals).trim());
    final value = _unquote(text.substring(equals + 1).trim());
    if (name.isEmpty) return null;
    return _StAssignment(name, value);
  }

  /// Variable name from a command argument: `x`, `x=anything`, or
  /// `key=x`/`name=x` named-argument form.
  String _nameArg(String args) {
    final text = args.trim();
    if (text.isEmpty) return '';
    final equals = text.indexOf('=');
    if (equals <= 0) {
      final space = _firstSpaceIndex(text);
      return _unquote(space < 0 ? text : text.substring(0, space));
    }
    final left = _unquote(text.substring(0, equals).trim());
    final right = text.substring(equals + 1).trim();
    final lowered = left.toLowerCase();
    if ((lowered == 'key' || lowered == 'name' || lowered == 'var') &&
        right.isNotEmpty) {
      final space = _firstSpaceIndex(right);
      return _unquote(space < 0 ? right : right.substring(0, space));
    }
    return left;
  }

  // ── macros ────────────────────────────────────────────────────────────

  String _expand(String text) {
    if (text.isEmpty || !text.contains('{{')) return text;
    final buffer = StringBuffer();
    var index = 0;
    while (index < text.length) {
      final start = text.indexOf('{{', index);
      if (start < 0) {
        buffer.write(text.substring(index));
        break;
      }
      buffer.write(text.substring(index, start));
      final end = text.indexOf('}}', start + 2);
      if (end < 0) {
        buffer.write(text.substring(start));
        break;
      }
      buffer.write(_resolveMacro(text.substring(start + 2, end).trim()));
      index = end + 2;
    }
    return buffer.toString();
  }

  String _resolveMacro(String inner) {
    if (inner.isEmpty) return '';
    final lowered = inner.toLowerCase();
    if (lowered == '.' || lowered == 'pipe') return _pipe;

    final separator = inner.indexOf('::');
    if (separator > 0) {
      final function = inner.substring(0, separator).trim().toLowerCase();
      final key = inner.substring(separator + 2).trim();
      if (function == 'getvar') return _stringOf(local[key]);
      if (function == 'getglobalvar') return _stringOf(global[key]);
      // Other macro functions belong to the prompt pipeline, not to us.
      return '{{$inner}}';
    }

    if (local.containsKey(inner)) return _stringOf(local[inner]);
    if (global.containsKey(inner)) return _stringOf(global[inner]);
    // Unknown bare macros are left alone so the prompt layer can expand them.
    return '{{$inner}}';
  }

  // ── small helpers ─────────────────────────────────────────────────────

  void _writeOutput(String text) {
    if (text.isEmpty) return;
    if (output.isNotEmpty) output.write('\n');
    output.write(text);
  }

  void _setPipe(String value) {
    _pipe = value;
    _pipeHistory.add(value);
    if (_pipeHistory.length > 32) _pipeHistory.removeAt(0);
  }

  int _firstSpaceIndex(String text) {
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code == 0x20 || code == 0x09) return i;
    }
    return -1;
  }

  String _unquote(String text) {
    if (text.length < 2) return text;
    final first = text[0];
    final last = text[text.length - 1];
    if ((first == '"' && last == '"') || (first == "'" && last == "'")) {
      return text.substring(1, text.length - 1);
    }
    return text;
  }

  num? _tryNum(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    return num.tryParse(trimmed);
  }

  String _stringOf(Object? value) {
    if (value == null) return '';
    if (value is double && value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value.toString();
  }
}
