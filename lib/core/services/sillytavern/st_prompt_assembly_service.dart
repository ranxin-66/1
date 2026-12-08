import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sillytavern_core/sillytavern_core.dart';

import '../../models/assistant.dart';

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
class StPromptAssemblyService {
  const StPromptAssemblyService._();

  /// Marker key used inside `Assistant.stCard` to carry an imported preset.
  static const String presetKey = '__kelivoPreset';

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
  }) {
    final a = assistant;
    if (a == null) return;
    if (!a.stPromptOrderEnabled) return;
    final cardJson = a.stCard;
    if (cardJson == null) return;

    try {
      final card = CharaCard.fromJson(
        _asMap(cardJson)['card'] is Map
            ? _asMap(_asMap(cardJson)['card'])
            : _asMap(cardJson),
      );
      final preset = _presetFor(a, cardJson);

      // Everything Kelivo injected after the history is kept verbatim and lands
      // where the card's `worldInfoBefore` slot sits, so memory / search /
      // workspace / skills keep reaching the model.
      final injected = <String>[];
      for (var i = history.length; i < apiMessages.length; i++) {
        final message = apiMessages[i];
        if ((message['role'] ?? '').toString() != 'system') continue;
        final content = (message['content'] ?? '').toString();
        if (content.trim().isEmpty) continue;
        injected.add(content);
      }

      final stHistory = <StHistoryMessage>[];
      final total = history.length;
      for (var i = 0; i < total; i++) {
        final message = history[i];
        stHistory.add(
          StHistoryMessage(
            role: (message['role'] ?? 'user').toString(),
            content: (message['content'] ?? '').toString(),
            isSystem: (message['role'] ?? '').toString() == 'system',
            depth: total - 1 - i,
          ),
        );
      }

      final pipeline = StPromptPipeline(preset: preset);
      final assembly = pipeline.build(
        StPromptInputs(
          card: card,
          userName: _stringOf(cardJson['userName']) ?? 'User',
          persona: _stringOf(cardJson['persona']) ?? '',
          history: stHistory,
          worldInfoBefore: injected.join('\n\n'),
          model: modelId,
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

      // The card's order decides where history goes; anything the pipeline could
      // not place (tool turns, carried messages) is appended so nothing is lost.
      final built = <Map<String, dynamic>>[
        for (final message in assembly.messages)
          <String, dynamic>{'role': message.role, 'content': message.content},
      ];

      final placedHistory = assembly.messages
          .where((m) => m.role == 'user' || m.role == 'assistant')
          .length;
      if (placedHistory < history.length) {
        final tail = history.sublist(placedHistory);
        built.addAll(tail.map((m) => Map<String, dynamic>.from(m)));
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

  /// Builds the preset: the imported one when the card carries it, otherwise a
  /// default order that mirrors SillyTavern's stock layout so an import still
  /// behaves like a card rather than like a raw chat.
  static StPreset _presetFor(
    Assistant assistant,
    Map<String, Object?> cardJson,
  ) {
    final rawPreset = cardJson[presetKey];
    if (rawPreset is Map) {
      return StPreset.fromJson(_asMap(rawPreset), name: assistant.name);
    }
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
