/// EJS-subset template engine for SillyTavern's **提示词模版** (prompt template)
/// extension.
///
/// That extension wires the EJS template engine into world-book entries and
/// prompt blocks, so authors can write loops and conditionals around live
/// variables instead of chaining regex rules and activation conditions:
///
/// ```ejs
/// <% if (getvar("stat_data").好感度 < 60) { %>
/// She keeps her distance.
/// <% } else { %>
/// She steps closer.
/// <% } %>
/// ```
///
/// Dart cannot run JavaScript, so this is a re-implementation of the subset that
/// actually appears in cards, not a JS engine:
///
/// * tags: `<% code %>`, `<%= expr %>`, `<%- expr %>` (same as `<%=` here: prompt
///   text is never HTML-escaped), `<%# comment %>`, `<%%` for a literal `<%`
/// * statements: `if` / `else if` / `else`, `for (const x of list)`,
///   `for (let i = 0; i < n; i++)`, `while`, plain assignment and `const`/`let`
/// * expressions: literals, identifiers, member access (`.` and `[]`), calls,
///   unary `! - +`, binary `* / % + - < > <= >= == != === !== && || ??`,
///   ternary, array and object literals
/// * built-ins: `getvar`, `setvar`, `getglobalvar`, `setglobalvar`,
///   `get_message_variable`, `getVariables`, `replaceVariables`, `random`,
///   `pick`, `range`, `Math`, `JSON`, `console`
///
/// Anything outside that subset raises [TemplateException] rather than silently
/// emitting wrong text — a card that quietly renders its `else` branch is worse
/// than one that reports "unsupported".
library;

import 'dart:convert';
import 'dart:math' as math;

/// Raised for template syntax the engine cannot evaluate.
class TemplateException implements Exception {
  TemplateException(this.message, {this.segment});

  final String message;
  final String? segment;

  @override
  String toString() =>
      'TemplateException: $message${segment == null ? '' : ' in "$segment"'}';
}

/// The data a template can reach.
class TemplateEnvironment {
  TemplateEnvironment({
    Map<String, Object?>? variables,
    Map<String, Object?>? globalVariables,
    this.messageVariables = const <int, Map<String, Object?>>{},
    math.Random? random,
  })  : variables = variables ?? <String, Object?>{},
        globalVariables = globalVariables ?? <String, Object?>{},
        random = random ?? math.Random();

  /// Chat-scoped variables (`getvar`).
  final Map<String, Object?> variables;

  /// Cross-chat variables (`getglobalvar`).
  final Map<String, Object?> globalVariables;

  /// Per-message variable snapshots, keyed by message index from the end
  /// (`get_message_variable`). 0 = newest message.
  final Map<int, Map<String, Object?>> messageVariables;

  final math.Random random;

  /// Warnings raised while rendering; never thrown, so one bad expression does
  /// not kill an entire prompt.
  final List<String> warnings = <String>[];

  void warn(String message) => warnings.add(message);
}

// -----------------------------------------------------------------------------
// Public entry point
// -----------------------------------------------------------------------------

/// Renders `source`, expanding EJS tags against [env].
///
/// When [strict] is false (the default) a failing expression renders as an empty
/// string and records a warning; when true the failure is thrown.
String renderTemplate(
  String source,
  TemplateEnvironment env, {
  bool strict = false,
}) {
  if (!source.contains('<%')) return source;
  final nodes = _Parser(_tokenize(source)).parse();
  final buffer = StringBuffer();
  try {
    _Executor(env, strict: strict).run(nodes, buffer);
  } on TemplateException catch (error) {
    if (strict) rethrow;
    env.warn('$error');
  }
  return buffer.toString();
}

/// True when [source] contains EJS tags that need rendering.
bool hasTemplateTags(String source) => source.contains('<%');

// -----------------------------------------------------------------------------
// Tokenising into text / code / output segments
// -----------------------------------------------------------------------------

class _Token {
  const _Token(this.kind, this.text);

  /// `text` | `code` | `output` | `comment`
  final String kind;
  final String text;
}

List<_Token> _tokenize(String source) {
  final tokens = <_Token>[];
  var index = 0;
  while (index < source.length) {
    final open = source.indexOf('<%', index);
    if (open < 0) {
      tokens.add(_Token('text', source.substring(index)));
      break;
    }
    if (open > index) {
      tokens.add(_Token('text', source.substring(index, open)));
    }
    // `<%%` is an escaped literal `<%`.
    if (source.startsWith('<%%', open)) {
      tokens.add(const _Token('text', '<%'));
      index = open + 3;
      continue;
    }

    var cursor = open + 2;
    var kind = 'code';
    // Trim modifiers: `<%_` strips leading whitespace, `<%-` outputs.
    if (cursor < source.length && source[cursor] == '_') {
      kind = 'code';
      cursor++;
    } else if (cursor < source.length && source[cursor] == '=') {
      kind = 'output';
      cursor++;
    } else if (cursor < source.length && source[cursor] == '-') {
      kind = 'output';
      cursor++;
    } else if (cursor < source.length && source[cursor] == '#') {
      kind = 'comment';
      cursor++;
    }

    final close = _findClose(source, cursor);
    if (close < 0) {
      // Unterminated tag: emit the rest verbatim so the user can see it.
      tokens.add(_Token('text', source.substring(open)));
      break;
    }
    var body = source.substring(cursor, close);
    var afterClose = close + 2;
    // `-%>` trims the following newline.
    if (body.endsWith('-')) {
      body = body.substring(0, body.length - 1);
      if (afterClose < source.length && source[afterClose] == '\n') {
        afterClose++;
      }
    }
    if (body.endsWith('_')) body = body.substring(0, body.length - 1);

    if (kind != 'comment') {
      tokens.add(_Token(kind, body));
    }
    index = afterClose;
  }
  return tokens;
}

int _findClose(String source, int from) {
  var i = from;
  while (i < source.length - 1) {
    final char = source[i];
    if (char == '%' && source[i + 1] == '>') return i;
    // Skip string literals so `%>` inside a string does not close the tag.
    if (char == '"' || char == "'") {
      final quote = char;
      i++;
      while (i < source.length && source[i] != quote) {
        if (source[i] == r'\') i++;
        i++;
      }
    }
    i++;
  }
  return -1;
}

// -----------------------------------------------------------------------------
// AST
// -----------------------------------------------------------------------------

abstract class _Node {}

class _TextNode extends _Node {
  _TextNode(this.text);
  final String text;
}

class _OutputNode extends _Node {
  _OutputNode(this.expression, this.source);
  final String expression;
  final String source;
}

class _AssignNode extends _Node {
  _AssignNode(this.name, this.expression, this.source);
  final String name;
  final String expression;
  final String source;
}

class _IfNode extends _Node {
  _IfNode(this.branches, this.elseBody);
  final List<({String condition, List<_Node> body})> branches;
  final List<_Node>? elseBody;
}

class _ForOfNode extends _Node {
  _ForOfNode(this.variable, this.iterable, this.body);
  final String variable;
  final String iterable;
  final List<_Node> body;
}

class _ForNumNode extends _Node {
  _ForNumNode(this.init, this.condition, this.step, this.body);
  final String init;
  final String condition;
  final String step;
  final List<_Node> body;
}

class _WhileNode extends _Node {
  _WhileNode(this.condition, this.body);
  final String condition;
  final List<_Node> body;
}

class _ExprStatementNode extends _Node {
  _ExprStatementNode(this.expression);
  final String expression;
}

// -----------------------------------------------------------------------------
// Parser
// -----------------------------------------------------------------------------

class _Parser {
  _Parser(this.tokens);

  final List<_Token> tokens;
  int _cursor = 0;

  List<_Node> parse() => _parseBlock(terminators: const <String>{}).$1;

  /// Parses until a code token that matches one of [terminators].
  ///
  /// Returns the parsed nodes plus the terminator that stopped parsing (null at
  /// end of input).
  (List<_Node>, String?) _parseBlock({required Set<String> terminators}) {
    final nodes = <_Node>[];
    while (_cursor < tokens.length) {
      final token = tokens[_cursor];
      if (token.kind == 'text') {
        nodes.add(_TextNode(token.text));
        _cursor++;
        continue;
      }
      if (token.kind == 'output') {
        nodes.add(_OutputNode(token.text, token.text));
        _cursor++;
        continue;
      }
      if (token.kind != 'code') {
        _cursor++;
        continue;
      }

      var code = token.text.trim();
      // Code segments are JS statements; the trailing `;` is noise here.
      while (code.endsWith(';')) {
        code = code.substring(0, code.length - 1).trimRight();
      }
      if (code.isEmpty) {
        _cursor++;
        continue;
      }
      if (terminators.contains(code)) {
        return (nodes, code);
      }
      // `} else if (…) {` and `} else {` begin with the closing brace of the
      // previous branch, so they must terminate the current block too.
      if (code.startsWith('}') &&
          terminators.any((t) => t == '}' || code.startsWith(t))) {
        return (nodes, code);
      }

      if (_isIfOpen(code)) {
        nodes.add(_parseIf(code));
        continue;
      }
      if (_isForOf(code)) {
        nodes.add(_parseForOf(code));
        continue;
      }
      if (_isForNum(code)) {
        nodes.add(_parseForNum(code));
        continue;
      }
      if (code.startsWith('while')) {
        _cursor++;
        final body = _parseBlock(terminators: const <String>{'}'}).$1;
        _expectCloseBrace();
        nodes.add(
          _WhileNode(
            _stripParens(code.substring('while'.length).trim()),
            body,
          ),
        );
        continue;
      }
      if (code == '}') {
        // Stray close brace inside a block we are already inside.
        _cursor++;
        continue;
      }

      final assignment = _matchAssignment(code);
      if (assignment != null) {
        nodes.add(_AssignNode(assignment.$1, assignment.$2, code));
      } else {
        nodes.add(_ExprStatementNode(code));
      }
      _cursor++;
    }
    return (nodes, null);
  }

  void _expectCloseBrace() {
    if (_cursor < tokens.length && tokens[_cursor].text.trim() == '}') {
      _cursor++;
    }
  }

  static bool _isIfOpen(String code) =>
      code == 'if' || code.startsWith('if ') || code.startsWith('if(');

  static bool _isForOf(String code) =>
      code.startsWith('for ') &&
      (code.contains(' of ') || code.contains(' in '));

  static bool _isForNum(String code) =>
      code.startsWith('for ') || code.startsWith('for(');

  _IfNode _parseIf(String firstCode) {
    final branches = <({String condition, List<_Node> body})>[];
    List<_Node>? elseBody;

    var code = firstCode;
    while (true) {
      _cursor++; // consume the `if (...) {` token
      final condition = _stripParens(
        code.substring(code.indexOf('if') + 2).trim(),
      ).replaceFirst(RegExp(r'\{\s*$'), '').trim();
      final body = _parseBlock(terminators: const <String>{'}'}).$1;
      branches.add((condition: condition, body: body));

      if (_cursor >= tokens.length) break;
      final next = tokens[_cursor].text.trim();
      if (next.startsWith('} else if') || next.startsWith('}else if')) {
        code = next.replaceFirst(RegExp(r'^\}\s*'), '');
        continue;
      }
      if (next == '} else {' || next == '}else{') {
        _cursor++;
        elseBody = _parseBlock(terminators: const <String>{'}'}).$1;
        _expectCloseBrace();
        break;
      }
      if (next == '}') {
        _cursor++;
        break;
      }
      break;
    }
    return _IfNode(branches, elseBody);
  }

  _ForOfNode _parseForOf(String code) {
    _cursor++;
    final inner = _stripParens(
      code.substring(code.indexOf('for') + 3).trim(),
    ).replaceFirst(RegExp(r'\{\s*$'), '').trim();
    final splitAt = inner.contains(' of ') ? ' of ' : ' in ';
    final parts = inner.split(splitAt);
    final variable =
        parts.first.replaceFirst(RegExp(r'^(const|let|var)\s+'), '').trim();
    final iterable =
        parts.length > 1 ? parts.sublist(1).join(splitAt).trim() : '[]';
    final body = _parseBlock(terminators: const <String>{'}'}).$1;
    _expectCloseBrace();
    return _ForOfNode(variable, iterable, body);
  }

  _ForNumNode _parseForNum(String code) {
    _cursor++;
    final inner = _stripParens(
      code.substring(code.indexOf('for') + 3).trim(),
    ).replaceFirst(RegExp(r'\{\s*$'), '').trim();
    final parts = _splitTopLevel(inner, ';');
    final body = _parseBlock(terminators: const <String>{'}'}).$1;
    _expectCloseBrace();
    return _ForNumNode(
      parts.isNotEmpty ? parts[0].trim() : '',
      parts.length > 1 ? parts[1].trim() : 'false',
      parts.length > 2 ? parts[2].trim() : '',
      body,
    );
  }

  static (String, String)? _matchAssignment(String code) {
    final match = RegExp(
      r'^(?:(?:const|let|var)\s+)?([A-Za-z_$][\w$]*)\s*=\s*([^=].*)$',
      dotAll: true,
    ).firstMatch(code);
    if (match == null) return null;
    // `==` and `>=` etc. must not be mistaken for assignment.
    final operatorIndex = code.indexOf('=');
    if (operatorIndex > 0) {
      final before = code[operatorIndex - 1];
      if (before == '=' || before == '!' || before == '<' || before == '>') {
        return null;
      }
    }
    return (match.group(1)!, match.group(2)!);
  }

  static String _stripParens(String value) {
    var text = value.trim();
    while (text.endsWith('{')) {
      text = text.substring(0, text.length - 1).trim();
    }
    if (text.startsWith('(') && text.endsWith(')')) {
      return text.substring(1, text.length - 1).trim();
    }
    return text;
  }
}

List<String> _splitTopLevel(String source, String separator) {
  final parts = <String>[];
  var depth = 0;
  var buffer = StringBuffer();
  String? quote;
  for (var i = 0; i < source.length; i++) {
    final char = source[i];
    if (quote != null) {
      buffer.write(char);
      if (char == quote && (i == 0 || source[i - 1] != r'\')) quote = null;
      continue;
    }
    if (char == '"' || char == "'") {
      quote = char;
      buffer.write(char);
      continue;
    }
    if (char == '(' || char == '[' || char == '{') depth++;
    if (char == ')' || char == ']' || char == '}') depth--;
    if (depth == 0 && source.startsWith(separator, i)) {
      parts.add(buffer.toString());
      buffer.clear();
      i += separator.length - 1;
      continue;
    }
    buffer.write(char);
  }
  parts.add(buffer.toString());
  return parts;
}

// -----------------------------------------------------------------------------
// Executor
// -----------------------------------------------------------------------------

class _Executor {
  _Executor(this.env, {this.strict = false});

  final TemplateEnvironment env;
  final bool strict;
  final Map<String, Object?> _locals = <String, Object?>{};

  void run(List<_Node> nodes, StringBuffer out) {
    for (final node in nodes) {
      _runNode(node, out);
    }
  }

  void _runNode(_Node node, StringBuffer out) {
    if (node is _TextNode) {
      out.write(node.text);
      return;
    }
    if (node is _OutputNode) {
      out.write(_stringify(_evaluate(node.expression, node.source)));
      return;
    }
    if (node is _AssignNode) {
      _locals[node.name] = _evaluate(node.expression, node.source);
      return;
    }
    if (node is _ExprStatementNode) {
      _evaluate(node.expression, node.expression);
      return;
    }
    if (node is _IfNode) {
      for (final branch in node.branches) {
        if (_truthy(_evaluate(branch.condition, branch.condition))) {
          run(branch.body, out);
          return;
        }
      }
      final elseBody = node.elseBody;
      if (elseBody != null) run(elseBody, out);
      return;
    }
    if (node is _ForOfNode) {
      final iterable = _evaluate(node.iterable, node.iterable);
      final items = _asIterable(iterable);
      for (final item in items) {
        _locals[node.variable] = item;
        run(node.body, out);
      }
      return;
    }
    if (node is _ForNumNode) {
      _runLoopStatement(node.init);
      var guard = 0;
      while (_truthy(_evaluate(node.condition, node.condition))) {
        run(node.body, out);
        _runLoopStatement(node.step);
        if (++guard > 100000) {
          throw TemplateException('for-loop exceeded 100000 iterations');
        }
      }
      return;
    }
    if (node is _WhileNode) {
      var guard = 0;
      while (_truthy(_evaluate(node.condition, node.condition))) {
        run(node.body, out);
        if (++guard > 100000) {
          throw TemplateException('while-loop exceeded 100000 iterations');
        }
      }
    }
  }

  /// Executes a `for(...)` initialiser or step, which uses statement syntax
  /// (`let i = 0`, `i++`, `i += 2`) rather than a bare expression.
  void _runLoopStatement(String statement) {
    var code = statement.trim();
    if (code.isEmpty) return;
    while (code.endsWith(';')) {
      code = code.substring(0, code.length - 1).trimRight();
    }
    if (code.isEmpty) return;

    final declared = RegExp(
      r'^(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(.+)$',
      dotAll: true,
    ).firstMatch(code);
    if (declared != null) {
      _locals[declared.group(1)!] = _evaluate(declared.group(2)!, code);
      return;
    }

    final postfix =
        RegExp(r'^([A-Za-z_$][\w$]*)\s*(\+\+|--)$').firstMatch(code);
    if (postfix != null) {
      final name = postfix.group(1)!;
      final delta = postfix.group(2) == '++' ? 1 : -1;
      final current = _toNumber(_locals[name] ?? env.variables[name]);
      _locals[name] = current + delta;
      return;
    }

    final compound = RegExp(
      r'^([A-Za-z_$][\w$]*)\s*(\+=|-=|\*=|/=)\s*(.+)$',
      dotAll: true,
    ).firstMatch(code);
    if (compound != null) {
      final name = compound.group(1)!;
      final value = _evaluate(compound.group(3)!, code);
      final current = _toNumber(_locals[name] ?? env.variables[name]);
      final right = _toNumber(value);
      _locals[name] = switch (compound.group(2)) {
        '+=' => current + right,
        '-=' => current - right,
        '*=' => current * right,
        _ => right == 0 ? 0 : current / right,
      };
      return;
    }

    final assigned = RegExp(
      r'^([A-Za-z_$][\w$]*)\s*=\s*(.+)$',
      dotAll: true,
    ).firstMatch(code);
    if (assigned != null) {
      _locals[assigned.group(1)!] = _evaluate(assigned.group(2)!, code);
      return;
    }

    _evaluate(code, code);
  }

  // ---- evaluation ----------------------------------------------------------

  Object? _evaluate(String expression, String source) {
    final parser = _ExpressionParser(expression);
    try {
      final result = parser.parseExpression();
      parser.expectEnd();
      return _resolveValue(result);
    } on TemplateException {
      rethrow;
    } on Object catch (error) {
      throw TemplateException('$error', segment: source);
    }
  }

  /// Walks the parsed expression tree, resolving identifiers and calls.
  Object? _resolveValue(Object? node) {
    if (node is _Literal) return node.value;
    if (node is _Identifier) return _lookup(node.name);
    if (node is _Unary) {
      final value = _resolveValue(node.operand);
      switch (node.operator) {
        case '!':
          return !_truthy(value);
        case '-':
          return -_toNumber(value);
        case '+':
          return _toNumber(value);
      }
      throw TemplateException('unsupported unary operator ${node.operator}');
    }
    if (node is _Binary) {
      if (node.operator == '&&') {
        final left = _resolveValue(node.left);
        return _truthy(left) ? _resolveValue(node.right) : left;
      }
      if (node.operator == '||') {
        final left = _resolveValue(node.left);
        return _truthy(left) ? left : _resolveValue(node.right);
      }
      if (node.operator == '??') {
        final left = _resolveValue(node.left);
        return left ?? _resolveValue(node.right);
      }
      final left = _resolveValue(node.left);
      final right = _resolveValue(node.right);
      return _applyBinary(node.operator, left, right);
    }
    if (node is _Ternary) {
      final condition = _resolveValue(node.condition);
      return _truthy(condition)
          ? _resolveValue(node.thenBranch)
          : _resolveValue(node.elseBranch);
    }
    if (node is _Member) {
      final target = _resolveValue(node.target);
      return _readMember(target, _resolveValue(node.property));
    }
    if (node is _Call) {
      final args = node.arguments.map(_resolveValue).toList(growable: false);
      if (node.target is _Identifier) {
        return _callFunction((node.target as _Identifier).name, args);
      }
      if (node.target is _Member) {
        final member = node.target as _Member;
        final receiver = _resolveValue(member.target);
        final name = _resolveValue(member.property);
        return _callMethod(receiver, '$name', args);
      }
      throw TemplateException('cannot call an expression');
    }
    if (node is _ArrayLiteral) {
      return node.items.map(_resolveValue).toList(growable: false);
    }
    if (node is _ObjectLiteral) {
      return <String, Object?>{
        for (final entry in node.entries.entries)
          entry.key: _resolveValue(entry.value),
      };
    }
    return node;
  }

  Object? _lookup(String name) {
    if (_locals.containsKey(name)) return _locals[name];
    if (env.variables.containsKey(name)) return env.variables[name];
    switch (name) {
      case 'Math':
        return const _MathNamespace();
      case 'JSON':
        return const _JsonNamespace();
      case 'console':
        return const _ConsoleNamespace();
      case 'String':
        return const _StringNamespace();
      case 'Number':
        return const _NumberNamespace();
      case 'true':
        return true;
      case 'false':
        return false;
      case 'null':
      case 'undefined':
        return null;
      case 'NaN':
        return double.nan;
    }
    return null;
  }

  Object? _readMember(Object? target, Object? property) {
    if (target == null) return null;
    final key = property;
    if (target is Map) return target[key] ?? target['$key'];
    if (target is List) {
      if (key == 'length') return target.length;
      final index = int.tryParse('$key');
      if (index != null) {
        return index >= 0 && index < target.length ? target[index] : null;
      }
      return null;
    }
    if (target is String) {
      if (key == 'length') return target.length;
      final index = int.tryParse('$key');
      if (index != null) {
        return index >= 0 && index < target.length ? target[index] : null;
      }
      return null;
    }
    return null;
  }

  Object? _callFunction(String name, List<Object?> args) {
    switch (name) {
      case 'getvar':
      case 'getVariables':
      case 'getChatVar':
        return _lookupVariable(args.isEmpty ? '' : '${args.first}');
      case 'setvar':
      case 'setChatVar':
        if (args.isEmpty) return null;
        final value = args.length > 1 ? args[1] : null;
        env.variables['${args.first}'] = value;
        return value;
      case 'getglobalvar':
        return _lookupGlobal(args.isEmpty ? '' : '${args.first}');
      case 'setglobalvar':
        if (args.isEmpty) return null;
        final value = args.length > 1 ? args[1] : null;
        env.globalVariables['${args.first}'] = value;
        return value;
      case 'get_message_variable':
      case 'getMessageVar':
        if (args.isEmpty) return null;
        // Optional index argument; default is the newest message.
        final index = args.length > 1 ? (_toNumber(args[1]).toInt()) : 0;
        final name = '${args.first}';
        final snapshot = env.messageVariables[index] ??
            env.messageVariables[0] ??
            const <String, Object?>{};
        return snapshot[name];
      case 'replaceVariables':
        if (args.isNotEmpty) {
          final incoming = args.first;
          if (incoming is Map) {
            env.variables.addAll(
              incoming.map((k, v) => MapEntry('$k', v)),
            );
          }
        }
        return null;
      case 'Math.random':
        return env.random.nextDouble();
      case 'random':
        if (args.isEmpty) return env.random.nextDouble();
        return env.random.nextInt(args.length);
      case 'pick':
        if (args.length <= 1) return args.isEmpty ? null : args.first;
        return args[env.random.nextInt(args.length)];
      case 'range':
        final count = args.isEmpty ? 0 : _toNumber(args.first).toInt();
        return List<int>.generate(count < 0 ? 0 : count, (i) => i);
      case 'console.log':
      case 'console.warn':
      case 'print':
        return null;
      default:
        // `Math.floor` and friends arrive here as dotted identifiers.
        final dotted = name.split('.');
        if (dotted.length == 2) {
          return _callMethod(_builtinNamespace(dotted.first), dotted[1], args);
        }
        throw TemplateException('unknown function "$name"');
    }
  }

  static Object? _builtinNamespace(String name) {
    switch (name) {
      case 'Math':
        return const _MathNamespace();
      case 'JSON':
        return const _JsonNamespace();
      case 'console':
        return const _ConsoleNamespace();
      case 'String':
        return const _StringNamespace();
      case 'Number':
        return const _NumberNamespace();
    }
    return null;
  }

  Object? _callMethod(Object? receiver, String name, List<Object?> args) {
    if (receiver is _MathNamespace) {
      switch (name) {
        case 'floor':
          return _toNumber(args.firstOrNull ?? 0).floor();
        case 'ceil':
          return _toNumber(args.firstOrNull ?? 0).ceil();
        case 'round':
          return _toNumber(args.firstOrNull ?? 0).round();
        case 'abs':
          return _toNumber(args.firstOrNull ?? 0).abs();
        case 'max':
          return args.map(_toNumber).fold<double>(
                double.negativeInfinity,
                (a, b) => a > b ? a : b,
              );
        case 'min':
          return args.map(_toNumber).fold<double>(
                double.infinity,
                (a, b) => a < b ? a : b,
              );
        case 'sqrt':
          return math.sqrt(_toNumber(args.firstOrNull ?? 0));
        case 'pow':
          return math.pow(
            _toNumber(args.firstOrNull ?? 0),
            _toNumber(args.length > 1 ? args[1] : 0),
          );
        case 'random':
          return env.random.nextDouble();
      }
      throw TemplateException('Math.$name is not supported');
    }
    if (receiver is _JsonNamespace) {
      switch (name) {
        case 'stringify':
          return jsonEncode(args.firstOrNull);
        case 'parse':
          final source = '${args.firstOrNull ?? ''}';
          try {
            return jsonDecode(source);
          } on FormatException {
            return null;
          }
      }
      throw TemplateException('JSON.$name is not supported');
    }
    if (receiver is _ConsoleNamespace) return null;
    if (receiver is _StringNamespace) return _stringify(args.firstOrNull);
    if (receiver is _NumberNamespace) return _toNumber(args.firstOrNull ?? 0);

    if (receiver is String) {
      switch (name) {
        case 'toLowerCase':
          return receiver.toLowerCase();
        case 'toUpperCase':
          return receiver.toUpperCase();
        case 'trim':
          return receiver.trim();
        case 'includes':
          return receiver.contains('${args.firstOrNull ?? ''}');
        case 'startsWith':
          return receiver.startsWith('${args.firstOrNull ?? ''}');
        case 'endsWith':
          return receiver.endsWith('${args.firstOrNull ?? ''}');
        case 'indexOf':
          return receiver.indexOf('${args.firstOrNull ?? ''}');
        case 'charAt':
          final index = _toNumber(args.firstOrNull ?? 0).toInt();
          return index >= 0 && index < receiver.length ? receiver[index] : '';
        case 'slice':
        case 'substring':
          final start = _toNumber(args.firstOrNull ?? 0).toInt();
          final end =
              args.length > 1 ? _toNumber(args[1]).toInt() : receiver.length;
          final safeStart = start.clamp(0, receiver.length);
          final safeEnd = end.clamp(safeStart, receiver.length);
          return receiver.substring(safeStart, safeEnd);
        case 'split':
          final separator = '${args.firstOrNull ?? ''}';
          if (separator.isEmpty) return receiver.split('');
          return receiver.split(separator);
        case 'replace':
          return receiver.replaceFirst(
            '${args.firstOrNull ?? ''}',
            '${args.length > 1 ? args[1] : ''}',
          );
        case 'replaceAll':
          return receiver.replaceAll(
            '${args.firstOrNull ?? ''}',
            '${args.length > 1 ? args[1] : ''}',
          );
        case 'toString':
          return receiver;
        case 'length':
          return receiver.length;
      }
      throw TemplateException('String.$name is not supported');
    }

    if (receiver is List) {
      switch (name) {
        case 'join':
          return receiver.map(_stringify).join('${args.firstOrNull ?? ','}');
        case 'includes':
          return receiver.contains(args.firstOrNull);
        case 'indexOf':
          return receiver.indexOf(args.firstOrNull);
        case 'push':
          receiver.add(args.firstOrNull);
          return receiver.length;
        case 'slice':
          final start = _toNumber(args.firstOrNull ?? 0).toInt();
          final end =
              args.length > 1 ? _toNumber(args[1]).toInt() : receiver.length;
          return receiver.sublist(
            start.clamp(0, receiver.length),
            end.clamp(0, receiver.length),
          );
        case 'reverse':
          return receiver.reversed.toList();
        case 'length':
          return receiver.length;
        case 'map':
          throw TemplateException('Array.map needs a callback, not supported');
      }
      throw TemplateException('Array.$name is not supported');
    }

    if (receiver is num) {
      switch (name) {
        case 'toFixed':
          return receiver.toDouble().toStringAsFixed(
                args.isEmpty ? 0 : _toNumber(args.first).toInt(),
              );
        case 'toString':
          return '${receiver}';
        case 'toInt':
          return receiver.toInt();
      }
      throw TemplateException('Number.$name is not supported');
    }

    if (receiver is Map) {
      switch (name) {
        case 'keys':
          return receiver.keys.map((k) => k).toList();
        case 'has':
        case 'hasOwnProperty':
          return receiver.containsKey(args.firstOrNull);
        case 'length':
          return receiver.length;
      }
    }

    throw TemplateException('cannot call "$name" on ${receiver.runtimeType}');
  }

  Object? _lookupVariable(String name) {
    if (env.variables.containsKey(name)) return env.variables[name];
    // Tavern Helper namespaced variables arrive as `chat.xxx` / `global.xxx`.
    final parts = name.split('.');
    if (parts.length > 1) {
      final head = parts.first;
      if ((head == 'chat' || head == 'message') &&
          env.variables.containsKey(parts[1])) {
        return env.variables[parts[1]];
      }
      if (head == 'global' && env.globalVariables.containsKey(parts[1])) {
        return env.globalVariables[parts[1]];
      }
    }
    return null;
  }

  Object? _lookupGlobal(String name) {
    if (env.globalVariables.containsKey(name)) return env.globalVariables[name];
    final parts = name.split('.');
    if (parts.length > 1 && parts.first == 'global') {
      return env.globalVariables[parts[1]];
    }
    return null;
  }

  static Object? _applyBinary(String operator, Object? left, Object? right) {
    switch (operator) {
      case '+':
        if (left is String || right is String) {
          return '${_stringify(left)}${_stringify(right)}';
        }
        return _toNumber(left) + _toNumber(right);
      case '-':
        return _toNumber(left) - _toNumber(right);
      case '*':
        return _toNumber(left) * _toNumber(right);
      case '/':
        final divisor = _toNumber(right);
        if (divisor == 0) return double.nan;
        return _toNumber(left) / divisor;
      case '%':
        final divisor = _toNumber(right);
        if (divisor == 0) return double.nan;
        return _toNumber(left) % divisor;
      case '==':
      case '===':
        return _looseEquals(left, right);
      case '!=':
      case '!==':
        return !_looseEquals(left, right);
      case '<':
        return _compare(left, right) < 0;
      case '>':
        return _compare(left, right) > 0;
      case '<=':
        return _compare(left, right) <= 0;
      case '>=':
        return _compare(left, right) >= 0;
    }
    throw TemplateException('unsupported operator "$operator"');
  }

  static int _compare(Object? left, Object? right) {
    if (left is num && right is num) return left.compareTo(right);
    return _stringify(left).compareTo(_stringify(right));
  }

  static bool _looseEquals(Object? left, Object? right) {
    if (left == null && right == null) return true;
    if (left is num && right is num) return left == right;
    if (left is num || right is num) {
      final leftNum = num.tryParse(_stringify(left));
      final rightNum = num.tryParse(_stringify(right));
      if (leftNum != null && rightNum != null) return leftNum == rightNum;
    }
    return _stringify(left) == _stringify(right);
  }

  static bool _truthy(Object? value) {
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value != 0 && !value.isNaN;
    if (value is String) return value.isNotEmpty;
    if (value is List) return value.isNotEmpty;
    if (value is Map) return value.isNotEmpty;
    return true;
  }

  static double _toNumber(Object? value) {
    if (value == null) return 0;
    if (value is num) return value.toDouble();
    if (value is bool) return value ? 1 : 0;
    return double.tryParse('$value') ?? 0;
  }

  static List<Object?> _asIterable(Object? value) {
    if (value is List) return value;
    if (value is Map) {
      return value.entries
          .map((e) => <String, Object?>{'key': e.key, 'value': e.value})
          .toList(growable: false);
    }
    if (value is String) return value.split('');
    if (value is num) {
      return List<Object?>.generate(
        value.abs().toInt(),
        (i) => i,
      );
    }
    return const <Object?>[];
  }

  static String _stringify(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is bool) return value ? 'true' : 'false';
    if (value is double) {
      if (value == value.roundToDouble() && value.isFinite) {
        return value.toInt().toString();
      }
      return value.toString();
    }
    if (value is List) {
      return value.map(_stringify).join(',');
    }
    if (value is Map) {
      try {
        return jsonEncode(value);
      } on Object {
        return value.toString();
      }
    }
    return value.toString();
  }
}

// Namespace sentinels so `Math.floor(…)` resolves through normal member access.
class _MathNamespace {
  const _MathNamespace();
}

class _JsonNamespace {
  const _JsonNamespace();
}

class _ConsoleNamespace {
  const _ConsoleNamespace();
}

class _StringNamespace {
  const _StringNamespace();
}

class _NumberNamespace {
  const _NumberNamespace();
}

// -----------------------------------------------------------------------------
// Expression parser (recursive descent)
// -----------------------------------------------------------------------------

sealed class _Expr {}

class _Literal extends _Expr {
  _Literal(this.value);
  final Object? value;
}

class _Identifier extends _Expr {
  _Identifier(this.name);
  final String name;
}

class _Unary extends _Expr {
  _Unary(this.operator, this.operand);
  final String operator;
  final _Expr operand;
}

class _Binary extends _Expr {
  _Binary(this.operator, this.left, this.right);
  final String operator;
  final _Expr left;
  final _Expr right;
}

class _Ternary extends _Expr {
  _Ternary(this.condition, this.thenBranch, this.elseBranch);
  final _Expr condition;
  final _Expr thenBranch;
  final _Expr elseBranch;
}

class _Member extends _Expr {
  _Member(this.target, this.property);
  final _Expr target;
  final _Expr property;
}

class _Call extends _Expr {
  _Call(this.target, this.arguments);
  final _Expr target;
  final List<_Expr> arguments;
}

class _ArrayLiteral extends _Expr {
  _ArrayLiteral(this.items);
  final List<_Expr> items;
}

class _ObjectLiteral extends _Expr {
  _ObjectLiteral(this.entries);
  final Map<String, _Expr> entries;
}

class _ExpressionParser {
  _ExpressionParser(this.source);

  final String source;
  int _index = 0;

  _Expr parseExpression() => _parseTernary();

  void expectEnd() {
    _skipWhitespace();
    if (_index < source.length) {
      throw TemplateException(
        'unexpected "${source.substring(_index)}"',
        segment: source,
      );
    }
  }

  _Expr _parseTernary() {
    final condition = _parseBinary(0);
    _skipWhitespace();
    if (_match('?')) {
      final thenBranch = _parseTernary();
      _skipWhitespace();
      if (!_match(':')) {
        throw TemplateException('expected ":" in ternary', segment: source);
      }
      final elseBranch = _parseTernary();
      return _Ternary(condition, thenBranch, elseBranch);
    }
    return condition;
  }

  static const List<List<String>> _operatorLevels = <List<String>>[
    <String>['??'],
    <String>['||'],
    <String>['&&'],
    <String>['===', '!==', '==', '!='],
    <String>['<=', '>=', '<', '>'],
    <String>['+', '-'],
    <String>['*', '/', '%'],
  ];

  _Expr _parseBinary(int level) {
    if (level >= _operatorLevels.length) return _parseUnary();
    var left = _parseBinary(level + 1);
    while (true) {
      _skipWhitespace();
      final operator = _matchAny(_operatorLevels[level]);
      if (operator == null) return left;
      final right = _parseBinary(level + 1);
      left = _Binary(operator, left, right);
    }
  }

  _Expr _parseUnary() {
    _skipWhitespace();
    for (final operator in const <String>['!', '-', '+']) {
      if (_match(operator)) {
        final operand = _parseUnary();
        return _Unary(operator, operand);
      }
    }
    return _parsePostfix();
  }

  _Expr _parsePostfix() {
    var expression = _parsePrimary();
    while (true) {
      _skipWhitespace();
      if (_match('.')) {
        _skipWhitespace();
        final name = _parseIdentifierName();
        expression = _Member(expression, _Literal(name));
        continue;
      }
      if (_match('[')) {
        final property = _parseTernary();
        _skipWhitespace();
        if (!_match(']')) {
          throw TemplateException('expected "]"', segment: source);
        }
        expression = _Member(expression, property);
        continue;
      }
      if (_match('(')) {
        final args = <_Expr>[];
        _skipWhitespace();
        if (!_match(')')) {
          while (true) {
            args.add(_parseTernary());
            _skipWhitespace();
            if (_match(')')) break;
            if (!_match(',')) {
              throw TemplateException('expected "," or ")"', segment: source);
            }
          }
        }
        expression = _Call(expression, args);
        continue;
      }
      break;
    }
    return expression;
  }

  _Expr _parsePrimary() {
    _skipWhitespace();
    if (_index >= source.length) {
      throw TemplateException('unexpected end of expression', segment: source);
    }
    final char = source[_index];

    if (char == '"' || char == "'") return _parseString(char);
    if (char == '`') return _parseTemplateString();
    if (char == '(') {
      _index++;
      final inner = _parseTernary();
      _skipWhitespace();
      if (!_match(')')) {
        throw TemplateException('expected ")"', segment: source);
      }
      return inner;
    }
    if (char == '[') return _parseArray();
    if (char == '{') return _parseObject();
    if (_isDigit(char)) return _parseNumber();
    if (_isIdentifierStart(char)) {
      final name = _parseIdentifierName();
      return _Identifier(name);
    }
    throw TemplateException('unexpected "$char"', segment: source);
  }

  _Expr _parseArray() {
    _index++; // [
    final items = <_Expr>[];
    _skipWhitespace();
    if (_match(']')) return _ArrayLiteral(items);
    while (true) {
      items.add(_parseTernary());
      _skipWhitespace();
      if (_match(']')) break;
      if (!_match(',')) {
        throw TemplateException('expected "," or "]"', segment: source);
      }
      _skipWhitespace();
      if (_match(']')) break;
    }
    return _ArrayLiteral(items);
  }

  _Expr _parseObject() {
    _index++; // {
    final entries = <String, _Expr>{};
    _skipWhitespace();
    if (_match('}')) return _ObjectLiteral(entries);
    while (true) {
      _skipWhitespace();
      final String key;
      if (_index < source.length &&
          (source[_index] == '"' || source[_index] == "'")) {
        key = (_parseString(source[_index]) as _Literal).value as String;
      } else {
        key = _parseIdentifierName();
      }
      _skipWhitespace();
      if (!_match(':')) {
        throw TemplateException('expected ":" in object literal',
            segment: source);
      }
      entries[key] = _parseTernary();
      _skipWhitespace();
      if (_match('}')) break;
      if (!_match(',')) {
        throw TemplateException('expected "," or "}"', segment: source);
      }
    }
    return _ObjectLiteral(entries);
  }

  _Expr _parseString(String quote) {
    _index++; // opening quote
    final buffer = StringBuffer();
    while (_index < source.length) {
      final char = source[_index];
      if (char == r'\') {
        _index++;
        if (_index >= source.length) break;
        final escaped = source[_index];
        buffer.write(
          switch (escaped) {
            'n' => '\n',
            't' => '\t',
            'r' => '\r',
            '0' => '\u0000',
            _ => escaped,
          },
        );
        _index++;
        continue;
      }
      if (char == quote) {
        _index++;
        return _Literal(buffer.toString());
      }
      buffer.write(char);
      _index++;
    }
    throw TemplateException('unterminated string', segment: source);
  }

  /// Backtick strings are treated as plain text; `${}` interpolation is not
  /// needed by the templates seen in the wild, and guessing would be worse.
  _Expr _parseTemplateString() => _parseString('`');

  _Expr _parseNumber() {
    final start = _index;
    while (_index < source.length &&
        (_isDigit(source[_index]) || source[_index] == '.')) {
      _index++;
    }
    final text = source.substring(start, _index);
    final value = num.tryParse(text);
    if (value == null) {
      throw TemplateException('bad number "$text"', segment: source);
    }
    return _Literal(value);
  }

  String _parseIdentifierName() {
    _skipWhitespace();
    final start = _index;
    if (_index >= source.length || !_isIdentifierStart(source[_index])) {
      throw TemplateException('expected an identifier', segment: source);
    }
    while (_index < source.length && _isIdentifierPart(source[_index])) {
      _index++;
    }
    return source.substring(start, _index);
  }

  void _skipWhitespace() {
    while (_index < source.length && source[_index].trim().isEmpty) {
      _index++;
    }
  }

  bool _match(String token) {
    if (source.startsWith(token, _index)) {
      _index += token.length;
      return true;
    }
    return false;
  }

  String? _matchAny(List<String> tokens) {
    for (final token in tokens) {
      if (source.startsWith(token, _index)) {
        _index += token.length;
        return token;
      }
    }
    return null;
  }

  static bool _isDigit(String char) {
    final code = char.codeUnitAt(0);
    return code >= 0x30 && code <= 0x39;
  }

  static bool _isIdentifierStart(String char) {
    final code = char.codeUnitAt(0);
    return (code >= 0x41 && code <= 0x5A) ||
        (code >= 0x61 && code <= 0x7A) ||
        char == '_' ||
        char == r'$' ||
        code > 0x7F;
  }

  static bool _isIdentifierPart(String char) {
    if (_isIdentifierStart(char)) return true;
    return _isDigit(char);
  }
}
