/// Kelivo-Tavern core engine.
///
/// A dependency-free Dart implementation of the SillyTavern feature core that
/// Kelivo's Flutter UI talks to:
///
///  * [TavernCard] / [importCardBytes] — CCv1/v2/v3 cards, PNG and JSON
///  * [WorldInfoBook] / [WorldInfoScanner] — lorebook activation engine
///  * [MacroEngine] — the `{{macro}}` language
///  * [PromptAssembler] — prompt-manager ordering and final message list
///  * [RegexScript] — SillyTavern regex scripts
///  * [Chat] / [ChatMessage] — swipes, branches, JSONL in/out
///  * [VariableStore] — local/global/scoped variables
library;

export 'src/character_card/card_io.dart';
export 'src/character_card/tavern_card.dart';
export 'src/chat/chat.dart';
export 'src/macros/macro_engine.dart';
export 'src/macros/variable_store.dart';
export 'src/png/png_text.dart'
    show
        buildPng,
        crc32,
        decodeCardPayload,
        decodeInternationalTextChunk,
        decodeTextChunk,
        encodeCardPayload,
        encodeInternationalTextChunkData,
        encodeTextChunkData,
        looksLikePng,
        parsePngChunks,
        readTextChunks,
        writeTextChunks,
        PngChunk;
export 'src/prompt/prompt_builder.dart';
export 'src/prompt/prompt_item.dart';
export 'src/regex/regex_script.dart';
export 'src/world_book/world_info_book.dart';
export 'src/world_book/world_info_entry.dart';
