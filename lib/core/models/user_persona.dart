/// A user persona: the identity the model is told it is talking to.
///
/// SillyTavern keeps a list of personas (name + description + avatar) and lets
/// you switch between them per chat. Kelivo had a single global user name, so a
/// card written for "a cartographer who smells of salt" had nowhere to put that
/// description — it only travelled inside the card payload.
library;

import 'dart:convert';

class UserPersona {
  const UserPersona({
    required this.id,
    this.name = '',
    this.description = '',
    this.avatarType,
    this.avatarValue,
  });

  final String id;
  final String name;

  /// Free-form description injected as `{{persona}}` / persona description.
  final String description;

  /// `emoji` | `url` | `file`, mirroring [UserProvider]'s avatar fields.
  final String? avatarType;
  final String? avatarValue;

  bool get isUsable => name.trim().isNotEmpty;

  UserPersona copyWith({
    String? name,
    String? description,
    String? avatarType,
    String? avatarValue,
    bool clearAvatar = false,
  }) {
    return UserPersona(
      id: id,
      name: name ?? this.name,
      description: description ?? this.description,
      avatarType: clearAvatar ? null : (avatarType ?? this.avatarType),
      avatarValue: clearAvatar ? null : (avatarValue ?? this.avatarValue),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'description': description,
    if (avatarType != null) 'avatarType': avatarType,
    if (avatarValue != null) 'avatarValue': avatarValue,
  };

  static UserPersona fromJson(Map<String, dynamic> json) => UserPersona(
    id: (json['id'] ?? '').toString(),
    name: (json['name'] ?? '').toString(),
    description: (json['description'] ?? '').toString(),
    avatarType: json['avatarType']?.toString(),
    avatarValue: json['avatarValue']?.toString(),
  );

  static String encodeList(List<UserPersona> personas) =>
      jsonEncode(personas.map((p) => p.toJson()).toList());

  static List<UserPersona> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const <UserPersona>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <UserPersona>[];
      return <UserPersona>[
        for (final item in decoded)
          if (item is Map) UserPersona.fromJson(item.cast<String, dynamic>()),
      ];
    } catch (_) {
      return const <UserPersona>[];
    }
  }
}
