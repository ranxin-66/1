/// SillyTavern compatibility core, in pure Dart.
///
/// This package exists so that Kelivo can read, write and execute every
/// SillyTavern artifact natively — no Node.js process, no embedded web UI.
///
/// Layers, bottom up:
///
///   * `src/png`        — PNG text chunk read/write (where card payloads live)
///   * `src/card`       — character card V1/V2/V3
///   * `src/worldinfo`  — card lorebooks and standalone World Info files
///   * `src/regex`      — the Regex extension's find/replace scripts
///   * `src/preset`     — generation presets and prompt manager layout
///   * `src/macro`      — the `{{macro}}` engine
///   * `src/prompt`     — prompt assembly, the pipeline that ties it together
library;

export 'src/adapter/kelivo_adapter.dart';
export 'src/card/chara_card.dart';
export 'src/macro/macro_engine.dart';
export 'src/png/png_chunks.dart';
export 'src/preset/st_preset.dart';
export 'src/prompt/st_prompt_pipeline.dart';
export 'src/plugin/tavern_helper.dart';
export 'src/regex/st_regex_script.dart';
export 'src/template/ejs_template.dart';
export 'src/worldinfo/character_book.dart';
export 'src/worldinfo/world_info.dart';
