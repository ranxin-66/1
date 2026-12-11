/// 酒馆助手 (JS-Slash-Runner) runtime.
///
/// SillyTavern extensions are plain JavaScript running in a browser tab. A
/// native app has no JS engine of its own, so this runtime keeps one hidden
/// `WebView` alive and evaluates card scripts inside it, behind a small shim of
/// the API that 酒馆助手 exposes to cards:
///
/// * `SillyTavern.getContext()` — chat log, names, chat metadata and settings
/// * `getVariables` / `replaceVariables` / `insertOrAssignVariables`
/// * `triggerSlash(command)` — routed to the app's own STscript engine
/// * `toastr`, `eventOn` / `eventEmit`, `TavernHelper.*` — no-ops rather than
///   `undefined`, so a script that expects them keeps running
///
/// Everything a card writes through the shim lands in the same variable store
/// the display-time macro expander reads, so a stat panel driven by
/// `{{getvar::hp}}` refreshes as soon as its script runs.
///
/// Deliberate limits: no extension installer, no `fetch` to third parties, no
/// service workers. A card runs; an extension bundle is not unpacked.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'st_script_engine.dart';

/// Hidden WebView that owns the JavaScript side.
class TavernJsRuntime {
  TavernJsRuntime._();

  static final TavernJsRuntime instance = TavernJsRuntime._();

  /// Bumped whenever scripts change variables, so the chat can rebuild.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  /// Diagnostics for the 酒馆扩展 settings page.
  final List<String> log = <String>[];

  WebViewController? _controller;
  bool _ready = false;
  bool _bootstrapping = false;
  String? _chatId;
  String _charName = '';
  String _userName = 'User';
  String _pendingBootstrapPayload = '{}';

  /// Messages whose scripts already ran in this session.
  final Set<String> _executed = <String>{};

  /// Last script error, surfaced in the settings page instead of a crash.
  String? lastError;

  bool get isReady => _ready;

  /// The controller is created by the host widget, which also mounts it.
  void attach(WebViewController controller) {
    if (identical(_controller, controller)) return;
    _controller = controller;
    _ready = false;
    unawaited(_bootstrap());
  }

  void detach() {
    _controller = null;
    _ready = false;
  }

  /// Chat context the shim hands to card scripts.
  void setChatContext({
    required String? chatId,
    required String charName,
    required String userName,
    List<Map<String, String>> chat = const <Map<String, String>>[],
  }) {
    _chatId = chatId;
    _charName = charName;
    _userName = userName;
    _pendingBootstrapPayload = jsonEncode(<String, Object?>{
      'chatId': chatId ?? '',
      'charName': charName,
      'userName': userName,
      'chat': chat,
    });
    if (_ready) {
      unawaited(_pushContext());
    }
  }

  Future<void> _pushContext() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.runJavaScript('window.__thSetContext($_pendingBootstrapPayload);');
    } catch (error) {
      lastError = '$error';
    }
  }

  static const String _shim = r'''
window.__thState = { chatId:'', charName:'', userName:'User', chat:[] };
window.__thVars = {};
window.__thGlobalVars = {};
window.__thPost = function (payload) {
  try { window.TavernBridge && window.TavernBridge.postMessage(JSON.stringify(payload)); } catch (e) {}
};
window.__thSetContext = function (ctx) {
  try {
    if (!ctx) return;
    window.__thState = ctx;
    if (ctx.vars) window.__thVars = ctx.vars;
    if (ctx.globalVars) window.__thGlobalVars = ctx.globalVars;
  } catch (e) {}
};
window.__thClone = function (value) {
  try { return JSON.parse(JSON.stringify(value)); } catch (e) { return value; }
};
window.getVariables = function (options) {
  var scope = (options && options.type) === 'global' ? window.__thGlobalVars : window.__thVars;
  return window.__thClone(scope || {});
};
window.replaceVariables = function (values, options) {
  var scopeName = (options && options.type) === 'global' ? 'global' : 'chat';
  var scope = scopeName === 'global' ? window.__thGlobalVars : window.__thVars;
  try {
    Object.keys(values || {}).forEach(function (k) { scope[k] = values[k]; });
  } catch (e) {}
  window.__thPost({ type: 'vars', scope: scopeName, values: window.__thClone(scope || {}) });
  return true;
};
window.insertOrAssignVariables = function (values, options) { return window.replaceVariables(values, options); };
window.deleteVariable = function (key, options) {
  var scope = (options && options.type) === 'global' ? window.__thGlobalVars : window.__thVars;
  try { delete scope[key]; } catch (e) {}
  window.__thPost({ type: 'vars', scope: (options && options.type) === 'global' ? 'global' : 'chat', values: window.__thClone(scope || {}) });
  return true;
};
window.triggerSlash = function (command) {
  window.__thPost({ type: 'slash', text: String(command == null ? '' : command) });
  return '';
};
window.toastr = { info: function () {}, success: function () {}, warning: function () {}, error: function () {} };
window.eventOn = function () {};
window.eventOnce = function () {};
window.eventEmit = function () {};
window.eventRemoveListener = function () {};
window.TavernHelper = {
  getVariables: window.getVariables,
  replaceVariables: window.replaceVariables,
  insertOrAssignVariables: window.insertOrAssignVariables,
  deleteVariable: window.deleteVariable,
  triggerSlash: window.triggerSlash,
  eventOn: window.eventOn,
  eventEmit: window.eventEmit,
  formatAsTavernRegexedString: function (value) { return String(value == null ? '' : value); },
  formatAsDisplayedMessage: function (value) { return String(value == null ? '' : value); }
};
window.SillyTavern = {
  getContext: function () {
    return {
      chat: window.__thState.chat || [],
      chatId: window.__thState.chatId || '',
      name1: window.__thState.userName || 'User',
      name2: window.__thState.charName || 'Character',
      characters: [],
      groups: [],
      chatMetadata: { variables: window.__thVars },
      extensionSettings: { variables: window.__thGlobalVars },
      eventTypes: {},
      eventSource: { on: function () {}, emit: function () {} },
      getCurrentChatId: function () { return window.__thState.chatId || ''; },
      saveMetadata: function () {},
      saveSettingsDebounced: function () {},
      reloadCurrentChat: function () {},
      renderMessage: function () {},
      SlashCommandParser: { addCommand: function () {}, addCommandObject: function () {} },
      SlashCommand: { fromProps: function (v) { return v; }, parser: { addCommand: function () {} } },
      libs: {},
    };
  },
  libs: {},
  getContext: null,
};
window.SillyTavern.getContext = window.SillyTavern.getContext;
document.addEventListener('error', function (e) {
  window.__thPost({ type: 'error', text: String((e && e.message) || 'script error') });
}, true);
''';

  static const String _html =
      '<!doctype html><html><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<style>html,body{margin:0;padding:0;background:transparent;}</style>'
      '</head><body><div id="th-root"></div></body></html>';

  /// The page the host loads. Kept here so the host widget stays dumb.
  static String get bootstrapHtml => _html;

  Future<void> _bootstrap() async {
    final controller = _controller;
    if (controller == null || _bootstrapping) return;
    _bootstrapping = true;
    try {
      await controller.runJavaScript(_shim);
      _ready = true;
      await _pushContext();
    } catch (error) {
      lastError = '$error';
      _ready = false;
    } finally {
      _bootstrapping = false;
    }
  }

  /// Messages from the JS channel.
  void handleBridgeMessage(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final map = decoded.cast<String, Object?>();
    switch ('${map['type']}') {
      case 'vars':
        _applyVariables(
          scope: '${map['scope']}' == 'global' ? 'global' : 'chat',
          values: map['values'],
        );
        break;
      case 'slash':
        unawaited(_runSlash('${map['text'] ?? ''}'));
        break;
      case 'error':
        lastError = '${map['text'] ?? 'script error'}';
        _log('JS: $lastError');
        break;
      case 'log':
        _log('${map['text'] ?? ''}');
        break;
      default:
        break;
    }
  }

  void _applyVariables({required String scope, required Object? values}) {
    if (values is! Map) return;
    final store = StScriptVariableStore.instance;
    final target = scope == 'global'
        ? store.globalVariables
        : store.chatScope(_chatId);
    for (final entry in values.entries) {
      target['${entry.key}'] = entry.value;
    }
    unawaited(store.save());
    _bump();
  }

  Future<void> _runSlash(String text) async {
    if (text.trim().isEmpty) return;
    try {
      final runner = StScriptRunner(conversationId: _chatId);
      final result = await runner.execute(text);
      for (final systemText in result.systemTexts) {
        StScriptVariableStore.instance.addPendingSystemText(_chatId, systemText);
      }
      if (result.error != null) lastError = result.error;
      _bump();
    } catch (error) {
      lastError = '$error';
    }
  }

  void _bump() {
    revision.value = revision.value + 1;
  }

  void _log(String line) {
    if (line.trim().isEmpty) return;
    log.insert(0, line);
    if (log.length > 50) log.removeLast();
  }

  /// Runs the `<script>` blocks of one message, once per message revision.
  ///
  /// Cards put their logic in `<script>` tags or in fenced ```html blocks; both
  /// are collected so the order the author wrote is preserved.
  Future<void> runMessageScripts({
    required String messageId,
    required String source,
    required String? chatId,
    required String charName,
    required String userName,
    List<Map<String, String>> chat = const <Map<String, String>>[],
  }) async {
    final scripts = extractTavernScripts(source);
    if (scripts.isEmpty) return;
    final key = '$messageId:${scripts.join('|').hashCode}';
    if (_executed.contains(key)) return;
    _executed.add(key);
    if (_executed.length > 500) _executed.clear();

    setChatContext(
      chatId: chatId,
      charName: charName,
      userName: userName,
      chat: chat,
    );
    final controller = _controller;
    if (controller == null) return;
    if (!_ready) {
      await _bootstrap();
      if (!_ready) return;
    }
    final payload = jsonEncode(<String, Object?>{
      'vars': StScriptVariableStore.instance.chatScope(chatId),
      'globalVars': StScriptVariableStore.instance.globalVariables,
    });
    try {
      await controller.runJavaScript('window.__thSetContext($payload);');
      for (final script in scripts) {
        // Each block runs in its own closure so one throwing script does not
        // stop the rest of the card.
        await controller.runJavaScript(
          'try {\n$script\n} catch (e) { window.__thPost({type:"error", text:String(e && e.message || e)}); }',
        );
      }
    } catch (error) {
      lastError = '$error';
      _log('执行失败：$error');
    }
  }

  /// Clears the "already ran" memory, e.g. when the user switches chats.
  void resetForChat(String? chatId) {
    if (_chatId == chatId) return;
    _chatId = chatId;
    _executed.clear();
  }
}

/// Collects the executable JavaScript a card ships in one message.
///
/// `<script>` bodies come first in document order, then the contents of
/// ```` ```html ```` fences that contain a script (酒馆助手 cards commonly wrap
/// their UI in one). Plain visible text is never treated as code.
List<String> extractTavernScripts(String source) {
  final scripts = <String>[];
  final tag = RegExp(r'<script\b[^>]*>([\s\S]*?)</script>', caseSensitive: false);
  for (final match in tag.allMatches(source)) {
    final body = match.group(1)?.trim() ?? '';
    if (body.isNotEmpty) scripts.add(body);
  }
  final fence = RegExp(r'```(?:html|xml)\s*\n([\s\S]*?)```', caseSensitive: false);
  for (final match in fence.allMatches(source)) {
    final body = match.group(1) ?? '';
    for (final inner in tag.allMatches(body)) {
      final script = inner.group(1)?.trim() ?? '';
      if (script.isNotEmpty) scripts.add(script);
    }
  }
  return scripts;
}
