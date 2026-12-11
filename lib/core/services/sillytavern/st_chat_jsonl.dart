/// SillyTavern chat files (`.jsonl`).
///
/// The Tavern stores a chat as newline-delimited JSON: a metadata line followed
/// by one line per message.
///
/// ```json
/// {"user_name":"You","character_name":"Alice","create_date":"…","chat_metadata":{}}
/// {"name":"You","is_user":true,"is_system":false,"send_date":"…","mes":"hi","extra":{}}
/// ```
///
/// Moving a chat between Kelivo and SillyTavern is the one interop path a card
/// library cannot work without, so both directions live here and nothing in the
/// UI has to know the format.
library;

import 'dart:convert';

/// One line of a Tavern chat.
class StChatLine {
  const StChatLine({
    required this.name,
    required this.text,
    required this.isUser,
    required this.isSystem,
    required this.sentAt,
  });

  final String name;
  final String text;
  final bool isUser;
  final bool isSystem;
  final DateTime sentAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'is_user': isUser,
    'is_system': isSystem,
    'send_date': sentAt.toIso8601String(),
    'mes': text,
    'extra': <String, Object?>{},
  };

  /// Role for the app's own message model.
  String get role => isUser ? 'user' : 'assistant';
}

/// Result of reading a `.jsonl` chat.
class StChatFile {
  const StChatFile({
    required this.userName,
    required this.characterName,
    required this.lines,
    this.metadata = const <String, Object?>{},
    this.error,
  });

  final String userName;
  final String characterName;
  final List<StChatLine> lines;
  final Map<String, Object?> metadata;
  final String? error;

  bool get ok => error == null;
}

/// Serialises [lines] into a Tavern `.jsonl` chat.
String buildStChatJsonl({
  required String userName,
  required String characterName,
  required List<StChatLine> lines,
  Map<String, Object?> metadata = const <String, Object?>{},
}) {
  final buffer = StringBuffer();
  buffer.writeln(
    jsonEncode(<String, Object?>{
      'user_name': userName,
      'character_name': characterName,
      'create_date': DateTime.now().toIso8601String(),
      'chat_metadata': metadata,
    }),
  );
  for (final line in lines) {
    if (line.text.trim().isEmpty) continue;
    buffer.writeln(jsonEncode(line.toJson()));
  }
  return buffer.toString();
}

/// Parses a Tavern `.jsonl` chat. Never throws: a bad file comes back with
/// [StChatFile.error] set so the importer can report it instead of crashing.
StChatFile parseStChatJsonl(String source) {
  final lines = <StChatLine>[];
  var userName = 'User';
  var characterName = '';
  var metadata = const <String, Object?>{};
  var index = 0;
  for (final raw in const LineSplitter().convert(source)) {
    final text = raw.trim();
    if (text.isEmpty) continue;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      index++;
      continue;
    }
    if (decoded is! Map) {
      index++;
      continue;
    }
    final map = decoded.cast<String, Object?>();
    if (index == 0 && !map.containsKey('mes') && !map.containsKey('is_user')) {
      userName = '${map['user_name'] ?? userName}';
      characterName = '${map['character_name'] ?? ''}';
      final meta = map['chat_metadata'];
      if (meta is Map) {
        metadata = meta.cast<String, Object?>();
      }
      index++;
      continue;
    }
    final body = (map['mes'] ?? map['message'] ?? '').toString();
    final isUser = map['is_user'] == true;
    final isSystem = map['is_system'] == true;
    DateTime sentAt;
    final rawDate = map['send_date'];
    if (rawDate is num) {
      sentAt = DateTime.fromMillisecondsSinceEpoch(rawDate.toInt());
    } else {
      sentAt = DateTime.tryParse('${rawDate ?? ''}') ?? DateTime.now();
    }
    final name = (map['name'] ?? (isUser ? userName : characterName)).toString();
    if (body.isNotEmpty) {
      lines.add(
        StChatLine(
          name: name.isEmpty ? (isUser ? userName : characterName) : name,
          text: body,
          isUser: isUser,
          isSystem: isSystem,
          sentAt: sentAt,
        ),
      );
    }
    index++;
  }
  if (lines.isEmpty) {
    return StChatFile(
      userName: userName,
      characterName: characterName,
      lines: const <StChatLine>[],
      metadata: metadata,
      error: '没有可导入的消息',
    );
  }
  return StChatFile(
    userName: userName,
    characterName: characterName,
    lines: lines,
    metadata: metadata,
  );
}
