import 'dart:convert';
import 'dart:typed_data';

import 'package:sillytavern_core/sillytavern_core.dart';

/// What a SillyTavern file turned out to be.
enum StArtifactKind {
  /// A `.png` with a `chara` / `ccv3` metadata chunk.
  characterCardPng,

  /// A `.json` character card (V1, or V2/V3 with a `data` object).
  characterCardJson,

  /// A standalone World Info / lorebook export.
  worldInfo,

  /// A generation preset (`temperature`, `prompts`, `prompt_order`, …).
  preset,

  /// A Regex extension script list.
  regexScripts,

  /// 酒馆助手 (Tavern Helper) variable export.
  tavernHelperVariables,

  /// Recognised as none of the above.
  unknown,
}

/// One file's worth of parsed result plus everything that could not be mapped.
class StImportPlan {
  const StImportPlan({
    required this.fileName,
    required this.kind,
    this.card,
    this.assistant,
    this.worldBook,
    this.preset,
    this.regexScripts = const <StRegexScript>[],
    this.tavernHelperVariables,
    this.notes = const <StMappingNote>[],
    this.error,
    this.imageBytes,
  });

  final String fileName;
  final StArtifactKind kind;

  /// The parsed card, when the file was one. Kept so the caller can re-export it
  /// back to a PNG without a round-trip through Kelivo's models.
  final CharaCard? card;

  /// Kelivo-shaped assistant, ready for the assistant store.
  final KelivoAssistantDraft? assistant;

  /// Kelivo-shaped lorebook, ready for the world book store.
  final KelivoWorldBookDraft? worldBook;

  final StPreset? preset;
  final List<StRegexScript> regexScripts;

  /// 酒馆助手 variables, when the file was such an export.
  final TavernHelperVariableSet? tavernHelperVariables;

  /// Everything the mapping could not express. Surface this in the import
  /// summary — silently dropping card data is how users lose their characters.
  final List<StMappingNote> notes;

  /// Set when the file could not be parsed at all.
  final String? error;

  /// The original PNG of a card, kept so the importer can use the artwork as
  /// the assistant's avatar instead of throwing it away.
  final Uint8List? imageBytes;

  bool get ok => error == null;

  /// Human-readable one-liner for the import list.
  String describe() {
    if (!ok) return '跳过 $fileName：$error';
    switch (kind) {
      case StArtifactKind.characterCardPng:
      case StArtifactKind.characterCardJson:
        return '角色卡「${card?.name ?? fileName}」'
            '（${card?.allGreetings.length ?? 0} 条问候'
            '${card?.hasLorebook == true ? '，${card!.characterBook!.entries.length} 条世界书' : ''}）';
      case StArtifactKind.worldInfo:
        return '世界书「${worldBook?.name ?? fileName}」'
            '（${worldBook?.entries.length ?? 0} 条）';
      case StArtifactKind.preset:
        return '预设「${preset?.name ?? fileName}」（${preset?.prompts.length ?? 0} 个提示块）';
      case StArtifactKind.regexScripts:
        return '正则脚本 ${regexScripts.length} 条';
      case StArtifactKind.tavernHelperVariables:
        return '酒馆助手变量 ${tavernHelperVariables?.totalCount ?? 0} 个';
      case StArtifactKind.unknown:
        return '无法识别 $fileName';
    }
  }
}

/// Parses SillyTavern artifacts into Kelivo-shaped plans.
///
/// This is the only place that knows about ST's on-disk shapes. Everything
/// below it (stores, UI) sees plain Kelivo drafts, so the Flutter layer never
/// has to branch on "is this a PNG or a JSON or a lorebook".
class StImportService {
  const StImportService();

  /// Parses one file. Never throws: failures come back as [StImportPlan.error]
  /// so a folder import can report per-file results instead of aborting.
  StImportPlan plan(Uint8List bytes, {required String fileName}) {
    try {
      final kind = detect(bytes, fileName: fileName);
      switch (kind) {
        case StArtifactKind.characterCardPng:
        case StArtifactKind.characterCardJson:
          return _planCard(bytes, fileName, kind);
        case StArtifactKind.worldInfo:
          return _planWorldInfo(bytes, fileName);
        case StArtifactKind.preset:
          return _planPreset(bytes, fileName);
        case StArtifactKind.regexScripts:
          return _planRegex(bytes, fileName);
        case StArtifactKind.tavernHelperVariables:
          return _planTavernHelper(bytes, fileName);
        case StArtifactKind.unknown:
          return StImportPlan(
            fileName: fileName,
            kind: kind,
            error: '不是角色卡、世界书、预设或正则脚本',
          );
      }
    } on Object catch (error) {
      return StImportPlan(
        fileName: fileName,
        kind: StArtifactKind.unknown,
        error: '$error',
      );
    }
  }

  /// Sniffs the artifact type from the bytes first, then the file name.
  StArtifactKind detect(Uint8List bytes, {required String fileName}) {
    if (looksLikePng(bytes)) {
      final hasCardChunk =
          findTextChunk(bytes, 'ccv3') != null ||
          findTextChunk(bytes, 'chara') != null;
      return hasCardChunk
          ? StArtifactKind.characterCardPng
          : StArtifactKind.unknown;
    }

    final lower = fileName.toLowerCase();
    Map<String, Object?>? decoded;
    try {
      var text = utf8.decode(bytes, allowMalformed: true);
      if (text.startsWith('\uFEFF')) text = text.substring(1);
      final raw = jsonDecode(text);
      if (raw is Map) {
        decoded = raw.map((k, v) => MapEntry(k.toString(), v));
      } else if (raw is List) {
        // A bare list is a regex script bundle.
        return StArtifactKind.regexScripts;
      }
    } on FormatException {
      return StArtifactKind.unknown;
    }

    if (decoded == null) return StArtifactKind.unknown;

    // A card: has a spec string, or nests its fields under `data`, or has the
    // distinctive V1 pair of name + first_mes.
    final spec = (decoded['spec'] ?? '').toString().toLowerCase();
    if (spec.startsWith('chara_card') || decoded['data'] is Map) {
      return lower.endsWith('.png')
          ? StArtifactKind.characterCardPng
          : StArtifactKind.characterCardJson;
    }
    if (decoded.containsKey('first_mes') &&
        (decoded.containsKey('name') || decoded.containsKey('description'))) {
      return StArtifactKind.characterCardJson;
    }

    // A preset: sampler or prompt-manager keys.
    if (decoded.containsKey('prompt_order') ||
        decoded.containsKey('prompts') ||
        decoded.containsKey('temperature')) {
      return StArtifactKind.preset;
    }

    // A lorebook: `entries`, plus at least one entry-looking key.
    final entries = decoded['entries'];
    if (entries is Map || entries is List) {
      return StArtifactKind.worldInfo;
    }

    if (decoded.containsKey('scripts')) return StArtifactKind.regexScripts;

    // 酒馆助手 variable exports carry these scope keys.
    if (decoded.containsKey('chatVariables') ||
        decoded.containsKey('globalVariables') ||
        decoded.containsKey('chat_variables') ||
        decoded.containsKey('scriptVariables') ||
        (decoded.containsKey('variables') && decoded['variables'] is Map) ||
        lower.contains('variable') ||
        lower.contains('变量')) {
      return StArtifactKind.tavernHelperVariables;
    }

    return StArtifactKind.unknown;
  }

  StImportPlan _planCard(
    Uint8List bytes,
    String fileName,
    StArtifactKind kind,
  ) {
    final card = CharaCard.fromBytes(bytes, fileName: fileName);
    final mapped = const StToKelivoMapper().assistantFromCard(
      card,
      id: _slug(fileName),
    );
    final notes = <StMappingNote>[...mapped.notes];

    KelivoWorldBookDraft? book;
    final cardBook = card.characterBook;
    if (cardBook != null && cardBook.entries.isNotEmpty) {
      final bookMapped = const StToKelivoMapper().worldBookFromCard(
        cardBook,
        id: '${_slug(fileName)}_book',
        name: cardBook.name.isEmpty ? '${card.name} 的世界书' : cardBook.name,
      );
      book = bookMapped.value;
      notes.addAll(bookMapped.notes);
    }

    return StImportPlan(
      fileName: fileName,
      kind: kind,
      card: card,
      assistant: mapped.value,
      worldBook: book,
      notes: notes,
      imageBytes: kind == StArtifactKind.characterCardPng ? bytes : null,
    );
  }

  StImportPlan _planWorldInfo(Uint8List bytes, String fileName) {
    final parsed = WorldInfoBook.fromBytes(bytes);
    final mapped = const StToKelivoMapper().worldBookFromSt(
      parsed,
      id: _slug(fileName),
      name: parsed.name.isEmpty ? _stripExtension(fileName) : parsed.name,
    );
    return StImportPlan(
      fileName: fileName,
      kind: StArtifactKind.worldInfo,
      worldBook: mapped.value,
      notes: mapped.notes,
    );
  }

  StImportPlan _planPreset(Uint8List bytes, String fileName) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final preset = decodePreset(text, name: _stripExtension(fileName));
    return StImportPlan(
      fileName: fileName,
      kind: StArtifactKind.preset,
      preset: preset,
    );
  }

  StImportPlan _planRegex(Uint8List bytes, String fileName) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final scripts = StRegexScript.listFromJson(jsonDecode(text));
    return StImportPlan(
      fileName: fileName,
      kind: StArtifactKind.regexScripts,
      regexScripts: scripts,
    );
  }

  StImportPlan _planTavernHelper(Uint8List bytes, String fileName) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final variables = parseTavernHelperVariables(text);
    return StImportPlan(
      fileName: fileName,
      kind: StArtifactKind.tavernHelperVariables,
      tavernHelperVariables: variables,
      notes: <StMappingNote>[
        for (final note in variables.notes)
          StMappingNote(field: 'variables', message: note),
        // Tavern Helper's JavaScript cannot run on-device; say so once.
        const StMappingNote(
          field: 'scripts',
          message: '酒馆助手的脚本（html/script 块）不会执行，只保留变量',
        ),
      ],
    );
  }

  static String _stripExtension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    return dot > 0 ? fileName.substring(0, dot) : fileName;
  }

  /// Builds a stable-ish id fragment from a file name.
  static String _slug(String fileName) {
    final base = _stripExtension(fileName).toLowerCase();
    final cleaned = base.replaceAll(RegExp(r'[^a-z0-9]+'), '_');
    final trimmed = cleaned.replaceAll(RegExp(r'^_+|_+$'), '');
    return trimmed.isEmpty ? 'st_import' : trimmed;
  }
}
