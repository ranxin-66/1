/// Reading and writing character cards: `.json`, `.png` (with embedded card
/// data) and `.charx` (zip container, see [CharxArchive]).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../png/png_text.dart';
import 'tavern_card.dart';

/// Result of importing a card, including the raw avatar when present.
class CardImportResult {
  CardImportResult({required this.card, this.warnings = const <String>[]});
  final TavernCard card;
  final List<String> warnings;
}

/// Imports a card from raw bytes, sniffing the container format.
///
/// Supported: PNG (tEXt/iTXt `ccv3`→`chara`), JSON (v1/v2/v3).
CardImportResult importCardBytes(Uint8List bytes, {String? hintExtension}) {
  final warnings = <String>[];

  if (looksLikePng(bytes)) {
    final chunks = readTextChunks(bytes);
    // SillyTavern prefers ccv3 and falls back to chara.
    for (final key in ['ccv3', 'chara']) {
      final payload = chunks.entries
          .where((e) => e.key.toLowerCase() == key)
          .map((e) => e.value)
          .firstOrNull;
      if (payload == null) continue;
      final json = decodeCardPayload(payload);
      if (json == null) {
        warnings.add('PNG chunk "$key" could not be decoded as JSON');
        continue;
      }
      final card = TavernCard.fromJson(json)
        ..avatar = bytes
        ..sourceFormat = CardSourceFormat.png;
      return CardImportResult(card: card, warnings: warnings);
    }
    throw const FormatException('PNG file does not contain character card data');
  }

  // JSON (optionally BOM-prefixed).
  var text = utf8.decode(bytes, allowMalformed: true);
  if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) text = text.substring(1);
  final trimmed = text.trimLeft();
  if (trimmed.startsWith('{')) {
    final card = TavernCard.fromJsonString(text)..sourceFormat = CardSourceFormat.json;
    return CardImportResult(card: card, warnings: warnings);
  }

  throw FormatException('Unsupported card container (hint: ${hintExtension ?? 'unknown'})');
}

/// Serializes a card back to a PNG avatar with embedded metadata.
///
/// Writes both `chara` (v2) and `ccv3` chunks like SillyTavern does.
Uint8List exportCardToPng(TavernCard card, Uint8List imageBytes) {
  final v2 = jsonEncode(card.toV2Json());
  final v3 = jsonEncode(card.toV3Json());
  return writeTextChunks(imageBytes, {
    'chara': base64.encode(utf8.encode(v2)),
    'ccv3': base64.encode(utf8.encode(v3)),
  });
}

/// Serializes a card to plain JSON (v3 by default).
String exportCardToJson(TavernCard card, {bool v3 = true}) => card.toJsonString(v3: v3);

/// A `.charx` archive: a zip holding `card.json` (CCv3) plus assets.
///
/// Zip writing/reading is intentionally absent from the core engine (it would
/// pull in a compression dependency); the Flutter layer uses `package:archive`
/// and only hands the extracted `card.json` bytes to [importCardBytes].
class CharxArchive {
  const CharxArchive._();

  static const String cardEntryName = 'card.json';

  /// Parses the `card.json` bytes of a `.charx` archive.
  static TavernCard parseCardJson(Uint8List cardJsonBytes) {
    final card = TavernCard.fromJsonString(utf8.decode(cardJsonBytes, allowMalformed: true))
      ..sourceFormat = CardSourceFormat.charx;
    return card;
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
