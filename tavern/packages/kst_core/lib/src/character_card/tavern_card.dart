/// SillyTavern character card model: v1 (legacy), v2 (chara_card_v2) and
/// v3 (chara_card_v3) specs, plus import/export helpers.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../world_book/world_info_book.dart';

/// Depth prompt extension shipped by SillyTavern in `extensions.depth_prompt`.
class DepthPrompt {
  const DepthPrompt({
    this.prompt = '',
    this.depth = 4,
    this.role = 'system',
  });

  final String prompt;
  final int depth;
  final String role;

  bool get isEmpty => prompt.trim().isEmpty;

  factory DepthPrompt.fromJson(Map<String, dynamic> json) => DepthPrompt(
        prompt: (json['prompt'] ?? '').toString(),
        depth: _asInt(json['depth'], 4),
        role: (json['role'] ?? 'system').toString(),
      );

  Map<String, dynamic> toJson() => {'prompt': prompt, 'depth': depth, 'role': role};

  DepthPrompt copyWith({String? prompt, int? depth, String? role}) => DepthPrompt(
        prompt: prompt ?? this.prompt,
        depth: depth ?? this.depth,
        role: role ?? this.role,
      );
}

/// The card payload itself — identical field names across v2 and v3.
class CharacterData {
  CharacterData({
    this.name = '',
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.firstMessage = '',
    this.messageExample = '',
    this.creatorNotes = '',
    this.systemPrompt = '',
    this.postHistoryInstructions = '',
    List<String>? alternateGreetings,
    List<String>? groupOnlyGreetings,
    List<String>? tags,
    this.creator = '',
    this.characterVersion = '',
    this.characterBook,
    Map<String, dynamic>? extensions,
    this.creationDate,
    this.modificationDate,
  })  : alternateGreetings = alternateGreetings ?? <String>[],
        groupOnlyGreetings = groupOnlyGreetings ?? <String>[],
        tags = tags ?? <String>[],
        extensions = extensions ?? <String, dynamic>{};

  String name;
  String description;
  String personality;
  String scenario;
  String firstMessage;
  String messageExample;
  String creatorNotes;
  String systemPrompt;
  String postHistoryInstructions;
  List<String> alternateGreetings;
  List<String> groupOnlyGreetings;
  List<String> tags;
  String creator;
  String characterVersion;
  WorldInfoBook? characterBook;
  Map<String, dynamic> extensions;
  int? creationDate;
  int? modificationDate;

  DepthPrompt get depthPrompt {
    final raw = extensions['depth_prompt'];
    if (raw is Map<String, dynamic>) return DepthPrompt.fromJson(raw);
    if (raw is Map) return DepthPrompt.fromJson(Map<String, dynamic>.from(raw));
    return const DepthPrompt();
  }

  set depthPrompt(DepthPrompt value) {
    extensions['depth_prompt'] = value.toJson();
  }

  /// All opening greetings: `first_mes` first, then `alternate_greetings`.
  List<String> get allGreetings => [
        if (firstMessage.isNotEmpty) firstMessage,
        ...alternateGreetings.where((g) => g.isNotEmpty),
      ];

  CharacterData copyWith({
    String? name,
    String? description,
    String? personality,
    String? scenario,
    String? firstMessage,
    String? messageExample,
    String? creatorNotes,
    String? systemPrompt,
    String? postHistoryInstructions,
    List<String>? alternateGreetings,
    List<String>? groupOnlyGreetings,
    List<String>? tags,
    String? creator,
    String? characterVersion,
    WorldInfoBook? characterBook,
    Map<String, dynamic>? extensions,
  }) {
    return CharacterData(
      name: name ?? this.name,
      description: description ?? this.description,
      personality: personality ?? this.personality,
      scenario: scenario ?? this.scenario,
      firstMessage: firstMessage ?? this.firstMessage,
      messageExample: messageExample ?? this.messageExample,
      creatorNotes: creatorNotes ?? this.creatorNotes,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      postHistoryInstructions: postHistoryInstructions ?? this.postHistoryInstructions,
      alternateGreetings: alternateGreetings ?? List<String>.from(this.alternateGreetings),
      groupOnlyGreetings: groupOnlyGreetings ?? List<String>.from(this.groupOnlyGreetings),
      tags: tags ?? List<String>.from(this.tags),
      creator: creator ?? this.creator,
      characterVersion: characterVersion ?? this.characterVersion,
      characterBook: characterBook ?? this.characterBook,
      extensions: extensions ?? Map<String, dynamic>.from(this.extensions),
      creationDate: creationDate,
      modificationDate: modificationDate,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'description': description,
        'personality': personality,
        'scenario': scenario,
        'first_mes': firstMessage,
        'mes_example': messageExample,
        'creator_notes': creatorNotes,
        'system_prompt': systemPrompt,
        'post_history_instructions': postHistoryInstructions,
        'alternate_greetings': alternateGreetings,
        'group_only_greetings': groupOnlyGreetings,
        'tags': tags,
        'creator': creator,
        'character_version': characterVersion,
        if (characterBook != null) 'character_book': characterBook!.toCharacterBookJson(),
        'extensions': extensions,
        if (creationDate != null) 'creation_date': creationDate,
        if (modificationDate != null) 'modification_date': modificationDate,
      };

  /// Parses either a v2/v3 `data` object or a flat v1 payload.
  factory CharacterData.fromJson(Map<String, dynamic> json) {
    final extensions = <String, dynamic>{};
    final rawExt = json['extensions'];
    if (rawExt is Map) extensions.addAll(Map<String, dynamic>.from(rawExt));

    // v1 cards sometimes nest depth prompt data at the top level.
    if (json['depth_prompt'] is Map) {
      extensions['depth_prompt'] = json['depth_prompt'];
    }

    WorldInfoBook? book;
    final rawBook = json['character_book'];
    if (rawBook is Map) {
      book = WorldInfoBook.fromJson(Map<String, dynamic>.from(rawBook));
    }

    String str(Object? v) => v?.toString() ?? '';
    List<String> strList(Object? v) {
      if (v is List) return v.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
      if (v is String && v.isNotEmpty) return [v];
      return <String>[];
    }

    int? intOrNull(Object? v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v);
      return null;
    }

    return CharacterData(
      // CCv2/v3 field names with legacy fallbacks.
      name: str(json['name'] ?? json['char_name']),
      description: str(json['description'] ?? json['char_persona'] ?? json['persona']),
      personality: str(json['personality']),
      scenario: str(json['scenario'] ?? json['world_scenario']),
      firstMessage: str(json['first_mes'] ?? json['char_greeting'] ?? json['greeting']),
      messageExample: str(json['mes_example'] ?? json['example_dialogue']),
      creatorNotes: str(json['creator_notes'] ?? json['creatorcomment']),
      systemPrompt: str(json['system_prompt']),
      postHistoryInstructions: str(json['post_history_instructions']),
      alternateGreetings: strList(json['alternate_greetings']),
      groupOnlyGreetings: strList(json['group_only_greetings']),
      tags: strList(json['tags']),
      creator: str(json['creator']),
      characterVersion: str(json['character_version']),
      characterBook: book,
      extensions: extensions,
      creationDate: intOrNull(json['creation_date']),
      modificationDate: intOrNull(json['modification_date']),
    );
  }
}

/// A parsed character card, normalised to CCv3 internally.
class TavernCard {
  TavernCard({
    required this.data,
    this.spec = specV3,
    this.specVersion = '3.0',
    this.avatar,
    this.sourceFormat = CardSourceFormat.json,
  });

  static const specV1 = 'chara_card_v1';
  static const specV2 = 'chara_card_v2';
  static const specV3 = 'chara_card_v3';

  final CharacterData data;
  String spec;
  String specVersion;
  Uint8List? avatar;
  CardSourceFormat sourceFormat;

  String get name => data.name;

  /// True when the card follows the v2+ envelope shape.
  bool get isEnvelope => spec == specV2 || spec == specV3;

  Map<String, dynamic> toV2Json() => {
        'spec': specV2,
        'spec_version': '2.0',
        'data': data.toJson(),
      };

  Map<String, dynamic> toV3Json() => {
        'spec': specV3,
        'spec_version': '3.0',
        'data': data.toJson(),
      };

  String toJsonString({bool v3 = true}) =>
      const JsonEncoder.withIndent('  ').convert(v3 ? toV3Json() : toV2Json());

  /// Parses a decoded JSON map into a card, detecting v1/v2/v3.
  static TavernCard fromJson(Map<String, dynamic> json) {
    final spec = (json['spec'] ?? '').toString();
    final specVersion = (json['spec_version'] ?? '').toString();
    final inner = json['data'];
    if (inner is Map) {
      return TavernCard(
        data: CharacterData.fromJson(Map<String, dynamic>.from(inner)),
        spec: spec.isEmpty ? specV2 : spec,
        specVersion: specVersion.isEmpty ? '2.0' : specVersion,
      );
    }
    // Flat v1 payload.
    return TavernCard(
      data: CharacterData.fromJson(json),
      spec: specV1,
      specVersion: specVersion.isEmpty ? '1.0' : specVersion,
    );
  }

  /// Parses a card JSON string.
  static TavernCard fromJsonString(String source) {
    final decoded = jsonDecode(source);
    if (decoded is! Map) {
      throw const FormatException('Character card JSON root must be an object');
    }
    return TavernCard.fromJson(Map<String, dynamic>.from(decoded));
  }

  TavernCard copyWith({CharacterData? data, Uint8List? avatar}) => TavernCard(
        data: data ?? this.data,
        spec: spec,
        specVersion: specVersion,
        avatar: avatar ?? this.avatar,
        sourceFormat: sourceFormat,
      );
}

enum CardSourceFormat { json, png, charx }

int _asInt(Object? value, int fallback) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}
