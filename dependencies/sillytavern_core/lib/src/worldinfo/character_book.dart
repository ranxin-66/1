/// The lorebook that can be embedded *inside* a character card.
///
/// This is a distinct shape from a standalone SillyTavern World Info file
/// (see `worldinfo/world_info.dart`): the card variant uses `snake_case` keys,
/// a list of entries with `keys` / `secondary_keys` arrays, string positions
/// (`before_char` / `after_char`) and no st/cooldown scheduling.
///
/// Keeping the two shapes in separate classes is deliberate — merging them
/// produces a model where every field is nullable and no field is trustworthy.
library;

/// A single entry inside a card-embedded lorebook.
class CharacterBookEntry {
  const CharacterBookEntry({
    this.id = 0,
    this.keys = const <String>[],
    this.secondaryKeys = const <String>[],
    this.content = '',
    this.name = '',
    this.comment = '',
    this.enabled = true,
    this.insertionOrder = 0,
    this.caseSensitive = false,
    this.priority = 10,
    this.selective = true,
    this.constant = false,
    this.position = CharacterBookPosition.afterChar,
    this.extensions = const <String, Object?>{},
  });

  final int id;

  /// Primary activation keywords.
  final List<String> keys;

  /// AND-ed with the primary keys when [selective] is true.
  final List<String> secondaryKeys;

  final String content;

  /// Display label. Falls back to [comment] in the ST UI.
  final String name;

  final String comment;
  final bool enabled;

  /// Higher values are inserted earlier.
  final int insertionOrder;

  final bool caseSensitive;
  final int priority;

  /// When true, [secondaryKeys] must also match.
  final bool selective;

  /// When true the entry is always injected, ignoring keywords.
  final bool constant;

  final CharacterBookPosition position;

  /// Vendor blob; ST keeps per-entry scheduling hints here for standalone
  /// lorebooks. Preserved so a round-trip does not destroy it.
  final Map<String, Object?> extensions;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'keys': keys,
        'secondary_keys': secondaryKeys,
        'content': content,
        'name': name,
        'comment': comment,
        'enabled': enabled,
        'insertion_order': insertionOrder,
        'case_sensitive': caseSensitive,
        'priority': priority,
        'selective': selective,
        'constant': constant,
        'position': position.toJson(),
        'extensions': extensions,
      };

  static CharacterBookEntry fromJson(Map<String, Object?> json) {
    return CharacterBookEntry(
      id: _int(json['id']),
      keys: _strList(json['keys'] ?? json['key']),
      secondaryKeys: _strList(
        json['secondary_keys'] ?? json['keysecondary'],
      ),
      content: _str(json['content']),
      name: _str(json['name']),
      comment: _str(json['comment']),
      enabled: _bool(json['enabled'], fallback: !_bool(json['disable'])),
      insertionOrder: _int(json['insertion_order'] ?? json['order']),
      caseSensitive: _bool(json['case_sensitive'] ?? json['caseSensitive']),
      priority: json['priority'] == null ? 10 : _int(json['priority']),
      selective: _bool(json['selective'], fallback: true),
      constant: _bool(json['constant']),
      position: CharacterBookPosition.fromJson(json['position']),
      extensions: _asMap(json['extensions']),
    );
  }
}

/// Where a card lorebook entry is injected relative to the character definition.
enum CharacterBookPosition {
  beforeChar('before_char'),
  afterChar('after_char'),
  beforeScenario('before_scenario'),
  afterScenario('after_scenario'),
  beforeExample('before_example'),
  afterExample('after_example');

  const CharacterBookPosition(this.wireName);

  final String wireName;

  String toJson() => wireName;

  static CharacterBookPosition fromJson(Object? value) {
    final v = (value ?? '').toString().toLowerCase().trim();
    for (final p in CharacterBookPosition.values) {
      if (p.wireName == v) return p;
    }
    return CharacterBookPosition.afterChar;
  }
}

/// A card-embedded lorebook.
class CharacterBook {
  const CharacterBook({
    this.name = '',
    this.description = '',
    this.scanDepth,
    this.tokenBudget,
    this.recursiveScanning = false,
    this.entries = const <CharacterBookEntry>[],
    this.extensions = const <String, Object?>{},
  });

  final String name;
  final String description;

  /// How many recent messages to scan for keywords. Null means "inherit".
  final int? scanDepth;

  /// Activation budget in tokens. Null means "inherit".
  final int? tokenBudget;

  final bool recursiveScanning;
  final List<CharacterBookEntry> entries;
  final Map<String, Object?> extensions;

  Map<String, Object?> toJson() => <String, Object?>{
        'name': name,
        'description': description,
        if (scanDepth != null) 'scan_depth': scanDepth,
        if (tokenBudget != null) 'token_budget': tokenBudget,
        'recursive_scanning': recursiveScanning,
        'entries': entries.map((e) => e.toJson()).toList(growable: false),
        'extensions': extensions,
      };

  static CharacterBook fromJson(Map<String, Object?> json) {
    final rawEntries = json['entries'];
    final entries = <CharacterBookEntry>[];
    if (rawEntries is List) {
      for (var i = 0; i < rawEntries.length; i++) {
        final entry = rawEntries[i];
        if (entry is Map) {
          final mapped = <String, Object?>{
            for (final e in entry.entries) e.key.toString(): e.value,
          };
          // Entries without an explicit id get their list index, matching ST.
          mapped['id'] ??= i;
          entries.add(CharacterBookEntry.fromJson(mapped));
        }
      }
    }
    return CharacterBook(
      name: (json['name'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      scanDepth: json['scan_depth'] == null ? null : _int(json['scan_depth']),
      tokenBudget:
          json['token_budget'] == null ? null : _int(json['token_budget']),
      recursiveScanning: _bool(json['recursive_scanning']),
      entries: entries,
      extensions: _asMap(json['extensions']),
    );
  }

  CharacterBook copyWith({
    String? name,
    String? description,
    int? scanDepth,
    int? tokenBudget,
    bool? recursiveScanning,
    List<CharacterBookEntry>? entries,
    Map<String, Object?>? extensions,
  }) {
    return CharacterBook(
      name: name ?? this.name,
      description: description ?? this.description,
      scanDepth: scanDepth ?? this.scanDepth,
      tokenBudget: tokenBudget ?? this.tokenBudget,
      recursiveScanning: recursiveScanning ?? this.recursiveScanning,
      entries: entries ?? this.entries,
      extensions: extensions ?? this.extensions,
    );
  }
}

// -----------------------------------------------------------------------------
// Shared coercion helpers. Card metadata is authored by dozens of tools and the
// types drift constantly, so every read goes through these.
// -----------------------------------------------------------------------------

String _str(Object? value) {
  if (value == null) return '';
  if (value is String) return value;
  if (value is num || value is bool) return value.toString();
  return '';
}

List<String> _strList(Object? value) {
  if (value is List) {
    return value
        .map(_str)
        .where((s) => s.trim().isNotEmpty)
        .toList(growable: false);
  }
  if (value is String && value.trim().isNotEmpty) return <String>[value];
  return const <String>[];
}

bool _bool(Object? value, {bool fallback = false}) {
  if (value == null) return fallback;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final v = value.toLowerCase().trim();
    if (v == 'true' || v == '1' || v == 'yes') return true;
    if (v == 'false' || v == '0' || v == 'no') return false;
  }
  return fallback;
}

int _int(Object? value, {int fallback = 0}) {
  if (value == null) return fallback;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  if (value is bool) return value ? 1 : 0;
  return fallback;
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
