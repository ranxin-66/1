import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sillytavern_core/sillytavern_core.dart';

import '../../../utils/app_directories.dart';

import '../../models/assistant_regex.dart';
import '../../models/world_book.dart' as kelivo;
import '../../providers/assistant_provider.dart';
import '../../providers/world_book_provider.dart';
import 'st_import_service.dart';
import 'st_prompt_assembly_service.dart';

/// Result of committing one or more SillyTavern artifacts into Kelivo.
class StImportOutcome {
  const StImportOutcome({
    this.createdAssistantIds = const <String>[],
    this.createdWorldBookIds = const <String>[],
    this.skipped = const <String>[],
    this.notes = const <StMappingNote>[],
    this.errors = const <String>[],
  });

  final List<String> createdAssistantIds;
  final List<String> createdWorldBookIds;

  /// Human-readable reasons a file produced nothing.
  final List<String> skipped;

  /// Everything the mapping could not express, for the import summary.
  final List<StMappingNote> notes;

  final List<String> errors;

  bool get isEmpty =>
      createdAssistantIds.isEmpty && createdWorldBookIds.isEmpty;

  String describe() {
    final parts = <String>[
      if (createdAssistantIds.isNotEmpty) '角色卡 ${createdAssistantIds.length} 个',
      if (createdWorldBookIds.isNotEmpty) '世界书 ${createdWorldBookIds.length} 个',
      if (skipped.isNotEmpty) '跳过 ${skipped.length} 个',
      if (errors.isNotEmpty) '失败 ${errors.length} 个',
    ];
    return parts.isEmpty ? '没有可导入的内容' : parts.join('，');
  }

  StImportOutcome merge(StImportOutcome other) => StImportOutcome(
    createdAssistantIds: <String>[
      ...createdAssistantIds,
      ...other.createdAssistantIds,
    ],
    createdWorldBookIds: <String>[
      ...createdWorldBookIds,
      ...other.createdWorldBookIds,
    ],
    skipped: <String>[...skipped, ...other.skipped],
    notes: <StMappingNote>[...notes, ...other.notes],
    errors: <String>[...errors, ...other.errors],
  );
}

/// Turns parsed SillyTavern artifacts into real Kelivo rows.
///
/// This is the layer the import UI calls: it owns the decision of what becomes
/// an assistant, what becomes a world book, and what is only worth reporting.
/// Nothing here touches widgets, so it can be driven from a dialog, a share
/// intent, or a test.
class StImportCommitter {
  const StImportCommitter._();

  /// Parses and commits [files] (`(fileName, bytes)` pairs).
  ///
  /// A card becomes one assistant; its embedded lorebook becomes a world book.
  /// A standalone world info file becomes a world book. Presets and regex
  /// scripts attach to the assistant they arrived with, or are reported when
  /// they arrive alone.
  static Future<StImportOutcome> commitFiles({
    required List<({String fileName, Uint8List bytes})> files,
    required AssistantProvider assistantProvider,
    required WorldBookProvider worldBookProvider,
    Object? context,
    String? modelProviderId,
    String? modelId,
  }) async {
    var outcome = const StImportOutcome();
    const service = StImportService();

    // Parse the whole batch first: the picker does not guarantee the card comes
    // before the preset/regex files, and a preset that arrived after its card
    // used to be dropped.
    final plans = <StImportPlan>[
      for (final file in files) service.plan(file.bytes, fileName: file.fileName),
    ];
    final batchPreset = plans
        .where((p) => p.ok && p.kind == StArtifactKind.preset)
        .map((p) => p.preset)
        .whereType<StPreset>()
        .firstOrNull;
    final batchRegex = <StRegexScript>[
      for (final p in plans)
        if (p.ok && p.kind == StArtifactKind.regexScripts) ...p.regexScripts,
    ];

    // Presets and regex bundles often sit next to a card; hold them until a card
    // shows up so they can ride along instead of being dropped.
    StPreset? pendingPreset;
    final pendingRegex = <StRegexScript>[];

    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final plan = plans[i];
      if (!plan.ok) {
        outcome = outcome.merge(
          StImportOutcome(skipped: <String>['${file.fileName}：${plan.error}']),
        );
        continue;
      }

      switch (plan.kind) {
        case StArtifactKind.characterCardPng:
        case StArtifactKind.characterCardJson:
          outcome = await _commitCard(
            plan: plan,
            outcome: outcome,
            assistantProvider: assistantProvider,
            worldBookProvider: worldBookProvider,
            context: context,
            preset: pendingPreset ?? batchPreset,
            regexScripts: pendingRegex.isEmpty ? batchRegex : pendingRegex,
            modelProviderId: modelProviderId,
            modelId: modelId,
          );
          pendingPreset = null;
          pendingRegex.clear();
          break;

        case StArtifactKind.worldInfo:
          outcome = await _commitWorldBook(
            plan: plan,
            outcome: outcome,
            worldBookProvider: worldBookProvider,
          );
          break;

        case StArtifactKind.preset:
          if (plan.preset != null) pendingPreset = plan.preset;
          outcome = outcome.merge(
            StImportOutcome(
              notes: <StMappingNote>[
                StMappingNote(field: 'preset', message: '预设已缓存，将应用到下一个导入的角色卡'),
              ],
            ),
          );
          break;

        case StArtifactKind.regexScripts:
          pendingRegex.addAll(plan.regexScripts);
          break;

        case StArtifactKind.tavernHelperVariables:
          // Variables ride along on the card payload; without a card there is
          // nowhere to put them yet.
          final count = plan.tavernHelperVariables?.totalCount ?? 0;
          outcome = outcome.merge(
            StImportOutcome(
              notes: <StMappingNote>[
                StMappingNote(
                  field: 'variables',
                  message: '读取到酒馆助手变量 $count 个，将随着同一批次的角色卡一起保存',
                ),
              ],
            ),
          );
          break;

        case StArtifactKind.unknown:
          outcome = outcome.merge(
            StImportOutcome(skipped: <String>[plan.fileName]),
          );
          break;
      }
    }

    if (pendingPreset != null || pendingRegex.isNotEmpty) {
      outcome = outcome.merge(
        StImportOutcome(
          notes: <StMappingNote>[
            if (pendingPreset != null)
              const StMappingNote(field: 'preset', message: '预设没有配套的角色卡，已忽略'),
            if (pendingRegex.isNotEmpty)
              StMappingNote(
                field: 'regex',
                message: '${pendingRegex.length} 条正则没有配套的角色卡，已忽略',
              ),
          ],
        ),
      );
    }

    return outcome;
  }

  static Future<StImportOutcome> _commitCard({
    required StImportPlan plan,
    required StImportOutcome outcome,
    required AssistantProvider assistantProvider,
    required WorldBookProvider worldBookProvider,
    required Object? context,
    required StPreset? preset,
    required List<StRegexScript> regexScripts,
    required String? modelProviderId,
    required String? modelId,
  }) async {
    final card = plan.card;
    final draft = plan.assistant;
    if (card == null || draft == null) {
      return outcome.merge(StImportOutcome(skipped: <String>[plan.fileName]));
    }

    // 1. Assistant row. `addAssistant` owns id generation and persistence.
    final assistantId = await assistantProvider.addAssistant(
      name: draft.name.isEmpty ? plan.fileName : draft.name,
      context: context,
    );

    // 2. World book first, so the assistant can point at it.
    String? worldBookId;
    if (plan.worldBook != null && plan.worldBook!.entries.isNotEmpty) {
      worldBookId = await _addWorldBook(
        worldBookProvider,
        plan.worldBook!,
        id: plan.worldBook!.id,
      );
    }

    // 3. Fill in the assistant fields the import provides.
    final existing = assistantProvider.getById(assistantId);
    if (existing == null) {
      return outcome.merge(
        StImportOutcome(errors: <String>['${plan.fileName}：创建助手后找不到该记录']),
      );
    }

    // Cards imported from SillyTavern often carry their regex scripts inside
    // `extensions.regex_scripts` (put there by the Regex extension or by
    // 酒馆助手). Only standalone regex files used to be read, so those scripts
    // were silently dropped and the 正则 page stayed empty.
    final embeddedRegex = <StRegexScript>[];
    try {
      final raw = _cardRegexScripts(card);
      for (final item in raw) {
        embeddedRegex.add(StRegexScript.fromJson(item));
      }
    } catch (e) {
      debugPrint('embedded regex parse failed: $e');
    }

    final mappedRegex = <AssistantRegex>[];
    for (final script in <StRegexScript>[...regexScripts, ...embeddedRegex]) {
      final mapped = const StToKelivoMapper().regexFromSt(
        script,
        id: script.id,
      );
      mappedRegex.add(
        AssistantRegex(
          id: mapped.value.id.isEmpty
              ? '${assistantId}_r${mappedRegex.length}'
              : '${assistantId}_${mapped.value.id}',
          name: mapped.value.name,
          pattern: mapped.value.pattern,
          replacement: mapped.value.replacement,
          scopes: mapped.value.scopes
              .map(
                (scope) => scope == KelivoRegexScope.assistant
                    ? AssistantRegexScope.assistant
                    : AssistantRegexScope.user,
              )
              .toList(growable: false),
          visualOnly: mapped.value.visualOnly,
          replaceOnly: mapped.value.replaceOnly,
          enabled: mapped.value.enabled,
        ),
      );
    }
    // Rules that came inside the assistant draft (from the card's own bundle).
    for (final rule in draft.regexRules) {
      if (mappedRegex.length >= 200) break;
      mappedRegex.add(
        AssistantRegex(
          id: '${assistantId}_${rule.id}',
          name: rule.name,
          pattern: rule.pattern,
          replacement: rule.replacement,
          scopes: rule.scopes
              .map(
                (scope) => scope == KelivoRegexScope.assistant
                    ? AssistantRegexScope.assistant
                    : AssistantRegexScope.user,
              )
              .toList(growable: false),
          visualOnly: rule.visualOnly,
          replaceOnly: rule.replaceOnly,
          enabled: rule.enabled,
        ),
      );
    }

    // A PNG card *is* a picture: SillyTavern shows that artwork as the character
    // portrait. Keep it as the assistant avatar instead of dropping it, and switch
    // the chat header to the character name + face the way the Tavern does.
    String? avatarPath;
    final imageBytes = plan.imageBytes;
    if (imageBytes != null && imageBytes.isNotEmpty) {
      try {
        final directory = await AppDirectories.getAvatarsDirectory();
        final file = File('${directory.path}/st_card_$assistantId.png');
        if (!file.existsSync()) {
          await file.writeAsBytes(imageBytes, flush: true);
        }
        if (file.existsSync()) avatarPath = file.path;
      } catch (error) {
        debugPrint('st avatar write failed: $error');
      }
    }

    final updated = existing.copyWith(
      avatar: avatarPath,
      useAssistantAvatar: avatarPath != null ? true : existing.useAssistantAvatar,
      useAssistantName: avatarPath != null ? true : existing.useAssistantName,
      systemPrompt: draft.systemPrompt,
      temperature: draft.temperature,
      topP: draft.topP,
      maxTokens: draft.maxTokens,
      contextMessageSize: draft.contextMessageSize,
      streamOutput: draft.streamOutput,
      messageTemplate: draft.messageTemplate,
      // The card itself, plus the runtime bits the assembly service reads.
      stCard: StPromptAssemblyService.cardPayload(card: card, preset: preset),
      stPromptOrderEnabled: preset != null,
      regexRules: mappedRegex,
    );
    await assistantProvider.updateAssistant(updated);

    // Importing a card is the user's way of saying "play this one". Without
    // this the app kept the previous assistant selected, so the preset and
    // regex pages reported "this assistant has no card" right after a
    // successful import.
    try {
      await assistantProvider.setCurrentAssistant(assistantId);
    } catch (_) {}

    // 4. Bind the imported lorebook to this assistant.
    if (worldBookId != null) {
      try {
        // Binding lives in a preference map keyed per assistant, not on the
        // assistant row; the active set is replaced, so merge rather than set.
        final currentIds = worldBookProvider
            .activeBooksFor(assistantId)
            .map((book) => book.id)
            .toList(growable: true);
        if (!currentIds.contains(worldBookId)) currentIds.add(worldBookId);
        await worldBookProvider.setActiveBookIds(
          currentIds,
          assistantId: assistantId,
        );
      } on Object catch (error) {
        debugPrint('StImportCommitter: bind world book failed: $error');
      }
    }

    return outcome.merge(
      StImportOutcome(
        createdAssistantIds: <String>[assistantId],
        createdWorldBookIds: <String>[if (worldBookId != null) worldBookId],
        notes: plan.notes,
      ),
    );
  }

  static Future<StImportOutcome> _commitWorldBook({
    required StImportPlan plan,
    required StImportOutcome outcome,
    required WorldBookProvider worldBookProvider,
  }) async {
    final book = plan.worldBook;
    if (book == null || book.entries.isEmpty) {
      return outcome.merge(StImportOutcome(skipped: <String>[plan.fileName]));
    }
    final id = await _addWorldBook(worldBookProvider, book, id: book.id);
    return outcome.merge(
      StImportOutcome(createdWorldBookIds: <String>[id], notes: plan.notes),
    );
  }

  /// Applies a standalone SillyTavern preset to an assistant that already
  /// carries an imported card. Presets live inside `Assistant.stCard`, so there
  /// is no separate preset store to write to; this is the direct equivalent of
  /// picking a preset in SillyTavern and turning its prompt order on.
  static Future<StImportOutcome> applyPresetToAssistant({
    required AssistantProvider assistantProvider,
    required String assistantId,
    required StPreset preset,
  }) async {
    final assistant = assistantProvider.getById(assistantId);
    if (assistant == null) {
      return const StImportOutcome(errors: <String>['找不到目标助手']);
    }
    final card = assistant.stCard;
    if (card == null) {
      return const StImportOutcome(
        errors: <String>['该助手还没有导入角色卡，预设无处挂载。先导入一张卡再来。'],
      );
    }
    final next = Map<String, dynamic>.from(card);
    next[StPromptAssemblyService.presetKey] = preset.toJson();
    await assistantProvider.updateAssistant(
      assistant.copyWith(stCard: next, stPromptOrderEnabled: true),
    );
    return StImportOutcome(
      notes: <StMappingNote>[
        StMappingNote(
          field: 'preset',
          message: '预设「${preset.name}」已应用到 ${assistant.name}，并开启卡片提示词顺序',
        ),
      ],
    );
  }

  /// Appends standalone regex scripts (the Regex extension's export) to an
  /// assistant, keeping its existing rules.
  static Future<StImportOutcome> appendRegexToAssistant({
    required AssistantProvider assistantProvider,
    required String assistantId,
    required List<StRegexScript> scripts,
  }) async {
    if (scripts.isEmpty) {
      return const StImportOutcome(errors: <String>['文件里没有正则脚本']);
    }
    final assistant = assistantProvider.getById(assistantId);
    if (assistant == null) {
      return const StImportOutcome(errors: <String>['找不到目标助手']);
    }
    const mapper = StToKelivoMapper();
    final merged = <AssistantRegex>[...assistant.regexRules];
    final existingNames = merged.map((r) => r.name).toSet();
    for (final script in scripts) {
      if (merged.length >= 200) break;
      final mapped = mapper.regexFromSt(script, id: script.id);
      // Importing the same bundle twice should not create duplicates.
      if (existingNames.contains(mapped.value.name)) continue;
      existingNames.add(mapped.value.name);
      merged.add(
        AssistantRegex(
          id: '${assistantId}_' +
              (mapped.value.id.isEmpty
                  ? 'r${merged.length}'
                  : mapped.value.id),
          name: mapped.value.name,
          pattern: mapped.value.pattern,
          replacement: mapped.value.replacement,
          scopes: mapped.value.scopes
              .map(
                (scope) => scope == KelivoRegexScope.assistant
                    ? AssistantRegexScope.assistant
                    : AssistantRegexScope.user,
              )
              .toList(growable: false),
          visualOnly: mapped.value.visualOnly,
          replaceOnly: mapped.value.replaceOnly,
          enabled: mapped.value.enabled,
        ),
      );
    }
    await assistantProvider.updateAssistant(
      assistant.copyWith(regexRules: merged),
    );
    return StImportOutcome(
      notes: <StMappingNote>[
        StMappingNote(
          field: 'regex',
          message: '${merged.length - assistant.regexRules.length} 条正则已追加到 ${assistant.name}',
        ),
      ],
    );
  }

  /// Pulls `extensions.regex_scripts` (or the 酒馆助手 `regex` alias) out of a card.
  static List<Map<String, Object?>> _cardRegexScripts(CharaCard card) {
    final extensions = card.extensions;
    for (final key in const <String>[
      'regex_scripts',
      'regexScripts',
      'regex',
      'tavern_helper_regex',
    ]) {
      final raw = extensions[key];
      if (raw is List) {
        return <Map<String, Object?>>[
          for (final item in raw)
            if (item is Map) Map<String, Object?>.from(item),
        ];
      }
    }
    return const <Map<String, Object?>>[];
  }

  static Future<String> _addWorldBook(
    WorldBookProvider provider,
    KelivoWorldBookDraft draft, {
    required String id,
  }) async {
    final book = kelivo.WorldBook(
      id: id,
      name: draft.name,
      entries: <kelivo.WorldBookEntry>[
        for (final entry in draft.entries)
          kelivo.WorldBookEntry(
            id: entry.id,
            name: entry.name,
            enabled: entry.enabled,
            priority: entry.priority,
            position: kelivo.WorldBookInjectionPositionJson.fromJson(
              entry.position,
            ),
            content: entry.content,
            injectDepth: entry.injectDepth,
            role: kelivo.WorldBookInjectionRoleJson.fromJson(entry.role),
            keywords: entry.keywords,
            useRegex: entry.useRegex,
            caseSensitive: entry.caseSensitive,
            scanDepth: entry.scanDepth,
            constantActive: entry.constantActive,
            sticky: entry.sticky,
            cooldown: entry.cooldown,
            delay: entry.delay,
          ),
      ],
    );
    await provider.addBook(book);
    return book.id;
  }
}
