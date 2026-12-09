/// Prompt assembly: turns a preset, a character, a persona, world-info results
/// and chat history into the exact message list sent to the model.
///
/// This mirrors SillyTavern's chat-completion path: ordered prompt-manager
/// items with markers, absolute-depth injections, macro substitution, merging
/// of adjacent same-role messages, and token budgeting.
library;

import '../character_card/tavern_card.dart';
import '../macros/macro_engine.dart';
import '../world_book/world_info_book.dart';
import '../world_book/world_info_entry.dart';
import 'prompt_item.dart';

/// A chat message in the assembled prompt.
class PromptMessage {
  const PromptMessage({required this.role, required this.content, this.name = '', this.source = ''});

  final PromptRole role;
  final String content;
  final String name;

  /// Marker id that produced this message (`chatHistory`, `worldInfoBefore`, …).
  final String source;

  Map<String, dynamic> toJson() => {'role': role.wire, 'content': content};

  /// OpenAI-compatible payload. `name` is omitted when empty.
  Map<String, dynamic> toWire() => {
        'role': role.wire,
        'content': content,
        if (name.isNotEmpty) 'name': name,
      };

  PromptMessage copyWith({PromptRole? role, String? content, String? name}) => PromptMessage(
        role: role ?? this.role,
        content: content ?? this.content,
        name: name ?? this.name,
        source: source,
      );
}

/// A persona (the user's in-chat identity).
class Persona {
  const Persona({this.name = 'You', this.description = '', this.avatarId = ''});
  final String name;
  final String description;
  final String avatarId;
}

/// Budget for a single assembly pass.
class PromptBudget {
  const PromptBudget({this.maxContext = 0, this.maxResponse = 0, this.reserveForResponse = true});
  final int maxContext;
  final int maxResponse;
  final bool reserveForResponse;

  int get effectiveLimit => maxContext <= 0 ? 0 : (reserveForResponse ? maxContext - maxResponse : maxContext);
}

/// Inputs for one assembly.
class PromptAssemblyInput {
  PromptAssemblyInput({
    required this.preset,
    required this.character,
    this.persona = const Persona(),
    List<PromptMessage> history = const <PromptMessage>[],
    this.worldInfo,
    this.macroContext,
    this.budget = const PromptBudget(),
    this.userInput = '',
    this.groupMembers = const <String>[],
    this.extraMacros = const <String>{},
    this.matchCharacterSystemPrompt = true,
    this.matchCharacterPostHistory = true,
  }) : history = List<PromptMessage>.unmodifiable(history);

  final PromptPreset preset;
  final CharacterData character;
  final Persona persona;
  final List<PromptMessage> history;
  final WorldInfoScanResult? worldInfo;
  final MacroContext? macroContext;
  final PromptBudget budget;
  final String userInput;
  final List<String> groupMembers;

  /// Macro names that must NOT be expanded inside this assembly (e.g. the ones
  /// the caller expands itself).
  final Set<String> extraMacros;

  /// When true a character-card `system_prompt` replaces the preset's main
  /// prompt (SillyTavern behaviour).
  final bool matchCharacterSystemPrompt;
  final bool matchCharacterPostHistory;
}

/// The assembled result.
class AssembledPrompt {
  AssembledPrompt({
    required this.messages,
    required this.tokenCount,
    this.droppedHistory = 0,
    this.worldInfoTokens = 0,
  });

  final List<PromptMessage> messages;
  final int tokenCount;
  final int droppedHistory;
  final int worldInfoTokens;

  List<Map<String, dynamic>> toWire() => messages.map((m) => m.toWire()).toList();

  /// Debug view: marker/role/content head for each message.
  String describe({int preview = 60}) {
    final buffer = StringBuffer();
    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      final text = m.content.replaceAll('\n', ' ');
      final head = text.length <= preview ? text : '${text.substring(0, preview)}…';
      buffer.writeln('[${i.toString().padLeft(2, '0')}] ${m.role.wire.padRight(9)} ${m.source.padRight(18)} $head');
    }
    return buffer.toString();
  }
}

/// The assembler.
class PromptAssembler {
  PromptAssembler({MacroEngine? macros, this.tokenCounter})
      : macros = macros ?? MacroEngine();

  final MacroEngine macros;

  /// Defaults to [estimateTokens]; inject a real tokenizer when available.
  final int Function(String text)? tokenCounter;

  int _count(String text) => (tokenCounter ?? estimateTokens)(text);

  /// Assembles the final prompt.
  AssembledPrompt assemble(PromptAssemblyInput input) {
    final parsed = _parseDialogueExamples(input.character.messageExample);
    final ctxBase = input.macroContext ??
        MacroContext(
          charName: input.character.name,
          userName: input.persona.name,
          description: input.character.description,
          personality: input.character.personality,
          scenario: input.character.scenario,
          personaDescription: input.persona.description,
          charPrompt: input.character.systemPrompt,
          charInstruction: input.character.postHistoryInstructions,
          exampleMessages: input.character.messageExample,
          charVersion: input.character.characterVersion,
          groupNames: input.groupMembers,
          input: input.userInput,
        );

    final wi = input.worldInfo;
    final beforeHistory = <PromptMessage>[];
    final afterHistory = <PromptMessage>[];
    var historySlotSeen = false;
    final depthInjections = <({int depth, int order, PromptMessage message})>[];

    for (final item in input.preset.prompts) {
      if (!item.enabled) continue;
      if (item.marker == PromptMarker.chatHistory) {
        historySlotSeen = true;
        continue;
      }
      final resolved = _resolveItem(item, input, wi, parsed, ctxBase);
      if (resolved.isEmpty) continue;
      for (final message in resolved) {
        if (item.injectionPosition == InjectionPosition.absolute) {
          depthInjections.add((
            depth: item.injectionDepth,
            order: item.injectionOrder,
            message: message,
          ));
        } else if (historySlotSeen) {
          afterHistory.add(message);
        } else {
          beforeHistory.add(message);
        }
      }
    }

    // World-info entries pinned to a depth go into the history stream.
    if (wi != null) {
      for (final activation in wi.activations) {
        if (activation.entry.position != WorldInfoPosition.atDepth) continue;
        final text = macros.substitute(activation.entry.content, ctxBase);
        if (text.trim().isEmpty) continue;
        depthInjections.add((
          depth: activation.entry.depth,
          order: activation.entry.order,
          message: PromptMessage(
            role: _roleForTavernId(activation.entry.role.value),
            content: text,
            source: 'worldInfoDepth',
          ),
        ));
      }
    }

    // Character-card depth prompt (SillyTavern `extensions.depth_prompt`).
    final charDepth = input.character.depthPrompt;
    if (!charDepth.isEmpty) {
      final text = macros.substitute(charDepth.prompt, ctxBase).trim();
      if (text.isNotEmpty) {
        depthInjections.add((
          depth: charDepth.depth,
          order: 1000,
          message: PromptMessage(
            role: PromptRole.fromWire(charDepth.role),
            content: text,
            source: 'characterDepthPrompt',
          ),
        ));
      }
    }

    // Build the chat-history segment, then splice absolute injections in.
    final historyMessages = <PromptMessage>[];
    for (final message in input.history) {
      historyMessages.add(PromptMessage(
        role: message.role,
        content: macros.substitute(message.content, ctxBase),
        name: message.name,
        source: 'chatHistory',
      ));
    }
    if (input.userInput.trim().isNotEmpty) {
      historyMessages.add(PromptMessage(
        role: PromptRole.user,
        content: macros.substitute(input.userInput, ctxBase),
        name: input.persona.name,
        source: 'chatHistory',
      ));
    }

    // depth 0 == right after the last message; depth N == N messages above it.
    depthInjections.sort((a, b) {
      final byDepth = a.depth.compareTo(b.depth);
      if (byDepth != 0) return byDepth;
      return b.order.compareTo(a.order);
    });
    for (final injection in depthInjections) {
      final index = (historyMessages.length - injection.depth).clamp(0, historyMessages.length);
      historyMessages.insert(index, injection.message);
    }

    var merged = _mergeAdjacent([...beforeHistory, ...historyMessages, ...afterHistory]);

    // Token budget: drop the oldest chat-history messages first.
    var dropped = 0;
    var total = merged.fold<int>(0, (sum, m) => sum + _count(m.content));
    final limit = input.budget.effectiveLimit;
    if (limit > 0) {
      while (total > limit) {
        final idx = merged.indexWhere((m) => m.source == 'chatHistory');
        if (idx < 0) break;
        total -= _count(merged[idx].content);
        merged = [...merged.sublist(0, idx), ...merged.sublist(idx + 1)];
        dropped++;
      }
      merged = _mergeAdjacent(merged);
      total = merged.fold<int>(0, (sum, m) => sum + _count(m.content));
    }

    return AssembledPrompt(
      messages: merged,
      tokenCount: total,
      droppedHistory: dropped,
      worldInfoTokens: wi?.usedTokens ?? 0,
    );
  }

  List<PromptMessage> _resolveItem(
    PromptItem item,
    PromptAssemblyInput input,
    WorldInfoScanResult? wi,
    List<PromptMessage> examples,
    MacroContext ctx,
  ) {
    final char = input.character;

    switch (item.marker) {
      case PromptMarker.main:
        final charMain = char.systemPrompt.trim();
        var content = item.content;
        if (input.matchCharacterSystemPrompt && charMain.isNotEmpty) {
          content = charMain;
        }
        return _one(item.role, content, 'main', ctx);

      case PromptMarker.jailbreak:
        final charJailbreak = char.postHistoryInstructions.trim();
        var content = item.content;
        if (input.matchCharacterPostHistory && charJailbreak.isNotEmpty) {
          content = charJailbreak;
        }
        return _one(item.role, content, 'jailbreak', ctx);

      case PromptMarker.worldInfoBefore:
        if (wi == null) return const [];
        final text = wi.textAt(WorldInfoPosition.before);
        return _one(item.role, text, 'worldInfoBefore', ctx);

      case PromptMarker.worldInfoAfter:
        if (wi == null) return const [];
        final parts = <String>[
          wi.textAt(WorldInfoPosition.after),
          wi.textAt(WorldInfoPosition.emTop),
          wi.textAt(WorldInfoPosition.emBottom),
        ].where((s) => s.trim().isNotEmpty);
        return _one(item.role, parts.join('\n'), 'worldInfoAfter', ctx);

      case PromptMarker.personaDescription:
        return _one(item.role, input.persona.description, 'personaDescription', ctx);

      case PromptMarker.charDescription:
        return _one(item.role, char.description, 'charDescription', ctx);

      case PromptMarker.charPersonality:
        return _one(item.role, char.personality, 'charPersonality', ctx);

      case PromptMarker.scenario:
        return _one(item.role, char.scenario, 'scenario', ctx);

      case PromptMarker.auxiliaryPrompt:
      case PromptMarker.none:
        if (item.content.trim().isEmpty) return const [];
        return _one(item.role, item.content, item.id, ctx);

      case PromptMarker.dialogueExamples:
        if (examples.isEmpty) return const [];
        // Consecutive example lines share one message per role.
        final out = <PromptMessage>[];
        var currentRole = examples.first.role;
        final buffer = StringBuffer();
        for (final ex in examples) {
          if (ex.role != currentRole) {
            out.add(PromptMessage(
              role: currentRole,
              content: macros.substitute(buffer.toString().trim(), ctx),
              source: 'dialogueExamples',
            ));
            buffer.clear();
            currentRole = ex.role;
          }
          buffer.writeln(ex.content);
        }
        if (buffer.isNotEmpty) {
          out.add(PromptMessage(
            role: currentRole,
            content: macros.substitute(buffer.toString().trim(), ctx),
            source: 'dialogueExamples',
          ));
        }
        return out.where((m) => m.content.trim().isNotEmpty).toList();

      case PromptMarker.chatHistory:
        // Handled by the caller — history is spliced in after items resolve.
        return const [];
    }
  }

  List<PromptMessage> _one(PromptRole role, String content, String source, MacroContext ctx) {
    final rendered = macros.substitute(content, ctx).trim();
    if (rendered.isEmpty) return const [];
    return [PromptMessage(role: role, content: rendered, source: source)];
  }

  /// Splits `{{user}}: ...\n{{char}}: ...` example dialogue into role turns.
  List<PromptMessage> _parseDialogueExamples(String example) {
    if (example.trim().isEmpty) return const [];
    final blocks = example.split(RegExp(r'<START>', caseSensitive: false));
    final out = <PromptMessage>[];
    for (final block in blocks) {
      final lines = block.trim().split('\n');
      PromptRole? currentRole;
      final buffer = StringBuffer();
      void flush() {
        final text = buffer.toString().trim();
        if (currentRole != null && text.isNotEmpty) {
          out.add(PromptMessage(role: currentRole, content: text, source: 'dialogueExamples'));
        }
        buffer.clear();
      }

      for (final rawLine in lines) {
        final line = rawLine.trimRight();
        if (line.trim().isEmpty) {
          if (buffer.isNotEmpty) {
            buffer.writeln();
          }
          continue;
        }
        final speaker = RegExp(r'^\{\{\s*([a-zA-Z]+)\s*\}\}\s*:').firstMatch(line);
        if (speaker != null) {
          flush();
          final who = (speaker.group(1) ?? '').toLowerCase();
          currentRole = who == 'user' ? PromptRole.user : PromptRole.assistant;
          buffer.writeln(line.substring(speaker.end).trimLeft());
        } else {
          buffer.writeln(line);
        }
      }
      flush();
    }
    return out;
  }

  List<PromptMessage> _mergeAdjacent(List<PromptMessage> messages) {
    final out = <PromptMessage>[];
    for (final message in messages) {
      if (message.content.trim().isEmpty) continue;
      if (out.isNotEmpty && out.last.role == message.role && out.last.source == message.source) {
        final prev = out.removeLast();
        out.add(PromptMessage(
          role: prev.role,
          content: '${prev.content}\n${message.content}',
          name: prev.name,
          source: prev.source,
        ));
      } else if (out.isNotEmpty &&
          out.last.role == message.role &&
          (message.source == 'chatHistory') &&
          (out.last.source == 'chatHistory')) {
        // Keep adjacent chat turns separate — merging them loses speaker turns.
        out.add(message);
      } else {
        out.add(message);
      }
    }
    return out;
  }

  PromptRole _roleForTavernId(int id) => switch (id) {
        1 => PromptRole.user,
        2 => PromptRole.assistant,
        _ => PromptRole.system,
      };
}

/// Builds the legacy "story string" used by text-completion backends and shown
/// in the UI as the context template.
String buildStoryString({
  required String template,
  required String systemPrompt,
  required String worldInfoBefore,
  required String worldInfoAfter,
  required String charDescription,
  required String charPersonality,
  required String scenario,
  required String personaDescription,
  required String exampleMessages,
  String charName = '',
  String userName = '',
  String anchorBefore = '',
  String anchorAfter = '',
}) {
  final env = <String, dynamic>{
    'system': systemPrompt,
    'wiBefore': worldInfoBefore,
    'wiAfter': worldInfoAfter,
    'description': charDescription,
    'personality': charPersonality,
    'scenario': scenario,
    'persona': personaDescription,
    'mesExamples': exampleMessages,
    'char': charName,
    'user': userName,
    'anchorBefore': anchorBefore,
    'anchorAfter': anchorAfter,
  };
  return const HandlebarsLite().render(template, env);
}
