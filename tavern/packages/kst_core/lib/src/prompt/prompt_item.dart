/// Prompt Manager data model — a list of ordered prompt items with markers,
/// mirroring SillyTavern's `PromptManager` entries and its default order.
library;

import 'dart:convert';

/// Chat-completion message roles.
enum PromptRole {
  system('system'),
  user('user'),
  assistant('assistant');

  const PromptRole(this.wire);
  final String wire;

  static PromptRole fromWire(Object? raw) {
    final value = raw?.toString().toLowerCase();
    for (final r in PromptRole.values) {
      if (r.wire == value) return r;
    }
    return PromptRole.system;
  }

  /// Prompt role ids used by world info `@depth` injections.
  int get tavernId => switch (this) {
        PromptRole.system => 0,
        PromptRole.user => 1,
        PromptRole.assistant => 2,
      };
}

/// Special slots that the assembler fills from chat state rather than content.
enum PromptMarker {
  none(''),
  main('main'),
  worldInfoBefore('worldInfoBefore'),
  worldInfoAfter('worldInfoAfter'),
  personaDescription('personaDescription'),
  charDescription('charDescription'),
  charPersonality('charPersonality'),
  scenario('scenario'),
  dialogueExamples('dialogueExamples'),
  chatHistory('chatHistory'),
  jailbreak('jailbreak'),
  auxiliaryPrompt('auxiliaryPrompt');

  const PromptMarker(this.id);
  final String id;

  static PromptMarker fromId(Object? raw) {
    final value = raw?.toString() ?? '';
    for (final m in PromptMarker.values) {
      if (m.id == value) return m;
    }
    return PromptMarker.none;
  }
}

/// Where an item is injected. Relative keeps prompt-manager ordering; absolute
/// pins the item to a fixed depth in the chat history (used by notes / world
/// info at depth).
enum InjectionPosition {
  relative(0),
  absolute(1);

  const InjectionPosition(this.value);
  final int value;

  static InjectionPosition fromValue(Object? raw) {
    final v = switch (raw) {
      int i => i,
      num n => n.toInt(),
      String s => int.tryParse(s) ?? 0,
      _ => 0,
    };
    return v == 1 ? InjectionPosition.absolute : InjectionPosition.relative;
  }
}

/// A single prompt-manager item.
class PromptItem {
  PromptItem({
    required this.id,
    this.name = '',
    this.content = '',
    this.role = PromptRole.system,
    this.marker = PromptMarker.none,
    this.enabled = true,
    this.systemPrompt = false,
    this.forbidOverrides = false,
    this.injectionPosition = InjectionPosition.relative,
    this.injectionDepth = 4,
    this.injectionOrder = 100,
    this.extension = false,
    Map<String, dynamic>? extra,
  }) : extra = extra ?? <String, dynamic>{};

  /// Stable identifier (`main`, `charDescription`, or a generated uuid).
  final String id;
  String name;
  String content;
  PromptRole role;
  PromptMarker marker;
  bool enabled;

  /// Marks the item as "system prompt" so character override is allowed.
  bool systemPrompt;
  bool forbidOverrides;
  InjectionPosition injectionPosition;
  int injectionDepth;
  int injectionOrder;

  /// True for items contributed by extensions / built-in toggles.
  bool extension;
  Map<String, dynamic> extra;

  bool get isMarker => marker != PromptMarker.none;

  PromptItem copyWith({
    String? name,
    String? content,
    PromptRole? role,
    PromptMarker? marker,
    bool? enabled,
    bool? systemPrompt,
    bool? forbidOverrides,
    InjectionPosition? injectionPosition,
    int? injectionDepth,
    int? injectionOrder,
    bool? extension,
    Map<String, dynamic>? extra,
  }) =>
      PromptItem(
        id: id,
        name: name ?? this.name,
        content: content ?? this.content,
        role: role ?? this.role,
        marker: marker ?? this.marker,
        enabled: enabled ?? this.enabled,
        systemPrompt: systemPrompt ?? this.systemPrompt,
        forbidOverrides: forbidOverrides ?? this.forbidOverrides,
        injectionPosition: injectionPosition ?? this.injectionPosition,
        injectionDepth: injectionDepth ?? this.injectionDepth,
        injectionOrder: injectionOrder ?? this.injectionOrder,
        extension: extension ?? this.extension,
        extra: extra ?? Map<String, dynamic>.from(this.extra),
      );

  Map<String, dynamic> toJson() => {
        'identifier': id,
        'name': name,
        'content': content,
        'role': role.wire,
        'marker': marker.id,
        'enabled': enabled,
        'system_prompt': systemPrompt,
        'forbid_overrides': forbidOverrides,
        'injection_position': injectionPosition.value,
        'injection_depth': injectionDepth,
        'injection_order': injectionOrder,
        'extension': extension,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory PromptItem.fromJson(Map<String, dynamic> json) => PromptItem(
        id: (json['identifier'] ?? json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        content: (json['content'] ?? '').toString(),
        role: PromptRole.fromWire(json['role']),
        marker: PromptMarker.fromId(json['marker']),
        enabled: json['enabled'] != false,
        systemPrompt: json['system_prompt'] == true,
        forbidOverrides: json['forbid_overrides'] == true,
        injectionPosition: InjectionPosition.fromValue(json['injection_position']),
        injectionDepth: _int(json['injection_depth'], 4),
        injectionOrder: _int(json['injection_order'], 100),
        extension: json['extension'] == true,
        extra: json['extra'] is Map
            ? Map<String, dynamic>.from(json['extra'] as Map)
            : <String, dynamic>{},
      );
}

/// The default SillyTavern prompt order (chat completion mode).
List<PromptItem> defaultPromptOrder() => [
      PromptItem(
        id: 'main',
        name: 'Main Prompt',
        marker: PromptMarker.main,
        systemPrompt: true,
        forbidOverrides: false,
        content:
            'Write {{char}}\'s next reply in a fictional chat between {{char}} and {{user}}.',
      ),
      PromptItem(id: 'worldInfoBefore', name: 'World Info (before)', marker: PromptMarker.worldInfoBefore),
      PromptItem(
        id: 'personaDescription',
        name: 'Persona Description',
        marker: PromptMarker.personaDescription,
      ),
      PromptItem(id: 'charDescription', name: 'Char Description', marker: PromptMarker.charDescription),
      PromptItem(id: 'charPersonality', name: 'Char Personality', marker: PromptMarker.charPersonality),
      PromptItem(id: 'scenario', name: 'Scenario', marker: PromptMarker.scenario),
      PromptItem(
        id: 'enhanceDefinitions',
        name: 'Enhance Definitions',
        enabled: false,
        content: '',
      ),
      PromptItem(id: 'worldInfoAfter', name: 'World Info (after)', marker: PromptMarker.worldInfoAfter),
      PromptItem(
        id: 'auxiliaryPrompt',
        name: 'Auxiliary Prompt',
        marker: PromptMarker.auxiliaryPrompt,
        content: '',
      ),
      PromptItem(
        id: 'dialogueExamples',
        name: 'Chat Examples',
        marker: PromptMarker.dialogueExamples,
      ),
      PromptItem(id: 'chatHistory', name: 'Chat History', marker: PromptMarker.chatHistory),
      PromptItem(
        id: 'jailbreak',
        name: 'Jailbreak',
        marker: PromptMarker.jailbreak,
        content: '[Start a new Chat]',
      ),
    ];

/// A named, serializable collection of prompt items plus sampling settings —
/// the SillyTavern "chat completion preset" (`openai` preset file).
class PromptPreset {
  PromptPreset({
    this.name = 'Default',
    List<PromptItem>? prompts,
    Map<String, dynamic>? settings,
  })  : prompts = prompts ?? defaultPromptOrder(),
        settings = settings ?? <String, dynamic>{};

  String name;
  List<PromptItem> prompts;

  /// Sampling knobs (temperature, top_p, max_tokens, …) kept as raw JSON so
  /// imported presets round-trip without losing unknown fields.
  Map<String, dynamic> settings;

  PromptItem? byMarker(PromptMarker marker) {
    for (final item in prompts) {
      if (item.marker == marker) return item;
    }
    return null;
  }

  PromptItem? byId(String id) {
    for (final item in prompts) {
      if (item.id == id) return item;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'prompts': prompts.map((p) => p.toJson()).toList(),
        ...settings,
      };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory PromptPreset.fromJson(Map<String, dynamic> json) {
    final rawPrompts = json['prompts'];
    final prompts = <PromptItem>[];
    if (rawPrompts is List) {
      for (final raw in rawPrompts) {
        if (raw is Map) prompts.add(PromptItem.fromJson(Map<String, dynamic>.from(raw)));
      }
    }
    final settings = Map<String, dynamic>.from(json)
      ..remove('prompts')
      ..remove('name');
    return PromptPreset(
      name: (json['name'] ?? json['preset_name'] ?? 'Imported').toString(),
      prompts: prompts.isEmpty ? defaultPromptOrder() : prompts,
      settings: settings,
    );
  }

  factory PromptPreset.decode(String source) =>
      PromptPreset.fromJson(jsonDecode(source) as Map<String, dynamic>);

  /// Merges an imported prompt order into [defaults], keeping marker items in
  /// the imported position and preserving any defaults the preset omitted.
  static List<PromptItem> mergeOrder(List<PromptItem> imported, List<PromptItem> defaults) {
    final result = <PromptItem>[];
    final seenIds = <String>{};
    for (final item in imported) {
      result.add(item);
      seenIds.add(item.id);
    }
    for (final item in defaults) {
      if (!seenIds.contains(item.id) && item.isMarker) result.add(item);
    }
    return result;
  }
}

int _int(Object? value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}
