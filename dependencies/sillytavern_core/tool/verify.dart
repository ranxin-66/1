/// Zero-dependency verification harness.
///
/// Run with: `dart run tool/verify.dart`
///
/// This exists so the package can be validated on machines that cannot resolve
/// `package:test` (the on-device Linux sandbox, an offline CI box). It exercises
/// the same code paths the real test suite does, against real SillyTavern
/// fixtures, and exits non-zero on the first hard failure.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../lib/sillytavern_core.dart';

int _passed = 0;
final List<String> _failures = <String>[];
String _group = '';

void group(String name) {
  _group = name;
  stdout.writeln('\n\x1B[1m$name\x1B[0m');
}

void check(String name, bool condition, [String? detail]) {
  if (condition) {
    _passed++;
    stdout.writeln('  \x1B[32m✓\x1B[0m $name');
  } else {
    _failures.add('[$_group] $name${detail == null ? '' : ' — $detail'}');
    stdout.writeln(
        '  \x1B[31m✗\x1B[0m $name${detail == null ? '' : '\n      $detail'}');
  }
}

void eq(String name, Object? actual, Object? expected) {
  final ok = '$actual' == '$expected';
  check(
    name,
    ok,
    ok
        ? null
        : 'expected ${jsonEncode(expected)}\n      actual   ${jsonEncode(actual)}',
  );
}

Future<void> main() async {
  final fixtures = Directory('test/fixtures');

  // ---------------------------------------------------------------------------
  group('Macro engine — names, card fields, system');
  // ---------------------------------------------------------------------------
  final ctx = MacroContext(
    charName: 'Seraphina',
    userName: 'Kai',
    description: 'A lighthouse keeper.',
    personality: 'Quiet, watchful.',
    scenario: 'A storm over the bay.',
    persona: 'Kai, a stranded sailor.',
    firstMessage: 'The light sweeps past you.',
    alternateGreetings: const <String>['Alt one.', 'Alt two.'],
    charVersion: '1.2',
    mesExamplesRaw: '<START>',
    model: 'gpt-5.6-terra',
    maxContext: 4095,
    maxPrompt: 3795,
    maxResponse: 300,
    input: 'draft text',
    now: DateTime(2026, 3, 9, 14, 5, 7),
  );
  final engine = MacroEngine(ctx, random: math.Random(7));

  eq('{{char}}', engine.expand('{{char}}'), 'Seraphina');
  eq('{{user}}', engine.expand('{{user}}'), 'Kai');
  eq('{{description}}', engine.expand('{{description}}'),
      'A lighthouse keeper.');
  eq('{{charPersonality}}', engine.expand('{{charPersonality}}'),
      'Quiet, watchful.');
  eq('{{persona}}', engine.expand('{{persona}}'), 'Kai, a stranded sailor.');
  eq('{{charVersion}}', engine.expand('{{charVersion}}'), '1.2');
  eq('{{greeting}}', engine.expand('{{greeting}}'),
      'The light sweeps past you.');
  eq('{{greeting::1}}', engine.expand('{{greeting::1}}'), 'Alt one.');
  eq('{{greeting::2}}', engine.expand('{{greeting::2}}'), 'Alt two.');
  eq('{{greeting::9}}', engine.expand('{{greeting::9}}'), '');
  eq('{{model}}', engine.expand('{{model}}'), 'gpt-5.6-terra');
  eq('{{maxContext}}', engine.expand('{{maxContext}}'), '4095');
  eq('{{input}}', engine.expand('{{input}}'), 'draft text');
  eq('{{group}} falls back to char', engine.expand('{{group}}'), 'Seraphina');

  group('Macro engine — utility');
  eq('{{space}}', engine.expand('{{space}}'), ' ');
  eq('{{space::3}}', engine.expand('{{space::3}}'), '   ');
  eq('{{newline}}', engine.expand('{{newline}}'), '\n');
  eq('{{newline::2}}', engine.expand('{{newline::2}}'), '\n\n');
  eq('{{noop}}', engine.expand('{{noop}}'), '');
  eq('{{reverse::abc}}', engine.expand('{{reverse::abc}}'), 'cba');
  eq('{{// a comment}}', engine.expand('a{{// note}}b'), 'ab');
  eq('{{comment}} alias', engine.expand('a{{comment note}}b'), 'ab');
  eq('unknown macro is left intact', engine.expand('x{{nope}}y'), 'x{{nope}}y');
  eq(
    '{{trim}} eats surrounding newlines',
    engine.expand('A\n{{trim}}\n\nB'),
    'AB',
  );

  group('Macro engine — conditionals');
  eq('if truthy', engine.expand('{{if description}}yes{{/if}}'), 'yes');
  // A bare, unregistered word is truthy in ST too — only empty resolves falsy.
  eq('bare word condition is truthy',
      engine.expand('{{if nothingHere}}yes{{/if}}'), 'yes');
  eq('empty condition is falsy',
      engine.expand('{{if {{getvar::nothing}}}}yes{{/if}}'), '');
  eq(
    'if/else picks the else branch',
    engine.expand('{{if {{getvar::nothing}}}}yes{{else}}no{{/if}}'),
    'no',
  );
  eq(
    'inverted condition',
    engine.expand('{{if !description}}yes{{else}}no{{/if}}'),
    'no',
  );
  eq(
    'falsy literal "0"',
    engine.expand('{{if 0}}a{{else}}b{{/if}}'),
    'b',
  );
  eq(
    'falsy literal "false"',
    engine.expand('{{if false}}a{{else}}b{{/if}}'),
    'b',
  );
  eq(
    'nested if blocks',
    engine.expand(
      '{{if description}}outer {{if personality}}inner{{/if}}{{/if}}',
    ),
    'outer inner',
  );
  eq(
    'if resolves a nested macro condition',
    engine.expand('{{if {{getvar::missing}}}}a{{else}}b{{/if}}'),
    'b',
  );
  ctx.setLocal('flag', 'on');
  eq(
    'if resolves a variable shorthand condition',
    engine.expand('{{if .flag}}a{{else}}b{{/if}}'),
    'a',
  );

  group('Macro engine — variables');
  eq('setvar produces nothing', engine.expand('{{setvar::mood::tense}}'), '');
  eq('getvar reads it back', engine.expand('{{getvar::mood}}'), 'tense');
  eq('shorthand read', engine.expand('{{.mood}}'), 'tense');
  eq(
    'addvar appends to a string',
    () {
      engine.expand('{{addvar::mood::-ish}}');
      return engine.expand('{{getvar::mood}}');
    }(),
    'tense-ish',
  );
  eq(
    'incvar returns the new value',
    () {
      engine.expand('{{setvar::count::1}}');
      return engine.expand('{{incvar::count}}');
    }(),
    '2',
  );
  eq(
    'decvar on a missing var starts at -1',
    engine.expand('{{decvar::nope}}'),
    '-1',
  );
  eq(
    'addvar is numeric for numeric strings',
    () {
      engine.expand('{{setvar::n::10}}');
      engine.expand('{{addvar::n::5}}');
      return engine.expand('{{getvar::n}}');
    }(),
    '15',
  );
  eq(
    'hasvar',
    engine.expand('{{hasvar::mood}}'),
    'true',
  );
  eq(
    'setglobalvar/getglobalvar',
    () {
      engine.expand('{{setglobalvar::g::1}}');
      return engine.expand('{{getglobalvar::g}}');
    }(),
    '1',
  );
  eq('deletevar then getvar', () {
    engine.expand('{{deletevar::mood}}');
    return engine.expand('{{getvar::mood}}');
  }(), '');

  group('Macro engine — random, dice, time');
  final randomValues = <String>{};
  for (var i = 0; i < 40; i++) {
    randomValues.add(engine.expand('{{random::a::b::c}}'));
  }
  check(
    '{{random}} only returns listed values',
    randomValues.every((v) => const <String>{'a', 'b', 'c'}.contains(v)),
    randomValues.join(','),
  );
  final pickValues = <String>{};
  for (var i = 0; i < 40; i++) {
    pickValues.add(engine.expand('{{pick::a::b::c}}'));
  }
  check(
    '{{pick}} is stable across calls',
    pickValues.length == 1,
    pickValues.join(','),
  );
  eq('{{roll::1d1}} always rolls 1', engine.expand('{{roll::1d1}}'), '1');
  eq('{{roll::6}} means 1d6', engine.expand('{{roll::6}}').length <= 2, true);
  final rollRange = <int>{};
  for (var i = 0; i < 80; i++) {
    rollRange.add(int.parse(engine.expand('{{roll::1d6}}')));
  }
  check(
    '{{roll::1d6}} stays within 1..6',
    rollRange.every((v) => v >= 1 && v <= 6),
    rollRange.join(','),
  );
  eq('{{time}} is HH:mm', engine.expand('{{time}}'), '14:05');
  eq('{{isotime}}', engine.expand('{{isotime}}'), '14:05');
  eq('{{isodate}}', engine.expand('{{isodate}}'), '2026-03-09');
  eq('{{weekday}}', engine.expand('{{weekday}}'), 'Monday');
  eq('{{date}}', engine.expand('{{date}}'), 'March 9, 2026');
  eq(
    '{{datetimeformat::YYYY-MM-DD HH:mm}}',
    engine.expand('{{datetimeformat::YYYY-MM-DD HH:mm}}'),
    '2026-03-09 14:05',
  );

  group('Macro engine — chat');
  final chatCtx = MacroContext(
    charName: 'Seraphina',
    userName: 'Kai',
    chat: <MacroChatMessage>[
      const MacroChatMessage(text: 'Hello.', isUser: true),
      const MacroChatMessage(text: 'You came back.', isUser: false),
      const MacroChatMessage(text: 'I did.', isUser: true),
      const MacroChatMessage(
        text: 'The lamp is lit.',
        isUser: false,
        swipes: <String>['a', 'b', 'c'],
        swipeId: 1,
      ),
    ],
  );
  final chatEngine = MacroEngine(chatCtx);
  eq('{{lastMessage}}', chatEngine.expand('{{lastMessage}}'),
      'The lamp is lit.');
  eq('{{lastUserMessage}}', chatEngine.expand('{{lastUserMessage}}'), 'I did.');
  eq(
    '{{lastCharMessage}}',
    chatEngine.expand('{{lastCharMessage}}'),
    'The lamp is lit.',
  );
  eq('{{lastMessageId}}', chatEngine.expand('{{lastMessageId}}'), '3');
  eq('{{allChatRange}}', chatEngine.expand('{{allChatRange}}'), '0-3');
  eq('{{currentSwipeId}} is 1-based', chatEngine.expand('{{currentSwipeId}}'),
      '2');
  eq('{{lastSwipeId}}', chatEngine.expand('{{lastSwipeId}}'), '3');

  group('Macro engine — {{original}} inside a prompt override');
  final overrideCtx = MacroContext(
    charName: 'Seraphina',
    userName: 'Kai',
    original: 'Original instruction.',
  );
  eq(
    '{{original}} substitution',
    MacroEngine(overrideCtx).expand('Before {{original}} after'),
    'Before Original instruction. after',
  );

  // ---------------------------------------------------------------------------
  group('World Info — real SillyTavern export');
  // ---------------------------------------------------------------------------
  final eldoria = File('${fixtures.path}/eldoria.json');
  if (!eldoria.existsSync()) {
    check('fixture eldoria.json present', false, eldoria.path);
  } else {
    final book = WorldInfoBook.fromBytes(
      Uint8List.fromList(await eldoria.readAsBytes()),
    );
    check('parsed entries', book.entries.isNotEmpty, '${book.entries.length}');
    check(
      'entries carry content',
      book.entries.every((e) => e.content.isNotEmpty),
    );
    check(
      'entries carry keys or are constant',
      book.entries.every((e) => e.key.isNotEmpty || e.constant),
      book.entries
          .where((e) => e.key.isEmpty && !e.constant)
          .map((e) => e.comment)
          .join(','),
    );
    check(
      'uid values are unique',
      book.entries.map((e) => e.uid).toSet().length == book.entries.length,
    );
    check(
      'position values are in 0..6',
      book.entries.every(
        (e) => e.position.wireValue >= 0 && e.position.wireValue <= 6,
      ),
    );
    check(
      'role values are in 0..2',
      book.entries.every(
        (e) => e.role.wireValue >= 0 && e.role.wireValue <= 2,
      ),
    );

    // Round-trip: serialise then re-parse; nothing may be lost.
    final roundTripped = WorldInfoBook.fromBytes(
      Uint8List.fromList(utf8.encode(jsonEncode(book.toJson()))),
    );
    eq(
      'round-trip preserves entry count',
      roundTripped.entries.length,
      book.entries.length,
    );
    eq(
      'round-trip preserves uid order',
      roundTripped.entries.map((e) => e.uid).join(','),
      book.entries.map((e) => e.uid).join(','),
    );
    final first = book.entries.first;
    final firstBack = roundTripped.entries.first;
    eq('round-trip content', firstBack.content, first.content);
    eq('round-trip position', firstBack.position, first.position);
    eq('round-trip role', firstBack.role, first.role);
    eq('round-trip order', firstBack.order, first.order);
    eq('round-trip sticky', firstBack.sticky, first.sticky);
    eq('round-trip cooldown', firstBack.cooldown, first.cooldown);
    eq('round-trip keys', firstBack.key.join('|'), first.key.join('|'));

    // Hand-built shapes that appear in the wild.
    final arrayShape = WorldInfoBook.fromJson(<String, Object?>{
      'entries': <Object?>[
        <String, Object?>{
          'uid': 0,
          'key': <String>['a'],
          'content': 'A'
        },
        <String, Object?>{
          'uid': 1,
          'key': <String>['b'],
          'content': 'B'
        },
      ],
    });
    eq('array-shaped entries', arrayShape.entries.length, 2);
    final bareShape = WorldInfoBook.fromJson(<String, Object?>{
      '0': <String, Object?>{
        'key': <String>['x'],
        'content': 'X'
      },
    });
    eq('bare uid map', bareShape.entries.length, 1);
    eq('bare uid map uid', bareShape.entries.first.uid, 0);
    final dupShape = WorldInfoBook.fromJson(<String, Object?>{
      'entries': <Object?>[
        <String, Object?>{'uid': 5, 'content': 'first'},
        <String, Object?>{'uid': 5, 'content': 'second'},
      ],
    });
    eq('duplicate uids are re-keyed, not dropped', dupShape.entries.length, 2);
    check(
      're-keyed uids stay unique',
      dupShape.entries.map((e) => e.uid).toSet().length == 2,
    );
    eq(
      'both entries survive',
      dupShape.entries.map((e) => e.content).join(','),
      'first,second',
    );
  }

  // ---------------------------------------------------------------------------
  group('Character card — JSON shapes');
  // ---------------------------------------------------------------------------
  final v2 = CharaCard.fromJson(<String, Object?>{
    'spec': 'chara_card_v2',
    'spec_version': '2.0',
    'data': <String, Object?>{
      'name': 'Seraphina',
      'description': 'A lighthouse keeper.',
      'personality': 'Quiet.',
      'scenario': 'A storm.',
      'first_mes': 'The light sweeps past you.',
      'mes_example': '<START>',
      'creator_notes': 'Made for testing.',
      'system_prompt': 'Stay in character.',
      'post_history_instructions': 'Keep it short.',
      'alternate_greetings': <String>['Alt one.', 'Alt two.'],
      'tags': <String>['test', 'lighthouse'],
      'creator': 'lead',
      'character_version': '1.2',
      'character_book': <String, Object?>{
        'name': 'Seraphina lore',
        'scan_depth': 4,
        'entries': <Object?>[
          <String, Object?>{
            'keys': <String>['lamp', 'light'],
            'content': 'The lamp is old.',
            'insertion_order': 10,
            'enabled': true,
            'position': 'after_char',
          },
          <String, Object?>{
            'keys': <String>['storm'],
            'content': 'The storm is unnatural.',
            'position': 'before_char',
          },
        ],
      },
      'extensions': <String, Object?>{'talkativeness': '0.5'},
    },
  });
  eq('v2 spec detected', v2.spec, CharaCardSpec.v2);
  eq('v2 name', v2.name, 'Seraphina');
  eq('v2 greetings', v2.allGreetings.length, 3);
  eq('v2 tags', v2.tags.join(','), 'test,lighthouse');
  eq('v2 systemPrompt', v2.systemPrompt, 'Stay in character.');
  eq('v2 postHistory', v2.postHistoryInstructions, 'Keep it short.');
  check('v2 has lorebook', v2.hasLorebook);
  eq('v2 lorebook entries', v2.characterBook!.entries.length, 2);
  eq(
    'lorebook positions',
    v2.characterBook!.entries.map((e) => e.position.wireName).join(','),
    'after_char,before_char',
  );
  eq('lorebook scan depth', v2.characterBook!.scanDepth, 4);
  eq(
    'lorebook insertion order',
    v2.characterBook!.entries.first.insertionOrder,
    10,
  );

  final v1 = CharaCard.fromJson(<String, Object?>{
    'name': 'Flat Card',
    'description': 'Old style.',
    'first_mes': 'Hi.',
    'personality': 'Blunt.',
    'scenario': 'Nowhere.',
    'mes_example': '',
    'creatorcomment': 'legacy note',
  });
  eq('v1 spec detected', v1.spec, CharaCardSpec.v1);
  eq('v1 name', v1.name, 'Flat Card');
  eq('v1 legacy creatorcomment', v1.creatorNotes, 'legacy note');

  final v3 = CharaCard.fromJson(<String, Object?>{
    'spec': 'chara_card_v3',
    'spec_version': '3.0',
    'data': <String, Object?>{
      'name': 'V3 Card',
      'nickname': 'Vee',
      'description': 'New style.',
      'group_only_greetings': <String>['Group hello.'],
      'creator_notes_multilingual': <String, Object?>{'zh': '中文备注'},
      'source': <String>['https://example.test'],
      'creation_date': 1767225600,
    },
  });
  eq('v3 spec detected', v3.spec, CharaCardSpec.v3);
  eq('v3 nickname', v3.nickname, 'Vee');
  eq('v3 group greeting', v3.groupOnlyGreetings.first, 'Group hello.');
  eq('v3 multilingual note', v3.creatorNotesMultilingual['zh'], '中文备注');
  eq('v3 creation date year', v3.creationDate!.year, 2026);

  check(
    'unknown top-level keys are preserved',
    CharaCard.fromJson(<String, Object?>{
          'data': <String, Object?>{'name': 'X', 'exotic_field': 42},
        }).unknown['exotic_field'] ==
        42,
  );

  group('Character card — serialisation');
  final reencoded = CharaCard.fromJson(
    jsonDecode(jsonEncode(v2.toJson())) as Map<String, Object?>,
  );
  eq('v2 round-trip name', reencoded.name, v2.name);
  eq('v2 round-trip greetings', reencoded.allGreetings.length, 3);
  eq(
    'v2 round-trip lorebook entries',
    reencoded.characterBook!.entries.length,
    2,
  );
  final asV3 = v2.toJson(asV3: true);
  eq('toJson(asV3) spec', (asV3['data'] as Map)['name'], 'Seraphina');
  eq('toJson emits spec string', asV3['spec'], 'chara_card_v3');
  eq('toJson emits spec_version', asV3['spec_version'], '3.0');

  // ---------------------------------------------------------------------------
  group('PNG — chunk read/write');
  // ---------------------------------------------------------------------------
  final png = _buildMinimalPng();
  check('synthetic PNG has a valid signature', looksLikePng(png));
  final withChunks = writeTextChunks(png, <String, String>{
    'chara': v2.toBase64Payload(),
  });
  check('PNG grew by the chunk', withChunks.length > png.length);
  final chunk = findTextChunk(withChunks, 'chara');
  check('chara chunk is found', chunk != null);
  eq('chunk kind is tEXt', chunk?.kind, 'tEXt');
  final decoded = CharaCard.fromBase64Payload(chunk!.text);
  eq('card survives the PNG round-trip', decoded.name, 'Seraphina');
  check(
    'unknown keyword lookup returns null',
    findTextChunk(withChunks, 'nope') == null,
  );

  final written = v2.embedIntoPng(png);
  check('embedIntoPng writes chara', findTextChunk(written, 'chara') != null);
  check('embedIntoPng writes ccv3', findTextChunk(written, 'ccv3') != null);
  eq(
    'ccv3 payload carries the v3 spec',
    (jsonDecode(
      utf8.decode(
        decodeBase64Lenient(findTextChunk(written, 'ccv3')!.text)!,
      ),
    ) as Map)['spec'],
    'chara_card_v3',
  );
  final fromPng = CharaCard.fromBytes(written, fileName: 'seraphina.png');
  eq('fromBytes reads the PNG card', fromPng.name, 'Seraphina');
  eq('fromBytes keeps the file name', fromPng.avatarFileName, 'seraphina.png');

  final replaced = writeTextChunks(withChunks, <String, String>{
    'chara': CharaCard.fromJson(<String, Object?>{
      'data': <String, Object?>{'name': 'Replaced'},
    }).toBase64Payload(),
  });
  eq(
    're-writing replaces rather than duplicates',
    readTextChunks(replaced).where((c) => c.keyword == 'chara').length,
    1,
  );
  eq(
    're-written payload wins',
    CharaCard.fromBytes(replaced).name,
    'Replaced',
  );

  if (File('${fixtures.path}/seraphina.png').existsSync()) {
    final realPng = Uint8List.fromList(
      await File('${fixtures.path}/seraphina.png').readAsBytes(),
    );
    final realText = readTextChunks(realPng);
    check(
      'real ST card PNG exposes text chunks',
      realText.isNotEmpty,
      realText.map((c) => c.keyword).join(','),
    );
    final realCard = CharaCard.fromBytes(realPng);
    check('real ST card PNG parses', realCard.name.isNotEmpty, realCard.name);
    stdout.writeln('      → real fixture card: "${realCard.name}" '
        '(${realCard.allGreetings.length} greetings'
        '${realCard.hasLorebook ? ', ${realCard.characterBook!.entries.length} lorebook entries' : ''})');
  } else {
    stdout.writeln('      (skipped real PNG fixture: not downloaded)');
  }

  // ---------------------------------------------------------------------------
  group('Regex scripts');
  // ---------------------------------------------------------------------------
  final script = StRegexScript.fromJson(<String, Object?>{
    'id': 'r1',
    'scriptName': 'Collapse spaces',
    'findRegex': r'/  +/g',
    'replaceString': ' ',
    'placement': <int>[2],
    'disabled': false,
  });
  eq('regex applies to AI output', script.apply('a    b'), 'a b');
  check(
    'regex is scoped to AI output only',
    !script.appliesTo(RegexPlacement.userInput),
  );

  final groupScript = StRegexScript.fromJson(<String, Object?>{
    'id': 'r2',
    'scriptName': 'Wrap',
    'findRegex': r'/(\w+)@(\w+)/g',
    'replaceString': r'$2 at $1',
    'placement': <int>[2],
  });
  eq(r'$1/$2 group references', groupScript.apply('kai@sea'), 'sea at kai');

  final caseScript = StRegexScript.fromJson(<String, Object?>{
    'id': 'r3',
    'scriptName': 'Case-insensitive',
    'findRegex': '/hello/i',
    'replaceString': 'hi',
    'placement': <int>[2],
  });
  eq('i flag', caseScript.apply('HELLO there'), 'hi there');

  final depthScript = StRegexScript.fromJson(<String, Object?>{
    'id': 'r4',
    'scriptName': 'Depth window',
    'findRegex': '/x/',
    'replaceString': 'y',
    'placement': <int>[2],
    'minDepth': 2,
    'maxDepth': 4,
  });
  eq('depth below window is untouched', depthScript.apply('x', depth: 1), 'x');
  eq('depth inside window applies', depthScript.apply('x', depth: 3), 'y');
  eq('depth above window is untouched', depthScript.apply('x', depth: 9), 'x');

  final trimScript = StRegexScript.fromJson(<String, Object?>{
    'id': 'r5',
    'scriptName': 'Trim quotes',
    'findRegex': r'/^.*$/',
    'replaceString': 'T',
    'trimStrings': <String>['"'],
    'placement': <int>[2],
  });
  eq('trimStrings strip the quotes', trimScript.apply('"hello"'), 'T');

  final parsedPattern = StRegexPattern.parse('/a\\/b/g');
  eq('escaped slash in pattern', parsedPattern.pattern, r'a\/b');
  check('g flag parsed', parsedPattern.global);

  final pass = applyRegexPass(
    input: 'one  two',
    scripts: <StRegexScript>[script],
    placement: RegexPlacement.aiOutput,
    forPrompt: true,
  );
  eq('applyRegexPass runs the chain', pass, 'one two');

  // ---------------------------------------------------------------------------
  group('Generation preset — real SillyTavern file');
  // ---------------------------------------------------------------------------
  final presetFile = File('${fixtures.path}/st_openai_default.json');
  if (!presetFile.existsSync()) {
    check('fixture st_openai_default.json present', false, presetFile.path);
  } else {
    final preset = decodePreset(presetFile.readAsStringSync(), name: 'Default');
    eq('preset name', preset.name, 'Default');
    eq('temperature', preset.temperature, 1);
    eq('top_p', preset.topP, 1);
    eq('max context', preset.openaiMaxContext, 4095);
    eq('max tokens', preset.openaiMaxTokens, 300);
    eq('derived prompt budget', preset.maxPromptTokens, 3795);
    eq('chat completion source', preset.chatCompletionSource, 'openai');
    eq('prompt block count', preset.prompts.length, 12);
    check(
      'prompt_order has the default layout',
      preset.promptOrder.containsKey(stDefaultPromptOrderId),
    );
    check(
      'prompt_order has the group layout',
      preset.promptOrder.containsKey(100001),
    );
    eq(
      'default layout length',
      preset.orderFor().length,
      preset.promptOrder[stDefaultPromptOrderId]!.length,
    );
    eq(
      'main prompt content survives',
      preset.promptByIdentifier('main')!.content,
      "Write {{char}}'s next reply in a fictional chat between {{char}} and {{user}}.",
    );
    check(
      'markers are flagged',
      preset.promptByIdentifier('chatHistory')!.marker &&
          preset.promptByIdentifier('worldInfoBefore')!.marker,
    );
    check(
      'main is not a marker',
      !preset.promptByIdentifier('main')!.marker,
    );
    final rePreset = StPreset.fromJson(
      jsonDecode(jsonEncode(preset.toJson())) as Map<String, Object?>,
      name: 'Default',
    );
    eq('preset round-trip block count', rePreset.prompts.length, 12);
    eq(
      'preset round-trip layout',
      rePreset.orderFor().map((o) => o.identifier).join(','),
      preset.orderFor().map((o) => o.identifier).join(','),
    );

    group('Prompt assembly');
    final cardForPrompt = CharaCard.fromJson(<String, Object?>{
      'data': <String, Object?>{
        'name': 'Seraphina',
        'description': 'A lighthouse keeper with salt-crusted hands.',
        'personality': 'Quiet, watchful.',
        'scenario': 'A storm is coming in over the bay.',
        'first_mes': 'The light sweeps past you.',
        'mes_example': '<START>\n{{user}}: Hello.\n{{char}}: You came back.',
        'post_history_instructions': 'Stay in character.',
      },
    });
    final pipeline = StPromptPipeline(preset: preset);
    final assembled = pipeline.build(
      StPromptInputs(
        card: cardForPrompt,
        userName: 'Kai',
        persona: 'Kai, a stranded sailor.',
        worldInfoBefore: 'The lighthouse was built in 1871.',
        history: const <StHistoryMessage>[
          StHistoryMessage(
            role: 'assistant',
            content: 'The light sweeps past you.',
            depth: 1,
          ),
          StHistoryMessage(
              role: 'user', content: 'I made it up the stairs.', depth: 0),
        ],
        model: 'gpt-5.6-terra',
      ),
    );
    check('assembled messages exist', assembled.messages.isNotEmpty);
    eq('first message is system', assembled.messages.first.role, 'system');
    check(
      'macros were expanded in the main prompt',
      assembled.messages
          .any((m) => m.content.contains("Write Seraphina's next reply")),
      assembled.messages.first.content,
    );
    check(
      'no {{char}}/{{user}} placeholders survive',
      assembled.messages.every(
        (m) =>
            !m.content.contains('{{char}}') && !m.content.contains('{{user}}'),
      ),
      assembled.messages
          .where((m) => m.content.contains('{{'))
          .map((m) => m.content)
          .join(' | '),
    );
    check(
      'world info was injected',
      assembled.messages.any(
        (m) => m.content.contains('built in 1871'),
      ),
    );
    check(
      'card description was injected',
      assembled.messages.any(
        (m) => m.content.contains('salt-crusted hands'),
      ),
    );
    check(
      'chat history was spliced in',
      assembled.messages.any((m) => m.content == 'I made it up the stairs.'),
    );
    final userIndex = assembled.messages
        .indexWhere((m) => m.content == 'I made it up the stairs.');
    eq(
      'history comes after the system blocks',
      userIndex > 0,
      true,
    );
    check(
      'nothing reported as an unsupported marker',
      !assembled.warnings.any((w) => w.contains('unsupported marker')),
      assembled.warnings.join(' | '),
    );
    check(
      'token estimate is positive',
      assembled.estimatedTokens > 0,
      '${assembled.estimatedTokens}',
    );
    check(
      'contributions cover the chat history marker',
      assembled.contributions.any((c) => c.identifier == 'chatHistory'),
    );
    check(
      'disabled slots are reported as skipped',
      assembled.contributions.any((c) => c.source == 'skipped'),
    );

    final squashed =
        StPromptPipeline(preset: preset, squashSystemMessages: true).build(
      StPromptInputs(
        card: cardForPrompt,
        history: const <StHistoryMessage>[
          StHistoryMessage(role: 'user', content: 'Hi.', depth: 0),
        ],
      ),
    );
    var adjacentSystems = 0;
    for (var i = 1; i < squashed.messages.length; i++) {
      if (squashed.messages[i].role == 'system' &&
          squashed.messages[i - 1].role == 'system') {
        adjacentSystems++;
      }
    }
    eq('squash merges adjacent system messages', adjacentSystems, 0);

    final samplers = samplerParameters(preset);
    eq('sampler temperature', samplers['temperature'], 1);
    eq('sampler max_tokens', samplers['max_tokens'], 300);
    eq('sampler stream', samplers['stream'], true);
    check('sampler omits seed when -1', !samplers.containsKey('seed'));

    group('Prompt assembly with ST regex applied');
    final regexPipeline = StPromptPipeline(
      preset: preset,
      regexScripts: <StRegexScript>[
        StRegexScript.fromJson(<String, Object?>{
          'id': 'strip',
          'scriptName': 'Strip emoji',
          'findRegex': '/\u2764\uFE0F/g',
          'replaceString': '',
          'placement': <int>[1, 2],
        }),
      ],
    );
    final regexResult = regexPipeline.build(
      StPromptInputs(
        card: cardForPrompt,
        history: const <StHistoryMessage>[
          StHistoryMessage(
              role: 'assistant', content: 'Hello \u2764\uFE0F there', depth: 0),
        ],
      ),
    );
    check(
      'regex cleaned the chat history',
      regexResult.messages.any((m) => m.content == 'Hello  there'),
      regexResult.messages
          .where((m) => m.content.contains('Hello'))
          .map((m) => m.content)
          .join(' | '),
    );
  }

  // ---------------------------------------------------------------------------
  group('Kelivo adapter — card to assistant');
  // ---------------------------------------------------------------------------
  const mapper = StToKelivoMapper();
  final draft = mapper.assistantFromCard(
    v2,
    id: 'a1',
    regexScripts: <StRegexScript>[
      StRegexScript.fromJson(<String, Object?>{
        'id': 's1',
        'scriptName': 'Strip emoji',
        'findRegex': '/\u2764\uFE0F/g',
        'replaceString': '',
        'placement': <int>[1, 2],
      }),
    ],
  );
  eq('draft id', draft.value.id, 'a1');
  eq('draft name', draft.value.name, 'Seraphina');
  check(
    'system prompt carries the description',
    draft.value.systemPrompt.contains('A lighthouse keeper.'),
    draft.value.systemPrompt,
  );
  check(
    'system prompt carries personality and scenario',
    draft.value.systemPrompt.contains('### Personality') &&
        draft.value.systemPrompt.contains('### Scenario'),
  );
  check(
    'card systemPrompt is kept first',
    draft.value.systemPrompt.startsWith('Stay in character.'),
    draft.value.systemPrompt.split('\n').first,
  );
  eq(
    'first_mes becomes the first preset message',
    draft.value.presetMessages.first.role,
    'assistant',
  );
  eq('preset messages count', draft.value.presetMessages.length, 3);
  eq('regex rule mapped', draft.value.regexRules.length, 1);
  check(
    'regex flags folded into the pattern',
    draft.value.regexRules.first.pattern.contains('(?i:') ||
        !draft.value.regexRules.first.pattern.startsWith('/'),
    draft.value.regexRules.first.pattern,
  );
  check(
    'regex never keeps JS delimiters',
    !draft.value.regexRules.first.pattern.startsWith('/'),
    draft.value.regexRules.first.pattern,
  );
  eq(
    'regex scopes follow placement',
    draft.value.regexRules.first.scopes.map((s) => s.wireName).join(','),
    'user,assistant',
  );
  check(
    'lossy fields are reported, not dropped silently',
    draft.notes.any((n) => n.field == 'mes_example') &&
        draft.notes.any((n) => n.field == 'post_history_instructions') &&
        draft.notes.any((n) => n.field == 'creator_notes'),
    draft.notes.join(' | '),
  );

  final presetDraft = mapper.assistantFromCard(
    v2,
    id: 'a2',
    preset: decodePreset(
      File('${fixtures.path}/st_openai_default.json').readAsStringSync(),
    ),
  );
  eq('preset temperature flows into the draft', presetDraft.value.temperature,
      1.0);
  eq('preset max tokens flows into the draft', presetDraft.value.maxTokens,
      300);

  group('Kelivo adapter — lorebooks');
  final cardBookMapped = mapper.worldBookFromCard(
    v2.characterBook!,
    id: 'wb1',
  );
  eq('card lorebook entries', cardBookMapped.value.entries.length, 2);
  eq(
    'card entry before_char maps to before system prompt',
    cardBookMapped.value.entries[1].position,
    'BEFORE_SYSTEM_PROMPT',
  );
  eq(
    'insertion order is negated for Kelivo priority',
    cardBookMapped.value.entries.first.priority,
    -10,
  );
  check(
    'keys become keywords',
    cardBookMapped.value.entries.first.keywords.length == 2,
  );

  final stBookMapped = mapper.worldBookFromSt(
    WorldInfoBook.fromBytes(
      Uint8List.fromList(
        await File('${fixtures.path}/eldoria.json').readAsBytes(),
      ),
    ),
    id: 'wb2',
    name: 'Eldoria',
  );
  eq(
    'ST world info entries all map',
    stBookMapped.value.entries.length,
    WorldInfoBook.fromBytes(
      Uint8List.fromList(
        await File('${fixtures.path}/eldoria.json').readAsBytes(),
      ),
    ).entries.length,
  );
  check(
    'every entry keeps its content',
    stBookMapped.value.entries.every((e) => e.content.isNotEmpty),
  );
  check(
    'positions are always one of the five Kelivo values',
    stBookMapped.value.entries.every(
      (e) => const <String>{
        'BEFORE_SYSTEM_PROMPT',
        'AFTER_SYSTEM_PROMPT',
        'TOP_OF_CHAT',
        'BOTTOM_OF_CHAT',
        'AT_DEPTH',
      }.contains(e.position),
    ),
  );
  check(
    'roles are only USER or ASSISTANT',
    stBookMapped.value.entries.every(
      (e) => e.role == 'USER' || e.role == 'ASSISTANT',
    ),
  );
  check(
    'unsupported ST features are reported',
    stBookMapped.notes.isNotEmpty,
    '${stBookMapped.notes.length} notes',
  );

  group('Kelivo adapter — regex edge cases');
  final worldInfoRegex = mapper.regexFromSt(
    StRegexScript.fromJson(<String, Object?>{
      'id': 'x',
      'scriptName': 'WI only',
      'findRegex': '/abc/',
      'replaceString': 'x',
      'placement': <int>[5],
    }),
    id: 'r',
  );
  check(
    'world-info-only rules are reported as unsupported',
    worldInfoRegex.notes.any((n) => n.field == 'placement'),
    worldInfoRegex.notes.join(' | '),
  );
  eq(
    'and fall back to both scopes',
    worldInfoRegex.value.scopes.length,
    2,
  );
  final depthRegex = mapper.regexFromSt(
    StRegexScript.fromJson(<String, Object?>{
      'id': 'y',
      'scriptName': 'Deep',
      'findRegex': '/q/',
      'replaceString': 'r',
      'placement': <int>[2],
      'minDepth': 1,
    }),
    id: 'r2',
  );
  check(
    'depth windows are reported as unsupported',
    depthRegex.notes.any((n) => n.field == 'depth'),
  );

  // ---------------------------------------------------------------------------
  group('提示词模版 — EJS engine');
  // ---------------------------------------------------------------------------
  final ejsEnv = TemplateEnvironment(
    variables: <String, Object?>{
      'hp': 42,
      'name': 'Seraphina',
      'affinity': 55,
      'tags': <Object?>['a', 'b', 'c'],
      'nested': <String, Object?>{'mood': 'calm'},
    },
    globalVariables: <String, Object?>{'route': 'A'},
    messageVariables: <int, Map<String, Object?>>{
      0: <String, Object?>{'love': 30},
    },
    random: math.Random(3),
  );
  String ejs(String source) => renderTemplate(source, ejsEnv);

  eq('plain text passes through', ejs('hello'), 'hello');
  eq('output tag', ejs('<%= 1 + 2 %>'), '3');
  eq('variable output', ejs('<%= name %>'), 'Seraphina');
  eq('raw output tag', ejs('<%- name %>'), 'Seraphina');
  eq('comment tag removed', ejs('a<%# note %>b'), 'ab');
  eq('literal escape', ejs('<%% not a tag %>'), '<% not a tag %>');
  eq(
    'if / else picks the else branch',
    ejs('<% if (getvar("affinity") < 60) { %>cold<% } else { %>warm<% } %>'),
    'cold',
  );
  eq(
    'if / else if / else',
    ejs(
      '<% if (hp > 90) { %>max<% } else if (hp > 40) { %>ok<% } else { %>low<% } %>',
    ),
    'ok',
  );
  eq(
    'for-of loop over an array',
    ejs('<% for (const t of tags) { %>[<%= t %>]<% } %>'),
    '[a][b][c]',
  );
  eq(
    'numeric for loop',
    ejs('<% for (let i = 0; i < 3; i++) { %><%= i %><% } %>'),
    '012',
  );
  eq(
    'ternary and comparison',
    ejs('<%= hp > 10 ? "alive" : "dead" %>'),
    'alive',
  );
  eq('logical operators', ejs('<%= 0 || "fallback" %>'), 'fallback');
  eq('nullish coalescing', ejs('<%= null ?? "d" %>'), 'd');
  eq('nested member access', ejs('<%= nested.mood %>'), 'calm');
  eq('index access', ejs('<%= tags[1] %>'), 'b');
  eq('string length method', ejs('<%= name.length %>'), '9');
  eq('string includes', ejs('<%= name.includes("raph") %>'), 'true');
  eq('array join', ejs('<%= tags.join("-") %>'), 'a-b-c');
  eq('Math.floor', ejs('<%= Math.floor(3.7) %>'), '3');
  eq('JSON.stringify', ejs('<%= JSON.stringify(tags) %>'), '["a","b","c"]');
  eq('getvar', ejs('<%= getvar("hp") %>'), '42');
  eq('getglobalvar', ejs('<%= getglobalvar("route") %>'), 'A');
  eq('get_message_variable', ejs('<%= get_message_variable("love") %>'), '30');
  eq('missing variable renders empty', ejs('<%= nope %>'), '');
  eq(
    'assignment then use',
    ejs('<% const bonus = 5; %><%= hp + bonus %>'),
    '47',
  );
  eq(
    'whitespace-trimming close tag',
    ejs('<%= hp -%>\ntail'),
    '42tail',
  );

  final warnEnv = TemplateEnvironment();
  final warnResult = renderTemplate('<%= unknownFn(1) %>', warnEnv);
  eq('unknown function renders empty', warnResult, '');
  check('unknown function records a warning', warnEnv.warnings.isNotEmpty);
  final strictFailed = () {
    try {
      renderTemplate('<%= unknownFn(1) %>', TemplateEnvironment(),
          strict: true);
      return false;
    } on TemplateException {
      return true;
    }
  }();
  check('strict mode throws on unsupported syntax', strictFailed);
  eq(
    'unterminated tag is left visible',
    renderTemplate('a<% if (x) {', TemplateEnvironment()),
    'a<% if (x) {',
  );
  check('hasTemplateTags detects tags', hasTemplateTags('<% x %>'));
  check('hasTemplateTags ignores plain text', !hasTemplateTags('no tags'));

  group('酒馆助手 — variable import');
  final thFlat = parseTavernHelperVariables('{"hp": 100, "mood": "calm"}');
  eq('flat export becomes chat variables', thFlat.variables.length, 2);
  eq('flat export value', thFlat.variables['hp'], 100);

  final thScoped = parseTavernHelperVariables(
    '{"chat": {"hp": 1}, "global": {"route": "B"},'
    ' "script": {"mvu": {"stat_data": {"xp": 5}}}}',
  );
  eq('chat scope', thScoped.variables['hp'], 1);
  eq('global scope', thScoped.globalVariables['route'], 'B');
  check(
    'script scope kept separately',
    thScoped.scriptVariables['mvu']!['stat_data'] is Map,
  );

  final thNested = parseTavernHelperVariables(
    '{"variables": {"stat_data": "{\\"xp\\": 9}"}}',
  );
  check(
    'JSON-string values are decoded',
    thNested.variables['stat_data'] is Map,
  );
  eq(
    'decoded nested value',
    (thNested.variables['stat_data']! as Map)['xp'],
    9,
  );
  final thBroken = parseTavernHelperVariables('not json');
  check('invalid payload reports a note', thBroken.notes.isNotEmpty);

  group('酒馆助手 — script blocks');
  const withBlocks = 'before\n```html\n<div id="bar"></div>\n```\nafter';
  final blocks = findTavernHelperScriptBlocks(withBlocks);
  eq('html fence detected', blocks.length, 1);
  eq('block kind', blocks.first.kind, 'html-fence');
  final stripped = stripTavernHelperScriptBlocks(withBlocks);
  check('block content removed', !stripped.contains('<div id="bar">'));
  check('surrounding text kept',
      stripped.contains('before') && stripped.contains('after'));
  check('removal marker left', stripped.contains('省略'));
  const withScriptTag = 'a<script>console.log(1)</script>b';
  eq(
    'script tag detected',
    findTavernHelperScriptBlocks(withScriptTag).length,
    1,
  );
  eq(
    'script tag stripped',
    stripTavernHelperScriptBlocks(withScriptTag).contains('console.log'),
    false,
  );

  group('Pipeline — templates and TH blocks inside prompts');
  final tmplPreset = decodePreset(
    File('${fixtures.path}/st_openai_default.json').readAsStringSync(),
  );
  final tmplPipeline = StPromptPipeline(preset: tmplPreset);
  final tmplResult = tmplPipeline.build(
    StPromptInputs(
      card: CharaCard.fromJson(<String, Object?>{
        'data': <String, Object?>{
          'name': 'Seraphina',
          'description':
              '<% if (getvar("affinity") < 60) { %>far away<% } else { %>close<% } %>',
          'personality': 'Quiet.',
          'scenario': 'Storm.',
          'first_mes': 'Hi.',
        },
      }),
      worldInfoBefore:
          '<% for (const t of tags) { %>- <%= t %>\n<% } %>```html\n<div/>\n```',
      history: const <StHistoryMessage>[
        StHistoryMessage(role: 'user', content: 'go', depth: 0),
      ],
      templateVariables: <String, Object?>{
        'affinity': 20,
        'tags': <Object?>['lamp', 'storm'],
      },
    ),
  );
  check(
    'EJS conditional rendered in the card description',
    tmplResult.messages.any((m) => m.content.contains('far away')),
    _preview(tmplResult.messages.map((m) => m.content).join(' | ')),
  );
  check(
    'EJS loop rendered in world info',
    tmplResult.messages.any(
      (m) => m.content.contains('- lamp') && m.content.contains('- storm'),
    ),
  );
  check(
    'no EJS tags survive into the prompt',
    tmplResult.messages.every((m) => !m.content.contains('<%')),
  );
  check(
    'TH html block never reaches the prompt',
    tmplResult.messages.every((m) => !m.content.contains('<div/>')),
  );

  // ---------------------------------------------------------------------------
  stdout.writeln('');
  stdout.writeln('─' * 62);
  if (_failures.isEmpty) {
    stdout.writeln('\x1B[32mPASS\x1B[0m  $_passed checks');
    exit(0);
  }
  stdout.writeln(
    '\x1B[31mFAIL\x1B[0m  ${_failures.length} failed / $_passed passed',
  );
  for (final failure in _failures) {
    stdout.writeln('  • $failure');
  }
  exit(1);
}

/// A 1×1 greyscale PNG, assembled by hand so the PNG tests need no fixture file.
Uint8List _buildMinimalPng() {
  final out = BytesBuilder();
  out.add(<int>[137, 80, 78, 71, 13, 10, 26, 10]);

  void chunk(String type, List<int> data) {
    final body = BytesBuilder()
      ..add(ascii.encode(type))
      ..add(data);
    final payload = body.takeBytes();
    out.add(<int>[
      (data.length >> 24) & 0xFF,
      (data.length >> 16) & 0xFF,
      (data.length >> 8) & 0xFF,
      data.length & 0xFF,
    ]);
    out.add(payload);
    out.add(_crc(payload));
  }

  // IHDR: 1x1, 8-bit greyscale
  chunk('IHDR', <int>[0, 0, 0, 1, 0, 0, 0, 1, 8, 0, 0, 0, 0]);
  // IDAT: zlib stream of one scanline (filter byte 0 + one grey byte)
  chunk('IDAT', <int>[0x78, 0x9C, 0x62, 0x00, 0x00, 0x00, 0x02, 0x00, 0x01]);
  chunk('IEND', const <int>[]);
  return out.takeBytes();
}

List<int> _crc(List<int> data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1;
    }
  }
  crc ^= 0xFFFFFFFF;
  return <int>[
    (crc >> 24) & 0xFF,
    (crc >> 16) & 0xFF,
    (crc >> 8) & 0xFF,
    crc & 0xFF,
  ];
}

String _preview(String value) =>
    value.length <= 200 ? value : '${value.substring(0, 200)}…';
