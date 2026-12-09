/// Chat model with SillyTavern semantics: multi-swipe messages, branching,
/// hidden messages, bookmarks and chat-level metadata (variables, world-info
/// bindings).
library;

import 'dart:convert';

enum ChatRole {
  system('system'),
  user('user'),
  assistant('assistant');

  const ChatRole(this.wire);
  final String wire;

  static ChatRole fromWire(Object? raw) {
    final value = raw?.toString().toLowerCase();
    for (final r in ChatRole.values) {
      if (r.wire == value) return r;
    }
    return ChatRole.assistant;
  }
}

/// One chat message. Swipes hold the alternative generations SillyTavern shows
/// with the left/right arrows.
class ChatMessage {
  ChatMessage({
    required this.role,
    List<String>? swipes,
    int swipeId = 0,
    this.name = '',
    DateTime? sendDate,
    this.hidden = false,
    this.bookmarked = false,
    this.isSystem = false,
    this.extra = const <String, dynamic>{},
    this.originalAvatar = '',
  })  : swipes = (swipes == null || swipes.isEmpty) ? <String>[''] : List<String>.from(swipes),
        _swipeId = swipeId,
        sendDate = sendDate ?? DateTime.now();

  final ChatRole role;
  final List<String> swipes;
  int _swipeId;
  String name;
  DateTime sendDate;
  bool hidden;
  bool bookmarked;
  bool isSystem;
  Map<String, dynamic> extra;
  String originalAvatar;

  bool get isUser => role == ChatRole.user;
  bool get isAssistant => role == ChatRole.assistant;

  int get swipeId => _swipeId.clamp(0, swipes.length - 1);

  set swipeId(int value) => _swipeId = value.clamp(0, swipes.length - 1);

  /// The currently selected generation.
  String get text => swipes[swipeId];

  set text(String value) {
    if (swipes.isEmpty) {
      swipes.add(value);
      _swipeId = 0;
    } else {
      swipes[swipeId] = value;
    }
  }

  /// Adds a new generation and selects it (SillyTavern "swipe").
  int addSwipe(String value) {
    swipes.add(value);
    _swipeId = swipes.length - 1;
    return _swipeId;
  }

  bool get hasMultipleSwipes => swipes.length > 1;

  /// Moves to the next swipe; returns false at the end.
  bool nextSwipe() {
    if (swipeId >= swipes.length - 1) return false;
    _swipeId++;
    return true;
  }

  /// Moves to the previous swipe; returns false at the start.
  bool previousSwipe() {
    if (swipeId <= 0) return false;
    _swipeId--;
    return true;
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'is_user': isUser,
        'is_system': isSystem,
        'send_date': sendDate.toIso8601String(),
        'mes': text,
        'swipes': swipes,
        'swipe_id': swipeId,
        'extra': {
          ...extra,
          if (hidden) 'hidden': true,
          if (bookmarked) 'bookmarked': true,
        },
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawExt = json['extra'];
    final extra = rawExt is Map ? Map<String, dynamic>.from(rawExt) : <String, dynamic>{};
    final rawSwipes = json['swipes'];
    final swipes = rawSwipes is List
        ? rawSwipes.map((e) => e?.toString() ?? '').toList()
        : <String>[if (json['mes'] != null) json['mes'].toString()];
    final isUser = json['is_user'] == true;
    final isSystem = json['is_system'] == true;
    return ChatMessage(
      role: isSystem ? ChatRole.system : (isUser ? ChatRole.user : ChatRole.assistant),
      swipes: swipes.isEmpty ? [''] : swipes,
      swipeId: (json['swipe_id'] is num) ? (json['swipe_id'] as num).toInt() : 0,
      name: (json['name'] ?? '').toString(),
      sendDate: DateTime.tryParse((json['send_date'] ?? '').toString()),
      hidden: extra['hidden'] == true,
      bookmarked: extra['bookmarked'] == true,
      isSystem: isSystem,
      extra: extra,
      originalAvatar: (json['original_avatar'] ?? '').toString(),
    );
  }

  ChatMessage copyWith({String? text, ChatRole? role, String? name, bool? hidden}) {
    final copy = ChatMessage(
      role: role ?? this.role,
      swipes: List<String>.from(swipes),
      swipeId: swipeId,
      name: name ?? this.name,
      sendDate: sendDate,
      hidden: hidden ?? this.hidden,
      bookmarked: bookmarked,
      isSystem: isSystem,
      extra: Map<String, dynamic>.from(extra),
      originalAvatar: originalAvatar,
    );
    if (text != null) copy.text = text;
    return copy;
  }
}

/// A conversation.
class Chat {
  Chat({
    required this.id,
    this.characterName = '',
    this.characterAvatar = '',
    List<ChatMessage>? messages,
    Map<String, dynamic>? metadata,
    DateTime? createdAt,
  })  : messages = messages ?? <ChatMessage>[],
        metadata = metadata ?? <String, dynamic>{},
        createdAt = createdAt ?? DateTime.now();

  String id;
  String characterName;
  String characterAvatar;
  List<ChatMessage> messages;

  /// Chat-scoped data: `variables`, `world_info` book names, `note_prompt`, …
  Map<String, dynamic> metadata;
  DateTime createdAt;

  /// Messages that are actually part of the context (hidden ones are skipped).
  List<ChatMessage> get visibleMessages => messages.where((m) => !m.hidden && !m.isSystem).toList();

  ChatMessage? get lastMessage => messages.isEmpty ? null : messages.last;

  ChatMessage append(ChatMessage message) {
    messages.add(message);
    return message;
  }

  ChatMessage addUser(String text, {String name = ''}) =>
      append(ChatMessage(role: ChatRole.user, swipes: [text], name: name));

  ChatMessage addAssistant(String text, {String name = ''}) =>
      append(ChatMessage(role: ChatRole.assistant, swipes: [text], name: name));

  bool deleteAt(int index) {
    if (index < 0 || index >= messages.length) return false;
    messages.removeAt(index);
    return true;
  }

  /// Forks the chat at [index] (inclusive). The new chat keeps messages up to
  /// and including that index — SillyTavern's "branch" behaviour.
  Chat branch(int index, {String? newId}) {
    final slice = messages.sublist(0, (index + 1).clamp(0, messages.length));
    return Chat(
      id: newId ?? '$id-branch-${DateTime.now().millisecondsSinceEpoch}',
      characterName: characterName,
      characterAvatar: characterAvatar,
      messages: slice.map((m) => m.copyWith()).toList(),
      metadata: Map<String, dynamic>.from(metadata),
    );
  }

  /// Exports to SillyTavern's JSONL chat format.
  String toJsonl() => messages.map((m) => jsonEncode(m.toJson())).join('\n');

  /// Imports a SillyTavern JSONL chat.
  static Chat fromJsonl(String source, {required String id, String characterName = ''}) {
    final chat = Chat(id: id, characterName: characterName);
    for (final line in const LineSplitter().convert(source)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      try {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          chat.messages.add(ChatMessage.fromJson(Map<String, dynamic>.from(decoded)));
        }
      } catch (_) {
        // Skip malformed lines the way SillyTavern tolerates hand-edited files.
      }
    }
    return chat;
  }

  /// Exports to a JSON object (used by backups and the app's own store).
  Map<String, dynamic> toJson() => {
        'id': id,
        'character_name': characterName,
        'character_avatar': characterAvatar,
        'created_at': createdAt.toIso8601String(),
        'metadata': metadata,
        'messages': messages.map((m) => m.toJson()).toList(),
      };

  factory Chat.fromJson(Map<String, dynamic> json) => Chat(
        id: (json['id'] ?? '').toString(),
        characterName: (json['character_name'] ?? '').toString(),
        characterAvatar: (json['character_avatar'] ?? '').toString(),
        createdAt: DateTime.tryParse((json['created_at'] ?? '').toString()),
        metadata: json['metadata'] is Map
            ? Map<String, dynamic>.from(json['metadata'] as Map)
            : <String, dynamic>{},
        messages: (json['messages'] is List)
            ? (json['messages'] as List)
                .whereType<Map>()
                .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : <ChatMessage>[],
      );
}

/// Group-chat turn scheduling (SillyTavern's "group chat" modes).
enum GroupChatMode {
  /// The model picks who speaks next.
  natural('natural'),

  /// Fixed rotation through the member list.
  list('list'),

  /// The user picks the speaker.
  manual('manual'),

  /// A separate call chooses the speaker before generating.
  pooled('pooled');

  const GroupChatMode(this.id);
  final String id;

  static GroupChatMode fromId(Object? raw) {
    final value = raw?.toString();
    for (final m in GroupChatMode.values) {
      if (m.id == value) return m;
    }
    return GroupChatMode.natural;
  }
}

/// Round-robin scheduler for list mode.
class GroupTurnScheduler {
  GroupTurnScheduler({required this.members, this.mode = GroupChatMode.list, this.muted = const <String>{}});

  final List<String> members;
  GroupChatMode mode;
  Set<String> muted;
  int _cursor = 0;

  /// Next speaker, skipping muted members. Returns null when everyone is muted.
  String? next() {
    final active = members.where((m) => !muted.contains(m)).toList();
    if (active.isEmpty) return null;
    if (mode == GroupChatMode.list) {
      final speaker = active[_cursor % active.length];
      _cursor++;
      return speaker;
    }
    return active[_cursor++ % active.length];
  }

  void reset() => _cursor = 0;
}
