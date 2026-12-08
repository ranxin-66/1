/// Minimal, dependency-free PNG chunk reader/writer.
///
/// SillyTavern stores character card payloads inside PNG metadata chunks:
///
///   * `tEXt` with keyword `chara`  — base64 of the UTF-8 JSON card (V2 era)
///   * `iTXt` with keyword `ccv3`   — base64 of the UTF-8 JSON card (V3 era)
///
/// A card may carry both. Readers must prefer `ccv3`; writers should emit both
/// so that old and new consumers keep working.
///
/// This file implements only what is needed for that: parse every ancillary
/// text chunk out of a PNG, and inject/replace text chunks while preserving the
/// rest of the image byte-for-byte. No image decoding happens here.
library;

import 'dart:convert';
import 'dart:typed_data';

/// A single textual metadata chunk found inside a PNG.
class PngTextChunk {
  const PngTextChunk({
    required this.keyword,
    required this.text,
    required this.kind,
    this.languageTag = '',
    this.translatedKeyword = '',
  });

  /// Chunk keyword, e.g. `chara`, `ccv3`, `Comment`, `Software`.
  final String keyword;

  /// Decoded payload.
  final String text;

  /// Either `tEXt` or `iTXt`.
  final String kind;

  /// `iTXt` only.
  final String languageTag;

  /// `iTXt` only.
  final String translatedKeyword;

  Map<String, Object?> toJson() => <String, Object?>{
        'keyword': keyword,
        'kind': kind,
        'length': text.length,
      };

  @override
  String toString() => 'PngTextChunk($kind:$keyword, ${text.length} chars)';
}

/// Thrown when the input is not a usable PNG container.
class PngFormatException implements Exception {
  PngFormatException(this.message, {this.offset});

  final String message;
  final int? offset;

  @override
  String toString() =>
      'PngFormatException: $message${offset == null ? '' : ' (offset $offset)'}';
}

const List<int> _pngSignature = <int>[137, 80, 78, 71, 13, 10, 26, 10];

bool looksLikePng(List<int> bytes) {
  if (bytes.length < _pngSignature.length) return false;
  for (var i = 0; i < _pngSignature.length; i++) {
    if (bytes[i] != _pngSignature[i]) return false;
  }
  return true;
}

class _RawChunk {
  _RawChunk(this.type, this.data, this.start, this.end);

  final String type;
  final Uint8List data;
  final int start;
  final int end;
}

List<_RawChunk> _readChunks(Uint8List bytes) {
  if (!looksLikePng(bytes)) {
    throw PngFormatException('not a PNG (bad signature)');
  }
  final chunks = <_RawChunk>[];
  var offset = _pngSignature.length;
  while (offset + 8 <= bytes.length) {
    final length = (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    if (length < 0) {
      throw PngFormatException('negative chunk length', offset: offset);
    }
    final type = String.fromCharCodes(bytes, offset + 4, offset + 8);
    final dataStart = offset + 8;
    final dataEnd = dataStart + length;
    if (dataEnd + 4 > bytes.length) {
      throw PngFormatException('truncated chunk "$type"', offset: offset);
    }
    chunks.add(
      _RawChunk(
        type,
        Uint8List.sublistView(bytes, dataStart, dataEnd),
        offset,
        dataEnd + 4,
      ),
    );
    offset = dataEnd + 4;
    if (type == 'IEND') break;
  }
  return chunks;
}

/// Reads every `tEXt` / `iTXt` chunk in the PNG at [bytes].
///
/// Chunks that fail to decode are skipped rather than aborting the whole read,
/// because real-world cards in the wild are frequently malformed and ST itself
/// is tolerant here.
List<PngTextChunk> readTextChunks(Uint8List bytes) {
  final out = <PngTextChunk>[];
  for (final chunk in _readChunks(bytes)) {
    try {
      if (chunk.type == 'tEXt') {
        final parsed = _parseTEXt(chunk.data);
        if (parsed != null) out.add(parsed);
      } else if (chunk.type == 'iTXt') {
        final parsed = _parseITXt(chunk.data);
        if (parsed != null) out.add(parsed);
      }
    } on Object {
      // Skip undecodable metadata; never lose the whole card over one chunk.
      continue;
    }
  }
  return out;
}

PngTextChunk? _parseTEXt(Uint8List data) {
  final nul = data.indexOf(0);
  if (nul <= 0) return null;
  final keyword = latin1.decode(data.sublist(0, nul));
  final text = latin1.decode(data.sublist(nul + 1));
  return PngTextChunk(keyword: keyword, text: text, kind: 'tEXt');
}

PngTextChunk? _parseITXt(Uint8List data) {
  final keywordEnd = data.indexOf(0);
  if (keywordEnd <= 0) return null;
  final keyword = latin1.decode(data.sublist(0, keywordEnd));
  var cursor = keywordEnd + 1;
  if (cursor + 2 > data.length) return null;
  final compressionFlag = data[cursor];
  final compressionMethod = data[cursor + 1];
  cursor += 2;
  if (compressionFlag != 0 || compressionMethod != 0) {
    // Compressed iTXt is legal but never produced by SillyTavern; we do not
    // ship a zlib implementation in this zero-dependency package.
    throw PngFormatException('compressed iTXt is unsupported');
  }
  final languageEnd = data.indexOf(0, cursor);
  if (languageEnd < 0) return null;
  final languageTag = latin1.decode(data.sublist(cursor, languageEnd));
  cursor = languageEnd + 1;
  final translatedEnd = data.indexOf(0, cursor);
  if (translatedEnd < 0) return null;
  final translatedKeyword = utf8.decode(
    data.sublist(cursor, translatedEnd),
    allowMalformed: true,
  );
  cursor = translatedEnd + 1;
  final text = utf8.decode(data.sublist(cursor), allowMalformed: true);
  return PngTextChunk(
    keyword: keyword,
    text: text,
    kind: 'iTXt',
    languageTag: languageTag,
    translatedKeyword: translatedKeyword,
  );
}

/// Returns the first text chunk whose keyword matches [keyword]
/// (case-insensitive), or null.
PngTextChunk? findTextChunk(Uint8List bytes, String keyword) {
  final wanted = keyword.toLowerCase();
  for (final chunk in readTextChunks(bytes)) {
    if (chunk.keyword.toLowerCase() == wanted) return chunk;
  }
  return null;
}

/// Decodes a base64 payload that may be standard or URL-safe, padded or not.
Uint8List? decodeBase64Lenient(String payload) {
  var cleaned = payload.replaceAll(RegExp(r'\s'), '');
  if (cleaned.isEmpty) return null;
  cleaned = cleaned.replaceAll('-', '+').replaceAll('_', '/');
  final remainder = cleaned.length % 4;
  if (remainder != 0)
    cleaned = cleaned.padRight(cleaned.length + 4 - remainder, '=');
  try {
    return base64.decode(cleaned);
  } on FormatException {
    return null;
  }
}

/// Builds a raw `tEXt` chunk byte sequence (length + type + data + CRC).
Uint8List buildTEXtChunk(String keyword, String text) {
  final keywordBytes = latin1.encode(keyword);
  final textBytes = latin1.encode(text);
  final body = BytesBuilder(copy: false)
    ..add(keywordBytes)
    ..addByte(0)
    ..add(textBytes);
  return _wrapChunk('tEXt', body.takeBytes());
}

/// Builds a raw `iTXt` chunk byte sequence (uncompressed, UTF-8).
Uint8List buildITXtChunk(
  String keyword,
  String text, {
  String languageTag = '',
  String translatedKeyword = '',
}) {
  final body = BytesBuilder(copy: false)
    ..add(latin1.encode(keyword))
    ..addByte(0)
    ..addByte(0) // compression flag: uncompressed
    ..addByte(0) // compression method
    ..add(latin1.encode(languageTag))
    ..addByte(0)
    ..add(utf8.encode(translatedKeyword))
    ..addByte(0)
    ..add(utf8.encode(text));
  return _wrapChunk('iTXt', body.takeBytes());
}

Uint8List _wrapChunk(String type, Uint8List data) {
  final out = BytesBuilder(copy: false);
  final length = data.length;
  out.add(<int>[
    (length >> 24) & 0xFF,
    (length >> 16) & 0xFF,
    (length >> 8) & 0xFF,
    length & 0xFF,
  ]);
  out.add(latin1.encode(type));
  out.add(data);
  out.add(_crc32Chunk(type, data));
  return out.takeBytes();
}

/// CRC32 (IEEE 802.3) as required by the PNG specification.
Uint8List _crc32Chunk(String type, Uint8List data) {
  var crc = 0xFFFFFFFF;
  final table = _crcTable();
  for (final byte in latin1.encode(type)) {
    crc = table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  for (final byte in data) {
    crc = table[(crc ^ byte) & 0xFF] ^ (crc >> 8);
  }
  crc ^= 0xFFFFFFFF;
  return Uint8List.fromList(<int>[
    (crc >> 24) & 0xFF,
    (crc >> 16) & 0xFF,
    (crc >> 8) & 0xFF,
    crc & 0xFF,
  ]);
}

List<int>? _cachedCrcTable;

List<int> _crcTable() {
  final cached = _cachedCrcTable;
  if (cached != null) return cached;
  final table = List<int>.filled(256, 0);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    table[n] = c;
  }
  _cachedCrcTable = table;
  return table;
}

/// Rewrites [bytes] so that each entry in [replacements] exists as a text chunk,
/// replacing any chunk with the same keyword.
///
/// New chunks are inserted immediately before `IEND`, which is where
/// SillyTavern and every other card tool expects to find them.
///
/// Pass [asITXt] = true to emit `iTXt` (needed for the `ccv3` chunk, whose
/// payload may legitimately exceed what `tEXt` readers handle).
Uint8List writeTextChunks(
  Uint8List bytes,
  Map<String, String> replacements, {
  Set<String> asITXt = const <String>{},
}) {
  final chunks = _readChunks(bytes);
  final wanted = <String, String>{
    for (final entry in replacements.entries)
      entry.key.toLowerCase(): entry.key,
  };

  final out = BytesBuilder(copy: false);
  out.add(_pngSignature);

  var inserted = false;
  for (final chunk in chunks) {
    if (chunk.type == 'IEND' && !inserted) {
      for (final entry in replacements.entries) {
        final payload = entry.value;
        if (asITXt.contains(entry.key)) {
          out.add(buildITXtChunk(entry.key, payload));
        } else {
          out.add(buildTEXtChunk(entry.key, payload));
        }
      }
      inserted = true;
    }
    // Drop an existing text chunk that we are about to replace.
    if (chunk.type == 'tEXt' || chunk.type == 'iTXt') {
      final parsed = chunk.type == 'tEXt'
          ? _tryTEXtKeyword(chunk.data)
          : _tryITXtKeyword(chunk.data);
      if (parsed != null && wanted.containsKey(parsed.toLowerCase())) {
        continue;
      }
    }
    out.add(Uint8List.sublistView(bytes, chunk.start, chunk.end));
  }

  if (!inserted) {
    // No IEND (malformed input): append anyway rather than losing the payload.
    for (final entry in replacements.entries) {
      out.add(
        asITXt.contains(entry.key)
            ? buildITXtChunk(entry.key, entry.value)
            : buildTEXtChunk(entry.key, entry.value),
      );
    }
  }

  return out.takeBytes();
}

String? _tryTEXtKeyword(Uint8List data) {
  final nul = data.indexOf(0);
  if (nul <= 0) return null;
  return latin1.decode(data.sublist(0, nul));
}

String? _tryITXtKeyword(Uint8List data) {
  final nul = data.indexOf(0);
  if (nul <= 0) return null;
  return latin1.decode(data.sublist(0, nul));
}
