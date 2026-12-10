enum WorldBookInjectionPosition {
  beforeSystemPrompt,
  afterSystemPrompt,
  topOfChat,
  bottomOfChat,
  atDepth,
}

extension WorldBookInjectionPositionJson on WorldBookInjectionPosition {
  static WorldBookInjectionPosition fromJson(dynamic value) {
    final v = (value ?? '').toString().trim().toUpperCase();
    switch (v) {
      case 'BEFORE_SYSTEM_PROMPT':
        return WorldBookInjectionPosition.beforeSystemPrompt;
      case 'TOP_OF_CHAT':
        return WorldBookInjectionPosition.topOfChat;
      case 'BOTTOM_OF_CHAT':
        return WorldBookInjectionPosition.bottomOfChat;
      case 'AT_DEPTH':
        return WorldBookInjectionPosition.atDepth;
      case 'AFTER_SYSTEM_PROMPT':
      default:
        return WorldBookInjectionPosition.afterSystemPrompt;
    }
  }

  String toJson() {
    return switch (this) {
      WorldBookInjectionPosition.beforeSystemPrompt => 'BEFORE_SYSTEM_PROMPT',
      WorldBookInjectionPosition.afterSystemPrompt => 'AFTER_SYSTEM_PROMPT',
      WorldBookInjectionPosition.topOfChat => 'TOP_OF_CHAT',
      WorldBookInjectionPosition.bottomOfChat => 'BOTTOM_OF_CHAT',
      WorldBookInjectionPosition.atDepth => 'AT_DEPTH',
    };
  }
}

enum WorldBookInjectionRole { user, assistant, system }

extension WorldBookInjectionRoleJson on WorldBookInjectionRole {
  static WorldBookInjectionRole fromJson(dynamic value) {
    final v = (value ?? '').toString().trim().toUpperCase();
    switch (v) {
      case 'ASSISTANT':
        return WorldBookInjectionRole.assistant;
      case 'SYSTEM':
        return WorldBookInjectionRole.system;
      case 'USER':
      default:
        return WorldBookInjectionRole.user;
    }
  }

  String toJson() {
    return switch (this) {
      WorldBookInjectionRole.user => 'USER',
      WorldBookInjectionRole.assistant => 'ASSISTANT',
      WorldBookInjectionRole.system => 'SYSTEM',
    };
  }
}

class WorldBookEntry {
  final String id;
  final String name;
  final bool enabled;
  final int priority;
  final WorldBookInjectionPosition position;
  final String content;
  final int injectDepth;
  final WorldBookInjectionRole role;
  final List<String> keywords;
  final bool useRegex;
  final bool caseSensitive;
  final int scanDepth;
  final bool constantActive;
  final int sticky;
  final int cooldown;
  final int delay;

  // ---- SillyTavern parity (all optional; existing books keep working) ----
  //
  // Kelivo's engine used to match primary keys only. These fields let an
  // imported lorebook behave like it does in SillyTavern: secondary-key logic,
  // activation probability, inclusion groups and whole-word matching.
  final List<String> secondaryKeywords;

  /// 0 = AND_ANY, 1 = NOT_ALL, 2 = NOT_ANY, 3 = AND_ALL.
  final int selectiveLogic;

  final bool useProbability;
  final int probability;

  /// Inclusion group: at most one active entry survives per group.
  final String group;
  final int groupWeight;
  final bool groupOverride;

  final bool matchWholeWords;

  const WorldBookEntry({
    required this.id,
    this.name = '',
    this.enabled = true,
    this.priority = 0,
    this.position = WorldBookInjectionPosition.afterSystemPrompt,
    this.content = '',
    this.injectDepth = 4,
    this.role = WorldBookInjectionRole.user,
    this.keywords = const <String>[],
    this.useRegex = false,
    this.caseSensitive = false,
    this.scanDepth = 4,
    this.constantActive = false,
    this.sticky = 0,
    this.cooldown = 0,
    this.delay = 0,
    this.secondaryKeywords = const <String>[],
    this.selectiveLogic = 0,
    this.useProbability = false,
    this.probability = 100,
    this.group = '',
    this.groupWeight = 100,
    this.groupOverride = false,
    this.matchWholeWords = false,
  });

  /// SillyTavern's `world_info_logic`
  static const int logicAndAny = 0;
  static const int logicNotAll = 1;
  static const int logicNotAny = 2;
  static const int logicAndAll = 3;

  WorldBookEntry copyWith({
    String? id,
    String? name,
    bool? enabled,
    int? priority,
    WorldBookInjectionPosition? position,
    String? content,
    int? injectDepth,
    WorldBookInjectionRole? role,
    List<String>? keywords,
    bool? useRegex,
    bool? caseSensitive,
    int? scanDepth,
    bool? constantActive,
    int? sticky,
    int? cooldown,
    int? delay,
    List<String>? secondaryKeywords,
    int? selectiveLogic,
    bool? useProbability,
    int? probability,
    String? group,
    int? groupWeight,
    bool? groupOverride,
    bool? matchWholeWords,
  }) {
    return WorldBookEntry(
      id: id ?? this.id,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      priority: priority ?? this.priority,
      position: position ?? this.position,
      content: content ?? this.content,
      injectDepth: injectDepth ?? this.injectDepth,
      role: role ?? this.role,
      keywords: keywords ?? this.keywords,
      useRegex: useRegex ?? this.useRegex,
      caseSensitive: caseSensitive ?? this.caseSensitive,
      scanDepth: scanDepth ?? this.scanDepth,
      constantActive: constantActive ?? this.constantActive,
      sticky: sticky ?? this.sticky,
      cooldown: cooldown ?? this.cooldown,
      delay: delay ?? this.delay,
      secondaryKeywords: secondaryKeywords ?? this.secondaryKeywords,
      selectiveLogic: selectiveLogic ?? this.selectiveLogic,
      useProbability: useProbability ?? this.useProbability,
      probability: probability ?? this.probability,
      group: group ?? this.group,
      groupWeight: groupWeight ?? this.groupWeight,
      groupOverride: groupOverride ?? this.groupOverride,
      matchWholeWords: matchWholeWords ?? this.matchWholeWords,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'priority': priority,
    'position': position.toJson(),
    'content': content,
    'injectDepth': injectDepth,
    'role': role.toJson(),
    'keywords': keywords,
    'useRegex': useRegex,
    'caseSensitive': caseSensitive,
    'scanDepth': scanDepth,
    'constantActive': constantActive,
    'sticky': sticky,
    'cooldown': cooldown,
    'delay': delay,
    'secondaryKeywords': secondaryKeywords,
    'selectiveLogic': selectiveLogic,
    'useProbability': useProbability,
    'probability': probability,
    'group': group,
    'groupWeight': groupWeight,
    'groupOverride': groupOverride,
    'matchWholeWords': matchWholeWords,
  };

  static WorldBookEntry fromJson(Map<String, dynamic> json) {
    final rawKeywords = json['keywords'];
    final keywords = (rawKeywords is List)
        ? rawKeywords
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .toList(growable: false)
        : const <String>[];
    return WorldBookEntry(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      enabled: (json['enabled'] as bool?) ?? true,
      priority: (json['priority'] as int?) ?? 0,
      position: WorldBookInjectionPositionJson.fromJson(json['position']),
      content: (json['content'] as String?) ?? '',
      injectDepth: (json['injectDepth'] as int?) ?? 4,
      role: WorldBookInjectionRoleJson.fromJson(json['role']),
      keywords: keywords,
      useRegex: (json['useRegex'] as bool?) ?? false,
      caseSensitive: (json['caseSensitive'] as bool?) ?? false,
      scanDepth: (json['scanDepth'] as int?) ?? 4,
      constantActive: (json['constantActive'] as bool?) ?? false,
      sticky: ((json['sticky'] as int?) ?? 0).clamp(0, 10000),
      cooldown: ((json['cooldown'] as int?) ?? 0).clamp(0, 10000),
      delay: ((json['delay'] as int?) ?? 0).clamp(0, 10000),
      secondaryKeywords: (json['secondaryKeywords'] is List)
          ? (json['secondaryKeywords'] as List)
                .map((e) => e.toString().trim())
                .where((e) => e.isNotEmpty)
                .toList(growable: false)
          : const <String>[],
      selectiveLogic: ((json['selectiveLogic'] as int?) ?? 0).clamp(0, 3),
      useProbability: (json['useProbability'] as bool?) ?? false,
      probability: ((json['probability'] as int?) ?? 100).clamp(0, 100),
      group: (json['group'] as String?) ?? '',
      groupWeight: ((json['groupWeight'] as int?) ?? 100).clamp(0, 10000),
      groupOverride: (json['groupOverride'] as bool?) ?? false,
      matchWholeWords: (json['matchWholeWords'] as bool?) ?? false,
    );
  }
}

class WorldBook {
  final String id;
  final String name;
  final String description;
  final bool enabled;
  final List<WorldBookEntry> entries;

  int get enabledEntryCount => entries.where((entry) => entry.enabled).length;

  const WorldBook({
    required this.id,
    this.name = '',
    this.description = '',
    this.enabled = true,
    this.entries = const <WorldBookEntry>[],
  });

  WorldBook copyWith({
    String? id,
    String? name,
    String? description,
    bool? enabled,
    List<WorldBookEntry>? entries,
  }) {
    return WorldBook(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      enabled: enabled ?? this.enabled,
      entries: entries ?? this.entries,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'enabled': enabled,
    'entries': entries.map((e) => e.toJson()).toList(growable: false),
  };

  static WorldBook fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'];
    final entries = (rawEntries is List)
        ? rawEntries
              .whereType<Map>()
              .map((e) => WorldBookEntry.fromJson(e.cast<String, dynamic>()))
              .toList(growable: false)
        : const <WorldBookEntry>[];
    return WorldBook(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      description: (json['description'] as String?) ?? '',
      enabled: (json['enabled'] as bool?) ?? true,
      entries: entries,
    );
  }
}
