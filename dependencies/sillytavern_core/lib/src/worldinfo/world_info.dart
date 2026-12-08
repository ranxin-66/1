/// Standalone SillyTavern **World Info** (lorebook) files.
///
/// A `.json` world info export is not the same shape as the lorebook embedded in
/// a character card. It is a map of entries keyed by uid, with integer enums for
/// injection position and role, plus the activation-scheduling fields
/// (`sticky` / `cooldown` / `delay`) that only standalone lorebooks have.
///
/// Everything here is modelled on what ST 1.19 writes. Unknown fields survive in
/// [WorldInfoEntry.extensions] and [WorldInfoEntry.unknown] so that importing a
/// lorebook into Kelivo and exporting it back is lossless.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../png/png_chunks.dart' show looksLikePng;

/// Where an entry's content is injected in the assembled prompt.
///
/// The integer values are the wire format; never renumber them.
enum WorldInfoPosition {
  /// Before the character definition block. Wire value `0`.
  before(0, 'before_char'),

  /// After the character definition block. Wire value `1`.
  after(1, 'after_char'),

  /// Top of the author's note block. Wire value `2`.
  anTop(2, 'before_an'),

  /// Bottom of the author's note block. Wire value `3`.
  anBottom(3, 'after_an'),

  /// At a fixed depth, counted back from the end of the chat. Wire value `4`.
  atDepth(4, 'at_depth'),

  /// Before example messages. Wire value `5`.
  emTop(5, 'before_em'),

  /// After example messages. Wire value `6`.
  emBottom(6, 'after_em');

  const WorldInfoPosition(this.wireValue, this.cardName);

  final int wireValue;

  /// The equivalent `before_char`/`after_char`-style name used by card lorebooks.
  final String cardName;

  static WorldInfoPosition fromWire(Object? value) {
    final parsed = _int(value, fallback: 0);
    for (final p in WorldInfoPosition.values) {
      if (p.wireValue == parsed) return p;
    }
    return WorldInfoPosition.before;
  }
}

/// Who "says" an injected entry.
enum WorldInfoRole {
  system(0),
  user(1),
  assistant(2);

  const WorldInfoRole(this.wireValue);

  final int wireValue;

  static WorldInfoRole fromWire(Object? value) {
    final parsed = _int(value, fallback: 0);
    for (final r in WorldInfoRole.values) {
      if (r.wireValue == parsed) return r;
    }
    return WorldInfoRole.system;
  }
}

/// How [WorldInfoEntry.secondaryKeys] combine with the primary keys.
enum WorldInfoSelectiveLogic {
  /// Any secondary key matches. Wire value `0`.
  andAny(0),

  /// Not all secondary keys match. Wire value `1`.
  notAll(1),

  /// No secondary key matches. Wire value `2`.
  notAny(2),

  /// All secondary keys match. Wire value `3`.
  andAll(3);

  const WorldInfoSelectiveLogic(this.wireValue);

  final int wireValue;

  static WorldInfoSelectiveLogic fromWire(Object? value) {
    final parsed = _int(value, fallback: 0);
    for (final l in WorldInfoSelectiveLogic.values) {
      if (l.wireValue == parsed) return l;
    }
    return WorldInfoSelectiveLogic.andAny;
  }
}

/// A single World Info entry.
class WorldInfoEntry {
  const WorldInfoEntry({
    required this.uid,
    this.key = const <String>[],
    this.keySecondary = const <String>[],
    this.comment = '',
    this.content = '',
    this.constant = false,
    this.vectorized = false,
    this.selective = true,
    this.selectiveLogic = WorldInfoSelectiveLogic.andAny,
    this.order = 100,
    this.position = WorldInfoPosition.before,
    this.disable = false,
    this.excludeRecursion = false,
    this.preventRecursion = false,
    this.delayUntilRecursion = false,
    this.probability = 100,
    this.useProbability = true,
    this.depth = 4,
    this.group = '',
    this.groupOverride = false,
    this.groupWeight = 100,
    this.scanDepth,
    this.caseSensitive,
    this.matchWholeWords,
    this.useGroupScoring,
    this.automationId = '',
    this.role = WorldInfoRole.system,
    this.sticky = 0,
    this.cooldown = 0,
    this.delay = 0,
    this.matchPersonaDescription = false,
    this.matchCharacterDescription = false,
    this.matchCharacterPersonality = false,
    this.matchCharacterDepthPrompt = false,
    this.matchScenario = false,
    this.matchCreatorNotes = false,
    this.displayIndex = 0,
    this.extensions = const <String, Object?>{},
    this.unknown = const <String, Object?>{},
  });

  final int uid;

  /// Primary activation keywords.
  final List<String> key;

  /// Secondary keys, combined per [selectiveLogic] when [selective].
  final List<String> keySecondary;

  /// The label shown in the ST entry list.
  final String comment;

  final String content;
  final bool constant;
  final bool vectorized;
  final bool selective;
  final WorldInfoSelectiveLogic selectiveLogic;

  /// Insertion order; lower values are inserted first.
  final int order;

  final WorldInfoPosition position;
  final bool disable;
  final bool excludeRecursion;
  final bool preventRecursion;
  final bool delayUntilRecursion;

  /// Activation chance in percent, when [useProbability] is true.
  final int probability;
  final bool useProbability;

  /// Injection depth, only meaningful for [WorldInfoPosition.atDepth].
  final int depth;

  final String group;
  final bool groupOverride;
  final int groupWeight;

  /// Per-entry overrides. Null means "inherit from the chat".
  final int? scanDepth;
  final bool? caseSensitive;
  final bool? matchWholeWords;
  final bool? useGroupScoring;

  final String automationId;
  final WorldInfoRole role;

  /// Remains active for this many messages after it fires.
  final int sticky;

  /// Cannot fire again for this many messages.
  final int cooldown;

  /// Cannot fire until this many messages have passed since the chat start.
  final int delay;

  /// Whether the entry's keywords are also matched against the named prompt
  /// blocks. All false by default.
  final bool matchPersonaDescription;
  final bool matchCharacterDescription;
  final bool matchCharacterPersonality;
  final bool matchCharacterDepthPrompt;
  final bool matchScenario;
  final bool matchCreatorNotes;

  /// Authoring order in the ST UI, independent of [order].
  final int displayIndex;

  final Map<String, Object?> extensions;
  final Map<String, Object?> unknown;

  bool get enabled => !disable;

  WorldInfoEntry copyWith({
    int? uid,
    List<String>? key,
    List<String>? keySecondary,
    String? comment,
    String? content,
    bool? constant,
    bool? selective,
    WorldInfoSelectiveLogic? selectiveLogic,
    int? order,
    WorldInfoPosition? position,
    bool? disable,
    int? probability,
    bool? useProbability,
    int? depth,
    String? group,
    bool? groupOverride,
    int? groupWeight,
    int? scanDepth,
    bool? caseSensitive,
    bool? matchWholeWords,
    String? automationId,
    WorldInfoRole? role,
    int? sticky,
    int? cooldown,
    int? delay,
    Map<String, Object?>? extensions,
  }) {
    return WorldInfoEntry(
      uid: uid ?? this.uid,
      key: key ?? this.key,
      keySecondary: keySecondary ?? this.keySecondary,
      comment: comment ?? this.comment,
      content: content ?? this.content,
      constant: constant ?? this.constant,
      vectorized: vectorized,
      selective: selective ?? this.selective,
      selectiveLogic: selectiveLogic ?? this.selectiveLogic,
      order: order ?? this.order,
      position: position ?? this.position,
      disable: disable ?? this.disable,
      excludeRecursion: excludeRecursion,
      preventRecursion: preventRecursion,
      delayUntilRecursion: delayUntilRecursion,
      probability: probability ?? this.probability,
      useProbability: useProbability ?? this.useProbability,
      depth: depth ?? this.depth,
      group: group ?? this.group,
      groupOverride: groupOverride ?? this.groupOverride,
      groupWeight: groupWeight ?? this.groupWeight,
      scanDepth: scanDepth ?? this.scanDepth,
      caseSensitive: caseSensitive ?? this.caseSensitive,
      matchWholeWords: matchWholeWords ?? this.matchWholeWords,
      useGroupScoring: useGroupScoring,
      automationId: automationId ?? this.automationId,
      role: role ?? this.role,
      sticky: sticky ?? this.sticky,
      cooldown: cooldown ?? this.cooldown,
      delay: delay ?? this.delay,
      matchPersonaDescription: matchPersonaDescription,
      matchCharacterDescription: matchCharacterDescription,
      matchCharacterPersonality: matchCharacterPersonality,
      matchCharacterDepthPrompt: matchCharacterDepthPrompt,
      matchScenario: matchScenario,
      matchCreatorNotes: matchCreatorNotes,
      displayIndex: displayIndex,
      extensions: extensions ?? this.extensions,
      unknown: unknown,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'uid': uid,
        'key': key,
        'keysecondary': keySecondary,
        'comment': comment,
        'content': content,
        'constant': constant,
        'vectorized': vectorized,
        'selective': selective,
        'selectiveLogic': selectiveLogic.wireValue,
        'addMemo': true,
        'order': order,
        'position': position.wireValue,
        'disable': disable,
        'excludeRecursion': excludeRecursion,
        'preventRecursion': preventRecursion,
        'delayUntilRecursion': delayUntilRecursion,
        'probability': probability,
        'useProbability': useProbability,
        'depth': depth,
        'group': group,
        'groupOverride': groupOverride,
        'groupWeight': groupWeight,
        'scanDepth': scanDepth,
        'caseSensitive': caseSensitive,
        'matchWholeWords': matchWholeWords,
        'useGroupScoring': useGroupScoring,
        'automationId': automationId,
        'role': role.wireValue,
        'sticky': sticky,
        'cooldown': cooldown,
        'delay': delay,
        'matchPersonaDescription': matchPersonaDescription,
        'matchCharacterDescription': matchCharacterDescription,
        'matchCharacterPersonality': matchCharacterPersonality,
        'matchCharacterDepthPrompt': matchCharacterDepthPrompt,
        'matchScenario': matchScenario,
        'matchCreatorNotes': matchCreatorNotes,
        'displayIndex': displayIndex,
        'extensions': extensions,
        ...unknown,
      };

  static WorldInfoEntry fromJson(
    Map<String, Object?> json, {
    required int fallbackUid,
  }) {
    const known = <String>{
      'uid',
      'key',
      'keysecondary',
      'comment',
      'content',
      'constant',
      'vectorized',
      'selective',
      'selectiveLogic',
      'addMemo',
      'order',
      'position',
      'disable',
      'excludeRecursion',
      'preventRecursion',
      'delayUntilRecursion',
      'probability',
      'useProbability',
      'depth',
      'group',
      'groupOverride',
      'groupWeight',
      'scanDepth',
      'caseSensitive',
      'matchWholeWords',
      'useGroupScoring',
      'automationId',
      'role',
      'sticky',
      'cooldown',
      'delay',
      'matchPersonaDescription',
      'matchCharacterDescription',
      'matchCharacterPersonality',
      'matchCharacterDepthPrompt',
      'matchScenario',
      'matchCreatorNotes',
      'displayIndex',
      'extensions',
    };
    return WorldInfoEntry(
      uid: json['uid'] == null
          ? fallbackUid
          : _int(json['uid'], fallback: fallbackUid),
      key: _strList(json['key']),
      keySecondary: _strList(json['keysecondary']),
      comment: _str(json['comment']),
      content: _str(json['content']),
      constant: _bool(json['constant']),
      vectorized: _bool(json['vectorized']),
      selective: _bool(json['selective'], fallback: true),
      selectiveLogic: WorldInfoSelectiveLogic.fromWire(json['selectiveLogic']),
      order: json['order'] == null ? 100 : _int(json['order']),
      position: WorldInfoPosition.fromWire(json['position']),
      disable: _bool(json['disable']),
      excludeRecursion: _bool(json['excludeRecursion']),
      preventRecursion: _bool(json['preventRecursion']),
      delayUntilRecursion: _bool(json['delayUntilRecursion']),
      probability:
          json['probability'] == null ? 100 : _int(json['probability']),
      useProbability: _bool(json['useProbability'], fallback: true),
      depth: json['depth'] == null ? 4 : _int(json['depth']),
      group: _str(json['group']),
      groupOverride: _bool(json['groupOverride']),
      groupWeight:
          json['groupWeight'] == null ? 100 : _int(json['groupWeight']),
      scanDepth: _nullableInt(json['scanDepth']),
      caseSensitive: _nullableBool(json['caseSensitive']),
      matchWholeWords: _nullableBool(json['matchWholeWords']),
      useGroupScoring: _nullableBool(json['useGroupScoring']),
      automationId: _str(json['automationId']),
      role: WorldInfoRole.fromWire(json['role']),
      sticky: _int(json['sticky']),
      cooldown: _int(json['cooldown']),
      delay: _int(json['delay']),
      matchPersonaDescription: _bool(json['matchPersonaDescription']),
      matchCharacterDescription: _bool(json['matchCharacterDescription']),
      matchCharacterPersonality: _bool(json['matchCharacterPersonality']),
      matchCharacterDepthPrompt: _bool(json['matchCharacterDepthPrompt']),
      matchScenario: _bool(json['matchScenario']),
      matchCreatorNotes: _bool(json['matchCreatorNotes']),
      displayIndex: _int(json['displayIndex']),
      extensions: _asMap(json['extensions']),
      unknown: <String, Object?>{
        for (final entry in json.entries)
          if (!known.contains(entry.key)) entry.key: entry.value,
      },
    );
  }
}

/// A whole world info file.
class WorldInfoBook {
  const WorldInfoBook({required this.entries, this.name = ''});

  final List<WorldInfoEntry> entries;
  final String name;

  bool get isEmpty => entries.isEmpty;

  List<WorldInfoEntry> get enabledEntries =>
      entries.where((e) => e.enabled).toList(growable: false);

  /// Serialises back to the ST on-disk shape: `entries` as an object keyed by
  /// uid string, because that is what ST writes and what its loader expects.
  Map<String, Object?> toJson() => <String, Object?>{
        'entries': <String, Object?>{
          for (final entry in entries) entry.uid.toString(): entry.toJson(),
        },
        if (name.isNotEmpty) 'name': name,
      };

  /// Parses a world info file from decoded JSON.
  ///
  /// Accepts three real-world shapes:
  ///  * `{"entries": {"0": {...}, "1": {...}}}` — ST's own export
  ///  * `{"entries": [ {...}, {...} ]}` — hand-edited / converted files
  ///  * `{...}` bare map of uid → entry — some third-party dumps
  static WorldInfoBook fromJson(Map<String, Object?> json) {
    final raw = json['entries'];
    final entries = <WorldInfoEntry>[];
    final seenUids = <int>{};

    void addEntry(Map<String, Object?> map, int fallbackUid) {
      final entry = WorldInfoEntry.fromJson(map, fallbackUid: fallbackUid);
      // Re-key duplicates instead of dropping data.
      var uid = entry.uid;
      while (!seenUids.add(uid)) {
        uid++;
      }
      entries.add(uid == entry.uid ? entry : entry.copyWith(uid: uid));
    }

    if (raw is List) {
      for (var i = 0; i < raw.length; i++) {
        final item = raw[i];
        if (item is Map) addEntry(_asMap(item), i);
      }
    } else if (raw is Map) {
      var next = 0;
      for (final item in raw.values) {
        if (item is Map) {
          addEntry(_asMap(item), next);
          next++;
        }
      }
    } else {
      // Bare uid → entry map.
      final candidates = <MapEntry<String, Object?>>[
        for (final entry in json.entries)
          if (entry.value is Map)
            MapEntry<String, Object?>(entry.key, entry.value),
      ];
      var next = 0;
      for (final candidate in candidates) {
        final parsedUid = int.tryParse(candidate.key);
        addEntry(_asMap(candidate.value), parsedUid ?? next);
        next++;
      }
    }

    return WorldInfoBook(
      entries: entries,
      name: _str(json['name']),
    );
  }

  static WorldInfoBook fromBytes(Uint8List bytes) {
    if (looksLikePng(bytes)) {
      throw ArgumentError('world info files are JSON, not PNG');
    }
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      throw ArgumentError('world info JSON is not an object');
    }
    return fromJson(_asMap(decoded));
  }
}

// -----------------------------------------------------------------------------
// Coercion helpers, shared shape with the card parser.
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

bool? _nullableBool(Object? value) {
  if (value == null) return null;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final v = value.toLowerCase().trim();
    if (v == 'true' || v == '1') return true;
    if (v == 'false' || v == '0') return false;
  }
  return null;
}

int _int(Object? value, {int fallback = 0}) {
  if (value == null) return fallback;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  if (value is bool) return value ? 1 : 0;
  return fallback;
}

int? _nullableInt(Object? value) {
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim());
  return null;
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
