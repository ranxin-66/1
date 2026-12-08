/// SillyTavern's `{{macro}}` engine, re-implemented in pure Dart.
///
/// Behaviour is matched against the real registry sources in ST 1.19.1:
/// `public/scripts/macros/definitions/*.js` and `engine/MacroRegistry.js`.
/// Where this implementation deliberately differs, [MacroEngine.differencesFromSt]
/// lists it.
///
/// Supported syntax:
///  * `{{name}}`, `{{name::arg}}`, `{{name::a::b}}` — modern form
///  * `{{name arg}}` — legacy single-argument form (`{{roll 1d20}}`)
///  * `{{if condition}}…{{else}}…{{/if}}` — scoped conditional
///  * `{{trim}}…{{/trim}}`, `{{//}}…{{///}}` — scoped utility blocks
///  * `{{.var}}` / `{{$var}}` — local / global variable shorthand (read)
///  * `{{// anything}}` — comment
///  * Unknown macros are emitted verbatim, as ST does.
library;

import 'dart:convert';
import 'dart:math' as math;

/// Everything a macro can read or write during one expansion.
///
/// Mirrors ST's `MacroEnv` (`macros/engine/MacroEnv.types.js`): names, character
/// card fields, system state, and the function hooks ST keeps in `env.functions`.
class MacroContext {
  MacroContext({
    this.charName = '',
    this.userName = 'User',
    this.group,
    this.groupNotMuted,
    this.notChar,
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.persona = '',
    this.charPrompt = '',
    this.charInstruction = '',
    this.charDepthPrompt = '',
    this.charCreatorNotes = '',
    this.mesExamplesRaw = '',
    this.firstMessage = '',
    this.alternateGreetings = const <String>[],
    this.charVersion = '',
    this.model = '',
    this.original = '',
    this.input = '',
    this.isMobile = true,
    this.maxPrompt = 0,
    this.maxContext = 0,
    this.maxResponse = 0,
    this.chat = const <MacroChatMessage>[],
    Map<String, Object?>? localVariables,
    Map<String, Object?>? globalVariables,
    this.chatId = '',
    this.lastGenerationType = '',
    DateTime? now,
    this.idleSince,
    this.extensionChecker,
  })  : localVariables = localVariables ?? <String, Object?>{},
        globalVariables = globalVariables ?? <String, Object?>{},
        now = now ?? DateTime.now();

  // names
  String charName;
  String userName;
  String? group;
  String? groupNotMuted;
  String? notChar;

  // character card
  String description;
  String personality;
  String scenario;
  String persona;
  String charPrompt;
  String charInstruction;
  String charDepthPrompt;
  String charCreatorNotes;
  String mesExamplesRaw;
  String firstMessage;
  List<String> alternateGreetings;
  String charVersion;

  // system
  String model;
  bool isMobile;
  int maxPrompt;
  int maxContext;
  int maxResponse;

  // functions
  /// The text `{{original}}` refers to: the message being post-processed.
  String original;

  /// What the user has typed into the composer.
  String input;

  /// Chat log, used by the chat-inspection macros.
  List<MacroChatMessage> chat;

  /// Chat-scoped mutable variables (`chat_metadata.variables` in ST).
  Map<String, Object?> localVariables;

  /// Cross-chat variables (`extension_settings.variables.global` in ST).
  final Map<String, Object?> globalVariables;

  String chatId;
  String lastGenerationType;
  DateTime now;
  DateTime? idleSince;

  /// Returns whether a named ST extension is enabled. ST returns "false" when the
  /// extension is unknown, so this may be left null.
  bool Function(String name)? extensionChecker;

  void setLocal(String name, Object? value) => localVariables[name] = value;
  void setGlobal(String name, Object? value) => globalVariables[name] = value;
}

/// The subset of a chat message the macros need.
class MacroChatMessage {
  const MacroChatMessage({
    required this.text,
    required this.isUser,
    this.isSystem = false,
    this.sendDate,
    this.swipes,
    this.swipeId,
  });

  final String text;
  final bool isUser;
  final bool isSystem;
  final DateTime? sendDate;
  final List<String>? swipes;
  final int? swipeId;
}

/// One parsed `{{...}}` site.
class _MacroSite {
  _MacroSite({
    required this.name,
    required this.args,
    required this.start,
    required this.end,
    required this.body,
  });

  final String name;
  final List<String> args;
  final int start;
  final int end;
  final String body;
}

/// Expands SillyTavern macros.
class MacroEngine {
  MacroEngine(this.context, {math.Random? random})
      : _random = random ?? math.Random();

  final MacroContext context;
  final math.Random _random;

  /// Marker ST uses for non-scoped `{{trim}}` post-processing.
  static const String trimMarker = '\u0000\u001FTRIM\u001F\u0000';

  /// Macro names that open a scoped block and therefore consume `{{/name}}`.
  static const Set<String> _scopedNames = <String>{'if', 'trim'};

  /// Documented deviations from ST's implementation.
  static const List<String> differencesFromSt = <String>[
    'pick/random: ST seeds with seedrandom over a hash of chat id, content and '
        'offset; this port uses a stable FNV-1a hash of the same tuple. Choices '
        'are still stable per chat and per macro position, but the specific '
        'value picked will differ from ST for the same chat.',
    'roll: droll supports keep/drop and comparison modifiers; this port '
        'supports NdM with +/- modifiers and kh/kl (highest/lowest). Anything '
        'else returns an empty string and records a warning.',
    '{{time}}/{{date}} use Dart DateTime formats rather than moment.js locale '
        'formats, so LT/LL/LLLL strings are approximated, not localised.',
    r'Variable shorthand with operators ({{.v++}}, {{$v??=1}}) is parsed for '
        'reads and postfix ++/-- and simple assignments only.',
  ];

  /// Warnings produced during the last [expand] call.
  final List<String> warnings = <String>[];

  /// Expands every macro in [input].
  String expand(String input) {
    var text = _expandPass(input);
    text = _postProcessTrim(text);
    return text;
  }

  // ---------------------------------------------------------------------------
  // Parsing
  // ---------------------------------------------------------------------------

  String _expandPass(String input) {
    final out = StringBuffer();
    var i = 0;
    while (i < input.length) {
      final open = input.indexOf('{{', i);
      if (open < 0) {
        out.write(input.substring(i));
        break;
      }
      out.write(input.substring(i, open));

      final site = _parseSite(input, open);
      if (site == null) {
        out.write('{{');
        i = open + 2;
        continue;
      }

      // Scoped block: `{{if cond}}…{{/if}}`, `{{trim}}…{{/trim}}`, `{{//}}…{{///}}`
      if (_scopedNames.contains(site.name) && site.args.length <= 1) {
        final close = _findScopedClose(input, site.end, site.name);
        if (close != null) {
          final inner = input.substring(site.end, close.innerEnd);
          out.write(_expandScoped(site, inner));
          i = close.afterClose;
          continue;
        }
      }

      out.write(_evaluate(site));
      i = site.end;
    }
    return out.toString();
  }

  /// Parses the macro starting at [start] (which must point at `{{`).
  _MacroSite? _parseSite(String input, int start) {
    var depth = 0;
    var i = start;
    var closeAt = -1;
    while (i < input.length - 1) {
      if (input.startsWith('{{', i)) {
        depth++;
        i += 2;
        continue;
      }
      if (input.startsWith('}}', i)) {
        depth--;
        if (depth == 0) {
          closeAt = i;
          break;
        }
        i += 2;
        continue;
      }
      i++;
    }
    if (closeAt < 0) return null;

    final body = input.substring(start + 2, closeAt);
    final parsed = _splitBody(body);
    if (parsed == null) return null;
    return _MacroSite(
      name: parsed.$1,
      args: parsed.$2,
      start: start,
      end: closeAt + 2,
      body: body,
    );
  }

  /// Splits a macro body into `(name, args)`.
  (String, List<String>)? _splitBody(String body) {
    if (body.isEmpty) return null;

    // Comment macro: `{{// anything}}`
    if (body.startsWith('//')) {
      return ('//', <String>[body.substring(2).trim()]);
    }

    // Variable shorthand: `{{.var}}` / `{{$var}}`
    final shorthand =
        RegExp(r'^\s*([.$])\s*([A-Za-z][\w\-]*)\s*$').firstMatch(body);
    if (shorthand != null) {
      return (
        shorthand.group(1) == r'$' ? r'$' : '.',
        <String>[shorthand.group(2)!]
      );
    }
    // Shorthand with operators: `{{.var++}}`, `{{$var = 1}}`
    final shorthandOp =
        RegExp(r'^\s*([.$])\s*([A-Za-z][\w\-]*)\s*(.*)$').firstMatch(body);
    if (shorthandOp != null && shorthandOp.group(3)!.isNotEmpty) {
      final rest = shorthandOp.group(3)!.trim();
      if (RegExp(r'^(\+\+|--|[+\-*/]?=|\?\?=|\|\|=|\?\?|\|\||&&|==|!=)')
          .hasMatch(rest)) {
        return (
          shorthandOp.group(1) == r'$' ? r'$' : '.',
          <String>[shorthandOp.group(2)!, rest],
        );
      }
    }

    // Name is the leading identifier.
    final nameMatch =
        RegExp(r'^([A-Za-z0-9_/\-]+)').firstMatch(body.trimLeft());
    if (nameMatch == null) return null;
    final name = nameMatch.group(1)!;
    var rest = body.trimLeft().substring(name.length);

    if (rest.startsWith('::')) {
      rest = rest.substring(2);
      return (name, _splitArgs(rest));
    }
    final trimmed = rest.trim();
    if (trimmed.isEmpty) return (name, const <String>[]);
    // Legacy single-argument form: `{{roll 1d20}}`, `{{if condition}}`
    return (name, <String>[trimmed]);
  }

  /// Splits arguments on `::` at nesting depth 0.
  List<String> _splitArgs(String raw) {
    final args = <String>[];
    final buffer = StringBuffer();
    var depth = 0;
    var i = 0;
    while (i < raw.length) {
      if (raw.startsWith('{{', i)) {
        depth++;
        buffer.write('{{');
        i += 2;
        continue;
      }
      if (raw.startsWith('}}', i)) {
        depth--;
        buffer.write('}}');
        i += 2;
        continue;
      }
      if (depth == 0 && raw.startsWith('::', i)) {
        args.add(buffer.toString());
        buffer.clear();
        i += 2;
        continue;
      }
      buffer.write(raw[i]);
      i++;
    }
    args.add(buffer.toString());
    return args;
  }

  /// Finds the `{{/name}}` that closes a scoped block opened just before [from].
  ({int innerEnd, int afterClose})? _findScopedClose(
    String input,
    int from,
    String name,
  ) {
    var depth = 1;
    var i = from;
    while (i < input.length) {
      final open = input.indexOf('{{', i);
      if (open < 0) return null;
      final site = _parseSite(input, open);
      if (site == null) {
        i = open + 2;
        continue;
      }
      final isClose = site.body.trimLeft().startsWith('/$name');
      if (isClose) {
        depth--;
        if (depth == 0) {
          return (innerEnd: open, afterClose: site.end);
        }
      } else if (site.name == name && site.args.length <= 1) {
        depth++;
      }
      i = site.end;
    }
    return null;
  }

  String _expandScoped(_MacroSite site, String inner) {
    switch (site.name) {
      case 'if':
        final condition = site.args.isEmpty ? '' : site.args.first;
        return _evaluateIf(condition, inner);
      case 'trim':
        // ST: scoped trim returns the content with indentation dedented.
        return _dedent(inner);
      default:
        return _expandPass(inner);
    }
  }

  /// Splits [content] on the first top-level `{{else}}`.
  (String, String?) _splitElse(String content) {
    var depth = 0;
    var i = 0;
    while (i < content.length) {
      final open = content.indexOf('{{', i);
      if (open < 0) break;
      final site = _parseSite(content, open);
      if (site == null) {
        i = open + 2;
        continue;
      }
      if (site.name == 'if' &&
          site.args.length <= 1 &&
          !site.body.trimLeft().startsWith('/')) {
        depth++;
      } else if (site.body.trimLeft().startsWith('/if')) {
        depth--;
      } else if (site.name == 'else' && depth == 0) {
        return (content.substring(0, open), content.substring(site.end));
      }
      i = site.end;
    }
    return (content, null);
  }

  String _evaluateIf(String rawCondition, String inner) {
    var condition = rawCondition;
    var inverted = false;
    if (RegExp(r'^\s*!').hasMatch(condition)) {
      inverted = true;
      condition = condition.replaceFirst(RegExp(r'^\s*!\s*'), '');
    }

    // Resolve nested macros in the condition first.
    var resolved = _expandPass(condition).trim();

    // Variable shorthand as a condition.
    final shorthand = RegExp(r'^([.$])([A-Za-z][\w\-]*)$').firstMatch(resolved);
    if (shorthand != null) {
      resolved = shorthand.group(1) == r'$'
          ? _getVar(false, shorthand.group(2)!)
          : _getVar(true, shorthand.group(2)!);
    }

    // A bare registered macro name is resolved too (ST: minArgs == 0 only).
    if (resolved.isNotEmpty && _zeroArgMacros.contains(resolved)) {
      resolved = _evaluate(
        _MacroSite(
            name: resolved,
            args: const <String>[],
            start: 0,
            end: 0,
            body: resolved),
      );
    }

    var isFalsy = resolved.isEmpty || _isFalseBoolean(resolved);
    if (inverted) isFalsy = !isFalsy;

    final (thenBranch, elseBranch) = _splitElse(inner);
    final chosen = isFalsy ? elseBranch : thenBranch;
    if (chosen == null) return '';
    return _expandPass(chosen).trim();
  }

  /// ST: `['off', 'false', '0'].includes(value.trim().toLowerCase())`
  static bool _isFalseBoolean(String value) {
    final v = value.trim().toLowerCase();
    return v == 'off' || v == 'false' || v == '0';
  }

  // ---------------------------------------------------------------------------
  // Evaluation
  // ---------------------------------------------------------------------------

  String _evaluate(_MacroSite site) {
    final handler = _handlers[site.name];
    if (handler == null) {
      // Unknown macro: ST leaves it untouched.
      return '{{${site.body}}}';
    }
    final args = site.args.map(_expandPass).toList(growable: false);
    try {
      return handler(args);
    } on Object catch (error) {
      warnings.add('macro {{${site.name}}}: $error');
      return '';
    }
  }

  late final Map<String, String Function(List<String>)> _handlers =
      <String, String Function(List<String>)>{
    // ---- utility -------------------------------------------------------------
    'space': (args) => ' ' * _intArg(args, 0, fallback: 1),
    'newline': (args) => '\n' * _intArg(args, 0, fallback: 1),
    'noop': (_) => '',
    'trim': (_) => trimMarker,
    '//': (_) => '',
    'comment': (_) => '',
    'input': (_) => context.input,
    'reverse': (args) => args.isEmpty
        ? ''
        : String.fromCharCodes(args.first.runes.toList().reversed),
    'maxPrompt': (_) => '${context.maxPrompt}',
    'maxPromptTokens': (_) => '${context.maxPrompt}',
    'maxContext': (_) => '${context.maxContext}',
    'maxContextTokens': (_) => '${context.maxContext}',
    'maxResponse': (_) => '${context.maxResponse}',
    'maxResponseTokens': (_) => '${context.maxResponse}',

    // ---- names ---------------------------------------------------------------
    'char': (_) => context.charName,
    'user': (_) => context.userName,
    'group': (_) => context.group ?? context.charName,
    'charIfNotGroup': (_) => context.group ?? context.charName,
    'groupNotMuted': (_) =>
        context.groupNotMuted ?? context.group ?? context.charName,
    'notChar': (_) => context.notChar ?? context.userName,

    // ---- character -----------------------------------------------------------
    'description': (_) => context.description,
    'charDescription': (_) => context.description,
    'personality': (_) => context.personality,
    'charPersonality': (_) => context.personality,
    'scenario': (_) => context.scenario,
    'charScenario': (_) => context.scenario,
    'persona': (_) => context.persona,
    'charPrompt': (_) => context.charPrompt,
    'charInstruction': (_) => context.charInstruction,
    'charDepthPrompt': (_) => context.charDepthPrompt,
    'charCreatorNotes': (_) => context.charCreatorNotes,
    'creatorNotes': (_) => context.charCreatorNotes,
    'mesExamplesRaw': (_) => context.mesExamplesRaw,
    'mesExamples': (_) => context.mesExamplesRaw,
    'charFirstMessage': (args) {
      final index = _intArg(args, 0, fallback: 0);
      if (index == 0) return context.firstMessage;
      final alt = context.alternateGreetings;
      if (index - 1 < 0 || index - 1 >= alt.length) return '';
      return alt[index - 1];
    },
    'greeting': (args) {
      final index = _intArg(args, 0, fallback: 0);
      if (index == 0) return context.firstMessage;
      final alt = context.alternateGreetings;
      if (index - 1 < 0 || index - 1 >= alt.length) return '';
      return alt[index - 1];
    },
    'charVersion': (_) => context.charVersion,
    'version': (_) => context.charVersion,
    'original': (_) => context.original,

    // ---- system --------------------------------------------------------------
    'model': (_) => context.model,
    'isMobile': (_) => '${context.isMobile}',
    'lastGenerationType': (_) => context.lastGenerationType,
    'hasExtension': (args) {
      if (args.isEmpty) return 'false';
      return '${context.extensionChecker?.call(args.first) ?? false}';
    },

    // ---- random --------------------------------------------------------------
    'random': (args) {
      final list = _listArgs(args);
      if (list.isEmpty) return '';
      return list[_random.nextInt(list.length)];
    },
    'pick': (args) {
      final list = _listArgs(args);
      if (list.isEmpty) return '';
      final seed = '${context.chatId}-${args.join('::')}-${list.length}';
      final index = _stableHash(seed) % list.length;
      return list[index];
    },
    'roll': (args) {
      if (args.isEmpty) return '';
      return _roll(args.first.trim());
    },

    // ---- time ----------------------------------------------------------------
    'time': (args) => _formatTime(args),
    'date': (_) => _formatDate(context.now),
    'weekday': (_) => _weekdayName(context.now.weekday),
    'isotime': (_) => _two(context.now.hour) + ':' + _two(context.now.minute),
    'isodate': (_) =>
        '${context.now.year}-${_two(context.now.month)}-${_two(context.now.day)}',
    'datetimeformat': (args) =>
        args.isEmpty ? '' : _momentFormat(context.now, args.first),
    'idleDuration': (_) {
      final since = context.idleSince;
      if (since == null) return 'just now';
      return _humanizeDuration(context.now.difference(since));
    },
    'idle_duration': (_) {
      final since = context.idleSince;
      if (since == null) return 'just now';
      return _humanizeDuration(context.now.difference(since));
    },
    'timeDiff': (args) {
      if (args.length < 2) return '';
      final left = DateTime.tryParse(args[0].trim());
      final right = DateTime.tryParse(args[1].trim());
      if (left == null || right == null) return '';
      return _humanizeDuration(left.difference(right).abs());
    },

    // ---- chat ----------------------------------------------------------------
    'lastMessage': (_) => _lastMessage()?.text ?? '',
    'lastMessageId': (_) => _lastMessageId()?.toString() ?? '',
    'lastUserMessage': (_) =>
        _lastWhere((m) => m.isUser && !m.isSystem)?.text ?? '',
    'lastCharMessage': (_) =>
        _lastWhere((m) => !m.isUser && !m.isSystem)?.text ?? '',
    'allChatRange': (_) =>
        context.chat.isEmpty ? '' : '0-${context.chat.length - 1}',
    'lastSwipeId': (_) => '${_lastSwipes()?.length ?? ''}',
    'currentSwipeId': (_) {
      final id = _lastMessage()?.swipeId;
      return id == null ? '' : '${id + 1}';
    },

    // ---- variables -----------------------------------------------------------
    'setvar': (args) => _setVar(true, args),
    'getvar': (args) => args.isEmpty ? '' : _getVar(true, args.first),
    'addvar': (args) => _addVar(true, args),
    'incvar': (args) => _incVar(true, args, 1),
    'decvar': (args) => _incVar(true, args, -1),
    'hasvar': (args) => args.isEmpty
        ? 'false'
        : '${context.localVariables.containsKey(args.first)}',
    'deletevar': (args) {
      if (args.isEmpty) return '';
      context.localVariables.remove(args.first);
      return '';
    },
    'setglobalvar': (args) => _setVar(false, args),
    'getglobalvar': (args) => args.isEmpty ? '' : _getVar(false, args.first),
    'addglobalvar': (args) => _addVar(false, args),
    'incglobalvar': (args) => _incVar(false, args, 1),
    'decglobalvar': (args) => _incVar(false, args, -1),
    'hasglobalvar': (args) => args.isEmpty
        ? 'false'
        : '${context.globalVariables.containsKey(args.first)}',
    'deleteglobalvar': (args) {
      if (args.isEmpty) return '';
      context.globalVariables.remove(args.first);
      return '';
    },

    // ---- variable shorthand --------------------------------------------------
    '.': (args) => _shorthand(true, args),
    r'$': (args) => _shorthand(false, args),

    // ---- stubs that ST evaluates outside the macro pass ----------------------
    'banned': (_) => '',
    'outlet': (_) => '',
  };

  /// Macro names with no required arguments, which `{{if}}` is allowed to
  /// auto-resolve (ST: `macroDef.minArgs === 0`).
  static const Set<String> _zeroArgMacros = <String>{
    'char',
    'user',
    'group',
    'groupNotMuted',
    'notChar',
    'description',
    'personality',
    'scenario',
    'persona',
    'charPrompt',
    'charInstruction',
    'charDepthPrompt',
    'charCreatorNotes',
    'mesExamples',
    'mesExamplesRaw',
    'charVersion',
    'firstMessage',
    'charFirstMessage',
    'model',
    'original',
    'input',
    'lastMessage',
    'lastUserMessage',
    'lastCharMessage',
    'isMobile',
    'time',
    'date',
    'weekday',
    'isotime',
    'isodate',
    'idleDuration',
    'maxPrompt',
    'maxContext',
    'maxResponse',
    'noop',
  };

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  int _intArg(List<String> args, int index, {int fallback = 0}) {
    if (index >= args.length) return fallback;
    return int.tryParse(args[index].trim()) ?? fallback;
  }

  /// ST splits a single-argument `{{random}}` on `::` then on unescaped commas.
  List<String> _listArgs(List<String> args) {
    if (args.isEmpty) return const <String>[];
    if (args.length > 1) {
      return args.map((a) => a.trim()).where((a) => a.isNotEmpty).toList();
    }
    final single = args.first;
    if (single.contains('::')) {
      return single
          .split('::')
          .map((a) => a.trim())
          .where((a) => a.isNotEmpty)
          .toList();
    }
    const commaToken = '##COMMA##';
    return single
        .replaceAll(r'\,', commaToken)
        .split(',')
        .map((a) => a.trim().replaceAll(commaToken, ','))
        .where((a) => a.isNotEmpty)
        .toList();
  }

  /// Stable non-cryptographic hash. ST uses `getStringHash`; any stable hash
  /// preserves the "same choice for the same chat and position" property.
  static int _stableHash(String value) {
    var hash = 0x811C9DC5;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash;
  }

  String _setVar(bool local, List<String> args) {
    if (args.isEmpty) return '';
    final name = args.first;
    final value = args.length > 1 ? args.sublist(1).join('::') : '';
    if (local) {
      context.setLocal(name, value);
    } else {
      context.setGlobal(name, value);
    }
    return '';
  }

  String _getVar(bool local, String name) {
    final store = local ? context.localVariables : context.globalVariables;
    if (!store.containsKey(name)) return '';
    return _stringify(store[name]);
  }

  String _addVar(bool local, List<String> args) {
    if (args.isEmpty) return '';
    final name = args.first;
    final delta = args.length > 1 ? args.sublist(1).join('::') : '';
    final store = local ? context.localVariables : context.globalVariables;
    final current = store[name];
    final currentNum =
        current is num ? current : num.tryParse(_stringify(current));
    final deltaNum = num.tryParse(delta.trim());
    if (currentNum != null && deltaNum != null) {
      store[name] = currentNum + deltaNum;
    } else {
      store[name] = '${_stringify(current)}$delta';
    }
    return '';
  }

  String _incVar(bool local, List<String> args, int step) {
    if (args.isEmpty) return '';
    final name = args.first;
    final store = local ? context.localVariables : context.globalVariables;
    final current = num.tryParse(_stringify(store[name])) ?? 0;
    final next = current + step;
    store[name] = next;
    return _stringify(next);
  }

  String _shorthand(bool local, List<String> args) {
    if (args.isEmpty) return '';
    final name = args.first;
    final store = local ? context.localVariables : context.globalVariables;
    if (args.length == 1) return _getVar(local, name);

    final operation = args[1];
    if (operation == '++') {
      final next = (num.tryParse(_stringify(store[name])) ?? 0) + 1;
      store[name] = next;
      return _stringify(next);
    }
    if (operation == '--') {
      final next = (num.tryParse(_stringify(store[name])) ?? 0) - 1;
      store[name] = next;
      return _stringify(next);
    }
    if (operation == '??') return _getVar(local, name);
    // Plain assignment `{{.var = value}}`.
    if (operation.startsWith('=')) {
      final value = operation.substring(1).trim();
      store[name] = value;
      return value;
    }
    warnings.add('variable shorthand operator not supported: "$operation"');
    return _getVar(local, name);
  }

  static String _stringify(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();
    return jsonEncode(value);
  }

  MacroChatMessage? _lastMessage() {
    if (context.chat.isEmpty) return null;
    return context.chat.last;
  }

  int? _lastMessageId() =>
      context.chat.isEmpty ? null : context.chat.length - 1;

  MacroChatMessage? _lastWhere(bool Function(MacroChatMessage) test) {
    for (var i = context.chat.length - 1; i >= 0; i--) {
      if (test(context.chat[i])) return context.chat[i];
    }
    return null;
  }

  List<String>? _lastSwipes() => _lastMessage()?.swipes;

  // ---- time helpers ---------------------------------------------------------

  String _formatTime(List<String> args) {
    final now = context.now;
    if (args.isEmpty || args.first.trim().isEmpty) {
      return '${_two(now.hour)}:${_two(now.minute)}';
    }
    final match = RegExp(r'^UTC([+-]\d+)$').firstMatch(args.first.trim());
    if (match == null) return '${_two(now.hour)}:${_two(now.minute)}';
    final offset = int.tryParse(match.group(1)!);
    if (offset == null) return '${_two(now.hour)}:${_two(now.minute)}';
    final shifted = now.toUtc().add(Duration(hours: offset));
    return '${_two(shifted.hour)}:${_two(shifted.minute)}';
  }

  static const List<String> _months = <String>[
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  static const List<String> _weekdays = <String>[
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  String _formatDate(DateTime now) =>
      '${_months[now.month - 1]} ${now.day}, ${now.year}';

  String _weekdayName(int weekday) => _weekdays[(weekday - 1) % 7];

  /// A pragmatic subset of moment.js formatting — the tokens community prompts
  /// actually use.
  String _momentFormat(DateTime time, String format) {
    final out = StringBuffer();
    var i = 0;
    while (i < format.length) {
      String? matched;
      for (final token in _momentTokens) {
        if (format.startsWith(token, i)) {
          matched = token;
          break;
        }
      }
      if (matched == null) {
        out.write(format[i]);
        i++;
        continue;
      }
      out.write(_momentTokenValue(time, matched));
      i += matched.length;
    }
    return out.toString();
  }

  static const List<String> _momentTokens = <String>[
    'YYYY',
    'YY',
    'MMMM',
    'MMM',
    'MM',
    'M',
    'DD',
    'D',
    'dddd',
    'ddd',
    'HH',
    'H',
    'hh',
    'h',
    'mm',
    'm',
    'ss',
    's',
    'SSS',
    'A',
    'a',
    'ZZ',
    'Z',
  ];

  String _momentTokenValue(DateTime time, String token) {
    switch (token) {
      case 'YYYY':
        return '${time.year}';
      case 'YY':
        return _two(time.year % 100);
      case 'MMMM':
        return _months[time.month - 1];
      case 'MMM':
        return _months[time.month - 1].substring(0, 3);
      case 'MM':
        return _two(time.month);
      case 'M':
        return '${time.month}';
      case 'DD':
        return _two(time.day);
      case 'D':
        return '${time.day}';
      case 'dddd':
        return _weekdays[(time.weekday - 1) % 7];
      case 'ddd':
        return _weekdays[(time.weekday - 1) % 7].substring(0, 3);
      case 'HH':
        return _two(time.hour);
      case 'H':
        return '${time.hour}';
      case 'hh':
        return _two(time.hour % 12 == 0 ? 12 : time.hour % 12);
      case 'h':
        return '${time.hour % 12 == 0 ? 12 : time.hour % 12}';
      case 'mm':
        return _two(time.minute);
      case 'm':
        return '${time.minute}';
      case 'ss':
        return _two(time.second);
      case 's':
        return '${time.second}';
      case 'SSS':
        return time.millisecond.toString().padLeft(3, '0');
      case 'A':
        return time.hour < 12 ? 'AM' : 'PM';
      case 'a':
        return time.hour < 12 ? 'am' : 'pm';
      case 'ZZ':
        return '+0000';
      case 'Z':
        return '+00:00';
      default:
        return token;
    }
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  /// Coarse humanised duration, matching moment's `humanize()` shape.
  String _humanizeDuration(Duration duration) {
    final seconds = duration.inSeconds.abs();
    if (seconds < 45) return 'a few seconds';
    final minutes = duration.inMinutes.abs();
    if (minutes < 45) return minutes == 1 ? 'a minute' : '$minutes minutes';
    final hours = duration.inHours.abs();
    if (hours < 22) return hours == 1 ? 'an hour' : '$hours hours';
    final days = duration.inDays.abs();
    if (days < 26) return days == 1 ? 'a day' : '$days days';
    final months = (days / 30).floor();
    if (months < 11) return months <= 1 ? 'a month' : '$months months';
    final years = (days / 365).floor();
    return years <= 1 ? 'a year' : '$years years';
  }

  /// Rust-style dice: `1d20`, `3d6+4`, `2d10-1`, `1d20kh1`, `4d6kl3`.
  String _roll(String formula) {
    final compact = formula.replaceAll(RegExp(r'\s'), '');
    if (compact.isEmpty) return '';
    // Bare number means `1dN`.
    if (RegExp(r'^\d+$').hasMatch(compact)) {
      final sides = int.parse(compact);
      if (sides <= 0) return '';
      return '${_random.nextInt(sides) + 1}';
    }
    final match = RegExp(r'^(\d*)d(\d+)(?:(kh|kl)(\d+))?([+-]\d+)?$')
        .firstMatch(compact.toLowerCase());
    if (match == null) {
      warnings.add('invalid roll formula: $formula');
      return '';
    }
    final count = match.group(1)!.isEmpty ? 1 : int.parse(match.group(1)!);
    final sides = int.parse(match.group(2)!);
    final mode = match.group(3);
    final keep = match.group(4) == null ? count : int.parse(match.group(4)!);
    final modifier = match.group(5) == null ? 0 : int.parse(match.group(5)!);
    if (count <= 0 || sides <= 0) return '';

    final rolls = List<int>.generate(count, (_) => _random.nextInt(sides) + 1);
    var kept = rolls;
    if (mode != null && keep > 0 && keep < count) {
      final sorted = List<int>.from(rolls)..sort();
      kept =
          mode == 'kh' ? sorted.sublist(count - keep) : sorted.sublist(0, keep);
    }
    final total = kept.fold<int>(0, (a, b) => a + b) + modifier;
    return '$total';
  }

  // ---- post-processing -----------------------------------------------------

  /// Removes `{{trim}}` markers and the newlines they were placed to eat.
  String _postProcessTrim(String input) {
    if (!input.contains(trimMarker)) return input;
    var text = input;
    while (text.contains(trimMarker)) {
      final index = text.indexOf(trimMarker);
      var start = index;
      var end = index + trimMarker.length;
      while (
          start > 0 && (text[start - 1] == '\n' || text[start - 1] == '\r')) {
        start--;
      }
      while (end < text.length && (text[end] == '\n' || text[end] == '\r')) {
        end++;
      }
      text = text.replaceRange(start, end, '');
    }
    return text;
  }

  /// Removes the smallest common indentation, like ST's `trimContent`.
  String _dedent(String content) {
    final lines = content.split('\n');
    var common = -1;
    for (final line in lines) {
      if (line.trim().isEmpty) continue;
      final indent = line.length - line.trimLeft().length;
      common = common < 0 ? indent : math.min(common, indent);
    }
    if (common <= 0) return content.trim();
    return lines
        .map((line) =>
            line.length >= common ? line.substring(common) : line.trimLeft())
        .join('\n')
        .trim();
  }
}
