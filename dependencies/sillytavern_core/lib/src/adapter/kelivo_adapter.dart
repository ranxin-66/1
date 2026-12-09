/// Bridges SillyTavern artifacts onto Kelivo's data model.
///
/// Kelivo has no notion of a character card: an `Assistant` is
/// `{id, name, avatar, systemPrompt, temperature, topP, maxTokens,
/// contextMessageSize, presetMessages[], regexRules[]}` and nothing else
/// (verified in `lib/core/models/assistant.dart`; there is no `worldBookIds`
/// and no `tags` field — world-book binding lives in a separate preference map,
/// and tags are their own entity).
///
/// So the bridge has to make one design decision for the caller: **how a card's
/// `description` / `personality` / `scenario` become a single system prompt.**
/// That is [StToKelivoMapper.composeSystemPrompt], and it is deliberately
/// explicit and reversible rather than trying to hide the loss.
///
/// The mirror classes below carry the *same field names and types* as the
/// Kelivo models they target, so this file compiles and tests as pure Dart. The
/// glue in Kelivo is then a straight field-for-field copy, with no mapping logic
/// left in the Flutter layer.
library;

import '../card/chara_card.dart';
import '../preset/st_preset.dart';
import '../regex/st_regex_script.dart';
import '../worldinfo/character_book.dart' as card_book;
import '../worldinfo/world_info.dart';

// -----------------------------------------------------------------------------
// Mirrors of Kelivo's models
// -----------------------------------------------------------------------------

/// Mirrors `lib/core/models/preset_message.dart`.
class KelivoPresetMessage {
  const KelivoPresetMessage({required this.role, required this.content});

  /// `'user'` or `'assistant'`.
  final String role;
  final String content;

  Map<String, Object?> toJson() => <String, Object?>{
        'role': role,
        'content': content,
      };

  @override
  String toString() => 'KelivoPresetMessage($role, ${content.length} chars)';
}

/// Mirrors `enum AssistantRegexScope { user, assistant }`.
enum KelivoRegexScope {
  user('user'),
  assistant('assistant');

  const KelivoRegexScope(this.wireName);

  final String wireName;
}

/// Mirrors `lib/core/models/assistant_regex.dart`.
class KelivoAssistantRegex {
  const KelivoAssistantRegex({
    required this.id,
    required this.name,
    required this.pattern,
    required this.replacement,
    this.scopes = const <KelivoRegexScope>[],
    this.visualOnly = false,
    this.replaceOnly = false,
    this.enabled = true,
  });

  final String id;
  final String name;

  /// A bare Dart-compatible pattern — `/.../flags` must already be stripped.
  final String pattern;

  final String replacement;
  final List<KelivoRegexScope> scopes;
  final bool visualOnly;
  final bool replaceOnly;
  final bool enabled;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'pattern': pattern,
        'replacement': replacement,
        'scopes': scopes.map((s) => s.wireName).toList(growable: false),
        'visualOnly': visualOnly,
        'replaceOnly': replaceOnly,
        'enabled': enabled,
      };
}

/// Mirrors `lib/core/models/assistant.dart` for the fields ST can populate.
class KelivoAssistantDraft {
  const KelivoAssistantDraft({
    required this.id,
    required this.name,
    this.avatar,
    this.systemPrompt = '',
    this.temperature,
    this.topP,
    this.maxTokens,
    this.contextMessageSize = 64,
    this.streamOutput = true,
    this.messageTemplate = '{{ message }}',
    this.presetMessages = const <KelivoPresetMessage>[],
    this.regexRules = const <KelivoAssistantRegex>[],
  });

  final String id;
  final String name;
  final String? avatar;
  final String systemPrompt;
  final double? temperature;
  final double? topP;
  final int? maxTokens;
  final int contextMessageSize;
  final bool streamOutput;
  final String messageTemplate;
  final List<KelivoPresetMessage> presetMessages;
  final List<KelivoAssistantRegex> regexRules;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'avatar': avatar,
        'systemPrompt': systemPrompt,
        'temperature': temperature,
        'topP': topP,
        'maxTokens': maxTokens,
        'contextMessageSize': contextMessageSize,
        'streamOutput': streamOutput,
        'messageTemplate': messageTemplate,
        'presetMessages':
            presetMessages.map((m) => m.toJson()).toList(growable: false),
        'regexRules': regexRules.map((r) => r.toJson()).toList(growable: false),
      };
}

/// Mirrors `WorldBookEntry` in `lib/core/models/world_book.dart`.
class KelivoWorldBookEntry {
  const KelivoWorldBookEntry({
    required this.id,
    this.name = '',
    this.enabled = true,
    this.priority = 0,
    this.position = 'AFTER_SYSTEM_PROMPT',
    this.content = '',
    this.injectDepth = 4,
    this.role = 'USER',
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

  final String id;
  final String name;
  final bool enabled;

  /// Kelivo sorts descending; ST's `order` is ascending-insertion, so the mapper
  /// negates it (matching `world_book_import.dart`'s existing convention).
  final int priority;

  /// `BEFORE_SYSTEM_PROMPT` | `AFTER_SYSTEM_PROMPT` | `TOP_OF_CHAT` |
  /// `BOTTOM_OF_CHAT` | `AT_DEPTH`.
  final String position;

  final String content;
  final int injectDepth;

  /// `USER` | `ASSISTANT`. Kelivo has no `SYSTEM`, so ST's `system` role is
  /// downgraded to `USER` and reported.
  final String role;

  final List<String> keywords;
  final bool useRegex;
  final bool caseSensitive;
  final int scanDepth;
  final bool constantActive;
  final int sticky;
  final int cooldown;
  final int delay;

  /// Secondary keys + logic, probability, inclusion group and whole-word
  /// matching now survive the trip into Kelivo.
  final List<String> secondaryKeywords;
  final int selectiveLogic;
  final bool useProbability;
  final int probability;
  final String group;
  final int groupWeight;
  final bool groupOverride;
  final bool matchWholeWords;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'enabled': enabled,
        'priority': priority,
        'position': position,
        'content': content,
        'injectDepth': injectDepth,
        'role': role,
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
}

/// Mirrors the `WorldBook` wrapper Kelivo stores one row per book for.
class KelivoWorldBookDraft {
  const KelivoWorldBookDraft({
    required this.id,
    required this.name,
    this.entries = const <KelivoWorldBookEntry>[],
  });

  final String id;
  final String name;
  final List<KelivoWorldBookEntry> entries;

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'entries': entries.map((e) => e.toJson()).toList(growable: false),
      };
}

/// Anything the mapper could not express losslessly.
class StMappingNote {
  const StMappingNote({required this.field, required this.message});

  final String field;
  final String message;

  @override
  String toString() => '$field: $message';
}

/// The result of a mapping operation: what was produced, and what was lost.
class StMappingResult<T> {
  const StMappingResult(
      {required this.value, this.notes = const <StMappingNote>[]});

  final T value;
  final List<StMappingNote> notes;

  bool get isLossless => notes.isEmpty;
}

// -----------------------------------------------------------------------------
// Mapper
// -----------------------------------------------------------------------------

/// Converts SillyTavern data into Kelivo-shaped drafts.
class StToKelivoMapper {
  const StToKelivoMapper();

  /// Composes Kelivo's single `systemPrompt` out of the card fields Kelivo has
  /// no home for.
  ///
  /// The output uses labelled sections so the user can see the seams in the
  /// assistant editor and edit them. ST keeps these as separate prompt-manager
  /// blocks; Kelivo does not, so flattening is unavoidable — but flattening in a
  /// visible, ordered way beats silently dropping three fields.
  static String composeSystemPrompt(
    CharaCard card, {
    bool includeSystemPrompt = true,
    bool includeDescription = true,
    bool includePersonality = true,
    bool includeScenario = true,
  }) {
    final parts = <String>[];
    final own = card.systemPrompt.trim();
    if (includeSystemPrompt && own.isNotEmpty) parts.add(own);

    void section(String label, String body) {
      final trimmed = body.trim();
      if (trimmed.isEmpty) return;
      parts.add('### $label\n$trimmed');
    }

    if (includeDescription)
      section(card.name.isEmpty ? 'Description' : card.name, card.description);
    if (includePersonality) section('Personality', card.personality);
    if (includeScenario) section('Scenario', card.scenario);
    return parts.join('\n\n');
  }

  /// Builds an assistant draft from a card.
  ///
  /// [id] must be a Kelivo id (uuid v4); this mapper never invents ids so the
  /// caller keeps control of collision handling.
  StMappingResult<KelivoAssistantDraft> assistantFromCard(
    CharaCard card, {
    required String id,
    String? modelProvider,
    String? modelId,
    StPreset? preset,
    List<StRegexScript> regexScripts = const <StRegexScript>[],
    bool includeDescription = true,
    bool includePersonality = true,
    bool includeScenario = true,
    String Function(String)? idFactory,
  }) {
    final notes = <StMappingNote>[];

    final presetMessages = <KelivoPresetMessage>[
      if (card.firstMes.trim().isNotEmpty)
        KelivoPresetMessage(role: 'assistant', content: card.firstMes),
      for (final greeting in card.alternateGreetings)
        if (greeting.trim().isNotEmpty)
          KelivoPresetMessage(role: 'assistant', content: greeting),
    ];

    if (card.mesExample.trim().isNotEmpty) {
      notes.add(
        const StMappingNote(
          field: 'mes_example',
          message:
              'dialogue examples have no Kelivo field; they are kept in the '
              'import report and can be pasted into presetMessages by hand',
        ),
      );
    }
    if (card.postHistoryInstructions.trim().isNotEmpty) {
      notes.add(
        const StMappingNote(
          field: 'post_history_instructions',
          message:
              'no dedicated field; append it to systemPrompt or to a trailing '
              'presetMessage if the model needs it after the history',
        ),
      );
    }
    if (card.creatorNotes.trim().isNotEmpty) {
      notes.add(
        const StMappingNote(
          field: 'creator_notes',
          message: 'imported into the report only — never sent to the model',
        ),
      );
    }
    if (card.groupOnlyGreetings.isNotEmpty) {
      notes.add(
        StMappingNote(
          field: 'group_only_greetings',
          message:
              '${card.groupOnlyGreetings.length} group-only greeting(s) dropped: '
              'Kelivo has no group chats',
        ),
      );
    }
    if (card.tags.isNotEmpty) {
      notes.add(
        StMappingNote(
          field: 'tags',
          message:
              '${card.tags.length} tag(s) dropped: Kelivo tags are separate rows '
              'and must be created through AssistantTagStore',
        ),
      );
    }

    final regexRules = <KelivoAssistantRegex>[];
    for (var i = 0; i < regexScripts.length; i++) {
      final mapped = regexFromSt(
        regexScripts[i],
        id: idFactory?.call('${id}_regex_$i') ?? '${id}_regex_$i',
      );
      regexRules.add(mapped.value);
      notes.addAll(mapped.notes);
    }

    return StMappingResult<KelivoAssistantDraft>(
      value: KelivoAssistantDraft(
        id: id,
        name: card.name,
        systemPrompt: composeSystemPrompt(
          card,
          includeDescription: includeDescription,
          includePersonality: includePersonality,
          includeScenario: includeScenario,
        ),
        temperature: preset?.temperature.toDouble(),
        topP: preset?.topP.toDouble(),
        maxTokens: preset?.openaiMaxTokens,
        contextMessageSize:
            preset == null ? 64 : preset.openaiMaxContext.clamp(1, 4096),
        streamOutput: preset?.streamOpenai ?? true,
        presetMessages: presetMessages,
        regexRules: regexRules,
      ),
      notes: notes,
    );
  }

  /// Converts a card-embedded lorebook into a Kelivo world book.
  StMappingResult<KelivoWorldBookDraft> worldBookFromCard(
    card_book.CharacterBook book, {
    required String id,
    String? name,
  }) {
    final notes = <StMappingNote>[];
    final entries = <KelivoWorldBookEntry>[];
    for (var i = 0; i < book.entries.length; i++) {
      final entry = book.entries[i];
      final mapped = _entryFromCardEntry(entry, index: i);
      entries.add(mapped.value);
      notes.addAll(mapped.notes);
    }
    if (book.recursiveScanning) {
      notes.add(
        const StMappingNote(
          field: 'character_book.recursive_scanning',
          message: 'Kelivo has no recursive scanning; entries run one pass',
        ),
      );
    }
    return StMappingResult<KelivoWorldBookDraft>(
      value: KelivoWorldBookDraft(
        id: id,
        name: name ?? (book.name.isEmpty ? 'Imported lorebook' : book.name),
        entries: entries,
      ),
      notes: notes,
    );
  }

  /// Converts a standalone ST World Info file into a Kelivo world book.
  ///
  /// This is the richer of the two shapes, so most ST fields survive. The ones
  /// Kelivo's model genuinely lacks are reported rather than silently dropped.
  StMappingResult<KelivoWorldBookDraft> worldBookFromSt(
    WorldInfoBook book, {
    required String id,
    String? name,
  }) {
    final notes = <StMappingNote>[];
    final entries = <KelivoWorldBookEntry>[];
    for (var i = 0; i < book.entries.length; i++) {
      final entry = book.entries[i];
      entries.add(_entryFromStEntry(entry, index: i, notes: notes));
    }
    return StMappingResult<KelivoWorldBookDraft>(
      value: KelivoWorldBookDraft(
        id: id,
        name: name ?? (book.name.isEmpty ? 'Imported world info' : book.name),
        entries: entries,
      ),
      notes: notes,
    );
  }

  /// Maps one ST regex script onto a Kelivo `AssistantRegex`.
  StMappingResult<KelivoAssistantRegex> regexFromSt(
    StRegexScript script, {
    required String id,
  }) {
    final notes = <StMappingNote>[];
    final parsed = script.pattern;

    // Kelivo compiles `pattern` directly with `RegExp(pattern)`, so the JS
    // literal's delimiters and flags must be resolved here, not there.
    var pattern = translateJsPatternToDart(parsed.pattern);
    if (parsed.caseInsensitive) pattern = '(?i:$pattern)';
    if (parsed.multiline) pattern = '(?m:$pattern)';
    if (parsed.dotAll) pattern = '(?s:$pattern)';

    final scopes = <KelivoRegexScope>[];
    for (final placement in script.placements) {
      switch (placement) {
        case RegexPlacement.userInput:
          scopes.add(KelivoRegexScope.user);
        case RegexPlacement.aiOutput:
          scopes.add(KelivoRegexScope.assistant);
        case RegexPlacement.mdDisplay:
        case RegexPlacement.slashCommand:
        case RegexPlacement.worldInfo:
        case RegexPlacement.reasoning:
          notes.add(
            StMappingNote(
              field: 'placement',
              message:
                  'placement ${placement.name} has no Kelivo equivalent and is '
                  'dropped from "${script.scriptName}"',
            ),
          );
      }
    }
    if (scopes.isEmpty) {
      // ST's default when placement is empty: both directions.
      scopes.addAll(<KelivoRegexScope>[
        KelivoRegexScope.user,
        KelivoRegexScope.assistant,
      ]);
    }

    if (script.minDepth != null || script.maxDepth != null) {
      notes.add(
        StMappingNote(
          field: 'depth',
          message:
              'minDepth/maxDepth on "${script.scriptName}" cannot be expressed; '
              'Kelivo applies the rule at every depth',
        ),
      );
    }
    if (script.trimStrings.isNotEmpty) {
      notes.add(
        StMappingNote(
          field: 'trimStrings',
          message:
              'trimStrings on "${script.scriptName}" is baked into the pattern '
              'as an anchored alternation',
        ),
      );
      pattern = _foldTrimStrings(pattern, script.trimStrings);
    }

    return StMappingResult<KelivoAssistantRegex>(
      value: KelivoAssistantRegex(
        id: id,
        name: script.scriptName.isEmpty ? 'Imported rule' : script.scriptName,
        pattern: pattern,
        replacement: script.replaceString,
        scopes: scopes,
        visualOnly: script.promptOnly,
        replaceOnly: script.markdownOnly,
        enabled: script.enabled,
      ),
      notes: notes,
    );
  }

  // ---------------------------------------------------------------------------

  StMappingResult<KelivoWorldBookEntry> _entryFromCardEntry(
    card_book.CharacterBookEntry entry, {
    required int index,
  }) {
    final notes = <StMappingNote>[];
    final position = switch (entry.position) {
      card_book.CharacterBookPosition.beforeChar => 'BEFORE_SYSTEM_PROMPT',
      card_book.CharacterBookPosition.beforeScenario => 'BEFORE_SYSTEM_PROMPT',
      card_book.CharacterBookPosition.beforeExample => 'TOP_OF_CHAT',
      card_book.CharacterBookPosition.afterExample => 'BOTTOM_OF_CHAT',
      card_book.CharacterBookPosition.afterScenario => 'AFTER_SYSTEM_PROMPT',
      card_book.CharacterBookPosition.afterChar => 'AFTER_SYSTEM_PROMPT',
    };
    // CCv2 keeps the SillyTavern-only knobs inside `extensions`; read them so a
    // card's embedded lorebook behaves like the standalone file it came from.
    final ext = entry.extensions;
    int extInt(String key, int fallback) {
      final value = ext[key];
      if (value is int) return value;
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value) ?? fallback;
      return fallback;
    }

    bool extBool(String key, bool fallback) {
      final value = ext[key];
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) return value.toLowerCase() == 'true';
      return fallback;
    }

    final selectiveLogic = switch (extInt('selectiveLogic', 0)) {
      1 => 1,
      2 => 2,
      3 => 3,
      _ => 0,
    };
    final roleValue = extInt('role', 0);

    return StMappingResult<KelivoWorldBookEntry>(
      value: KelivoWorldBookEntry(
        id: 'card_entry_$index',
        name: entry.name.isEmpty ? entry.comment : entry.name,
        enabled: entry.enabled,
        priority: -entry.insertionOrder,
        position: position,
        content: entry.content,
        injectDepth: extInt('depth', 4),
        role: roleValue == 2 ? 'ASSISTANT' : 'USER',
        keywords: entry.keys,
        constantActive: entry.constant,
        caseSensitive: entry.caseSensitive,
        sticky: extInt('sticky', 0),
        cooldown: extInt('cooldown', 0),
        delay: extInt('delay', 0),
        secondaryKeywords: entry.secondaryKeys,
        selectiveLogic: selectiveLogic,
        useProbability: extBool('useProbability', true),
        probability: extInt('probability', 100).clamp(0, 100),
        group: (ext['group'] ?? '').toString(),
        groupWeight: extInt('group_weight', 100).clamp(0, 10000),
        groupOverride: extBool('group_override', false),
        matchWholeWords: extBool('match_whole_words', false),
      ),
      notes: notes,
    );
  }

  KelivoWorldBookEntry _entryFromStEntry(
    WorldInfoEntry entry, {
    required int index,
    required List<StMappingNote> notes,
  }) {
    final position = switch (entry.position) {
      WorldInfoPosition.before => 'BEFORE_SYSTEM_PROMPT',
      WorldInfoPosition.after => 'AFTER_SYSTEM_PROMPT',
      WorldInfoPosition.anTop => 'TOP_OF_CHAT',
      WorldInfoPosition.anBottom => 'BOTTOM_OF_CHAT',
      WorldInfoPosition.atDepth => 'AT_DEPTH',
      WorldInfoPosition.emTop => 'TOP_OF_CHAT',
      WorldInfoPosition.emBottom => 'BOTTOM_OF_CHAT',
    };

    var role = 'USER';
    if (entry.role == WorldInfoRole.assistant) {
      role = 'ASSISTANT';
    } else if (entry.role == WorldInfoRole.system) {
      notes.add(
        StMappingNote(
          field: 'role',
          message:
              'entry "${entry.comment}" wants role=system; Kelivo injects as '
              'USER instead',
        ),
      );
    }

    // Secondary keys, probability, inclusion groups and whole-word matching are
    // carried through the model now, so they no longer need a lossy note.
    final selectiveLogic = switch (entry.selectiveLogic) {
      WorldInfoSelectiveLogic.andAny => 0,
      WorldInfoSelectiveLogic.notAll => 1,
      WorldInfoSelectiveLogic.notAny => 2,
      WorldInfoSelectiveLogic.andAll => 3,
    };

    return KelivoWorldBookEntry(
      id: 'st_${entry.uid}_$index',
      name: entry.comment.isEmpty
          ? (entry.key.isEmpty ? 'Entry ${entry.uid}' : entry.key.first)
          : entry.comment,
      enabled: entry.enabled,
      priority: -entry.order,
      position: position,
      content: entry.content,
      injectDepth: entry.depth,
      role: role,
      keywords: entry.key,
      useRegex: false,
      caseSensitive: entry.caseSensitive ?? false,
      scanDepth: entry.scanDepth ?? 4,
      constantActive: entry.constant,
      sticky: entry.sticky,
      cooldown: entry.cooldown,
      delay: entry.delay,
      secondaryKeywords: entry.keySecondary,
      selectiveLogic: selectiveLogic,
      useProbability: entry.useProbability,
      probability: entry.probability.clamp(0, 100),
      group: entry.group,
      groupWeight: entry.groupWeight.clamp(0, 10000),
      groupOverride: entry.groupOverride,
      matchWholeWords: entry.matchWholeWords ?? false,
    );
  }

  /// Folds ST's `trimStrings` (trimmed from both ends before matching) into the
  /// pattern, because Kelivo has no trim hook.
  static String _foldTrimStrings(String pattern, List<String> trimStrings) {
    final literals = trimStrings
        .where((s) => s.isNotEmpty)
        .map(RegExp.escape)
        .toList(growable: false);
    if (literals.isEmpty) return pattern;
    final alternation = literals.join('|');
    return '^(?:$alternation)*($pattern)(?:$alternation)*\$';
  }
}
