/// SillyTavern's prompt assembly, re-implemented for Kelivo.
///
/// ST's Chat Completion pipeline is: take the ordered list of blocks from the
/// preset's `prompt_order`, fill every `marker` from live state (character card,
/// world info, chat history), expand `{{macros}}` everywhere, then walk the list
/// once — appending each populated block as a message — splicing the chat
/// history in where the `chatHistory` marker sits.
///
/// This class reproduces that walk. It deliberately does **not** reproduce ST's
/// provider-specific transforms (Claude prefill, Gemini contents, logit bias,
/// names behaviour), which belong to Kelivo's own provider layer.
library;

import '../card/chara_card.dart';
import '../macro/macro_engine.dart';
import '../preset/st_preset.dart';
import '../plugin/tavern_helper.dart';
import '../regex/st_regex_script.dart';
import '../template/ejs_template.dart';

/// A message in the assembled prompt.
class StPromptMessage {
  const StPromptMessage({required this.role, required this.content});

  /// `system` | `user` | `assistant`.
  final String role;
  final String content;

  StPromptMessage copyWith({String? role, String? content}) => StPromptMessage(
      role: role ?? this.role, content: content ?? this.content);

  Map<String, Object?> toJson() => <String, Object?>{
        'role': role,
        'content': content,
      };

  @override
  String toString() => '$role: $content';
}

/// One chat turn handed to the pipeline.
class StHistoryMessage {
  const StHistoryMessage({
    required this.role,
    required this.content,
    this.isSystem = false,
    this.depth = 0,
  });

  final String role;
  final String content;
  final bool isSystem;

  /// Distance from the end of the chat; 0 is the newest message. Drives
  /// regex `minDepth`/`maxDepth` filtering.
  final int depth;
}

/// Everything the pipeline needs from the running app.
class StPromptInputs {
  const StPromptInputs({
    this.card,
    this.userName = 'User',
    this.persona = '',
    this.history = const <StHistoryMessage>[],
    this.worldInfoBefore = '',
    this.worldInfoAfter = '',
    this.worldInfoAtDepth = const <String, String>{},
    this.model = '',
    this.input = '',
    this.group,
    this.groupNotMuted,
    this.notChar,
    this.alternateGreetingIndex = 0,
    this.localVariables,
    this.globalVariables,
    this.chatId = '',
    this.idleSince,
    this.templateVariables,
    this.templateGlobalVariables,
    this.templateMessageVariables,
  });

  final CharaCard? card;
  final String userName;
  final String persona;
  final List<StHistoryMessage> history;

  /// World info entries positioned before / after the character block.
  final String worldInfoBefore;
  final String worldInfoAfter;

  /// World info entries injected in-chat at a depth. Key is the depth as a
  /// string; ST groups them by depth and inserts one message per group.
  final Map<String, String> worldInfoAtDepth;

  final String model;
  final String input;
  final String? group;
  final String? groupNotMuted;
  final String? notChar;
  final int alternateGreetingIndex;
  final Map<String, Object?>? localVariables;
  final Map<String, Object?>? globalVariables;
  final String chatId;
  final DateTime? idleSince;

  /// Variables exposed to 提示词模版 (EJS) blocks. Defaults to [localVariables].
  final Map<String, Object?>? templateVariables;

  /// Defaults to [globalVariables].
  final Map<String, Object?>? templateGlobalVariables;

  /// Per-message variable snapshots for `get_message_variable`.
  final Map<int, Map<String, Object?>>? templateMessageVariables;
}

/// A single assembled block, kept for the context-preview UI.
class StPromptContribution {
  const StPromptContribution({
    required this.identifier,
    required this.label,
    required this.role,
    required this.content,
    required this.source,
  });

  final String identifier;
  final String label;
  final String role;
  final String content;

  /// `prompt` | `marker` | `history` | `worldInfo` | `skipped`.
  final String source;

  int get characterCount => content.length;
}

/// The result of one assembly pass.
class StAssemblyResult {
  const StAssemblyResult({
    required this.messages,
    required this.contributions,
    required this.warnings,
  });

  final List<StPromptMessage> messages;
  final List<StPromptContribution> contributions;

  /// Non-fatal problems: unknown markers, blocks with no data, dropped entries.
  final List<String> warnings;

  /// Rough token estimate. Real tokenisation lives in Kelivo's provider layer;
  /// this is the same ~4 chars/token heuristic used for previews.
  int get estimatedTokens {
    var chars = 0;
    for (final message in messages) {
      chars += message.content.length;
    }
    return (chars / 4).ceil();
  }

  @override
  String toString() =>
      'StAssemblyResult(${messages.length} messages, ~$estimatedTokens tokens)';
}

/// Builds provider-ready messages from an ST preset plus live state.
class StPromptPipeline {
  StPromptPipeline({
    required this.preset,
    List<StRegexScript> regexScripts = const <StRegexScript>[],
    this.squashSystemMessages,
    this.stripScriptBlocks = true,
    this.renderTemplates = true,
  }) : regexScripts = regexScripts;

  final StPreset preset;
  final List<StRegexScript> regexScripts;

  /// Overrides `preset.squashSystemMessages` when set.
  final bool? squashSystemMessages;

  /// Strip 酒馆助手 HTML/script blocks before they reach the prompt.
  final bool stripScriptBlocks;

  /// Render 提示词模版 (EJS) blocks before SillyTavern macros run.
  final bool renderTemplates;

  /// Warnings from the template pass; merged into the assembly result.
  final List<String> templateWarnings = <String>[];

  /// Markers with special handling. Anything else that is marked `marker` but
  /// unknown to this port is reported in [StAssemblyResult.warnings].
  static const Set<String> knownMarkers = <String>{
    'chatHistory',
    'worldInfoBefore',
    'worldInfoAfter',
    'charDescription',
    'charPersonality',
    'scenario',
    'personaDescription',
    'dialogueExamples',
    'jailbreak',
    'enhanceDefinitions',
  };

  /// Assembles the prompt.
  ///
  /// [characterId] selects which `prompt_order` layout to use (ST keys group
  /// chats separately); it defaults to the global layout.
  StAssemblyResult build(
    StPromptInputs inputs, {
    int characterId = stDefaultPromptOrderId,
  }) {
    final warnings = <String>[];
    final contributions = <StPromptContribution>[];
    final messages = <StPromptMessage>[];

    final engine = MacroEngine(
      MacroContext(
        charName: inputs.card?.name ?? '',
        userName: inputs.userName,
        group: inputs.group,
        groupNotMuted: inputs.groupNotMuted,
        notChar: inputs.notChar,
        description: inputs.card?.description ?? '',
        personality: inputs.card?.personality ?? '',
        scenario: inputs.card?.scenario ?? '',
        persona: inputs.persona,
        charPrompt: inputs.card?.systemPrompt ?? '',
        charInstruction: inputs.card?.postHistoryInstructions ?? '',
        mesExamplesRaw: inputs.card?.mesExample ?? '',
        firstMessage: inputs.card?.firstMes ?? '',
        alternateGreetings: inputs.card?.alternateGreetings ?? const <String>[],
        charVersion: inputs.card?.characterVersion ?? '',
        charCreatorNotes: inputs.card?.creatorNotes ?? '',
        model: inputs.model,
        input: inputs.input,
        maxContext: preset.openaiMaxContext,
        maxPrompt: preset.maxPromptTokens,
        maxResponse: preset.openaiMaxTokens,
        localVariables: inputs.localVariables == null
            ? null
            : Map<String, Object?>.from(inputs.localVariables!),
        globalVariables: inputs.globalVariables == null
            ? null
            : Map<String, Object?>.from(inputs.globalVariables!),
        chatId: inputs.chatId,
        idleSince: inputs.idleSince,
        chat: inputs.history
            .map(
              (m) => MacroChatMessage(
                text: m.content,
                isUser: m.role == 'user',
                isSystem: m.isSystem,
              ),
            )
            .toList(growable: false),
      ),
    );

    final templateEnv = TemplateEnvironment(
      variables: Map<String, Object?>.from(
        inputs.templateVariables ??
            inputs.localVariables ??
            const <String, Object?>{},
      ),
      globalVariables: Map<String, Object?>.from(
        inputs.templateGlobalVariables ??
            inputs.globalVariables ??
            const <String, Object?>{},
      ),
      messageVariables: inputs.templateMessageVariables ??
          const <int, Map<String, Object?>>{},
    );

    String expand(String text) {
      if (text.isEmpty) return '';
      // 1. 酒馆助手 UI blocks are never prompt text.
      var working = text;
      if (stripScriptBlocks) {
        working = stripTavernHelperScriptBlocks(working);
      }
      // 2. 提示词模版 (EJS): conditionals/loops over live variables.
      if (renderTemplates && hasTemplateTags(working)) {
        working = renderTemplate(working, templateEnv);
      }
      // 3. SillyTavern {{macros}}.
      final expanded = engine.expand(working);
      // Prompt-side regex pass: `promptOnly` and unscoped rules apply here.
      return applyRegexPass(
        input: expanded,
        scripts: regexScripts,
        placement: RegexPlacement.aiOutput,
        forPrompt: true,
      );
    }

    final order = preset.orderFor(characterId: characterId);
    if (order.isEmpty) {
      warnings.add('preset has no prompt_order; nothing to assemble');
      return StAssemblyResult(
        messages: const <StPromptMessage>[],
        contributions: const <StPromptContribution>[],
        warnings: warnings,
      );
    }

    var historyInserted = false;

    void push(
      String identifier,
      String label,
      String role,
      String content,
      String source,
    ) {
      if (content.trim().isEmpty) {
        contributions.add(
          StPromptContribution(
            identifier: identifier,
            label: label,
            role: role,
            content: '',
            source: 'skipped',
          ),
        );
        return;
      }
      messages.add(StPromptMessage(role: role, content: content));
      contributions.add(
        StPromptContribution(
          identifier: identifier,
          label: label,
          role: role,
          content: content,
          source: source,
        ),
      );
    }

    for (final slot in order) {
      if (!slot.enabled) {
        contributions.add(
          StPromptContribution(
            identifier: slot.identifier,
            label: slot.identifier,
            role: '',
            content: '',
            source: 'skipped',
          ),
        );
        continue;
      }

      final entry = preset.promptByIdentifier(slot.identifier);
      final isMarker = entry?.marker ?? knownMarkers.contains(slot.identifier);

      if (!isMarker) {
        if (entry == null) {
          warnings.add(
              'prompt_order references unknown block "${slot.identifier}"');
          continue;
        }
        push(
          entry.identifier,
          entry.name.isEmpty ? entry.identifier : entry.name,
          entry.role,
          expand(entry.content),
          'prompt',
        );
        continue;
      }

      switch (slot.identifier) {
        case 'chatHistory':
          for (final message in inputs.history) {
            final role = message.isSystem ? 'system' : message.role;
            final content = applyRegexPass(
              input: message.content,
              scripts: regexScripts,
              placement: RegexPlacement.aiOutput,
              forPrompt: true,
              depth: message.depth,
            );
            messages.add(StPromptMessage(role: role, content: content));
            contributions.add(
              StPromptContribution(
                identifier: 'chatHistory',
                label: 'Chat History',
                role: role,
                content: content,
                source: 'history',
              ),
            );
          }
          historyInserted = true;
          // In-chat world info lands right after the deepest history.
          _insertAtDepth(messages, contributions, inputs, expand);
        case 'worldInfoBefore':
          push(
            'worldInfoBefore',
            'World Info (before)',
            'system',
            expand(_formatWorldInfo(inputs.worldInfoBefore)),
            'worldInfo',
          );
        case 'worldInfoAfter':
          push(
            'worldInfoAfter',
            'World Info (after)',
            'system',
            expand(_formatWorldInfo(inputs.worldInfoAfter)),
            'worldInfo',
          );
        case 'charDescription':
          push(
            'charDescription',
            'Char Description',
            'system',
            expand(inputs.card?.description ?? ''),
            'marker',
          );
        case 'charPersonality':
          final raw = inputs.card?.personality ?? '';
          if (raw.trim().isEmpty) {
            push(
                'charPersonality', 'Char Personality', 'system', '', 'skipped');
          } else {
            push(
              'charPersonality',
              'Char Personality',
              'system',
              expand(_applyFormat(preset.personalityFormat, raw)),
              'marker',
            );
          }
        case 'scenario':
          final raw = inputs.card?.scenario ?? '';
          if (raw.trim().isEmpty) {
            push('scenario', 'Scenario', 'system', '', 'skipped');
          } else {
            push(
              'scenario',
              'Scenario',
              'system',
              expand(_applyFormat(preset.scenarioFormat, raw)),
              'marker',
            );
          }
        case 'personaDescription':
          push(
            'personaDescription',
            'Persona Description',
            'system',
            expand(inputs.persona),
            'marker',
          );
        case 'dialogueExamples':
          push(
            'dialogueExamples',
            'Chat Examples',
            'system',
            expand(inputs.card?.mesExample ?? ''),
            'marker',
          );
        case 'jailbreak':
          // Post-history instructions: the entry's own content, then the card's.
          final entryContent = entry?.content ?? '';
          final cardContent = inputs.card?.postHistoryInstructions ?? '';
          final combined = <String>[
            if (entryContent.trim().isNotEmpty) expand(entryContent),
            if (cardContent.trim().isNotEmpty) expand(cardContent),
          ].join('\n');
          push('jailbreak', 'Post-History Instructions', 'system', combined,
              'marker');
        case 'enhanceDefinitions':
          push(
            'enhanceDefinitions',
            'Enhance Definitions',
            'system',
            expand(entry?.content ?? ''),
            'marker',
          );
        default:
          warnings.add(
              'unsupported marker "${slot.identifier}" — nothing injected');
      }
    }

    if (!historyInserted) {
      warnings.add(
        'prompt_order has no enabled "chatHistory" slot; the model would see no conversation',
      );
    }

    final squashed = squashSystemMessages ?? preset.squashSystemMessages;
    final finalMessages = squashed ? _squash(messages) : messages;

    warnings.addAll(engine.warnings);
    warnings.addAll(templateEnv.warnings);

    return StAssemblyResult(
      messages: finalMessages,
      contributions: contributions,
      warnings: warnings,
    );
  }

  /// ST's `wi_format` wraps world info text, e.g. `"{0}"`.
  String _formatWorldInfo(String text) {
    if (text.trim().isEmpty) return '';
    final format = preset.wiFormat;
    if (format.contains('{0}')) return format.replaceAll('{0}', text);
    return text;
  }

  /// ST's `scenario_format` / `personality_format` are macro strings that already
  /// reference the field, so the raw value is only used as a fallback.
  String _applyFormat(String format, String raw) {
    if (format.trim().isEmpty) return raw;
    if (format.contains('{{')) return format;
    return format.contains('{0}') ? format.replaceAll('{0}', raw) : raw;
  }

  /// Inserts world info entries that target a specific chat depth.
  void _insertAtDepth(
    List<StPromptMessage> messages,
    List<StPromptContribution> contributions,
    StPromptInputs inputs,
    String Function(String) expand,
  ) {
    final entries = inputs.worldInfoAtDepth.entries
        .where((e) => e.value.trim().isNotEmpty)
        .toList();
    if (entries.isEmpty) return;
    // Depth 0 means "after the newest message"; deeper values go further back.
    final depths = entries.map((e) => int.tryParse(e.key) ?? 0).toList()
      ..sort();
    for (final depth in depths) {
      final text =
          entries.firstWhere((e) => (int.tryParse(e.key) ?? 0) == depth).value;
      final content = expand(text);
      if (content.trim().isEmpty) continue;
      final index = (messages.length - depth).clamp(0, messages.length);
      messages.insert(index, StPromptMessage(role: 'system', content: content));
      contributions.add(
        StPromptContribution(
          identifier: 'worldInfoAtDepth:$depth',
          label: 'World Info (at depth $depth)',
          role: 'system',
          content: content,
          source: 'worldInfo',
        ),
      );
    }
  }

  /// Merges consecutive `system` messages, which some providers require.
  static List<StPromptMessage> _squash(List<StPromptMessage> messages) {
    final out = <StPromptMessage>[];
    for (final message in messages) {
      if (out.isNotEmpty &&
          out.last.role == 'system' &&
          message.role == 'system') {
        out[out.length - 1] = out.last.copyWith(
          content: '${out.last.content}\n\n${message.content}',
        );
      } else {
        out.add(message);
      }
    }
    return out;
  }
}

/// Maps an ST preset's sampler numbers onto a generic parameter bag that a
/// provider adapter can consume.
Map<String, Object?> samplerParameters(StPreset preset) => <String, Object?>{
      'temperature': preset.temperature,
      'top_p': preset.topP,
      if (preset.topK != 0) 'top_k': preset.topK,
      if (preset.topA != 0) 'top_a': preset.topA,
      if (preset.minP != 0) 'min_p': preset.minP,
      'frequency_penalty': preset.frequencyPenalty,
      'presence_penalty': preset.presencePenalty,
      if (preset.repetitionPenalty != 1)
        'repetition_penalty': preset.repetitionPenalty,
      'max_tokens': preset.openaiMaxTokens,
      if (preset.seed >= 0) 'seed': preset.seed,
      if (preset.n > 1) 'n': preset.n,
      'stream': preset.streamOpenai,
    };
