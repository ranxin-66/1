/// Character Card V1 / V2 / V3 in one tolerant model.
///
/// SillyTavern accepts three on-disk shapes and so must we:
///
/// * **V1** — flat JSON, every field at the top level (`name`, `description`,
///   `first_mes`, …). Still what most old cards look like.
/// * **V2** — `{spec: "chara_card_v2", spec_version: "2.0", data: {...}}`.
/// * **V3** — `{spec: "chara_card_v3", spec_version: "3.0", data: {...}}`,
///   a superset of V2 that adds `nickname`, `creator_notes_multilingual`,
///   `source`, `group_only_greetings`, and ISO/epoch date stamps.
///
/// The model below is the V2/V3 superset. Parsing V1 simply lifts the flat
/// fields into it, and parsing is deliberately lossy-tolerant: unknown keys are
/// preserved under [CharaCard.unknown], because round-tripping a card through
/// Kelivo must not silently delete data an author put there.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../png/png_chunks.dart';
import '../worldinfo/character_book.dart';

/// Which on-disk card dialect a payload used.
enum CharaCardSpec {
  v1(''),
  v2('chara_card_v2'),
  v3('chara_card_v3');

  const CharaCardSpec(this.specName);

  final String specName;

  static CharaCardSpec fromSpec(Object? spec, {bool hasData = false}) {
    final value = (spec ?? '').toString().toLowerCase().trim();
    if (value == 'chara_card_v3') return CharaCardSpec.v3;
    if (value == 'chara_card_v2') return CharaCardSpec.v2;
    if (value.isNotEmpty) return CharaCardSpec.v2; // unknown future spec
    return hasData ? CharaCardSpec.v2 : CharaCardSpec.v1;
  }
}

/// Thrown when a payload cannot be understood as a character card at all.
class CharaCardException implements Exception {
  CharaCardException(this.message);

  final String message;

  @override
  String toString() => 'CharaCardException: $message';
}

/// A parsed character card. Immutable; use [copyWith] to derive variants.
class CharaCard {
  const CharaCard({
    required this.spec,
    this.name = '',
    this.description = '',
    this.personality = '',
    this.scenario = '',
    this.firstMes = '',
    this.mesExample = '',
    this.creatorNotes = '',
    this.systemPrompt = '',
    this.postHistoryInstructions = '',
    this.alternateGreetings = const <String>[],
    this.groupOnlyGreetings = const <String>[],
    this.tags = const <String>[],
    this.creator = '',
    this.characterVersion = '',
    this.nickname = '',
    this.creatorNotesMultilingual = const <String, String>{},
    this.source = const <String>[],
    this.creationDate,
    this.modificationDate,
    this.characterBook,
    this.extensions = const <String, Object?>{},
    this.unknown = const <String, Object?>{},
    this.avatarFileName,
  });

  final CharaCardSpec spec;
  final String name;
  final String description;
  final String personality;
  final String scenario;
  final String firstMes;
  final String mesExample;
  final String creatorNotes;

  /// Replaces the chat-level system prompt when the card is loaded in ST.
  final String systemPrompt;

  /// Appended after the chat history, right before the model answers.
  final String postHistoryInstructions;

  final List<String> alternateGreetings;
  final List<String> groupOnlyGreetings;
  final List<String> tags;
  final String creator;
  final String characterVersion;

  /// V3 only.
  final String nickname;
  final Map<String, String> creatorNotesMultilingual;
  final List<String> source;
  final DateTime? creationDate;
  final DateTime? modificationDate;

  /// The embedded lorebook, when the card carries one.
  final CharacterBook? characterBook;

  final Map<String, Object?> extensions;

  /// Keys we did not model. Preserved verbatim for round-tripping.
  final Map<String, Object?> unknown;

  /// Only set when the card was read from a PNG: the source file name, which
  /// ST uses as the character's folder name.
  final String? avatarFileName;

  bool get hasLorebook =>
      characterBook != null && characterBook!.entries.isNotEmpty;

  /// All greetings in the order ST presents them: the primary one first, then
  /// alternate greetings, then group-only greetings.
  List<String> get allGreetings => <String>[
        if (firstMes.isNotEmpty) firstMes,
        ...alternateGreetings.where((g) => g.isNotEmpty),
        ...groupOnlyGreetings.where((g) => g.isNotEmpty),
      ];

  /// True when the card has no meaningful content at all. ST refuses to import
  /// these, and so should we.
  bool get isEmpty =>
      name.trim().isEmpty &&
      description.trim().isEmpty &&
      firstMes.trim().isEmpty &&
      personality.trim().isEmpty;

  CharaCard copyWith({
    String? name,
    String? description,
    String? personality,
    String? scenario,
    String? firstMes,
    String? mesExample,
    String? creatorNotes,
    String? systemPrompt,
    String? postHistoryInstructions,
    List<String>? alternateGreetings,
    List<String>? groupOnlyGreetings,
    List<String>? tags,
    String? creator,
    String? characterVersion,
    String? nickname,
    Map<String, String>? creatorNotesMultilingual,
    List<String>? source,
    DateTime? creationDate,
    DateTime? modificationDate,
    CharacterBook? characterBook,
    Map<String, Object?>? extensions,
    String? avatarFileName,
  }) {
    return CharaCard(
      spec: spec,
      name: name ?? this.name,
      description: description ?? this.description,
      personality: personality ?? this.personality,
      scenario: scenario ?? this.scenario,
      firstMes: firstMes ?? this.firstMes,
      mesExample: mesExample ?? this.mesExample,
      creatorNotes: creatorNotes ?? this.creatorNotes,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      postHistoryInstructions:
          postHistoryInstructions ?? this.postHistoryInstructions,
      alternateGreetings: alternateGreetings ?? this.alternateGreetings,
      groupOnlyGreetings: groupOnlyGreetings ?? this.groupOnlyGreetings,
      tags: tags ?? this.tags,
      creator: creator ?? this.creator,
      characterVersion: characterVersion ?? this.characterVersion,
      nickname: nickname ?? this.nickname,
      creatorNotesMultilingual:
          creatorNotesMultilingual ?? this.creatorNotesMultilingual,
      source: source ?? this.source,
      creationDate: creationDate ?? this.creationDate,
      modificationDate: modificationDate ?? this.modificationDate,
      characterBook: characterBook ?? this.characterBook,
      extensions: extensions ?? this.extensions,
      unknown: unknown,
      avatarFileName: avatarFileName ?? this.avatarFileName,
    );
  }

  // ---------------------------------------------------------------------------
  // Parsing
  // ---------------------------------------------------------------------------

  /// Parses a card from already-decoded JSON.
  static CharaCard fromJson(Map<String, Object?> json,
      {String? avatarFileName}) {
    final hasData = json['data'] is Map;
    final spec = CharaCardSpec.fromSpec(json['spec'], hasData: hasData);

    // Both V2 and V3 nest the real fields under `data`; V1 does not. Some
    // exporters emit `data` without a spec string, so trusting `data`'s
    // presence is the safe read.
    final Map<String, Object?> body;
    final Map<String, Object?> outer;
    if (hasData) {
      body = _asMap(json['data']);
      outer = json;
    } else {
      body = json;
      outer = const <String, Object?>{};
    }

    final known = <String>{
      'name',
      'description',
      'personality',
      'scenario',
      'first_mes',
      'mes_example',
      'creator_notes',
      'creatorcomment',
      'system_prompt',
      'post_history_instructions',
      'alternate_greetings',
      'group_only_greetings',
      'tags',
      'creator',
      'character_version',
      'nickname',
      'creator_notes_multilingual',
      'source',
      'creation_date',
      'modification_date',
      'character_book',
      'extensions',
      'avatar',
      'talkativeness',
      'fav',
      'create_date',
      'chat',
      'depth_prompt',
      'assets',
      'data',
      'spec',
      'spec_version',
    };
    final unknown = <String, Object?>{
      for (final entry in body.entries)
        if (!known.contains(entry.key)) entry.key: entry.value,
      for (final entry in outer.entries)
        if (!known.contains(entry.key)) 'outer.${entry.key}': entry.value,
    };

    final book = body['character_book'];
    return CharaCard(
      spec: spec,
      name:
          _str(body['name']).isEmpty ? _str(outer['name']) : _str(body['name']),
      description: _str(body['description']),
      personality: _str(body['personality']),
      scenario: _str(body['scenario']),
      firstMes: _str(body['first_mes']),
      mesExample: _str(body['mes_example']),
      creatorNotes: _str(body['creator_notes']).isEmpty
          ? _str(body['creatorcomment'])
          : _str(body['creator_notes']),
      systemPrompt: _str(body['system_prompt']),
      postHistoryInstructions: _str(body['post_history_instructions']),
      alternateGreetings: _strList(body['alternate_greetings']),
      groupOnlyGreetings: _strList(body['group_only_greetings']),
      tags: _strList(body['tags']),
      creator: _str(body['creator']),
      characterVersion: _str(body['character_version']),
      nickname: _str(body['nickname']),
      creatorNotesMultilingual: _strMap(body['creator_notes_multilingual']),
      source: _strList(body['source']),
      creationDate: _date(body['creation_date'] ?? outer['create_date']),
      modificationDate: _date(body['modification_date']),
      characterBook: book is Map ? CharacterBook.fromJson(_asMap(book)) : null,
      extensions: _asMap(body['extensions']),
      unknown: unknown,
      avatarFileName: avatarFileName,
    );
  }

  /// Parses a card from raw file bytes: PNG with an embedded chunk, or plain
  /// JSON (a `.json` export, or a PNG-less card the user renamed).
  ///
  /// Throws [CharaCardException] when the bytes are neither.
  static CharaCard fromBytes(Uint8List bytes, {String? fileName}) {
    if (looksLikePng(bytes)) {
      final card = _cardFromPng(bytes, fileName: fileName);
      if (card != null) return card;
      throw CharaCardException(
        'PNG has no "ccv3"/"chara" metadata chunk; not a character card',
      );
    }
    // Not a PNG: treat as JSON (tolerate a UTF-8 BOM).
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final trimmed = text.trim();
    if (!trimmed.startsWith('{')) {
      throw CharaCardException('payload is neither a PNG nor a JSON object');
    }
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      throw CharaCardException('JSON payload is not an object');
    }
    return fromJson(_asMap(decoded), avatarFileName: fileName);
  }

  /// Convenience: parse from a base64 payload string (what a PNG chunk holds).
  static CharaCard fromBase64Payload(String payload, {String? fileName}) {
    final bytes = decodeBase64Lenient(payload);
    if (bytes == null) {
      throw CharaCardException('payload is not valid base64');
    }
    return fromJson(
      _asMap(jsonDecode(utf8.decode(bytes, allowMalformed: true))),
      avatarFileName: fileName,
    );
  }

  static CharaCard? _cardFromPng(Uint8List bytes, {String? fileName}) {
    // `ccv3` wins: it is the newer, lossless chunk. Fall back to `chara`.
    for (final keyword in const <String>['ccv3', 'chara']) {
      final chunk = findTextChunk(bytes, keyword);
      if (chunk == null) continue;
      final decoded = decodeBase64Lenient(chunk.text);
      if (decoded == null) continue;
      try {
        final parsed = jsonDecode(utf8.decode(decoded, allowMalformed: true));
        if (parsed is Map) {
          return fromJson(_asMap(parsed), avatarFileName: fileName);
        }
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Serialisation
  // ---------------------------------------------------------------------------

  /// Emits a V2-shaped map, which every ST version and every third-party tool
  /// can read. Set [asV3] to emit the V3 superset instead.
  Map<String, Object?> toJson({bool asV3 = false}) {
    final data = <String, Object?>{
      'name': name,
      'description': description,
      'personality': personality,
      'scenario': scenario,
      'first_mes': firstMes,
      'mes_example': mesExample,
      'creator_notes': creatorNotes,
      'system_prompt': systemPrompt,
      'post_history_instructions': postHistoryInstructions,
      'alternate_greetings': alternateGreetings,
      if (asV3 && groupOnlyGreetings.isNotEmpty)
        'group_only_greetings': groupOnlyGreetings,
      if (characterBook != null) 'character_book': characterBook!.toJson(),
      'tags': tags,
      'creator': creator,
      'character_version': characterVersion,
      if (asV3 && nickname.isNotEmpty) 'nickname': nickname,
      if (asV3 && creatorNotesMultilingual.isNotEmpty)
        'creator_notes_multilingual': creatorNotesMultilingual,
      if (asV3 && source.isNotEmpty) 'source': source,
      if (asV3 && creationDate != null)
        'creation_date': creationDate!.millisecondsSinceEpoch,
      if (asV3 && modificationDate != null)
        'modification_date': modificationDate!.millisecondsSinceEpoch,
      'extensions': extensions,
      ...unknown,
    };
    return <String, Object?>{
      'spec': asV3 ? CharaCardSpec.v3.specName : CharaCardSpec.v2.specName,
      'spec_version': asV3 ? '3.0' : '2.0',
      'data': data,
    };
  }

  /// Serialises to the compact JSON bytes ST writes into a PNG chunk.
  Uint8List toJsonBytes({bool asV3 = false}) =>
      Uint8List.fromList(utf8.encode(jsonEncode(toJson(asV3: asV3))));

  /// Base64 payload for embedding in a PNG chunk.
  String toBase64Payload({bool asV3 = false}) =>
      base64.encode(toJsonBytes(asV3: asV3));

  /// Writes this card into [pngBytes], producing a card PNG.
  ///
  /// Both chunks are written — `chara` (V2-shaped JSON) and `ccv3` (V3-shaped
  /// JSON) — both as `tEXt`, because SillyTavern's own reader
  /// (`src/character-card-parser.js`) filters strictly on `chunk.name === 'tEXt'`
  /// and would ignore an `iTXt` payload entirely. Verified against ST 1.19.1.
  Uint8List embedIntoPng(Uint8List pngBytes) {
    return writeTextChunks(
      pngBytes,
      <String, String>{
        'chara': toBase64Payload(),
        'ccv3': toBase64Payload(asV3: true),
      },
    );
  }

  @override
  String toString() =>
      'CharaCard(${spec.name}, "$name", ${allGreetings.length} greetings'
      '${hasLorebook ? ', lorebook ${characterBook!.entries.length} entries' : ''})';

  // ---------------------------------------------------------------------------
  // Coercion helpers — cards in the wild are wildly typed.
  // ---------------------------------------------------------------------------

  static Map<String, Object?> _asMap(Object? value) {
    if (value is Map<String, Object?>) return value;
    if (value is Map) {
      return <String, Object?>{
        for (final entry in value.entries) entry.key.toString(): entry.value,
      };
    }
    return <String, Object?>{};
  }

  static String _str(Object? value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();
    if (value is List)
      return value.map(_str).where((s) => s.isNotEmpty).join('\n');
    return '';
  }

  static List<String> _strList(Object? value) {
    if (value is List) {
      return value
          .map(_str)
          .where((s) => s.trim().isNotEmpty)
          .toList(growable: false);
    }
    if (value is String && value.trim().isNotEmpty) {
      // Some exporters collapse a one-element array into a bare string.
      return <String>[value];
    }
    return const <String>[];
  }

  static Map<String, String> _strMap(Object? value) {
    if (value is Map) {
      return <String, String>{
        for (final entry in value.entries)
          entry.key.toString(): _str(entry.value),
      };
    }
    return const <String, String>{};
  }

  static DateTime? _date(Object? value) {
    if (value == null) return null;
    if (value is num) {
      final millis =
          value > 100000000000 ? value.toInt() : value.toInt() * 1000;
      return DateTime.fromMillisecondsSinceEpoch(millis);
    }
    if (value is String) {
      final asInt = int.tryParse(value);
      if (asInt != null) return _date(asInt);
      return DateTime.tryParse(value);
    }
    return null;
  }
}
