// End-to-end demo: import a SillyTavern character card + lorebook, run the
// world-info scanner, assemble the exact prompt that would be sent to the
// model, then show macro / regex / swipe behaviour.
//
//   dart run example/demo.dart [card.json|card.png]
//
// With no argument a built-in sample card is used.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:kst_core/kst_core.dart';

Future<void> main(List<String> args) async {
  TavernCard card;
  final warnings = <String>[];
  if (args.isNotEmpty) {
    final file = File(args.first);
    if (!file.existsSync()) {
      stderr.writeln('File not found: ${args.first}');
      exitCode = 1;
      return;
    }
    final result = importCardBytes(Uint8List.fromList(file.readAsBytesSync()),
        hintExtension: args.first.split('.').last);
    card = result.card;
    warnings.addAll(result.warnings);
  } else {
    card = TavernCard.fromJson(sampleCardJson());
  }

  final c = card.data;
  print('=' * 66);
  print('CARD  ${c.name}   [${card.spec} ${card.specVersion}]');
  print('=' * 66);
  if (warnings.isNotEmpty) print('warnings: ${warnings.join('; ')}');
  print('description : ${_clip(c.description)}');
  print('personality : ${_clip(c.personality)}');
  print('scenario    : ${_clip(c.scenario)}');
  print('greetings   : ${c.allGreetings.length}');
  print('tags        : ${c.tags.join(', ')}');
  print('depth prompt: ${c.depthPrompt.isEmpty ? '-' : _clip(c.depthPrompt.prompt)}');

  // ------------------------------------------------------------------ lorebook
  final book = c.characterBook ?? WorldInfoBook(name: '${c.name} (inline)', entries: []);
  print('\nLOREBOOK "${book.name}" — ${book.entries.length} entries');

  final chat = Chat(id: 'demo', characterName: c.name)
    ..addUser('I climb up to the lighthouse and knock on the door.')
    ..addAssistant('The door creaks open. "You made it before the storm."');

  final scanner = WorldInfoScanner(
    settings: const WorldInfoSettings(scanDepth: 4, maxRecursionSteps: 2, tokenBudget: 800),
  );
  final scan = scanner.scan(
    books: [(book: book, isGlobal: false)],
    messages: chat.messages
        .map((m) => ScanMessage(text: m.text, name: m.name, isUser: m.isUser))
        .toList(),
  );

  print('activated   : ${scan.activations.length}   tokens: ${scan.usedTokens}');
  for (final activation in scan.activations) {
    print('  + [${activation.entry.uid}] ${activation.reason.padRight(8)} '
        '${_clip(activation.entry.comment.isEmpty ? activation.entry.content : activation.entry.comment, 44)}');
  }

  // ------------------------------------------------------------------- prompt
  final preset = PromptPreset(name: 'SillyTavern default');
  final assembler = PromptAssembler();
  final assembled = assembler.assemble(PromptAssemblyInput(
    preset: preset,
    character: c,
    persona: const Persona(name: 'Mira', description: 'A cartographer who smells of salt.'),
    history: [
      PromptMessage(role: PromptRole.user, content: chat.messages[0].text, source: 'chatHistory'),
      PromptMessage(role: PromptRole.assistant, content: chat.messages[1].text, source: 'chatHistory'),
    ],
    worldInfo: scan,
    budget: const PromptBudget(maxContext: 4096, maxResponse: 512),
    userInput: 'What do you keep in the lamp room?',
  ));

  print('\nASSEMBLED PROMPT — ${assembled.messages.length} messages, '
      '${assembled.tokenCount} tokens');
  print('-' * 66);
  print(assembled.describe(preview: 74));
  print('-' * 66);

  // ---------------------------------------------------------------- regex + UI
  final scripts = [
    RegexScript(
      id: 'r1',
      scriptName: 'Hide reasoning',
      findRegex: '/<think>[\\s\\S]*?<\\/think>/g',
      replaceString: '',
      placement: [RegexPlacement.aiOutput],
    ),
  ];
  const raw = '<think>plotting</think>Seraphina turns the brass key.';
  print('\nREGEX  display : ${applyRegexScripts(raw, scripts, placement: RegexPlacement.aiOutput, isPrompt: false)}');
  print('REGEX  prompt  : ${applyRegexScripts(raw, scripts, placement: RegexPlacement.aiOutput, isPrompt: true)}');

  // ------------------------------------------------------------------- swipes
  final reply = chat.messages.last;
  reply.addSwipe('"Only the light," she says. "And the names of every ship that never came back."');
  print('\nSWIPES ${reply.swipes.length}  current=${reply.swipeId}');
  for (var i = 0; i < reply.swipes.length; i++) {
    print('  ${i == reply.swipeId ? '*' : ' '} $i: ${_clip(reply.swipes[i], 60)}');
  }

  // ------------------------------------------------------------------ json out
  final exported = TavernCard.fromJsonString(card.toJsonString());
  print('\nROUND-TRIP ${exported.name} / ${exported.data.characterBook?.entries.length ?? 0} lorebook entries');
  print('JSONL chat export: ${chat.toJsonl().split('\n').length} lines');
}

String _clip(String text, [int max = 58]) {
  final flat = text.replaceAll('\n', ' ').trim();
  return flat.length <= max ? flat : '${flat.substring(0, max)}…';
}

/// A complete CCv2 sample card with an embedded lorebook.
Map<String, dynamic> sampleCardJson() => jsonDecode('''
{
  "spec": "chara_card_v2",
  "spec_version": "2.0",
  "data": {
    "name": "Seraphina Vale",
    "description": "Seraphina is the lighthouse keeper of Greywake Point. Salt-crusted coat, ink-stained fingers, a ledger of every ship she has guided home.",
    "personality": "Patient, dry-humoured, quietly stubborn. Speaks in short sentences. Distrusts flattery.",
    "scenario": "A three-day storm has cut Greywake Point off from the mainland. You climbed the cliff path in the rain.",
    "first_mes": "*The lamp swings overhead. Seraphina does not look up from her ledger.*\\n\\nYou are early. The storm is not.",
    "mes_example": "<START>\\n{{user}}: Do you ever sleep?\\n{{char}}: I sleep when the light does not need me.\\n<START>\\n{{user}}: Why keep the ledger?\\n{{char}}: Someone has to remember the ships.",
    "creator_notes": "Slow-burn atmospheric roleplay.",
    "system_prompt": "",
    "post_history_instructions": "Stay in Seraphina's voice. Never narrate Mira's actions.",
    "alternate_greetings": ["*A gust slams the door shut behind you.*\\n\\nYou brought weather with you."],
    "tags": ["atmospheric", "slow burn", "female"],
    "creator": "demo",
    "character_version": "1.0",
    "extensions": {
      "depth_prompt": {"prompt": "Keep replies under 120 words.", "depth": 4, "role": "system"}
    },
    "character_book": {
      "name": "Greywake Point",
      "entries": [
        {
          "id": 0,
          "keys": ["lighthouse", "lamp", "lamp room"],
          "content": "The lighthouse lamp is a Fresnel lens of green glass, shipped from France in 1871. It must be wound every four hours.",
          "enabled": true,
          "insertion_order": 100,
          "extensions": {"position": 0, "depth": 4, "probability": 100, "useProbability": true}
        },
        {
          "id": 1,
          "keys": ["ledger", "ships", "names"],
          "content": "The ledger lists every vessel Seraphina has guided in and every one that never arrived. The last page is always blank.",
          "enabled": true,
          "insertion_order": 90,
          "extensions": {"position": 0, "depth": 4}
        },
        {
          "id": 2,
          "keys": ["storm"],
          "secondary_keys": ["cliff", "sea"],
          "selective": true,
          "selectiveLogic": 0,
          "content": "Storms at Greywake come from the southwest and last three days. The cliff path floods at the second switchback.",
          "enabled": true,
          "insertion_order": 80,
          "extensions": {"position": 1, "depth": 4, "selectiveLogic": 0}
        },
        {
          "id": 3,
          "keys": [],
          "content": "[Greywake Point, 1891. Rain, oil smoke, cold iron.]",
          "constant": true,
          "enabled": true,
          "insertion_order": 50,
          "extensions": {"position": 0, "depth": 4}
        }
      ]
    }
  }
}
''') as Map<String, dynamic>;
