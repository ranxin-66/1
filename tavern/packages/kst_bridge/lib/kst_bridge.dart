/// Bridges between Kelivo's existing data shapes and the `kst_core` engine.
///
/// Kelivo already ships a world-book model (`lib/core/models/world_book.dart`)
/// with its own JSON encoding, plus a chat model whose messages serialize to
/// `{role, content, ...}`. Rather than forking those models, this package
/// converts to and from plain maps, so it stays pure Dart (no Flutter import)
/// and can be unit-tested without a device.
///
/// What the engine adds over Kelivo's built-in activation:
///   * SillyTavern's full eight injection positions
///   * secondary keys + the four selective logics
///   * recursion (`maxRecursionSteps`, exclude/prevent/delay)
///   * group mutual exclusion with weights
///   * per-entry probability
///   * token budget with deterministic ordering
library;

import 'dart:convert';

import 'package:kst_core/kst_core.dart';

export 'package:kst_core/kst_core.dart';

/// Maps Kelivo's `WorldBookInjectionPosition` onto SillyTavern positions.
///
/// Kelivo positions: BEFORE_SYSTEM_PROMPT, AFTER_SYSTEM_PROMPT, TOP_OF_CHAT,
/// BOTTOM_OF_CHAT, AT_DEPTH.
WorldInfoPosition positionFromKelivo(String? value) {
  switch ((value ?? '').toUpperCase()) {
    case 'BEFORE_SYSTEM_PROMPT':
      return WorldInfoPosition.before;
    case 'TOP_OF_CHAT':
      return WorldInfoPosition.anTop;
    case 'BOTTOM_OF_CHAT':
      return WorldInfoPosition.anBottom;
    case 'AT_DEPTH':
      return WorldInfoPosition.atDepth;
    case 'AFTER_SYSTEM_PROMPT':
    default:
      return WorldInfoPosition.after;
  }
}

/// Inverse mapping. SillyTavern's EM/outlet positions collapse into Kelivo's
/// closest equivalent so nothing is lost on a round trip through the UI.
String positionToKelivo(WorldInfoPosition position) => switch (position) {
      WorldInfoPosition.before => 'BEFORE_SYSTEM_PROMPT',
      WorldInfoPosition.after || WorldInfoPosition.emTop || WorldInfoPosition.emBottom =>
        'AFTER_SYSTEM_PROMPT',
      WorldInfoPosition.anTop => 'TOP_OF_CHAT',
      WorldInfoPosition.anBottom => 'BOTTOM_OF_CHAT',
      WorldInfoPosition.atDepth => 'AT_DEPTH',
      WorldInfoPosition.outlet => 'BOTTOM_OF_CHAT',
    };

WorldInfoRole roleFromKelivo(String? value) =>
    (value ?? '').toUpperCase() == 'ASSISTANT' ? WorldInfoRole.assistant : WorldInfoRole.user;

String roleToKelivo(WorldInfoRole role) =>
    role == WorldInfoRole.assistant ? 'ASSISTANT' : 'USER';

/// Converts one Kelivo world-book entry (from `WorldBookEntry.toJson()`) into an
/// engine entry. Uid is derived deterministically from the book id + entry id so
/// sticky/cooldown bookkeeping survives re-scans.
WorldInfoEntry entryFromKelivo(
  Map<String, dynamic> json, {
  String bookId = '',
  int fallbackIndex = 0,
}) {
  final keywords = (json['keywords'] is List)
      ? (json['keywords'] as List).map((e) => e.toString()).where((e) => e.trim().isNotEmpty).toList()
      : <String>[];
  final rawId = (json['id'] ?? '').toString();
  final uid = _stableUid(bookId, rawId, fallbackIndex);
  final position = positionFromKelivo(json['position']?.toString());
  return WorldInfoEntry(
    uid: uid,
    keys: keywords,
    comment: (json['name'] ?? '').toString(),
    content: (json['content'] ?? '').toString(),
    constant: json['constantActive'] == true,
    keyRelative: json['useRegex'] == true,
    caseSensitive: json['caseSensitive'] == true,
    scanDepth: json['scanDepth'] is num ? (json['scanDepth'] as num).toInt() : null,
    role: roleFromKelivo(json['role']?.toString()),
    depth: json['injectDepth'] is num ? (json['injectDepth'] as num).toInt() : 4,
    position: position,
    sticky: json['sticky'] is num ? (json['sticky'] as num).toInt() : 0,
    cooldown: json['cooldown'] is num ? (json['cooldown'] as num).toInt() : 0,
    delay: json['delay'] is num ? (json['delay'] as num).toInt() : 0,
    order: json['priority'] is num ? (json['priority'] as num).toInt() : 0,
    displayIndex: fallbackIndex,
    disable: json['enabled'] == false,
    extensions: {'kelivoId': rawId, 'kelivoBookId': bookId},
  );
}

/// Converts a whole Kelivo world book (`WorldBook.toJson()`) into an engine book.
WorldInfoBook bookFromKelivo(Map<String, dynamic> json) {
  final bookId = (json['id'] ?? '').toString();
  final rawEntries = json['entries'];
  final entries = <WorldInfoEntry>[];
  if (rawEntries is List) {
    var i = 0;
    for (final raw in rawEntries) {
      if (raw is Map) {
        entries.add(entryFromKelivo(
          Map<String, dynamic>.from(raw),
          bookId: bookId,
          fallbackIndex: i,
        ));
      }
      i++;
    }
  }
  final topLevelEnabled = json['enabled'] != false;
  if (!topLevelEnabled) {
    for (final entry in entries) {
      entry.disable = true;
    }
  }
  return WorldInfoBook(
    name: (json['name'] ?? '').toString(),
    entries: entries,
    extensions: {'kelivoId': bookId, if (json['description'] != null) 'description': json['description']},
  );
}

/// Converts engine entries back into Kelivo's shape so the UI can display cards
/// produced by an imported SillyTavern lorebook.
Map<String, dynamic> entryToKelivo(WorldInfoEntry entry) => {
      'id': entry.extensions['kelivoId']?.toString().isNotEmpty == true
          ? entry.extensions['kelivoId']
          : entry.uid.toString(),
      'name': entry.comment,
      'enabled': !entry.disable,
      'priority': entry.order,
      'position': positionToKelivo(entry.position),
      'content': entry.content,
      'injectDepth': entry.depth,
      'role': roleToKelivo(entry.role),
      'keywords': entry.keys,
      'useRegex': entry.keyRelative,
      'caseSensitive': entry.caseSensitive,
      'scanDepth': entry.scanDepth ?? 4,
      'constantActive': entry.constant,
      'sticky': entry.sticky,
      'cooldown': entry.cooldown,
      'delay': entry.delay,
    };

Map<String, dynamic> bookToKelivo(WorldInfoBook book) => {
      'id': book.extensions['kelivoId']?.toString() ?? _slug(book.name),
      'name': book.name,
      'description': book.extensions['description']?.toString() ?? '',
      'enabled': true,
      'entries': book.entries.map(entryToKelivo).toList(),
    };

/// Converts Kelivo chat messages (`{role, content, ...}`) into scan messages.
///
/// Tool calls, synthetic injections and empty messages are skipped, matching the
/// behaviour Kelivo's own activation already had.
List<ScanMessage> scanMessagesFromKelivo(List<Map<String, dynamic>> messages) {
  final out = <ScanMessage>[];
  for (final message in messages) {
    final role = (message['role'] ?? '').toString();
    if (role != 'user' && role != 'assistant') continue;
    final content = (message['content'] ?? '').toString().trim();
    if (content.isEmpty) continue;
    out.add(ScanMessage(
      text: content,
      name: (message['name'] ?? '').toString(),
      isUser: role == 'user',
    ));
  }
  return out;
}

/// One assembled prompt, plus the activation detail the UI wants to show.
class TavernAssembly {
  TavernAssembly({
    required this.prompt,
    required this.activation,
    required this.assembled,
  });

  final AssembledPrompt prompt;
  final WorldInfoScanResult activation;
  final Map<String, dynamic> assembled;

  /// Diagnostic payload for a "preview what we send" panel.
  Map<String, dynamic> toDiagnostics() => buildDiagnostics(prompt, activation);
}

/// Builds the diagnostic payload shown in the prompt-preview panel.
Map<String, dynamic> buildDiagnostics(AssembledPrompt prompt, WorldInfoScanResult activation) => {
      'messages': prompt.toWire(),
      'tokenCount': prompt.tokenCount,
      'droppedHistory': prompt.droppedHistory,
      'worldInfoTokens': prompt.worldInfoTokens,
      'activated': activation.activations
          .map((a) => {
                'uid': a.uid,
                'book': a.bookName,
                'reason': a.reason,
                'comment': a.entry.comment,
                'position': a.entry.position.name,
                'tokens': estimateTokens(a.entry.content),
              })
          .toList(),
    };

/// Runs the full tavern pipeline for one send.
///
/// [kelivoBooks] are `WorldBook.toJson()` maps, [kelivoMessages] are
/// `{role, content}` maps of the conversation so far.
TavernAssembly assembleForSend({
  required List<Map<String, dynamic>> kelivoBooks,
  required List<Map<String, dynamic>> kelivoMessages,
  required Map<String, dynamic> characterData,
  String personaName = '',
  String personaDescription = '',
  String userInput = '',
  List<Map<String, dynamic>> presetPrompts = const [],
  Map<String, dynamic> presetSettings = const {},
  WorldInfoSettings scanSettings = const WorldInfoSettings(
    scanDepth: 4,
    maxRecursionSteps: 2,
    tokenBudget: 1024,
  ),
  PromptBudget budget = const PromptBudget(maxContext: 0),
  WorldInfoTracker? tracker,
  DateTime? now,
}) {
  final books = kelivoBooks.map(bookFromKelivo).toList();
  final scan = WorldInfoScanner(settings: scanSettings, tracker: tracker).scan(
    books: [for (final book in books) (book: book, isGlobal: true)],
    messages: scanMessagesFromKelivo(kelivoMessages),
    personaName: personaName,
    personaDescription: personaDescription,
  );

  final card = TavernCard.fromJson(characterData);
  final preset = presetPrompts.isEmpty
      ? PromptPreset(settings: Map<String, dynamic>.from(presetSettings))
      : PromptPreset.fromJson({
          'prompts': presetPrompts,
          ...presetSettings,
        });

  final history = <PromptMessage>[];
  for (final message in kelivoMessages) {
    final role = (message['role'] ?? '').toString();
    if (role != 'user' && role != 'assistant' && role != 'system') continue;
    final content = (message['content'] ?? '').toString();
    if (content.trim().isEmpty) continue;
    history.add(PromptMessage(
      role: PromptRole.fromWire(role),
      content: content,
      name: (message['name'] ?? '').toString(),
      source: 'chatHistory',
    ));
  }

  final macroContext = MacroContext(
    charName: card.data.name,
    userName: personaName.isEmpty ? 'You' : personaName,
    description: card.data.description,
    personality: card.data.personality,
    scenario: card.data.scenario,
    personaDescription: personaDescription,
    charPrompt: card.data.systemPrompt,
    charInstruction: card.data.postHistoryInstructions,
    exampleMessages: card.data.messageExample,
    charVersion: card.data.characterVersion,
    input: userInput,
    chat: [
      for (final m in history)
        MacroMessage(text: m.content, isUser: m.role == PromptRole.user),
    ],
    now: now,
  );

  final assembled = PromptAssembler().assemble(PromptAssemblyInput(
    preset: preset,
    character: card.data,
    persona: Persona(name: personaName.isEmpty ? 'You' : personaName, description: personaDescription),
    history: history,
    worldInfo: scan,
    macroContext: macroContext,
    budget: budget,
    userInput: userInput,
  ));

  return TavernAssembly(prompt: assembled, activation: scan, assembled: buildDiagnostics(assembled, scan));
}

/// Exports a Kelivo world book to SillyTavern's native lorebook JSON.
String exportKelivoBookToTavernJson(Map<String, dynamic> kelivoBook) =>
    const JsonEncoder.withIndent('  ').convert(bookFromKelivo(kelivoBook).toTavernJson());

/// Imports a SillyTavern lorebook JSON into Kelivo's world-book shape.
Map<String, dynamic> importTavernJsonToKelivo(String source, {String? name}) {
  final decoded = jsonDecode(source);
  if (decoded is! Map) throw const FormatException('Lorebook root must be an object');
  final book = WorldInfoBook.fromTavernJson(
    name ?? (decoded['name'] ?? 'Imported').toString(),
    Map<String, dynamic>.from(decoded),
  );
  return bookToKelivo(book);
}

int _stableUid(String bookId, String entryId, int fallback) {
  final seed = '$bookId::$entryId';
  var hash = 0;
  for (final unit in seed.codeUnits) {
    hash = (hash * 31 + unit) & 0x7FFFFFFF;
  }
  return hash == 0 ? fallback : hash;
}

String _slug(String name) {
  final cleaned = name.trim().replaceAll(RegExp(r'[^A-Za-z0-9\u4e00-\u9fff]+'), '-');
  return cleaned.isEmpty ? 'world-book-${DateTime.now().millisecondsSinceEpoch}' : cleaned;
}
