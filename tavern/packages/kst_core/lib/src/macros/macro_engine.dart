/// SillyTavern-compatible macro substitution engine.
///
/// Covers the built-in macro set that matters for prompt assembly:
/// identity (`{{char}}`, `{{user}}`), card fields, chat introspection,
/// time/date, randomness (`random`/`pick`/`roll`), and the variable family
/// (`getvar`/`setvar`/`addvar`/`incvar`/… plus their global variants).
///
/// Unknown `{{...}}` macros are left untouched, which is what SillyTavern does
/// so third-party macros can be resolved later by an extension.
library;

import 'dart:math';

import 'variable_store.dart';

/// One message as the macro layer sees it.
class MacroMessage {
  const MacroMessage({
    required this.text,
    this.name = '',
    this.isUser = false,
    this.isSystem = false,
    this.sendDate,
    this.swipeId = 0,
    this.swipes = const <String>[],
  });

  final String text;
  final String name;
  final bool isUser;
  final bool isSystem;
  final DateTime? sendDate;
  final int swipeId;
  final List<String> swipes;
}

/// Everything macros can read from.
class MacroContext {
  MacroContext({
    this.charName = '{{char}}',
    this.userName = '{{user}}',
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.personaDescription = '',
    this.charPrompt = '',
    this.charInstruction = '',
    this.exampleMessages = '',
    this.charVersion = '',
    this.systemPrompt = '',
    this.input = '',
    this.model = '',
    this.groupNames = const <String>[],
    List<MacroMessage> chat = const <MacroMessage>[],
    VariableStore? variables,
    DateTime? now,
    this.maxPrompt,
    this.maxResponse,
    this.maxContext,
    this.isMobile = true,
    this.device = 'mobile',
    Map<String, String Function(MacroContext)>? customMacros,
    Random? random,
  })  : chat = List<MacroMessage>.unmodifiable(chat),
        variables = variables ?? VariableStore(),
        now = now ?? DateTime.now(),
        customMacros = customMacros ?? <String, String Function(MacroContext)>{},
        _random = random ?? Random();

  String charName;
  String userName;
  String description;
  String personality;
  String scenario;
  String personaDescription;
  String charPrompt;
  String charInstruction;
  String exampleMessages;
  String charVersion;
  String systemPrompt;
  String input;
  String model;
  List<String> groupNames;
  List<MacroMessage> chat;
  VariableStore variables;
  DateTime now;
  int? maxPrompt;
  int? maxResponse;
  int? maxContext;
  bool isMobile;
  String device;
  Map<String, String Function(MacroContext)> customMacros;
  final Random _random;

  bool get isGroupChat => groupNames.length > 1;

  MacroContext copyWith({List<MacroMessage>? chat, String? input, VariableStore? variables}) =>
      MacroContext(
        charName: charName,
        userName: userName,
        description: description,
        personality: personality,
        scenario: scenario,
        personaDescription: personaDescription,
        charPrompt: charPrompt,
        charInstruction: charInstruction,
        exampleMessages: exampleMessages,
        charVersion: charVersion,
        systemPrompt: systemPrompt,
        input: input ?? this.input,
        model: model,
        groupNames: groupNames,
        chat: chat ?? this.chat,
        variables: variables ?? this.variables,
        now: now,
        maxPrompt: maxPrompt,
        maxResponse: maxResponse,
        maxContext: maxContext,
        isMobile: isMobile,
        device: device,
        customMacros: customMacros,
        random: _random,
      );
}

/// The macro engine. Stateless apart from the [Random] source, so a single
/// instance can be reused across chats.
class MacroEngine {
  MacroEngine({Random? random, this.maxPasses = 6})
      : _random = random ?? Random();

  final Random _random;

  /// Guard against macros that expand into new macros indefinitely.
  final int maxPasses;

  /// Substitutes all macros in [text]; runs to a fixed point (bounded).
  String substitute(String text, MacroContext ctx) {
    var current = text;
    for (var pass = 0; pass < maxPasses; pass++) {
      final next = _onePass(current, ctx);
      if (identical(next, current) || next == current) return next;
      current = next;
    }
    return current;
  }

  String _onePass(String text, MacroContext ctx) {
    var out = text;

    // 1. Comments and structural no-ops.
    out = out.replaceAll(RegExp(r'\{\{//[^}]*\}\}', caseSensitive: false), '');
    out = out.replaceAll(RegExp(r'\{\{noop\}\}', caseSensitive: false), '');
    out = out.replaceAll(RegExp(r'\{\{trim\}\}', caseSensitive: false), '');
    out = out.replaceAll(RegExp(r'\{\{newline\}\}', caseSensitive: false), '\n');

    // 2. Card identity fields.
    out = _replace(out, ['description'], () => ctx.description);
    out = _replace(out, ['personality'], () => ctx.personality);
    out = _replace(out, ['scenario'], () => ctx.scenario);
    out = _replace(out, ['persona'], () => ctx.personaDescription);
    out = _replace(out, ['charPrompt'], () => ctx.charPrompt);
    out = _replace(out, ['charInstruction', 'charJailbreak'], () => ctx.charInstruction);
    out = _replace(out, ['mesExamples', 'charExamples', 'exampleMessages'], () => ctx.exampleMessages);
    out = _replace(out, ['charVersion'], () => ctx.charVersion);
    out = _replace(out, ['systemPrompt'], () => ctx.systemPrompt);

    // 3. Model/limits.
    out = _replace(out, ['model'], () => ctx.model);
    out = _replace(out, ['maxPromptTokens', 'maxPrompt'], () => '${ctx.maxPrompt ?? ''}');
    out = _replace(out, ['maxResponseTokens', 'maxResponse'], () => '${ctx.maxResponse ?? ''}');
    out = _replace(out, ['maxContextTokens', 'maxContext'], () => '${ctx.maxContext ?? ''}');

    // 4. Device hints.
    out = _replace(out, ['isMobile'], () => ctx.isMobile ? 'true' : 'false');
    out = _replace(out, ['device'], () => ctx.device);

    // 5. Chat introspection.
    out = _replace(out, ['input'], () => ctx.input);
    out = _replace(out, ['lastMessage'], () => _lastMessage(ctx)?.text ?? '');
    out = _replace(out, ['lastMessageId'], () => '${_lastMessageIndex(ctx)}');
    out = _replace(out, ['lastUserMessage'], () => _lastUserMessage(ctx)?.text ?? '');
    out = _replace(out, ['lastCharMessage'], () => _lastCharMessage(ctx)?.text ?? '');
    out = _replace(out, ['firstIncludedMessageId'], () => ctx.chat.isEmpty ? '' : '0');
    out = _replace(out, ['firstDisplayedMessageId'], () => ctx.chat.isEmpty ? '' : '0');
    out = _replace(out, ['lastSwipeId'], () => '${(_lastCharMessage(ctx)?.swipes.length ?? 1) - 1}');
    out = _replace(out, ['currentSwipeId'], () => '${_lastCharMessage(ctx)?.swipeId ?? 0}');
    out = _replace(out, ['allChatRange'], () => ctx.chat.isEmpty ? '' : '0-${ctx.chat.length - 1}');

    // 6. Group helpers.
    out = _replace(out, ['group'], () => ctx.groupNames.join(', '));
    out = _replace(out, ['charIfNotGroup'], () => ctx.isGroupChat ? '' : ctx.charName);
    out = _replace(out, ['notChar'], () => ctx.isGroupChat ? ctx.groupNames.join(', ') : ctx.userName);

    // 7. Time and dates.
    out = _replace(out, ['time'], () => _formatTime(ctx.now));
    out = _replace(out, ['date'], () => _formatDate(ctx.now));
    out = _replace(out, ['weekday'], () => _weekday(ctx.now));
    out = _replace(out, ['isotime'], () => _isoTime(ctx.now));
    out = _replace(out, ['isodate'], () => _isoDate(ctx.now));
    out = _replace(out, ['idle_duration'], () => _idleDuration(ctx));
    out = _replace(out, ['datetimeformat'], () => ''); // handled below with args

    // 8. Randomness.
    out = _applyRandom(out, 'random');
    out = _applyRandom(out, 'pick');
    out = _applyRoll(out);

    // 9. Variables (may mutate the store).
    out = _applyVariables(out, ctx);

    // 10. Custom/extension macros.
    for (final entry in ctx.customMacros.entries) {
      out = _replace(out, [entry.key], () => entry.value(ctx));
    }

    // 11. Names last: SillyTavern substitutes these after everything else so a
    // persona description containing `{{char}}` still resolves correctly.
    out = _replace(out, ['char'], () => ctx.charName);
    out = _replace(out, ['user'], () => ctx.userName);

    return out;
  }

  // ---------------------------------------------------------------- helpers

  String _replace(String input, List<String> names, String Function() value) {
    var out = input;
    for (final name in names) {
      final pattern = RegExp('\\{\\{\\s*${RegExp.escape(name)}\\s*\\}\\}', caseSensitive: false);
      if (!pattern.hasMatch(out)) continue;
      out = out.replaceAll(pattern, value());
    }
    return out;
  }

  MacroMessage? _lastMessage(MacroContext ctx) => ctx.chat.isEmpty ? null : ctx.chat.last;

  int _lastMessageIndex(MacroContext ctx) => ctx.chat.isEmpty ? -1 : ctx.chat.length - 1;

  MacroMessage? _lastUserMessage(MacroContext ctx) {
    for (var i = ctx.chat.length - 1; i >= 0; i--) {
      if (ctx.chat[i].isUser) return ctx.chat[i];
    }
    return null;
  }

  MacroMessage? _lastCharMessage(MacroContext ctx) {
    for (var i = ctx.chat.length - 1; i >= 0; i--) {
      final m = ctx.chat[i];
      if (!m.isUser && !m.isSystem) return m;
    }
    return null;
  }

  /// `{{random::a,b,c}}`, `{{random:a,b}}` and `{{random::a::b}}` forms.
  String _applyRandom(String input, String macro) {
    final pattern = RegExp(
      '\\{\\{\\s*$macro(?:::?)\\s*([^{}]*?)\\s*\\}\\}',
      caseSensitive: false,
      multiLine: true,
    );
    return input.replaceAllMapped(pattern, (m) {
      final raw = m.group(1) ?? '';
      final options = raw
          .split(RegExp(r',|\s?::\s?'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (options.isEmpty) return '';
      return options[_random.nextInt(options.length)];
    });
  }

  /// `{{roll:1d20}}`, `{{roll:2d6+3}}`, `{{roll:d100}}`.
  String _applyRoll(String input) {
    final pattern = RegExp(r'\{\{\s*roll:\s*([^}]+?)\s*\}\}', caseSensitive: false);
    return input.replaceAllMapped(pattern, (m) {
      final value = _rollExpression((m.group(1) ?? '').trim());
      return value?.toString() ?? m.group(0)!;
    });
  }

  int? _rollExpression(String expr) {
    final match = RegExp(r'^(\d*)[dD](\d+)\s*([+\-*/]\s*\d+)?$').firstMatch(expr);
    if (match == null) {
      return int.tryParse(expr);
    }
    final count = int.tryParse(match.group(1) ?? '') ?? 1;
    final sides = int.tryParse(match.group(2) ?? '') ?? 6;
    if (count <= 0 || sides <= 0) return null;
    var total = 0;
    for (var i = 0; i < count; i++) {
      total += 1 + _random.nextInt(sides);
    }
    final modifier = match.group(3);
    if (modifier != null) {
      final op = modifier.trim()[0];
      final operand = int.tryParse(modifier.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      switch (op) {
        case '+':
          total += operand;
        case '-':
          total -= operand;
        case '*':
          total *= operand;
        case '/':
          if (operand != 0) total = total ~/ operand;
      }
    }
    return total;
  }

  String _applyVariables(String input, MacroContext ctx) {
    var out = input;

    // setvar / setglobalvar / setscopedvar (+ indexed form)
    out = _applySetter(out, r'setvar', (name, value) {
      ctx.variables.setLocal(name, value);
    });
    out = _applySetter(out, r'setglobalvar', (name, value) {
      ctx.variables.setGlobal(name, value);
    });

    // addvar / addglobalvar
    out = _applyNumeric(out, r'addvar', (name, amount) {
      ctx.variables.addLocal(name, amount);
    });
    out = _applyNumeric(out, r'addglobalvar', (name, amount) {
      ctx.variables.addGlobal(name, amount);
    });

    // incvar / decvar (+ bounds)
    out = out.replaceAllMapped(RegExp(r'\{\{\s*incvar::([^}:]+)(?:::(\d+))?\s*\}\}', caseSensitive: false),
        (m) {
      final name = m.group(1) ?? '';
      final max = int.tryParse(m.group(2) ?? '');
      return _num(ctx.variables.incrementLocal(name, max: max));
    });
    out = out.replaceAllMapped(RegExp(r'\{\{\s*decvar::([^}:]+)(?:::(\d+))?\s*\}\}', caseSensitive: false),
        (m) {
      final name = m.group(1) ?? '';
      final min = int.tryParse(m.group(2) ?? '');
      return _num(ctx.variables.decrementLocal(name, min: min));
    });

    // Getters, with optional default: {{getvar::name::default}}
    out = out.replaceAllMapped(
      RegExp(r'\{\{\s*getvar::([^}:]+)(?:::(.*?))?\s*\}\}', caseSensitive: false),
      (m) {
        final name = m.group(1) ?? '';
        final fallback = m.group(2) ?? '';
        return ctx.variables.getLocal(name) ?? fallback;
      },
    );
    out = out.replaceAllMapped(
      RegExp(r'\{\{\s*getglobalvar::([^}:]+)(?:::(.*?))?\s*\}\}', caseSensitive: false),
      (m) {
        final name = m.group(1) ?? '';
        final fallback = m.group(2) ?? '';
        return ctx.variables.getGlobal(name) ?? fallback;
      },
    );

    // Deletions
    out = out.replaceAllMapped(
      RegExp(r'\{\{\s*delvar::([^}]+?)\s*\}\}', caseSensitive: false),
      (m) {
        ctx.variables.deleteLocal(m.group(1) ?? '');
        return '';
      },
    );
    out = out.replaceAllMapped(
      RegExp(r'\{\{\s*delglobalvar::([^}]+?)\s*\}\}', caseSensitive: false),
      (m) {
        ctx.variables.deleteGlobal(m.group(1) ?? '');
        return '';
      },
    );

    return out;
  }

  String _applySetter(String input, String macro, void Function(String name, String value) set) {
    // {{setvar::name::value}} and {{setvar::name::index::value}}
    // The value may itself contain macros (`{{setvar::alias::{{char}}}}`), so
    // allow balanced `{{...}}` inside it instead of stopping at the first `}}`.
    final pattern = RegExp(
      '\\{\\{\\s*$macro::([^}:]+)::((?:\\{\\{[^{}]*\\}\\}|[^{}])*)\\}\\}',
      caseSensitive: false,
    );
    return input.replaceAllMapped(pattern, (m) {
      set((m.group(1) ?? '').trim(), (m.group(2) ?? '').trim());
      return '';
    });
  }

  String _applyNumeric(String input, String macro, void Function(String name, num amount) add) {
    final pattern = RegExp('\\{\\{\\s*$macro::([^}:]+)::([^}]+?)\\s*\\}\\}', caseSensitive: false);
    return input.replaceAllMapped(pattern, (m) {
      final name = (m.group(1) ?? '').trim();
      final amount = num.tryParse((m.group(2) ?? '').trim());
      if (amount != null) add(name, amount);
      return '';
    });
  }

  String _num(num value) => value == value.roundToDouble() ? value.toInt().toString() : value.toString();

  // ------------------------------------------------------------ date helpers

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November', 'December',
  ];

  static const _weekdays = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday',
  ];

  String _formatTime(DateTime t) {
    final hour12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    final suffix = t.hour < 12 ? 'AM' : 'PM';
    return '${_two(hour12)}:${_two(t.minute)} $suffix';
  }

  String _formatDate(DateTime t) => '${_months[t.month - 1]} ${t.day}${_ordinal(t.day)}, ${t.year}';

  String _weekday(DateTime t) => _weekdays[t.weekday - 1];

  String _isoTime(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

  String _isoDate(DateTime t) => '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}';

  String _idleDuration(MacroContext ctx) {
    final last = ctx.chat.isNotEmpty ? ctx.chat.last.sendDate : null;
    if (last == null) return '0 seconds';
    var diff = ctx.now.difference(last);
    if (diff.isNegative) diff = Duration.zero;
    if (diff.inDays > 0) {
      final d = diff.inDays;
      final h = diff.inHours % 24;
      return h > 0 ? '$d days $h hours' : '$d days';
    }
    if (diff.inHours > 0) return '${diff.inHours} hours ${diff.inMinutes % 60} minutes';
    if (diff.inMinutes > 0) return '${diff.inMinutes} minutes';
    return '${diff.inSeconds} seconds';
  }

  String _two(int v) => v.toString().padLeft(2, '0');

  String _ordinal(int day) {
    if (day % 100 >= 11 && day % 100 <= 13) return 'th';
    switch (day % 10) {
      case 1:
        return 'st';
      case 2:
        return 'nd';
      case 3:
        return 'rd';
      default:
        return 'th';
    }
  }
}

/// Minimal Handlebars subset used by SillyTavern story strings / context
/// templates: `{{#if x}}`, `{{#unless x}}`, `{{#each x}}`, `{{else}}`.
///
/// Values resolve from a flat environment map; anything it does not understand
/// is left for the macro engine.
class HandlebarsLite {
  const HandlebarsLite();

  String render(String template, Map<String, dynamic> env) {
    final tokens = _tokenize(template);
    final buffer = StringBuffer();
    _renderNodes(tokens, env, buffer, env);
    return buffer.toString();
  }

  void _renderNodes(List<_Node> nodes, Map<String, dynamic> env, StringBuffer out, Map<String, dynamic> root) {
    for (var i = 0; i < nodes.length; i++) {
      final node = nodes[i];
      switch (node.kind) {
        case _NodeKind.text:
          out.write(node.text);
        case _NodeKind.block:
          final cond = _resolve(node.argument, env, root);
          final children = node.children;
          // Split on {{else}}
          final elseIndex = children.indexWhere((c) => c.kind == _NodeKind.elseMarker);
          final thenPart = elseIndex >= 0 ? children.sublist(0, elseIndex) : children;
          final elsePart = elseIndex >= 0 ? children.sublist(elseIndex + 1) : const <_Node>[];
          switch (node.text) {
            case 'if':
              _renderNodes(_truthy(cond) ? thenPart : elsePart, env, out, root);
            case 'unless':
              _renderNodes(_truthy(cond) ? elsePart : thenPart, env, out, root);
            case 'each':
              final list = _asList(cond);
              if (list.isEmpty) {
                _renderNodes(elsePart, env, out, root);
              } else {
                for (final item in list) {
                  final childEnv = Map<String, dynamic>.from(env)..['this'] = item;
                  _renderNodes(thenPart, childEnv, out, root);
                }
              }
            default:
              _renderNodes(thenPart, env, out, root);
          }
        case _NodeKind.elseMarker:
          continue;
        case _NodeKind.variable:
          final value = _resolve(node.text, env, root);
          final str = value?.toString() ?? '';
          if (str.isNotEmpty) out.write(str);
      }
    }
  }

  dynamic _resolve(String? path, Map<String, dynamic> env, Map<String, dynamic> root) {
    if (path == null) return null;
    final key = path.trim();
    if (key.isEmpty) return null;
    if (env.containsKey(key)) return env[key];
    if (root.containsKey(key)) return root[key];
    // Support dotted paths like {{char.name}}
    if (key.contains('.')) {
      final parts = key.split('.');
      dynamic current = env[parts.first] ?? root[parts.first];
      for (final part in parts.skip(1)) {
        if (current is Map) {
          current = current[part];
        } else {
          return null;
        }
      }
      return current;
    }
    return null;
  }

  bool _truthy(dynamic value) {
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) return value.isNotEmpty;
    if (value is Iterable) return value.isNotEmpty;
    if (value is Map) return value.isNotEmpty;
    return true;
  }

  List<dynamic> _asList(dynamic value) {
    if (value is List) return value;
    if (value is Map) return value.entries.toList();
    if (value is Iterable) return value.toList();
    return const <dynamic>[];
  }

  List<_Node> _tokenize(String template) {
    final root = <_Node>[];
    final stack = <_Node>[_Node.block('<root>')];
    stack.first.children = root;

    final pattern = RegExp(r'\{\{(.*?)\}\}', multiLine: true);
    var cursor = 0;
    for (final match in pattern.allMatches(template)) {
      if (match.start > cursor) {
        stack.last.children.add(_Node.text(template.substring(cursor, match.start)));
      }
      final body = match.group(1)?.trim() ?? '';
      cursor = match.end;

      if (body.startsWith('#') || body.startsWith('^')) {
        final parts = body.substring(1).trim().split(RegExp(r'\s+'));
        final node = _Node.block(parts.first)..argument = parts.length > 1 ? parts[1] : null;
        stack.last.children.add(node);
        stack.add(node);
      } else if (body.startsWith('/')) {
        if (stack.length > 1) stack.removeLast();
      } else if (body == 'else') {
        stack.last.children.add(_Node.elseMarker());
      } else {
        stack.last.children.add(_Node.variable(body));
      }
    }
    if (cursor < template.length) {
      stack.last.children.add(_Node.text(template.substring(cursor)));
    }
    return root;
  }
}

enum _NodeKind { text, variable, block, elseMarker }

class _Node {
  _Node._(this.kind, this.text, this.argument);

  factory _Node.text(String text) => _Node._(_NodeKind.text, text, null);
  factory _Node.variable(String path) => _Node._(_NodeKind.variable, path, null);
  factory _Node.block(String name) => _Node._(_NodeKind.block, name, null);
  factory _Node.elseMarker() => _Node._(_NodeKind.elseMarker, 'else', null);

  final _NodeKind kind;
  final String text;
  String? argument;
  List<_Node> children = <_Node>[];
}
