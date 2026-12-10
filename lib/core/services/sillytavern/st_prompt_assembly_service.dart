import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sillytavern_core/sillytavern_core.dart';

import '../../models/assistant.dart';
import 'st_script_engine.dart';

/// Drives prompt assembly for assistants imported from a SillyTavern character
/// card, using the card's own `prompt_order` instead of Kelivo's fixed order.
///
/// Kelivo assembles prompts in a hardcoded sequence (system → memory → search →
/// instructions → world book → workspace → skills). SillyTavern lets the user
/// drag those blocks into any order and switch them on and off per character.
/// When an assistant carries a card (`Assistant.stCard`) and the user opts in
/// (`Assistant.stPromptOrderEnabled`), this service rebuilds the message list in
/// the card's order.
///
/// Design constraints, both deliberate:
///
/// * **Opt-in.** Existing assistants are untouched; a bad card cannot silently
///   reorder someone's working setup.
/// * **Additive, not invasive.** It runs *after* the normal injection pass and
///   rewrites `apiMessages` in place, so no call site has to change its
///   variables or control flow. If anything goes wrong it logs and leaves the
///   original messages alone.
///
/// ## Two things this service must never break
///
/// **Tool turns.** A conversation that used MCP / local tools carries messages
/// with `role: tool` and `tool_calls`. SillyTavern's prompt-order model has no
/// concept of those, and rebuilding the list as `{role, content}` pairs would
/// drop the call ids — the provider then rejects the request. When the history
/// contains tool turns the service leaves Kelivo's order alone and says so,
/// because a reordered prompt is worth less than a working tool call.
///
/// **Injected context.** Memory, search results, instructions, world book and
/// skills arrive as extra messages appended after the history. They are handed
/// to the pipeline through the `worldInfoAfter` slot, and then verified: if the
/// card's `prompt_order` dropped that slot, the block is re-inserted right after
/// the first system message instead of vanishing.
class StPromptAssemblyService {
  const StPromptAssemblyService._();

  /// Marker key used inside `Assistant.stCard` to carry an imported preset.
  static const String presetKey = '__kelivoPreset';

  /// One-entry cache: a long card is re-parsed on every generation otherwise.
  static String? _cachedCardKey;
  static CharaCard? _cachedCard;

  /// Rewrites [apiMessages] into SillyTavern's prompt order when the assistant
  /// opted in. Safe to call unconditionally: it is a no-op otherwise.
  ///
  /// [history] must be the message list *before* Kelivo's own injections — that
  /// is what the `chatHistory` marker stands for.
  static void applyIfEnabled({
    required Assistant? assistant,
    required List<Map<String, dynamic>> apiMessages,
    required List<Map<String, dynamic>> history,
    required String modelId,
    DateTime? promptTime,
    /// Selected persona's name; falls back to the card's own `userName`.
    String? personaName,
    /// Selected persona's description; falls back to the card's `persona`.
    String? personaDescription,
    /// Global preset from the shared pool, used when the card has none.
    StPreset? globalPreset,
    /// Conversation id, so `/setvar` writes land in this chat's scope.
    String? chatId,
  }) {
    final a = assistant;
    if (a == null) return;
    if (!a.stPromptOrderEnabled) return;
    final cardJson = a.stCard;
    if (cardJson == null) return;

    try {
      // --- Guard: tool turns cannot survive a rebuild -----------------------
      if (_hasToolTurns(history)) {
        debugPrint(
          'StPromptAssemblyService: history contains tool turns, keeping '
          "Kelivo's order so tool_call ids stay intact",
        );
        return;
      }

      final card = _parseCard(cardJson);
      final preset = _presetFor(a, cardJson, globalPreset: globalPreset);

      // --- Everything Kelivo injected after the history ---------------------
      //
      // No role filter: memory can be injected as `user` on some setups, and
      // filtering by `system` used to drop those blocks silently.
      final injected = <String>[];
      for (var i = history.length; i < apiMessages.length; i++) {
        final content = (apiMessages[i]['content'] ?? '').toString();
        if (content.trim().isEmpty) continue;
        injected.add(content);
      }
      final injectedBlock = injected.join('\n\n');

      // --- History, minus synthetic system turns ---------------------------
      final stHistory = <StHistoryMessage>[];
      final total = history.length;
      for (var i = 0; i < total; i++) {
        final message = history[i];
        final role = (message['role'] ?? 'user').toString();
        if (role == 'system' || role == 'tool') continue;
        stHistory.add(
          StHistoryMessage(
            role: role,
            content: (message['content'] ?? '').toString(),
            isSystem: false,
            depth: total - 1 - i,
          ),
        );
      }

      final pipeline = StPromptPipeline(preset: preset);
      final assembly = pipeline.build(
        StPromptInputs(
          card: card,
          userName:
              _stringOf(personaName) ??
              _stringOf(cardJson['userName']) ??
              'User',
          persona:
              _stringOf(personaDescription) ??
              _stringOf(cardJson['persona']) ??
              '',
          history: stHistory,
          // World-info slots stay for real lorebooks; Kelivo's injections ride
          // the "after" slot and are verified below.
          worldInfoBefore: '',
          worldInfoAfter: injectedBlock,
          model: modelId,
          // `/setvar` and friends write here, so a card's `{{getvar::hp}}`
          // resolves the same way it does inside the Tavern.
          localVariables: <String, Object?>{
            ...StScriptVariableStore.instance.chatScope(chatId),
            ...?_mapOf(cardJson['variables']),
          },
          globalVariables: <String, Object?>{
            ...StScriptVariableStore.instance.globalVariables,
            ...?_mapOf(cardJson['globalVariables']),
          },
          chatId: chatId ?? '',
          templateVariables: _mapOf(cardJson['variables']),
          templateGlobalVariables: _mapOf(cardJson['globalVariables']),
          templateMessageVariables: _messageVariablesOf(
            cardJson['messageVariables'],
          ),
          idleSince: promptTime,
        ),
      );

      if (assembly.messages.isEmpty) {
        debugPrint(
          'StPromptAssemblyService: assembly produced no messages, keeping the '
          'original prompt',
        );
        return;
      }

      final built = <Map<String, dynamic>>[
        for (final message in assembly.messages)
          <String, dynamic>{'role': message.role, 'content': message.content},
      ];

      // --- Verify the injected block survived ------------------------------
      if (injectedBlock.isNotEmpty && !_containsBlock(built, injectedBlock)) {
        final insertAt = built.indexWhere((m) => m['role'] == 'system');
        built.insert(
          insertAt < 0 ? 0 : insertAt + 1,
          <String, dynamic>{'role': 'system', 'content': injectedBlock},
        );
        debugPrint(
          'StPromptAssemblyService: prompt_order had no worldInfoAfter slot, '
          're-inserted ${injected.length} injected block(s) after the system prompt',
        );
      }

      // --- History fallback ------------------------------------------------
      //
      // Only when the pipeline placed no conversation turns at all. Counting
      // `user`/`assistant` messages was wrong: dialogue examples are also
      // user/assistant, and the count silently cancelled the context limit.
      final hasConversation = built.any(
        (m) => m['role'] == 'user' || m['role'] == 'assistant',
      );
      if (!hasConversation && history.isNotEmpty) {
        built.addAll(
          history
              .where((m) {
                final role = (m['role'] ?? '').toString();
                return role == 'user' || role == 'assistant';
              })
              .map((m) => Map<String, dynamic>.from(m)),
        );
        debugPrint(
          'StPromptAssemblyService: prompt_order has no chatHistory slot, '
          'appended ${history.length} conversation turn(s)',
        );
      }

      if (assembly.warnings.isNotEmpty) {
        debugPrint(
          'StPromptAssemblyService warnings: ${assembly.warnings.join(' | ')}',
        );
      }

      apiMessages
        ..clear()
        ..addAll(built);
    } catch (error, stack) {
      // Never break a generation because a card is malformed.
      debugPrint('StPromptAssemblyService failed, using Kelivo order: $error');
      debugPrintStack(stackTrace: stack);
    }
  }

  /// True when the history carries tool calls or tool results.
  static bool _hasToolTurns(List<Map<String, dynamic>> history) {
    for (final message in history) {
      final role = (message['role'] ?? '').toString();
      if (role == 'tool') return true;
      if (message['tool_calls'] != null) return true;
      if (message['tool_call_id'] != null) return true;
    }
    return false;
  }

  /// Whether [block] (or its head) already appears in [built].
  static bool _containsBlock(List<Map<String, dynamic>> built, String block) {
    final probe = block.length <= 40 ? block : block.substring(0, 40);
    if (probe.trim().isEmpty) return true;
    for (final message in built) {
      if ((message['content'] ?? '').toString().contains(probe)) return true;
    }
    return false;
  }

  /// Parses the card, reusing the previous parse when the payload is unchanged.
  static CharaCard _parseCard(Map<String, Object?> cardJson) {
    final inner = cardJson['card'] is Map ? _asMap(cardJson['card']) : cardJson;
    final key = '${identityHashCode(inner)}:${inner.length}:${_cardName(inner)}';
    final cached = _cachedCard;
    if (cached != null && _cachedCardKey == key) return cached;
    final parsed = CharaCard.fromJson(Map<String, dynamic>.from(inner));
    _cachedCardKey = key;
    _cachedCard = parsed;
    return parsed;
  }

  static String _cardName(Map<String, Object?> card) =>
      (card['name'] ?? card['data'] ?? '').toString();

  /// Builds the preset: the imported one when the card carries it, otherwise a
  /// default order that mirrors SillyTavern's stock layout so an import still
  /// behaves like a card rather than like a raw chat.
  static StPreset _presetFor(
    Assistant assistant,
    Map<String, Object?> cardJson, {
    StPreset? globalPreset,
  }) {
    final rawPreset = cardJson[presetKey];
    if (rawPreset is Map) {
      return StPreset.fromJson(_asMap(rawPreset), name: assistant.name);
    }
    // No preset inside the card: use the one selected in the global library.
    if (globalPreset != null) return globalPreset;
    final maxTokens = assistant.maxTokens ?? 300;
    final maxContext = assistant.contextMessageSize > 0
        ? assistant.contextMessageSize
        : 4095;
    return StPreset(
      name: assistant.name,
      temperature: assistant.temperature ?? 1,
      topP: assistant.topP ?? 1,
      openaiMaxContext: maxContext,
      openaiMaxTokens: maxTokens,
      streamOpenai: assistant.streamOutput,
      prompts: const <StPromptEntry>[
        StPromptEntry(
          identifier: 'main',
          name: 'Main Prompt',
          content: '',
          role: 'system',
        ),
        StPromptEntry(identifier: 'worldInfoBefore', marker: true),
        StPromptEntry(identifier: 'charDescription', marker: true),
        StPromptEntry(identifier: 'charPersonality', marker: true),
        StPromptEntry(identifier: 'scenario', marker: true),
        StPromptEntry(identifier: 'dialogueExamples', marker: true),
        StPromptEntry(identifier: 'chatHistory', marker: true),
        // Present so Kelivo's memory / search / skills blocks have a home even
        // when the card itself carries no lorebook.
        StPromptEntry(identifier: 'worldInfoAfter', marker: true),
        StPromptEntry(identifier: 'jailbreak', marker: true),
      ],
      promptOrder: const <int, List<StPromptOrderItem>>{
        stDefaultPromptOrderId: <StPromptOrderItem>[
          StPromptOrderItem(identifier: 'main'),
          StPromptOrderItem(identifier: 'worldInfoBefore'),
          StPromptOrderItem(identifier: 'charDescription'),
          StPromptOrderItem(identifier: 'charPersonality'),
          StPromptOrderItem(identifier: 'scenario'),
          StPromptOrderItem(identifier: 'dialogueExamples'),
          StPromptOrderItem(identifier: 'chatHistory'),
          StPromptOrderItem(identifier: 'worldInfoAfter'),
          StPromptOrderItem(identifier: 'jailbreak'),
        ],
      },
    );
  }

  static Map<String, Object?> _asMap(Object? value) {
    if (value is Map<String, Object?>) return value;
    if (value is Map) {
      return <String, Object?>{
        for (final e in value.entries) '${e.key}': e.value,
      };
    }
    return <String, Object?>{};
  }

  static Map<String, Object?>? _mapOf(Object? value) {
    if (value is Map) return _asMap(value);
    return null;
  }

  static Map<int, Map<String, Object?>>? _messageVariablesOf(Object? value) {
    if (value is! Map) return null;
    final result = <int, Map<String, Object?>>{};
    for (final entry in value.entries) {
      final index = int.tryParse('${entry.key}');
      if (index == null) continue;
      result[index] = _asMap(entry.value);
    }
    return result.isEmpty ? null : result;
  }

  static String? _stringOf(Object? value) {
    if (value == null) return null;
    final text = value.toString();
    return text.isEmpty ? null : text;
  }

  /// Stores a card plus the runtime extras this service needs back into
  /// `Assistant.stCard`.
  ///
  /// Kept here so the import path has one place to write and the assembly path
  /// has one place to read; the shape is `{card: <V2/V3 json>, ...extras}`.
  static Map<String, dynamic> cardPayload({
    required CharaCard card,
    StPreset? preset,
    String? userName,
    String? persona,
    Map<String, Object?>? variables,
    Map<String, Object?>? globalVariables,
  }) {
    return <String, dynamic>{
      'card': card.toJson(asV3: true),
      if (preset != null) presetKey: preset.toJson(),
      if (userName != null && userName.isNotEmpty) 'userName': userName,
      if (persona != null && persona.isNotEmpty) 'persona': persona,
      if (variables != null && variables.isNotEmpty) 'variables': variables,
      if (globalVariables != null && globalVariables.isNotEmpty)
        'globalVariables': globalVariables,
      'importedAt': DateTime.now().toUtc().toIso8601String(),
      // Kept for debugging an import without re-reading the PNG.
      'encoder': 'kelivo-st',
      'encoderVersion': 1,
      'json': jsonEncode(<String, Object?>{'name': card.name}),
    };
  }
}
