/// SillyTavern generation presets, as stored in `default/content/presets/openai/*.json`
/// and in a user's `settings.json`.
///
/// A preset is really three things in one file:
///  1. sampler/limit numbers passed to the provider,
///  2. a `prompts[]` table of editable prompt blocks (the Prompt Manager),
///  3. a `prompt_order[]` list saying which blocks exist and in what order,
///     keyed by `character_id` (100000 = the default/global layout).
///
/// Field names are taken from a real ST 1.19.1 preset; see
/// `test/fixtures/st_openai_default.json`.
library;

import 'dart:convert';

/// One row of the Prompt Manager: an editable prompt block.
class StPromptEntry {
  const StPromptEntry({
    required this.identifier,
    this.name = '',
    this.content = '',
    this.role = 'system',
    this.systemPrompt = true,
    this.marker = false,
    this.injectionPosition = 0,
    this.injectionDepth = 4,
    this.injectionOrder = 100,
    this.forbidOverrides = false,
    this.unknown = const <String, Object?>{},
  });

  /// Stable id used by `prompt_order` to reference this block.
  /// Built-ins: `main`, `nsfw`, `jailbreak`, `worldInfoBefore`, `worldInfoAfter`,
  /// `charDescription`, `charPersonality`, `scenario`, `personaDescription`,
  /// `dialogueExamples`, `chatHistory`, `enhanceDefinitions`.
  final String identifier;

  final String name;

  /// The editable text. Markers ignore this.
  final String content;

  /// `system` | `user` | `assistant`.
  final String role;

  /// Whether ST shows this block in the "system prompt" group of the UI.
  final bool systemPrompt;

  /// True for placeholders that are filled from chat/card state rather than
  /// from [content].
  final bool marker;

  /// 0 = relative (ordered), 1 = in-chat at [injectionDepth].
  final int injectionPosition;
  final int injectionDepth;
  final int injectionOrder;

  final bool forbidOverrides;
  final Map<String, Object?> unknown;

  bool get isInChat => injectionPosition == 1;

  Map<String, Object?> toJson() => <String, Object?>{
        'identifier': identifier,
        'name': name,
        'content': content,
        'role': role,
        'system_prompt': systemPrompt,
        if (marker) 'marker': true,
        if (isInChat) ...<String, Object?>{
          'injection_position': injectionPosition,
          'injection_depth': injectionDepth,
          'injection_order': injectionOrder,
        },
        if (forbidOverrides) 'forbid_overrides': true,
        ...unknown,
      };

  static StPromptEntry fromJson(Map<String, Object?> json) {
    const known = <String>{
      'identifier',
      'name',
      'content',
      'role',
      'system_prompt',
      'marker',
      'injection_position',
      'injection_depth',
      'injection_order',
      'forbid_overrides',
    };
    return StPromptEntry(
      identifier: (json['identifier'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
      role: (json['role'] ?? 'system').toString(),
      systemPrompt: _bool(json['system_prompt'], fallback: true),
      marker: _bool(json['marker']),
      injectionPosition: _int(json['injection_position']),
      injectionDepth:
          json['injection_depth'] == null ? 4 : _int(json['injection_depth']),
      injectionOrder:
          json['injection_order'] == null ? 100 : _int(json['injection_order']),
      forbidOverrides: _bool(json['forbid_overrides']),
      unknown: <String, Object?>{
        for (final entry in json.entries)
          if (!known.contains(entry.key)) entry.key: entry.value,
      },
    );
  }
}

/// One slot in a prompt order: which block, and whether it is switched on.
class StPromptOrderItem {
  const StPromptOrderItem({required this.identifier, this.enabled = true});

  final String identifier;
  final bool enabled;

  Map<String, Object?> toJson() => <String, Object?>{
        'identifier': identifier,
        'enabled': enabled,
      };

  static StPromptOrderItem fromJson(Map<String, Object?> json) =>
      StPromptOrderItem(
        identifier: (json['identifier'] ?? '').toString(),
        enabled: _bool(json['enabled'], fallback: true),
      );
}

/// The `character_id` ST uses for the global/default prompt order.
const int stDefaultPromptOrderId = 100000;

/// A generation preset.
class StPreset {
  const StPreset({
    this.name = '',
    this.temperature = 1,
    this.frequencyPenalty = 0,
    this.presencePenalty = 0,
    this.topP = 1,
    this.topK = 0,
    this.topA = 0,
    this.minP = 0,
    this.repetitionPenalty = 1,
    this.openaiMaxContext = 4095,
    this.openaiMaxTokens = 300,
    this.maxContextUnlocked = false,
    this.streamOpenai = true,
    this.namesBehavior = 0,
    this.squashSystemMessages = false,
    this.useSysprompt = false,
    this.seed = -1,
    this.n = 1,
    this.wiFormat = '{0}',
    this.scenarioFormat = '{{scenario}}',
    this.personalityFormat = '{{personality}}',
    this.impersonationPrompt = '',
    this.newChatPrompt = '[Start a new Chat]',
    this.newGroupChatPrompt =
        '[Start a new group chat. Group members: {{group}}]',
    this.newExampleChatPrompt = '[Example Chat]',
    this.continueNudgePrompt = '',
    this.groupNudgePrompt = '',
    this.assistantPrefill = '',
    this.assistantImpersonation = '',
    this.continuePrefill = false,
    this.continuePostfix = ' ',
    this.chatCompletionSource = '',
    this.model = '',
    this.prompts = const <StPromptEntry>[],
    this.promptOrder = const <int, List<StPromptOrderItem>>{},
    this.unknown = const <String, Object?>{},
  });

  final String name;

  // Samplers
  final num temperature;
  final num frequencyPenalty;
  final num presencePenalty;
  final num topP;
  final num topK;
  final num topA;
  final num minP;
  final num repetitionPenalty;

  // Limits
  final int openaiMaxContext;
  final int openaiMaxTokens;
  final bool maxContextUnlocked;

  final bool streamOpenai;
  final int namesBehavior;
  final bool squashSystemMessages;
  final bool useSysprompt;
  final int seed;
  final int n;

  // Formats applied when composing the character block.
  final String wiFormat;
  final String scenarioFormat;
  final String personalityFormat;

  // Nudges and prefill
  final String impersonationPrompt;
  final String newChatPrompt;
  final String newGroupChatPrompt;
  final String newExampleChatPrompt;
  final String continueNudgePrompt;
  final String groupNudgePrompt;
  final String assistantPrefill;
  final String assistantImpersonation;
  final bool continuePrefill;
  final String continuePostfix;

  final String chatCompletionSource;
  final String model;

  final List<StPromptEntry> prompts;

  /// `character_id` → ordered slots. ST ships 100000 (default) and
  /// 100001 (group chat) layouts.
  final Map<int, List<StPromptOrderItem>> promptOrder;

  final Map<String, Object?> unknown;

  int get maxPromptTokens =>
      (openaiMaxContext - openaiMaxTokens).clamp(0, openaiMaxContext);

  /// Looks up a prompt block by identifier.
  StPromptEntry? promptByIdentifier(String identifier) {
    for (final prompt in prompts) {
      if (prompt.identifier == identifier) return prompt;
    }
    return null;
  }

  /// The order to use for [characterId], falling back to the default layout,
  /// then to the only layout present.
  List<StPromptOrderItem> orderFor({int characterId = stDefaultPromptOrderId}) {
    final exact = promptOrder[characterId];
    if (exact != null && exact.isNotEmpty) return exact;
    final fallback = promptOrder[stDefaultPromptOrderId];
    if (fallback != null && fallback.isNotEmpty) return fallback;
    if (promptOrder.length == 1) return promptOrder.values.first;
    return const <StPromptOrderItem>[];
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'temperature': temperature,
        'frequency_penalty': frequencyPenalty,
        'presence_penalty': presencePenalty,
        'top_p': topP,
        'top_k': topK,
        'top_a': topA,
        'min_p': minP,
        'repetition_penalty': repetitionPenalty,
        'openai_max_context': openaiMaxContext,
        'openai_max_tokens': openaiMaxTokens,
        'max_context_unlocked': maxContextUnlocked,
        'stream_openai': streamOpenai,
        'names_behavior': namesBehavior,
        'squash_system_messages': squashSystemMessages,
        'use_sysprompt': useSysprompt,
        'seed': seed,
        'n': n,
        'wi_format': wiFormat,
        'scenario_format': scenarioFormat,
        'personality_format': personalityFormat,
        'impersonation_prompt': impersonationPrompt,
        'new_chat_prompt': newChatPrompt,
        'new_group_chat_prompt': newGroupChatPrompt,
        'new_example_chat_prompt': newExampleChatPrompt,
        'continue_nudge_prompt': continueNudgePrompt,
        'group_nudge_prompt': groupNudgePrompt,
        'assistant_prefill': assistantPrefill,
        'assistant_impersonation': assistantImpersonation,
        'continue_prefill': continuePrefill,
        'continue_postfix': continuePostfix,
        'chat_completion_source': chatCompletionSource,
        'prompts': prompts.map((p) => p.toJson()).toList(growable: false),
        // ST stores prompt_order as a LIST of {character_id, order} groups.
        'prompt_order': promptOrder.entries
            .map(
              (entry) => <String, Object?>{
                'character_id': entry.key,
                'order':
                    entry.value.map((i) => i.toJson()).toList(growable: false),
              },
            )
            .toList(growable: false),
        ...unknown,
      };

  /// Parses one preset file. [name] is the preset's display name, which ST keeps
  /// in the file name rather than in the JSON body.
  static StPreset fromJson(Map<String, Object?> json, {String name = ''}) {
    const known = <String>{
      'temperature',
      'frequency_penalty',
      'presence_penalty',
      'top_p',
      'top_k',
      'top_a',
      'min_p',
      'repetition_penalty',
      'openai_max_context',
      'openai_max_tokens',
      'max_context_unlocked',
      'stream_openai',
      'names_behavior',
      'squash_system_messages',
      'use_sysprompt',
      'seed',
      'n',
      'wi_format',
      'scenario_format',
      'personality_format',
      'impersonation_prompt',
      'new_chat_prompt',
      'new_group_chat_prompt',
      'new_example_chat_prompt',
      'continue_nudge_prompt',
      'group_nudge_prompt',
      'assistant_prefill',
      'assistant_impersonation',
      'continue_prefill',
      'continue_postfix',
      'chat_completion_source',
      'prompts',
      'prompt_order',
    };

    final prompts = <StPromptEntry>[];
    final rawPrompts = json['prompts'];
    if (rawPrompts is List) {
      for (final item in rawPrompts) {
        if (item is Map) prompts.add(StPromptEntry.fromJson(_asMap(item)));
      }
    }

    final promptOrder = <int, List<StPromptOrderItem>>{};
    final rawOrder = json['prompt_order'];
    if (rawOrder is List) {
      for (final group in rawOrder) {
        if (group is! Map) continue;
        final mapped = _asMap(group);
        final id =
            _int(mapped['character_id'], fallback: stDefaultPromptOrderId);
        final items = <StPromptOrderItem>[];
        final rawItems = mapped['order'];
        if (rawItems is List) {
          for (final slot in rawItems) {
            if (slot is Map)
              items.add(StPromptOrderItem.fromJson(_asMap(slot)));
          }
        }
        promptOrder[id] = items;
      }
    }

    return StPreset(
      name: name,
      temperature: _num(json['temperature'], fallback: 1),
      frequencyPenalty: _num(json['frequency_penalty']),
      presencePenalty: _num(json['presence_penalty']),
      topP: _num(json['top_p'], fallback: 1),
      topK: _num(json['top_k']),
      topA: _num(json['top_a']),
      minP: _num(json['min_p']),
      repetitionPenalty: _num(json['repetition_penalty'], fallback: 1),
      openaiMaxContext: _int(json['openai_max_context'], fallback: 4095),
      openaiMaxTokens: _int(json['openai_max_tokens'], fallback: 300),
      maxContextUnlocked: _bool(json['max_context_unlocked']),
      streamOpenai: _bool(json['stream_openai'], fallback: true),
      namesBehavior: _int(json['names_behavior']),
      squashSystemMessages: _bool(json['squash_system_messages']),
      useSysprompt: _bool(json['use_sysprompt']),
      seed: json['seed'] == null ? -1 : _int(json['seed'], fallback: -1),
      n: json['n'] == null ? 1 : _int(json['n'], fallback: 1),
      wiFormat: (json['wi_format'] ?? '{0}').toString(),
      scenarioFormat: (json['scenario_format'] ?? '{{scenario}}').toString(),
      personalityFormat:
          (json['personality_format'] ?? '{{personality}}').toString(),
      impersonationPrompt: (json['impersonation_prompt'] ?? '').toString(),
      newChatPrompt: (json['new_chat_prompt'] ?? '').toString(),
      newGroupChatPrompt: (json['new_group_chat_prompt'] ?? '').toString(),
      newExampleChatPrompt: (json['new_example_chat_prompt'] ?? '').toString(),
      continueNudgePrompt: (json['continue_nudge_prompt'] ?? '').toString(),
      groupNudgePrompt: (json['group_nudge_prompt'] ?? '').toString(),
      assistantPrefill: (json['assistant_prefill'] ?? '').toString(),
      assistantImpersonation:
          (json['assistant_impersonation'] ?? '').toString(),
      continuePrefill: _bool(json['continue_prefill']),
      continuePostfix: (json['continue_postfix'] ?? ' ').toString(),
      chatCompletionSource: (json['chat_completion_source'] ?? '').toString(),
      model: (json['openai_model'] ?? json['claude_model'] ?? '').toString(),
      prompts: prompts,
      promptOrder: promptOrder,
      unknown: <String, Object?>{
        for (final entry in json.entries)
          if (!known.contains(entry.key)) entry.key: entry.value,
      },
    );
  }

  StPreset copyWith({
    int? openaiMaxContext,
    int? openaiMaxTokens,
    List<StPromptEntry>? prompts,
    Map<int, List<StPromptOrderItem>>? promptOrder,
  }) {
    return StPreset(
      name: name,
      temperature: temperature,
      frequencyPenalty: frequencyPenalty,
      presencePenalty: presencePenalty,
      topP: topP,
      topK: topK,
      topA: topA,
      minP: minP,
      repetitionPenalty: repetitionPenalty,
      openaiMaxContext: openaiMaxContext ?? this.openaiMaxContext,
      openaiMaxTokens: openaiMaxTokens ?? this.openaiMaxTokens,
      maxContextUnlocked: maxContextUnlocked,
      streamOpenai: streamOpenai,
      namesBehavior: namesBehavior,
      squashSystemMessages: squashSystemMessages,
      useSysprompt: useSysprompt,
      seed: seed,
      n: n,
      wiFormat: wiFormat,
      scenarioFormat: scenarioFormat,
      personalityFormat: personalityFormat,
      impersonationPrompt: impersonationPrompt,
      newChatPrompt: newChatPrompt,
      newGroupChatPrompt: newGroupChatPrompt,
      newExampleChatPrompt: newExampleChatPrompt,
      continueNudgePrompt: continueNudgePrompt,
      groupNudgePrompt: groupNudgePrompt,
      assistantPrefill: assistantPrefill,
      assistantImpersonation: assistantImpersonation,
      continuePrefill: continuePrefill,
      continuePostfix: continuePostfix,
      chatCompletionSource: chatCompletionSource,
      model: model,
      prompts: prompts ?? this.prompts,
      promptOrder: promptOrder ?? this.promptOrder,
      unknown: unknown,
    );
  }
}

// -----------------------------------------------------------------------------

bool _bool(Object? value, {bool fallback = false}) {
  if (value == null) return fallback;
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    final v = value.toLowerCase().trim();
    if (v == 'true' || v == '1') return true;
    if (v == 'false' || v == '0') return false;
  }
  return fallback;
}

int _int(Object? value, {int fallback = 0}) {
  if (value == null) return fallback;
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? fallback;
  return fallback;
}

num _num(Object? value, {num fallback = 0}) {
  if (value == null) return fallback;
  if (value is num) return value;
  if (value is String) return num.tryParse(value.trim()) ?? fallback;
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

/// Reads a preset JSON string; the display name comes from the caller because
/// ST stores it as the file name.
StPreset decodePreset(String source, {String name = ''}) {
  final decoded = jsonDecode(source);
  if (decoded is! Map) return StPreset(name: name);
  return StPreset.fromJson(
    <String, Object?>{
      for (final entry in decoded.entries) entry.key.toString(): entry.value,
    },
    name: name,
  );
}
