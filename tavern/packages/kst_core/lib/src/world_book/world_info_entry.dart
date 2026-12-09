/// World Info (lorebook) data model — field-compatible with SillyTavern's
/// `world_info` entries and the CCv2 `character_book` block.
library;

/// Where an activated entry is injected, mirroring `world_info_position`.
enum WorldInfoPosition {
  before(0, '↑Char'),
  after(1, '↓Char'),
  anTop(2, '↑AT'),
  anBottom(3, '↓AT'),
  atDepth(4, '@D'),
  emTop(5, '↑EM'),
  emBottom(6, '↓EM'),
  outlet(7, '↗O');

  const WorldInfoPosition(this.value, this.icon);
  final int value;
  final String icon;

  static WorldInfoPosition fromValue(Object? raw) {
    final v = switch (raw) {
      int i => i,
      num n => n.toInt(),
      String s => int.tryParse(s) ?? 0,
      _ => 0,
    };
    for (final p in WorldInfoPosition.values) {
      if (p.value == v) return p;
    }
    return WorldInfoPosition.before;
  }
}

/// Secondary-key matching strategy, mirroring `world_info_logic`.
enum WorldInfoLogic {
  andAny(0),
  notAll(1),
  notAny(2),
  andAll(3);

  const WorldInfoLogic(this.value);
  final int value;

  static WorldInfoLogic fromValue(Object? raw) {
    final v = switch (raw) {
      int i => i,
      num n => n.toInt(),
      String s => int.tryParse(s) ?? 0,
      _ => 0,
    };
    for (final l in WorldInfoLogic.values) {
      if (l.value == v) return l;
    }
    return WorldInfoLogic.andAny;
  }
}

/// Message role used when a `@depth` entry is injected.
enum WorldInfoRole {
  system(0, 'system'),
  user(1, 'user'),
  assistant(2, 'assistant');

  const WorldInfoRole(this.value, this.name);
  final int value;
  final String name;

  static WorldInfoRole fromValue(Object? raw) {
    if (raw is String) {
      for (final r in WorldInfoRole.values) {
        if (r.name == raw.toLowerCase()) return r;
      }
    }
    final v = switch (raw) {
      int i => i,
      num n => n.toInt(),
      _ => 0,
    };
    for (final r in WorldInfoRole.values) {
      if (r.value == v) return r;
    }
    return WorldInfoRole.system;
  }
}

/// One lorebook entry.
class WorldInfoEntry {
  WorldInfoEntry({
    this.uid = 0,
    List<String>? keys,
    List<String>? secondaryKeys,
    this.comment = '',
    this.content = '',
    this.constant = false,
    this.selective = false,
    this.selectiveLogic = WorldInfoLogic.andAny,
    this.keyRelative = false,
    this.secondaryRelative = false,
    this.caseSensitive = false,
    this.matchWholeWords = false,
    this.useGroupScoring = false,
    this.automationId = '',
    this.role = WorldInfoRole.system,
    this.vectorized = false,
    this.sticky = 0,
    this.cooldown = 0,
    this.delay = 0,
    this.probability = 100,
    this.useProbability = true,
    this.depth = 4,
    this.position = WorldInfoPosition.before,
    this.outletName = '',
    this.group = '',
    this.groupOverride = false,
    this.groupWeight = 100,
    this.scanDepth = null,
    this.excludeRecursion = false,
    this.preventRecursion = false,
    this.delayUntilRecursion = false,
    this.matchPersonaName = false,
    this.matchPersonaDescription = false,
    this.useMemo = false,
    this.disable = false,
    this.order = 100,
    this.displayIndex = 0,
    Map<String, dynamic>? extensions,
    this.createdAt,
  })  : keys = keys ?? <String>[],
        secondaryKeys = secondaryKeys ?? <String>[],
        extensions = extensions ?? <String, dynamic>{};

  int uid;
  List<String> keys;
  List<String> secondaryKeys;
  String comment;

  /// The text inserted into the prompt when the entry activates.
  String content;

  /// Always-on entry (blue lightbulb in SillyTavern).
  bool constant;

  /// Requires secondary-key matching (green lightbulb).
  bool selective;
  WorldInfoLogic selectiveLogic;

  bool keyRelative;
  bool secondaryRelative;
  bool caseSensitive;
  bool matchWholeWords;
  bool useGroupScoring;
  String automationId;
  WorldInfoRole role;
  bool vectorized;

  /// Number of messages the entry stays active after triggering.
  int sticky;

  /// Number of messages the entry is suppressed after becoming inactive.
  int cooldown;

  /// Number of messages to wait before the entry can activate at all.
  int delay;

  int probability;
  bool useProbability;
  int depth;
  WorldInfoPosition position;
  String outletName;

  String group;
  bool groupOverride;
  int groupWeight;

  /// Per-entry scan depth override; `null` inherits the global setting.
  int? scanDepth;

  bool excludeRecursion;
  bool preventRecursion;
  bool delayUntilRecursion;

  bool matchPersonaName;
  bool matchPersonaDescription;
  bool useMemo;
  bool disable;

  /// Insertion order; higher values are inserted earlier.
  int order;
  int displayIndex;
  Map<String, dynamic> extensions;
  int? createdAt;

  /// Every primary key with surrounding whitespace removed and empties dropped.
  List<String> get effectiveKeys =>
      keys.map((k) => k.trim()).where((k) => k.isNotEmpty).toList();

  List<String> get effectiveSecondaryKeys =>
      secondaryKeys.map((k) => k.trim()).where((k) => k.isNotEmpty).toList();

  bool get isActive => !disable && content.trim().isNotEmpty;

  /// Parses a CCv2 `character_book.entries[i]` object, where most knobs live
  /// under `extensions`.
  factory WorldInfoEntry.fromCharacterBookJson(Map<String, dynamic> json) {
    final ext = <String, dynamic>{};
    final rawExt = json['extensions'];
    if (rawExt is Map) ext.addAll(Map<String, dynamic>.from(rawExt));

    Object? pick(String key, Object? fallback) => ext.containsKey(key) ? ext[key] : fallback;

    return WorldInfoEntry(
      uid: _asInt(json['id'] ?? json['uid'], 0),
      keys: _asStringList(json['keys'] ?? json['key']),
      secondaryKeys: _asStringList(json['secondary_keys'] ?? json['secondaryKeys']),
      comment: (json['comment'] ?? json['name'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      constant: _asBool(json['constant'], false),
      selective: _asBool(json['selective'], false),
      selectiveLogic: WorldInfoLogic.fromValue(pick('selectiveLogic', json['selectiveLogic'])),
      keyRelative: _asBool(pick('keyRelative', false), false),
      secondaryRelative: _asBool(pick('secondaryRelative', false), false),
      caseSensitive: _asBool(pick('case_sensitive', false), false),
      matchWholeWords: _asBool(pick('match_whole_words', false), false),
      useGroupScoring: _asBool(pick('use_group_scoring', false), false),
      automationId: (pick('automation_id', '') ?? '').toString(),
      role: WorldInfoRole.fromValue(pick('role', 0)),
      vectorized: _asBool(pick('vectorized', false), false),
      sticky: _asInt(pick('sticky', 0), 0),
      cooldown: _asInt(pick('cooldown', 0), 0),
      delay: _asInt(pick('delay', 0), 0),
      probability: _asInt(pick('probability', json['priority'] ?? 100), 100),
      useProbability: _asBool(pick('useProbability', true), true),
      depth: _asInt(pick('depth', 4), 4),
      position: WorldInfoPosition.fromValue(json['position'] ?? pick('position', 0)),
      outletName: _asString(json['outletName'] ?? pick('outletName', '')),
      group: _asString(pick('group', '')),
      groupOverride: _asBool(pick('group_override', false), false),
      groupWeight: _asInt(pick('group_weight', 100), 100),
      scanDepth: ext['scan_depth'] == null ? null : _asInt(ext['scan_depth'], 0),
      excludeRecursion: _asBool(pick('exclude_recursion', false), false),
      preventRecursion: _asBool(pick('prevent_recursion', false), false),
      delayUntilRecursion: _asBool(pick('delay_until_recursion', false), false),
      matchPersonaName: _asBool(pick('match_persona_name', false), false),
      matchPersonaDescription: _asBool(pick('match_persona_description', false), false),
      useMemo: _asBool(pick('useMemo', false), false),
      disable: _asBool(json['enabled'] == null ? pick('disable', false) : !_asBool(json['enabled'], true), false),
      order: _asInt(json['insertion_order'] ?? json['order'] ?? 100, 100),
      displayIndex: _asInt(json['displayIndex'] ?? json['id'] ?? 0, 0),
      extensions: ext,
    );
  }

  /// Parses a SillyTavern native world-info entry (`world_names` JSON format).
  factory WorldInfoEntry.fromTavernJson(String uidKey, Map<String, dynamic> json) {
    final ext = <String, dynamic>{};
    final rawExt = json['extensions'];
    if (rawExt is Map) ext.addAll(Map<String, dynamic>.from(rawExt));

    return WorldInfoEntry(
      uid: int.tryParse(uidKey) ?? _asInt(json['uid'], 0),
      keys: _asStringList(json['key']),
      secondaryKeys: _asStringList(json['keysecondary'] ?? json['secondary_keys']),
      comment: _asString(json['comment']),
      content: _asString(json['content']),
      constant: _asBool(json['constant'], false),
      selective: _asBool(json['selective'], false),
      selectiveLogic: WorldInfoLogic.fromValue(json['selectiveLogic']),
      keyRelative: _asBool(json['keyrelative'] ?? json['keyRelative'], false),
      secondaryRelative: _asBool(json['secondaryrelative'] ?? json['secondaryRelative'], false),
      caseSensitive: _asBool(ext['case_sensitive'] ?? json['caseSensitive'], false),
      matchWholeWords: _asBool(ext['match_whole_words'] ?? json['matchWholeWords'], false),
      useGroupScoring: _asBool(ext['use_group_scoring'] ?? json['useGroupScoring'], false),
      automationId: _asString(ext['automation_id'] ?? json['automationId']),
      role: WorldInfoRole.fromValue(ext['role'] ?? json['role']),
      vectorized: _asBool(ext['vectorized'] ?? json['vectorized'], false),
      sticky: _asInt(ext['sticky'], 0),
      cooldown: _asInt(ext['cooldown'], 0),
      delay: _asInt(ext['delay'], 0),
      probability: _asInt(ext['probability'] ?? json['probability'], 100),
      useProbability: _asBool(ext['useProbability'] ?? json['useProbability'], true),
      depth: _asInt(ext['depth'] ?? json['depth'], 4),
      position: WorldInfoPosition.fromValue(json['position']),
      outletName: _asString(ext['outletName'] ?? json['outletName']),
      group: _asString(ext['group'] ?? json['group']),
      groupOverride: _asBool(ext['group_override'] ?? json['groupOverride'], false),
      groupWeight: _asInt(ext['group_weight'] ?? json['groupWeight'], 100),
      scanDepth: ext['scan_depth'] == null ? null : _asInt(ext['scan_depth'], 0),
      excludeRecursion: _asBool(ext['exclude_recursion'] ?? json['excludeRecursion'], false),
      preventRecursion: _asBool(ext['prevent_recursion'] ?? json['preventRecursion'], false),
      delayUntilRecursion: _asBool(ext['delay_until_recursion'] ?? json['delayUntilRecursion'], false),
      matchPersonaName: _asBool(ext['match_persona_name'] ?? json['matchPersonaName'], false),
      matchPersonaDescription:
          _asBool(ext['match_persona_description'] ?? json['matchPersonaDescription'], false),
      useMemo: _asBool(ext['useMemo'] ?? json['useMemo'], false),
      disable: _asBool(json['disable'], false),
      order: _asInt(json['order'], 100),
      displayIndex: _asInt(json['displayIndex'] ?? json['uid'], 0),
      extensions: ext,
      createdAt: json['createdAt'] is num ? (json['createdAt'] as num).toInt() : null,
    );
  }

  WorldInfoEntry copyWith({
    int? uid,
    List<String>? keys,
    List<String>? secondaryKeys,
    String? comment,
    String? content,
    bool? constant,
    bool? selective,
    WorldInfoLogic? selectiveLogic,
    bool? caseSensitive,
    bool? matchWholeWords,
    int? sticky,
    int? cooldown,
    int? delay,
    int? probability,
    bool? useProbability,
    int? depth,
    WorldInfoPosition? position,
    String? group,
    int? scanDepth,
    bool? disable,
    int? order,
    int? displayIndex,
  }) {
    return WorldInfoEntry(
      uid: uid ?? this.uid,
      keys: keys ?? List<String>.from(this.keys),
      secondaryKeys: secondaryKeys ?? List<String>.from(this.secondaryKeys),
      comment: comment ?? this.comment,
      content: content ?? this.content,
      constant: constant ?? this.constant,
      selective: selective ?? this.selective,
      selectiveLogic: selectiveLogic ?? this.selectiveLogic,
      keyRelative: keyRelative,
      secondaryRelative: secondaryRelative,
      caseSensitive: caseSensitive ?? this.caseSensitive,
      matchWholeWords: matchWholeWords ?? this.matchWholeWords,
      useGroupScoring: useGroupScoring,
      automationId: automationId,
      role: role,
      vectorized: vectorized,
      sticky: sticky ?? this.sticky,
      cooldown: cooldown ?? this.cooldown,
      delay: delay ?? this.delay,
      probability: probability ?? this.probability,
      useProbability: useProbability ?? this.useProbability,
      depth: depth ?? this.depth,
      position: position ?? this.position,
      outletName: outletName,
      group: group ?? this.group,
      groupOverride: groupOverride,
      groupWeight: groupWeight,
      scanDepth: scanDepth ?? this.scanDepth,
      excludeRecursion: excludeRecursion,
      preventRecursion: preventRecursion,
      delayUntilRecursion: delayUntilRecursion,
      matchPersonaName: matchPersonaName,
      matchPersonaDescription: matchPersonaDescription,
      useMemo: useMemo,
      disable: disable ?? this.disable,
      order: order ?? this.order,
      displayIndex: displayIndex ?? this.displayIndex,
      extensions: Map<String, dynamic>.from(extensions),
      createdAt: createdAt,
    );
  }

  /// Serializes back to the SillyTavern native entry shape.
  Map<String, dynamic> toTavernJson() => {
        'uid': uid,
        'key': keys,
        'keysecondary': secondaryKeys,
        'comment': comment,
        'content': content,
        'constant': constant,
        'selective': selective,
        'selectiveLogic': selectiveLogic.value,
        'order': order,
        'position': position.value,
        'disable': disable,
        'displayIndex': displayIndex,
        'probability': probability,
        'depth': depth,
        'group': group,
        'extensions': {
          ...extensions,
          'position': position.value,
          'exclude_recursion': excludeRecursion,
          'probability': probability,
          'useProbability': useProbability,
          'depth': depth,
          'selectiveLogic': selectiveLogic.value,
          'group': group,
          'group_override': groupOverride,
          'group_weight': groupWeight,
          'prevent_recursion': preventRecursion,
          'delay_until_recursion': delayUntilRecursion,
          if (scanDepth != null) 'scan_depth': scanDepth,
          'match_whole_words': matchWholeWords,
          'use_group_scoring': useGroupScoring,
          'case_sensitive': caseSensitive,
          'automation_id': automationId,
          'role': role.value,
          'vectorized': vectorized,
          'sticky': sticky,
          'cooldown': cooldown,
          'delay': delay,
        },
      };

  /// Serializes to the CCv2 `character_book` entry shape.
  Map<String, dynamic> toCharacterBookJson() => {
        'id': uid,
        'keys': keys,
        'secondary_keys': secondaryKeys,
        'comment': comment,
        'content': content,
        'constant': constant,
        'selective': selective,
        'insertion_order': order,
        'enabled': !disable,
        'position': position == WorldInfoPosition.before
            ? 'before_char'
            : position == WorldInfoPosition.after
                ? 'after_char'
                : position.name,
        'use_regex': false,
        'extensions': toTavernJson()['extensions'],
      };
}

int _asInt(Object? v, int fallback) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is bool) return v ? 1 : 0;
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

bool _asBool(Object? v, bool fallback) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final lower = v.toLowerCase();
    if (lower == 'true') return true;
    if (lower == 'false') return false;
  }
  return fallback;
}

String _asString(Object? v) => v?.toString() ?? '';

List<String> _asStringList(Object? v) {
  if (v is List) {
    return v.map((e) => e?.toString() ?? '').where((e) => e.trim().isNotEmpty).toList();
  }
  if (v is String) {
    if (v.trim().isEmpty) return <String>[];
    return v.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  }
  return <String>[];
}
