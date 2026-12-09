// Self-check for the engine. Run with:
//   dart run tool/selftest.dart
//
// Kept dependency-free so it works before `dart pub get` has ever run.
import 'dart:convert';
import 'dart:typed_data';

import 'package:kst_core/kst_core.dart';

int _passed = 0;
int _failed = 0;
final List<String> _failures = [];

void check(String name, bool condition, [String? detail]) {
  if (condition) {
    _passed++;
  } else {
    _failed++;
    _failures.add(detail == null ? name : '$name — $detail');
    print('  FAIL  $name${detail == null ? '' : ' :: $detail'}');
  }
}

void group(String name) => print('\n[$name]');

void main() {
  group('macros');
  {
    final engine = MacroEngine();
    final ctx = MacroContext(
      charName: 'Seraphina',
      userName: 'Alex',
      description: 'A lighthouse keeper.',
      personality: 'Calm, observant.',
      scenario: 'Storm season.',
      personaDescription: 'A traveller.',
      now: DateTime(2026, 12, 9, 22, 5),
      chat: [
        MacroMessage(text: 'Who goes there?', name: 'Seraphina'),
        MacroMessage(text: 'Just me.', name: 'Alex', isUser: true),
      ],
      input: 'Hello',
      maxContext: 8192,
    );

    check('char', engine.substitute('{{char}} speaks', ctx) == 'Seraphina speaks');
    check('user', engine.substitute('{{user}} listens', ctx) == 'Alex listens');
    check('case-insensitive', engine.substitute('{{CHAR}} {{User}}', ctx) == 'Seraphina Alex');
    check('description', engine.substitute('{{description}}', ctx) == 'A lighthouse keeper.');
    check('persona', engine.substitute('{{persona}}', ctx) == 'A traveller.');
    check('newline', engine.substitute('a{{newline}}b', ctx) == 'a\nb');
    check('comment', engine.substitute('a{{//hidden}}b', ctx) == 'ab');
    check('input', engine.substitute('{{input}}', ctx) == 'Hello');
    check('lastMessage', engine.substitute('{{lastMessage}}', ctx) == 'Just me.');
    check('lastUserMessage', engine.substitute('{{lastUserMessage}}', ctx) == 'Just me.');
    check('lastCharMessage', engine.substitute('{{lastCharMessage}}', ctx) == 'Who goes there?');
    check('maxContext', engine.substitute('{{maxContext}}', ctx) == '8192');
    check('date', engine.substitute('{{date}}', ctx) == 'December 9th, 2026');
    check('weekday', engine.substitute('{{weekday}}', ctx) == 'Wednesday');
    check('isotime', engine.substitute('{{isotime}}', ctx) == '22:05');
    check('isodate', engine.substitute('{{isodate}}', ctx) == '2026-12-09');
    check('time12h', engine.substitute('{{time}}', ctx) == '10:05 PM');
    check('unknown kept', engine.substitute('{{unknownMacro}}', ctx) == '{{unknownMacro}}');

    // random / pick / roll
    final randomOut = engine.substitute('{{random::a,b,c}}', ctx);
    check('random in set', ['a', 'b', 'c'].contains(randomOut), randomOut);
    final rollOut = int.tryParse(engine.substitute('{{roll:1d1}}', ctx));
    check('roll 1d1 == 1', rollOut == 1, '$rollOut');
    final rollRange = int.tryParse(engine.substitute('{{roll:1d6}}', ctx));
    check('roll 1d6 in range', rollRange != null && rollRange >= 1 && rollRange <= 6, '$rollRange');

    // variables
    final vars = VariableStore();
    final varCtx = MacroContext(charName: 'C', userName: 'U', variables: vars);
    engine.substitute('{{setvar::hp::10}}', varCtx);
    check('setvar/getvar', engine.substitute('HP={{getvar::hp}}', varCtx) == 'HP=10');
    engine.substitute('{{addvar::hp::5}}', varCtx);
    check('addvar', engine.substitute('{{getvar::hp}}', varCtx) == '15');
    check('incvar', engine.substitute('{{incvar::hp}}', varCtx) == '16');
    check('decvar', engine.substitute('{{decvar::hp}}', varCtx) == '15');
    engine.substitute('{{setglobalvar::gold::99}}', varCtx);
    check('global var', engine.substitute('{{getglobalvar::gold}}', varCtx) == '99');
    check('var default', engine.substitute('{{getvar::missing::none}}', varCtx) == 'none');

    // nested macro expansion (setvar producing another macro)
    engine.substitute('{{setvar::alias::{{char}}}}', varCtx);
    check('nested var macro', engine.substitute('{{getvar::alias}}', varCtx) == 'C');

    // handlebars-lite
    const hb = HandlebarsLite();
    check(
      'hb if',
      hb.render('{{#if description}}D={{description}}{{else}}none{{/if}}', {'description': 'x'}) == 'D=x',
    );
    check(
      'hb if empty',
      hb.render('{{#if description}}D{{else}}none{{/if}}', {'description': ''}) == 'none',
    );
    check(
      'hb unless',
      hb.render('{{#unless description}}none{{/unless}}', {'description': ''}) == 'none',
    );
    check(
      'hb each',
      hb.render('{{#each items}}[{{this}}]{{/each}}', {
        'items': ['a', 'b']
      }) == '[a][b]',
    );
  }

  group('world info');
  {
    final book = WorldInfoBook(name: 'Test', entries: [
      WorldInfoEntry(
        uid: 1,
        keys: ['lighthouse'],
        content: 'The lighthouse is old.',
        order: 100,
      ),
      WorldInfoEntry(
        uid: 2,
        keys: ['storm'],
        content: 'Storms are frequent.',
        order: 90,
      ),
      WorldInfoEntry(
        uid: 3,
        keys: [],
        content: 'Always on.',
        constant: true,
        order: 50,
      ),
      WorldInfoEntry(
        uid: 4,
        keys: ['ghost'],
        secondaryKeys: ['night'],
        selective: true,
        selectiveLogic: WorldInfoLogic.andAny,
        content: 'Ghosts appear at night.',
        order: 80,
      ),
      WorldInfoEntry(
        uid: 5,
        keys: ['lighthouse'],
        content: 'Recursive hook: keeper.',
        order: 10,
      ),
      WorldInfoEntry(
        uid: 6,
        keys: ['keeper'],
        content: 'The keeper keeps the light.',
        order: 5,
      ),
    ]);

    final scanner = WorldInfoScanner(
      settings: const WorldInfoSettings(scanDepth: 4, maxRecursionSteps: 0),
    );
    final result = scanner.scan(
      books: [(book: book, isGlobal: false)],
      messages: const [ScanMessage(text: 'I walk to the lighthouse.')],
    );

    final uids = result.activations.map((a) => a.uid).toSet();
    check('key match', uids.contains(1), '$uids');
    check('constant match', uids.contains(3), '$uids');
    check('no false positive', !uids.contains(2), '$uids');
    check('order first', result.activations.first.uid == 1, '${result.activations.map((a) => a.uid)}');
    check('recursion off', !uids.contains(6), '$uids');

    final recursive = WorldInfoScanner(
      settings: const WorldInfoSettings(scanDepth: 4, maxRecursionSteps: 2, recursive: true),
    ).scan(
      books: [(book: book, isGlobal: false)],
      messages: const [ScanMessage(text: 'I walk to the lighthouse.')],
    );
    final recursiveUids = recursive.activations.map((a) => a.uid).toSet();
    check('recursion on', recursiveUids.contains(6), '$recursiveUids');

    // secondary keys
    final secondary = scanner.scan(
      books: [(book: book, isGlobal: false)],
      messages: const [ScanMessage(text: 'A ghost at night.')],
    );
    check('secondary satisfied', secondary.activations.any((a) => a.uid == 4));

    final secondaryMiss = scanner.scan(
      books: [(book: book, isGlobal: false)],
      messages: const [ScanMessage(text: 'A ghost at noon.')],
    );
    check('secondary miss', !secondaryMiss.activations.any((a) => a.uid == 4));

    // case sensitivity
    final caseBook = WorldInfoBook(name: 'C', entries: [
      WorldInfoEntry(uid: 9, keys: ['Storm'], content: 'x'),
    ]);
    final caseSensitive = WorldInfoScanner(
      settings: const WorldInfoSettings(caseSensitive: true),
    ).scan(books: [(book: caseBook, isGlobal: false)], messages: const [ScanMessage(text: 'storm')]);
    check('case sensitive miss', caseSensitive.activations.isEmpty);

    // probability
    final probBook = WorldInfoBook(name: 'P', entries: [
      WorldInfoEntry(uid: 10, keys: ['x'], content: 'y', probability: 0, useProbability: true),
    ]);
    final prob = WorldInfoScanner().scan(
      books: [(book: probBook, isGlobal: false)],
      messages: const [ScanMessage(text: 'x')],
    );
    check('probability 0 never fires', prob.activations.isEmpty);

    // token budget
    final budgetBook = WorldInfoBook(name: 'B', entries: [
      WorldInfoEntry(uid: 11, keys: ['a'], content: 'x' * 400, order: 100),
      WorldInfoEntry(uid: 12, keys: ['a'], content: 'x' * 400, order: 90),
    ]);
    final budget = WorldInfoScanner(
      settings: const WorldInfoSettings(tokenBudget: 50),
    ).scan(books: [(book: budgetBook, isGlobal: false)], messages: const [ScanMessage(text: 'a')]);
    check('token budget limits entries', budget.activations.isEmpty, '${budget.usedTokens}');

    // groups pick exactly one
    final groupBook = WorldInfoBook(name: 'G', entries: [
      WorldInfoEntry(uid: 13, keys: ['a'], content: 'one', group: 'g1', groupWeight: 100),
      WorldInfoEntry(uid: 14, keys: ['a'], content: 'two', group: 'g1', groupWeight: 100),
    ]);
    final grouped = WorldInfoScanner().scan(
      books: [(book: groupBook, isGlobal: false)],
      messages: const [ScanMessage(text: 'a')],
    );
    check('group yields one', grouped.activations.length == 1, '${grouped.activations.length}');
  }

  group('character card');
  {
    final v2 = {
      'spec': 'chara_card_v2',
      'spec_version': '2.0',
      'data': {
        'name': 'Seraphina',
        'description': 'A keeper.',
        'personality': 'Calm',
        'scenario': 'Storm',
        'first_mes': 'Hello.',
        'mes_example': '<START>\n{{user}}: hi\n{{char}}: hello',
        'alternate_greetings': ['Hi there.'],
        'tags': ['test'],
        'extensions': {
          'depth_prompt': {'prompt': 'Stay in character.', 'depth': 4, 'role': 'system'}
        },
        'character_book': {
          'name': 'Keeper lore',
          'entries': [
            {
              'id': 1,
              'keys': ['lighthouse'],
              'content': 'Old tower.',
              'enabled': true,
              'insertion_order': 10,
              'extensions': {'position': 0, 'depth': 4},
            }
          ]
        },
      }
    };

    final card = TavernCard.fromJson(v2);
    check('v2 name', card.name == 'Seraphina', card.name);
    check('v2 spec', card.spec == TavernCard.specV2);
    check('v2 greetings', card.data.allGreetings.length == 2, '${card.data.allGreetings}');
    check('v2 depth prompt', card.data.depthPrompt.prompt == 'Stay in character.');
    check('v2 book', card.data.characterBook?.entries.length == 1);
    check('v2 book keys', card.data.characterBook!.entries.first.keys.first == 'lighthouse');

    final v1 = {
      'char_name': 'Old',
      'char_persona': 'An old card.',
      'world_scenario': 'Village',
      'char_greeting': 'Hey.',
      'example_dialogue': 'x',
    };
    final legacy = TavernCard.fromJson(v1);
    check('v1 name', legacy.name == 'Old', legacy.name);
    check('v1 description', legacy.data.description == 'An old card.');
    check('v1 spec', legacy.spec == TavernCard.specV1);

    // Round-trip through JSON
    final round = TavernCard.fromJsonString(card.toJsonString());
    check('round trip name', round.name == 'Seraphina');
    check('round trip book', round.data.characterBook?.entries.length == 1);

    // PNG embed / extract
    final minimalPng = _minimalPng();
    final embedded = exportCardToPng(card, minimalPng);
    check('png signature', looksLikePng(embedded));
    final chunks = readTextChunks(embedded);
    check('png has chara', chunks.containsKey('chara'));
    check('png has ccv3', chunks.containsKey('ccv3'));
    final imported = importCardBytes(embedded);
    check('png import name', imported.card.name == 'Seraphina', imported.card.name);
    check('png import keeps avatar', imported.card.avatar != null);

    // JSON import
    final fromJson = importCardBytes(Uint8List.fromList(utf8.encode(card.toJsonString())));
    check('json import', fromJson.card.name == 'Seraphina');
  }

  group('prompt assembly');
  {
    final character = CharacterData(
      name: 'Seraphina',
      description: 'A lighthouse keeper.',
      personality: 'Calm.',
      scenario: 'A storm at sea.',
      firstMessage: 'Hello there.',
      messageExample: '<START>\n{{user}}: hi\n{{char}}: hello',
      systemPrompt: '',
      postHistoryInstructions: '',
    );

    final book = WorldInfoBook(name: 'L', entries: [
      WorldInfoEntry(uid: 1, keys: ['lighthouse'], content: 'The tower is tall.'),
    ]);
    final worldInfo = WorldInfoScanner().scan(
      books: [(book: book, isGlobal: false)],
      messages: const [ScanMessage(text: 'I see the lighthouse.')],
    );

    final preset = PromptPreset(name: 'default');
    final assembler = PromptAssembler();
    final assembled = assembler.assemble(PromptAssemblyInput(
      preset: preset,
      character: character,
      persona: const Persona(name: 'Alex', description: 'A traveller.'),
      history: const [
        PromptMessage(role: PromptRole.user, content: 'Hello', source: 'chatHistory'),
        PromptMessage(role: PromptRole.assistant, content: 'Hi.', source: 'chatHistory'),
      ],
      worldInfo: worldInfo,
      userInput: 'Tell me about the lighthouse.',
    ));

    final sources = assembled.messages.map((m) => m.source).toList();
    check('has main', sources.contains('main'), '$sources');
    check('has world info before', sources.contains('worldInfoBefore'), '$sources');
    check('has char description', sources.contains('charDescription'), '$sources');
    check('has persona', sources.contains('personaDescription'), '$sources');
    check('has examples', sources.contains('dialogueExamples'), '$sources');
    check('has history', sources.contains('chatHistory'), '$sources');
    check('has jailbreak', sources.contains('jailbreak'), '$sources');
    check('main before history', sources.indexOf('main') < sources.indexOf('chatHistory'), '$sources');
    check('jailbreak after history', sources.indexOf('jailbreak') > sources.indexOf('chatHistory'), '$sources');
    check('world info rendered', assembled.messages.any((m) => m.content.contains('The tower is tall.')));
    check('macros expanded', !assembled.messages.any((m) => m.content.contains('{{char}}')),
        assembled.messages.map((m) => m.content).join('|'));
    check('tokens counted', assembled.tokenCount > 0, '${assembled.tokenCount}');

    // depth injection
    final withDepth = PromptAssembler().assemble(PromptAssemblyInput(
      preset: PromptPreset(prompts: [
        ...defaultPromptOrder(),
        PromptItem(
          id: 'note',
          name: 'Author note',
          content: 'Remember the storm.',
          injectionPosition: InjectionPosition.absolute,
          injectionDepth: 1,
          injectionOrder: 100,
        ),
      ]),
      character: character,
      persona: const Persona(name: 'Alex'),
      history: const [
        PromptMessage(role: PromptRole.user, content: 'one', source: 'chatHistory'),
        PromptMessage(role: PromptRole.assistant, content: 'two', source: 'chatHistory'),
      ],
    ));
    final noteIndex = withDepth.messages.indexWhere((m) => m.content.contains('Remember the storm.'));
    final lastHistoryIndex =
        withDepth.messages.lastIndexWhere((m) => m.source == 'chatHistory');
    check('depth injection placed', noteIndex > 0 && noteIndex < lastHistoryIndex,
        'note=$noteIndex lastHistory=$lastHistoryIndex');

    // budget trimming
    final longHistory = List.generate(
      40,
      (i) => PromptMessage(role: PromptRole.assistant, content: 'x' * 400, source: 'chatHistory'),
    );
    final trimmed = PromptAssembler().assemble(PromptAssemblyInput(
      preset: preset,
      character: character,
      persona: const Persona(name: 'Alex'),
      history: longHistory,
      budget: const PromptBudget(maxContext: 1000, maxResponse: 200),
    ));
    check('budget trimmed history', trimmed.droppedHistory > 0, '${trimmed.droppedHistory}');
    check('budget respected', trimmed.tokenCount <= 800, '${trimmed.tokenCount}');
  }

  group('regex scripts');
  {
    final scripts = [
      RegexScript(
        id: '1',
        scriptName: 'Strip think tags',
        findRegex: '/<think>[\\s\\S]*?<\\/think>/g',
        replaceString: '',
        placement: [RegexPlacement.aiOutput],
      ),
      RegexScript(
        id: '2',
        scriptName: 'Uppercase names',
        findRegex: '/seraphina/gi',
        replaceString: 'Seraphina',
        placement: [RegexPlacement.aiOutput, RegexPlacement.userInput],
      ),
      RegexScript(
        id: '3',
        scriptName: 'Prompt only',
        findRegex: '/badword/g',
        replaceString: 'goodword',
        placement: [RegexPlacement.userInput],
        promptOnly: true,
      ),
    ];

    final out = applyRegexScripts(
      '<think>secret</think> seraphina said badword',
      scripts,
      placement: RegexPlacement.aiOutput,
      isPrompt: false,
    );
    check('strip think', !out.contains('think'), out);
    check('case replace', out.contains('Seraphina'), out);

    final promptOnlySkipped = applyRegexScripts(
      'badword',
      scripts,
      placement: RegexPlacement.userInput,
      isPrompt: false,
    );
    check('promptOnly skipped on display', promptOnlySkipped == 'badword', promptOnlySkipped);

    final promptOnlyApplied = applyRegexScripts(
      'badword',
      scripts,
      placement: RegexPlacement.userInput,
      isPrompt: true,
    );
    check('promptOnly applied on prompt', promptOnlyApplied == 'goodword', promptOnlyApplied);

    final literal = parseRegexLiteral('/foo/gi');
    check('regex literal pattern', literal.pattern == 'foo');
    check('regex literal flags', literal.caseSensitive == false && literal.global);
  }

  group('chat');
  {
    final chat = Chat(id: 'c1', characterName: 'Seraphina');
    final msg = chat.addAssistant('Hello.');
    check('one message', chat.messages.length == 1);
    check('text', msg.text == 'Hello.');

    msg.addSwipe('Hi there.');
    check('swipe added', msg.swipes.length == 2);
    check('swipe selected last', msg.swipeId == 1 && msg.text == 'Hi there.');
    msg.previousSwipe();
    check('prev swipe', msg.text == 'Hello.');
    msg.previousSwipe();
    check('prev at start returns false', msg.text == 'Hello.');
    msg.nextSwipe();
    check('next swipe', msg.text == 'Hi there.');

    chat.addUser('Yo.');
    final branch = chat.branch(0);
    check('branch length', branch.messages.length == 1, '${branch.messages.length}');
    check('branch copies', branch.messages.first.text == 'Hi there.');

    final jsonl = chat.toJsonl();
    final restored = Chat.fromJsonl(jsonl, id: 'c2');
    check('jsonl round trip', restored.messages.length == chat.messages.length);
    check('jsonl swipes kept', restored.messages.first.swipes.length == 2);

    chat.messages[1].hidden = true;
    check('visible filters hidden', chat.visibleMessages.length == 1, '${chat.visibleMessages.length}');

    final scheduler = GroupTurnScheduler(members: ['A', 'B', 'C']);
    final turns = [scheduler.next(), scheduler.next(), scheduler.next(), scheduler.next()];
    check('round robin', turns.join(',') == 'A,B,C,A', turns.join(','));
  }

  group('variables');
  {
    final store = VariableStore();
    store.setLocal('HP', '10');
    check('case-insensitive keys', store.getLocal('hp') == '10');
    store.addLocal('hp', 5);
    check('add numeric', store.getLocal('hp') == '15');
    store.setGlobal('gold', 3);
    check('global', store.getGlobal('gold') == '3');
    final encoded = store.encode();
    final decoded = VariableStore.decode(encoded);
    check('encode/decode', decoded.getLocal('hp') == '15' && decoded.getGlobal('gold') == '3');
    store.setIndexed('inventory', 1, 'torch');
    check('indexed set', store.getIndexed('inventory', 1) == 'torch');
  }

  print('\n${'=' * 46}');
  print('passed: $_passed   failed: $_failed');
  if (_failed > 0) {
    print('\nfailures:');
    for (final f in _failures) {
      print('  - $f');
    }
  }
  print('=' * 46);
}

/// Builds a structurally valid (but pixel-less) PNG: signature + IHDR + IEND.
Uint8List _minimalPng() {
  final ihdr = PngChunk('IHDR', Uint8List.fromList([
    0, 0, 0, 1, // width 1
    0, 0, 0, 1, // height 1
    8, // bit depth
    6, // color type RGBA
    0, 0, 0, // compression, filter, interlace
  ]));
  return buildPng([ihdr, PngChunk('IEND', Uint8List(0))]);
}
