/// PNG chunk-level reader/writer for Tavern character cards.
///
/// SillyTavern stores character card payloads in PNG text chunks:
///  * `chara`  -> base64 of the (v2 or v1) JSON payload
///  * `ccv3`   -> base64 of the CCv3 JSON payload (preferred when present)
///
/// This implementation is dependency-free: it walks the PNG chunk stream,
/// verifies CRCs, and rewrites the stream in place without re-encoding pixels.
library;

import 'dart:convert';
import 'dart:typed_data';

/// A single PNG chunk.
class PngChunk {
  PngChunk(this.type, this.data);
  final String type;
  final Uint8List data;

  @override
  String toString() => 'PngChunk($type, ${data.length} bytes)';
}

/// CRC-32 (IEEE 802.3) as used by PNG.
int crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

const List<int> _pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];

bool looksLikePng(List<int> bytes) {
  if (bytes.length < 16) return false;
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != _pngSignature[i]) return false;
  }
  return true;
}

int _readUint32(Uint8List b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

void _writeUint32(Uint8List b, int o, int v) {
  b[o] = (v >> 24) & 0xFF;
  b[o + 1] = (v >> 16) & 0xFF;
  b[o + 2] = (v >> 8) & 0xFF;
  b[o + 3] = v & 0xFF;
}

/// Parses a PNG file into its chunk list.
///
/// Throws [FormatException] when the signature or a chunk CRC is invalid.
List<PngChunk> parsePngChunks(Uint8List bytes) {
  if (!looksLikePng(bytes)) {
    throw const FormatException('Not a PNG file');
  }
  final chunks = <PngChunk>[];
  var offset = 8;
  while (offset + 12 <= bytes.length) {
    final length = _readUint32(bytes, offset);
    if (length < 0 || offset + 12 + length > bytes.length) {
      throw const FormatException('Truncated PNG chunk');
    }
    final type = String.fromCharCodes(bytes.sublist(offset + 4, offset + 8));
    final data = Uint8List.sublistView(bytes, offset + 8, offset + 8 + length);
    final storedCrc = _readUint32(bytes, offset + 8 + length);
    final typeBytes = bytes.sublist(offset + 4, offset + 8);
    final actualCrc = crc32([...typeBytes, ...data]);
    if (storedCrc != actualCrc) {
      throw FormatException('Bad CRC for PNG chunk $type');
    }
    chunks.add(PngChunk(type, Uint8List.fromList(data)));
    offset += 12 + length;
    if (type == 'IEND') break;
  }
  return chunks;
}

/// Serializes chunks back into a PNG byte stream.
Uint8List buildPng(List<PngChunk> chunks) {
  final builder = BytesBuilder(copy: false);
  builder.add(_pngSignature);
  for (final chunk in chunks) {
    final typeBytes = ascii.encode(chunk.type);
    final payload = BytesBuilder(copy: false)
      ..add(typeBytes)
      ..add(chunk.data);
    final body = payload.takeBytes();
    final head = Uint8List(4);
    _writeUint32(head, 0, chunk.data.length);
    final crcBytes = Uint8List(4);
    _writeUint32(crcBytes, 0, crc32(body));
    builder
      ..add(head)
      ..add(body)
      ..add(crcBytes);
  }
  return builder.takeBytes();
}

/// Decodes a `tEXt` chunk payload into keyword/text.
///
/// Returns `null` for non-text chunks or malformed payloads.
({String keyword, String text})? decodeTextChunk(PngChunk chunk) {
  if (chunk.type != 'tEXt') return null;
  final sep = chunk.data.indexOf(0);
  if (sep <= 0) return null;
  final keyword = latin1.decode(chunk.data.sublist(0, sep));
  final text = latin1.decode(chunk.data.sublist(sep + 1));
  return (keyword: keyword, text: text);
}

/// Decodes an `iTXt` chunk payload (UTF-8 capable).
({String keyword, String text})? decodeInternationalTextChunk(PngChunk chunk) {
  if (chunk.type != 'iTXt') return null;
  final data = chunk.data;
  final sep = data.indexOf(0);
  if (sep <= 0 || sep + 3 > data.length) return null;
  final keyword = latin1.decode(data.sublist(0, sep));
  final compressionFlag = data[sep + 1];
  // compressionMethod = data[sep + 2] (only 0 is defined)
  var p = sep + 3;
  final langEnd = data.indexOf(0, p);
  if (langEnd < 0) return null;
  p = langEnd + 1;
  final translatedEnd = data.indexOf(0, p);
  if (translatedEnd < 0) return null;
  p = translatedEnd + 1;
  final raw = data.sublist(p);
  if (compressionFlag != 0) return null; // compressed text is not supported
  return (keyword: keyword, text: utf8.decode(raw, allowMalformed: true));
}

/// Encodes a `tEXt` chunk payload. Keyword must be Latin-1, text Latin-1.
Uint8List encodeTextChunkData(String keyword, String text) {
  final kb = latin1.encode(keyword);
  final tb = latin1.encode(text);
  final out = Uint8List(kb.length + 1 + tb.length);
  out.setRange(0, kb.length, kb);
  out[kb.length] = 0;
  out.setRange(kb.length + 1, out.length, tb);
  return out;
}

/// Encodes an `iTXt` chunk payload with UTF-8 text and no compression.
Uint8List encodeInternationalTextChunkData(String keyword, String text) {
  final kb = latin1.encode(keyword);
  final tb = utf8.encode(text);
  final out = BytesBuilder(copy: false)
    ..add(kb)
    ..addByte(0) // keyword terminator
    ..addByte(0) // compression flag: uncompressed
    ..addByte(0) // compression method
    ..add([0]) // language tag: empty
    ..add([0]) // translated keyword: empty
    ..add(tb);
  return out.takeBytes();
}

/// All text chunks in a PNG keyed by keyword (later chunks win).
Map<String, String> readTextChunks(Uint8List pngBytes) {
  final result = <String, String>{};
  for (final chunk in parsePngChunks(pngBytes)) {
    final t = decodeTextChunk(chunk) ?? decodeInternationalTextChunk(chunk);
    if (t != null) result[t.keyword] = t.text;
  }
  return result;
}

/// Returns a copy of [pngBytes] with [textChunks] written.
///
/// Existing chunks with the same keyword are replaced, new chunks are inserted
/// before `IEND`.
///
/// SillyTavern only reads `tEXt` chunks (see `src/character-card-parser.js`),
/// so card payloads must stay Latin-1 safe — which they always are, since the
/// payload is base64. Set [utf8] to true only for custom, non-card metadata.
Uint8List writeTextChunks(
  Uint8List pngBytes,
  Map<String, String> textChunks, {
  bool utf8 = false,
}) {
  final chunks = parsePngChunks(pngBytes);
  final keywords = textChunks.keys.toSet();
  final output = <PngChunk>[];

  for (final chunk in chunks) {
    if (chunk.type == 'tEXt' || chunk.type == 'iTXt') {
      final decoded = decodeTextChunk(chunk) ?? decodeInternationalTextChunk(chunk);
      if (decoded != null && keywords.contains(decoded.keyword)) continue;
    }
    output.add(chunk);
  }

  final insertAt = output.indexWhere((c) => c.type == 'IEND');
  final newChunks = textChunks.entries.map((e) {
    final keyword = e.key;
    final value = e.value;
    final latin1Safe = _isLatin1Safe(value);
    if (!utf8 && !latin1Safe) {
      throw ArgumentError(
        'Value for "$keyword" is not Latin-1 encodable; pass utf8: true',
      );
    }
    if (latin1Safe && !utf8) {
      return PngChunk('tEXt', encodeTextChunkData(keyword, value));
    }
    return PngChunk('iTXt', encodeInternationalTextChunkData(keyword, value));
  }).toList();

  if (insertAt >= 0) {
    output.insertAll(insertAt, newChunks);
  } else {
    output.addAll(newChunks);
    output.add(PngChunk('IEND', Uint8List(0)));
  }
  return buildPng(output);
}

bool _isLatin1Safe(String s) {
  for (final unit in s.codeUnits) {
    if (unit > 0xFF) return false;
  }
  return true;
}

/// Convenience: base64-encode a JSON string exactly the way SillyTavern does.
String encodeCardPayload(Object json) => base64.encode(utf8.encode(jsonEncode(json)));

/// Convenience: decode a base64 card payload (tolerates whitespace/newlines).
Map<String, dynamic>? decodeCardPayload(String base64Text) {
  final cleaned = base64Text.replaceAll(RegExp(r'\s'), '');
  try {
    final raw = base64.decode(base64.normalize(cleaned));
    final decoded = jsonDecode(utf8.decode(raw, allowMalformed: true));
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}
