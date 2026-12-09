/// SillyTavern-compatible variable store.
///
/// SillyTavern keeps three layers: chat-local variables, chat-wide (scoped)
/// variables stored in chat metadata, and global variables shared across chats.
/// Macros read and write them (`{{getvar::name}}`, `{{setvar::name::value}}`,
/// `{{getglobalvar::name}}`, …), and `/setvar` slash commands use the same API.
library;

import 'dart:convert';

class VariableStore {
  VariableStore({
    Map<String, dynamic>? local,
    Map<String, dynamic>? global,
    Map<String, dynamic>? scoped,
    Map<String, dynamic>? messageScope,
  })  : _local = local ?? <String, dynamic>{},
        _global = global ?? <String, dynamic>{},
        _scoped = scoped ?? <String, dynamic>{},
        _message = messageScope ?? <String, dynamic>{};

  final Map<String, dynamic> _local;
  final Map<String, dynamic> _global;
  final Map<String, dynamic> _scoped;
  final Map<String, dynamic> _message;

  Map<String, dynamic> get local => Map.unmodifiable(_local);
  Map<String, dynamic> get global => Map.unmodifiable(_global);
  Map<String, dynamic> get scoped => Map.unmodifiable(_scoped);
  Map<String, dynamic> get messageScope => Map.unmodifiable(_message);

  static String _key(String name) => name.trim().toLowerCase();

  /// `{{getvar::name}}` — falls back to the message scope like SillyTavern.
  String? getLocal(String name) {
    final key = _key(name);
    if (_local.containsKey(key)) return _stringify(_local[key]);
    if (_message.containsKey(key)) return _stringify(_message[key]);
    return null;
  }

  /// `{{getglobalvar::name}}`
  String? getGlobal(String name) {
    final key = _key(name);
    return _global.containsKey(key) ? _stringify(_global[key]) : null;
  }

  String? getScoped(String name) => _scoped.containsKey(_key(name)) ? _stringify(_scoped[_key(name)]) : null;

  String? getMessage(String name) =>
      _message.containsKey(_key(name)) ? _stringify(_message[_key(name)]) : null;

  void setLocal(String name, dynamic value) => _local[_key(name)] = value;
  void setGlobal(String name, dynamic value) => _global[_key(name)] = value;
  void setScoped(String name, dynamic value) => _scoped[_key(name)] = value;
  void setMessage(String name, dynamic value) => _message[_key(name)] = value;

  bool deleteLocal(String name) => _local.remove(_key(name)) != null;
  bool deleteGlobal(String name) => _global.remove(_key(name)) != null;
  bool deleteScoped(String name) => _scoped.remove(_key(name)) != null;

  /// `{{addvar::name::n}}` — numeric add, creating the variable when missing.
  num addLocal(String name, num delta) {
    final current = _numeric(_local[_key(name)]);
    final next = current + delta;
    _local[_key(name)] = _normalizeNumber(next);
    return next;
  }

  num addGlobal(String name, num delta) {
    final current = _numeric(_global[_key(name)]);
    final next = current + delta;
    _global[_key(name)] = _normalizeNumber(next);
    return next;
  }

  num addScoped(String name, num delta) {
    final current = _numeric(_scoped[_key(name)]);
    final next = current + delta;
    _scoped[_key(name)] = _normalizeNumber(next);
    return next;
  }

  /// Increment by 1 with an optional upper bound.
  num incrementLocal(String name, {num? max}) {
    final next = addLocal(name, 1);
    if (max != null && next > max) {
      _local[_key(name)] = _normalizeNumber(max);
      return max;
    }
    return next;
  }

  num decrementLocal(String name, {num? min}) {
    final next = addLocal(name, -1);
    if (min != null && next < min) {
      _local[_key(name)] = _normalizeNumber(min);
      return min;
    }
    return next;
  }

  /// SillyTavern's `{{setvar::name::index::value}}` "indexed" form writes into
  /// the scoped layer, e.g. `/setvar key=hp index=0 10`.
  void setIndexed(String name, int index, dynamic value) {
    final key = _key(name);
    final existing = _scoped[key];
    List<dynamic> list;
    if (existing is List) {
      list = List<dynamic>.from(existing);
    } else {
      list = <dynamic>[];
    }
    while (list.length <= index) {
      list.add('');
    }
    list[index] = value;
    _scoped[key] = list;
  }

  String? getIndexed(String name, int index) {
    final existing = _scoped[_key(name)];
    if (existing is List && index >= 0 && index < existing.length) {
      return _stringify(existing[index]);
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'local': _local,
        'global': _global,
        'scoped': _scoped,
        'message': _message,
      };

  String encode() => jsonEncode(toJson());

  factory VariableStore.decode(String source) {
    final map = jsonDecode(source) as Map<String, dynamic>;
    Map<String, dynamic> layer(String key) {
      final raw = map[key];
      return raw is Map ? raw.map((k, v) => MapEntry(k.toString(), v)) : <String, dynamic>{};
    }

    return VariableStore(
      local: layer('local'),
      global: layer('global'),
      scoped: layer('scoped'),
      messageScope: layer('message'),
    );
  }

  static num _numeric(dynamic value) {
    if (value is num) return value;
    if (value is String) return num.tryParse(value.trim()) ?? 0;
    if (value is bool) return value ? 1 : 0;
    return 0;
  }

  static dynamic _normalizeNumber(num value) =>
      value == value.roundToDouble() ? value.toInt() : value;

  static String _stringify(dynamic value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is double && value == value.roundToDouble()) return value.toInt().toString();
    if (value is List) return value.map(_stringify).join(', ');
    if (value is Map) return jsonEncode(value);
    return value.toString();
  }
}
