// Verifies the Kelivo ↔ kst_core bridge end to end.
//   dart run tool/selftest.dart
import 'dart:convert';

import 'package:kst_bridge/kst_bridge.dart';

int passed = 0;
final List<String> failures = [];

void check(String name, bool ok, [String? detail]) {
  if (ok) {
    passed++;
  } else {
    failures.add('$name${detail == null ? '' : ' :: $detail'}');
    print('  FAIL  $name${detail == null ? '' : ' :: $detail'}');
  }
}

/// A world book exactly as Kelivo stores it (`WorldBook.toJson()`).
Map<String, dynamic> kelivoBook() => {
      'id': 'wb-1',
      'name': 'Greywake',
      'description': 'Lighthouse lore',
      'enabled': true,
      'entries': [
        {
          'id': 'e1',
          'name': 'Lamp',
          'enabled': true,
          'priority': 100,
          'position': 'AFTER_SYSTEM_PROMPT',
          'content': 'The Fresnel lens is green glass, wound every four hours.',
          'injectDepth': 4,
          'role': 'USER',
          'keywords': ['lighthouse', 'lamp'],
          'useRegex': false,
          'caseSensitive': false,
          'scanDepth': 4,
          'constantActive': false,
          'sticky': 0,
          'cooldown': 0,
          'delay': 0,
        },
        {
          'id': 'e2',
          'name': 'Always',
          'enabled': true,
          'priority': 50,
          'position': 'BEFORE_SYSTEM_PROMPT',
          'content': '[Greywake Point, 1891.]',
          'injectDepth': 4,
          'role': 'USER',
          'keywords': <String>[],
          'useRegex': false,
          'caseSensitive': false,
          'scanDepth': 4,
          'constantActive': true,
          'sticky': 0,
          'cooldown': 0,
          'delay': 0,
        },
        {
          'id': 'e3',
          'name': 'Disabled',
          'enabled': false,
          'priority': 10,
          'position': 'AT_DEPTH',
          'content': 'should never appear',
          'injectDepth': 2,
          'role': 'USER',
          'keywords': ['lighthouse'],
          'useRegex': false,
          'caseSensitive': false,
          'scanDepth': 4,
          'constantActive': false,
          'sticky': 0,
          'cooldown': 0,
          'delay': 0,
        },
      ],
    };

Map<String, dynamic> character() => {
      'spec': 'chara_card_v2',
      'spec_version': '2.0',
      'data': {
        'name': 'Seraphina',
        'description': 'Keeper of the light.',
        'personality': 'Dry.',
        'scenario': 'Storm season.',
        'first_mes': 'You are early.',
        'mes_example': '<START>\n{{user}}: hi\n{{char}}: hello',
        'system_prompt': '',
        'post_history_instructions': '',
        'extensions': <String, dynamic>{},
      }
    };

void main() {
  print('[bridge conversion]');
  final book = bookFromKelivo(kelivoBook());
  check('book name', book.name == 'Greywake');
  check('entry count', book.entries.length == 3, '${book.entries.length}');
  check('disabled mapped', book.entries[2].disable);
  check('constant mapped', book.entries[1].constant);
  check('position mapped', book.entries[0].position.name == 'after', book.entries[0].position.name);
  check('keys mapped', book.entries[0].keys.length == 2);

  final roundTrip = bookToKelivo(book);
  check('round trip id', roundTrip['id'] == 'wb-1', '${roundTrip['id']}');
  check('round trip entry id', (roundTrip['entries'] as List).first['id'] == 'e1');
  check('round trip position', (roundTrip['entries'] as List).first['position'] == 'AFTER_SYSTEM_PROMPT');

  print('[assembly]');
  final messages = <Map<String, dynamic>>[
    {'role': 'user', 'content': 'I climb to the lighthouse.'},
    {'role': 'assistant', 'content': 'The door opens.'},
  ];

  final result = assembleForSend(
    kelivoBooks: [kelivoBook()],
    kelivoMessages: messages,
    characterData: character(),
    personaName: 'Mira',
    personaDescription: 'A cartographer.',
    userInput: 'What is in the lamp room?',
  );

  final wire = result.prompt.messages;
  final joined = wire.map((m) => m.content).join('\n');
  check('has world info content', joined.contains('Fresnel lens'), 'missing lorebook text');
  check('has constant entry', joined.contains('1891'), 'missing constant entry');
  check('disabled entry absent', !joined.contains('should never appear'));
  check('persona present', joined.contains('A cartographer.'));
  check('char description present', joined.contains('Keeper of the light.'));
  check('mira name substituted', !joined.contains('{{user}}'), 'macro left unexpanded');
  check('user input present', joined.contains('What is in the lamp room?'));
  check('token count', result.prompt.tokenCount > 0, '${result.prompt.tokenCount}');
  check('activation recorded', result.activation.activations.length >= 2,
      '${result.activation.activations.length}');

  print('[diagnostics]');
  final diag = result.toDiagnostics();
  check('diag messages', (diag['messages'] as List).isNotEmpty);
  check('diag activated', (diag['activated'] as List).isNotEmpty);
  check('diag tokens', (diag['tokenCount'] as int) > 0);

  print('[lorebook interchange]');
  final tavernJson = exportKelivoBookToTavernJson(kelivoBook());
  final decoded = jsonDecode(tavernJson) as Map<String, dynamic>;
  check('tavern export has entries', decoded['entries'] is Map);
  final back = importTavernJsonToKelivo(tavernJson, name: 'Greywake');
  check('reimport entries', (back['entries'] as List).length == 3, '${(back['entries'] as List).length}');
  check('reimport content', jsonEncode(back).contains('Fresnel lens'));

  print('\n${'=' * 40}');
  print('passed: $passed   failed: ${failures.length}');
  for (final f in failures) {
    print('  - $f');
  }
  print('=' * 40);
}
