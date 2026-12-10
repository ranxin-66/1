/// Character expression (立绘) support.
///
/// SillyTavern's Expressions extension swaps a character portrait based on the
/// emotion of the latest reply. Kelivo cards do not ship those images, so the
/// user assigns one file per emotion here; the message renderer looks up the
/// speaker's map, guesses the emotion from the reply text, and shows the image.
library;

import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

/// Emotions with a keyword table. The set matches SillyTavern's defaults, so an
/// imported card's naming mostly lines up.
enum StEmotion {
  joy,
  anger,
  sadness,
  fear,
  surprise,
  disgust,
  neutral,
}

/// Keywords used to guess an emotion. Deliberately short and high-precision —
/// this is a display hint, not a classifier, so a miss just keeps the previous
/// portrait.
const Map<StEmotion, List<String>> kEmotionKeywords = <StEmotion, List<String>>{
  StEmotion.joy: <String>[
    '笑', '高兴', '开心', '愉快', '喜欢', '太好了', '哈哈',
    'smile', 'grin', 'laugh', 'happy', 'joy', 'delight',
  ],
  StEmotion.anger: <String>[
    '怒', '生气', '愤怒', '恼火', '滚', '混蛋',
    'angry', 'furious', 'rage', 'irritated', 'annoyed',
  ],
  StEmotion.sadness: <String>[
    '难过', '伤心', '悲伤', '哭', '泪', '遗憾',
    'sad', 'cry', 'tear', 'sorrow', 'grief',
  ],
  StEmotion.fear: <String>[
    '害怕', '恐惧', '颤抖', '不敢', '惊慌',
    'afraid', 'fear', 'terrified', 'tremble', 'panic',
  ],
  StEmotion.surprise: <String>[
    '惊讶', '震惊', '竟然', '没想到', '咦',
    'surprised', 'shock', 'startled', 'unexpected',
  ],
  StEmotion.disgust: <String>[
    '恶心', '厌恶', '嫌弃', '厌恶地',
    'disgust', 'revolted', 'sickening',
  ],
};

/// Extra words per emotion, tuned for chat prose rather than UI labels.
const Map<StEmotion, List<String>> kEmotionExtraKeywords =
    <StEmotion, List<String>>{
  StEmotion.joy: <String>[
    '微笑', '眯眼', '轻声笑', '忍不住笑', '笑意', '欢快', '雀跃', '温柔地笑',
    'grinning', 'smiling', 'chuckle', 'giggle', 'cheerful', 'beaming', 'amused',
  ],
  StEmotion.anger: <String>[
    '皱眉', '冷冷', '怒视', '咬牙', '咆哮', '低吼', '不满', '冷声',
    'growl', 'scowl', 'frown', 'snarl', 'glare', 'hiss', 'indignant',
  ],
  StEmotion.sadness: <String>[
    '低头', '叹气', '抽泣', '眼眶', '哽咽', '落寞', '苦闷', '黯然',
    'sigh', 'weep', 'sobbing', 'teary', 'mournful', 'melancholy', 'dejected',
  ],
  StEmotion.fear: <String>[
    '发抖', '后退', '脸色苍白', '心跳', '冷汗', '惊恐', '仓皇',
    'shiver', 'shudder', 'trembling', 'frightened', 'dread', 'horrified',
  ],
  StEmotion.surprise: <String>[
    '愣住', '怔', '扬眉', '挑眉', '睁大眼', '诧异', '惊叹', '出乎意料',
    'eyebrow', 'astonished', 'amazed', 'stunned', 'whoa', 'gasp',
  ],
  StEmotion.disgust: <String>[
    '皱眉退后', '反胃', '作呕', '嗤笑', '不屑', '鄙夷',
    'disgusted', 'repulsed', 'sneer', 'nausea', 'contempt',
  ],
  StEmotion.neutral: <String>[
    '平静', '淡淡', '沉默', '看着', '点头', '轻声',
    'calm', 'neutral', 'quietly', 'flatly', 'nodded',
  ],
};

/// Words that map a *file name* to an emotion when a portrait folder is
/// imported. SillyTavern's Expressions extension uses the English names, so
/// those come first; the Chinese aliases cover hand-made folders.
const Map<StEmotion, List<String>> kEmotionFileAliases =
    <StEmotion, List<String>>{
  StEmotion.joy: <String>['joy', 'happy', 'smile', 'laugh', '开心', '高兴', '笑'],
  StEmotion.anger: <String>['anger', 'angry', 'rage', 'mad', '生气', '愤怒', '怒'],
  StEmotion.sadness: <String>[
    'sadness', 'sad', 'cry', 'sorrow', '难过', '伤心', '哭', '悲'
  ],
  StEmotion.fear: <String>['fear', 'afraid', 'scared', '恐惧', '害怕', '惊惧'],
  StEmotion.surprise: <String>[
    'surprise', 'surprised', 'shock', '惊讶', '震惊', '惊'
  ],
  StEmotion.disgust: <String>['disgust', 'disgusted', '厌恶', '嫌弃', '恶心'],
  StEmotion.neutral: <String>['neutral', 'calm', '平静', '普通', '默认', 'normal'],
};

/// Emotion a portrait file name stands for, or null.
StEmotion? emotionForFileName(String fileName) {
  var name = fileName.split(RegExp(r'[/\\]')).last;
  final dot = name.lastIndexOf('.');
  if (dot > 0) name = name.substring(0, dot);
  final lower = name.toLowerCase().trim();
  if (lower.isEmpty) return null;
  // Exact match first so `happy_2` and `happy` behave the same.
  for (final entry in kEmotionFileAliases.entries) {
    for (final alias in entry.value) {
      if (lower == alias) return entry.key;
    }
  }
  for (final entry in kEmotionFileAliases.entries) {
    for (final alias in entry.value) {
      if (lower.contains(alias)) return entry.key;
    }
  }
  return null;
}

/// Picks the strongest emotion present in [text], or null when nothing matches.
StEmotion? detectEmotion(String text) {
  if (text.isEmpty) return null;
  final lower = text.toLowerCase();
  StEmotion? best;
  var bestHits = 0;
  for (final entry in kEmotionKeywords.entries) {
    final extras = kEmotionExtraKeywords[entry.key] ?? const <String>[];
    var hits = 0;
    for (final keyword in entry.value) {
      if (lower.contains(keyword.toLowerCase())) hits++;
    }
    // Extras count half: they are looser and must not outvote a direct hit.
    for (final keyword in extras) {
      if (lower.contains(keyword.toLowerCase())) hits++;
    }
    if (entry.key == StEmotion.neutral) {
      // Neutral only wins when nothing else moved the needle.
      continue;
    }
    if (hits > bestHits) {
      bestHits = hits;
      best = entry.key;
    }
  }
  if (best == null) {
    final neutralHits = (kEmotionExtraKeywords[StEmotion.neutral] ??
            const <String>[])
        .where((keyword) => lower.contains(keyword.toLowerCase()))
        .length;
    if (neutralHits > 0) return StEmotion.neutral;
  }
  return best;
}

/// Per-assistant emotion → image path map.
class StExpressionStore {
  StExpressionStore._();

  static final StExpressionStore instance = StExpressionStore._();

  static const String _kExpressions = 'st_expressions_v1';
  static const String _kFolders = 'st_expression_folders_v1';
  static const String _kDisplay = 'st_expression_display_v1';

  /// Portrait placement options, in the order the settings page shows them.
  static const List<String> positions = <String>['topRight', 'left', 'bottomLeft'];

  Map<String, Map<String, String>> _byAssistant = <String, Map<String, String>>{};
  Map<String, String> _folders = <String, String>{};
  double _portraitSize = 56;
  String _portraitPosition = 'topRight';
  bool _loaded = false;

  /// Side length of the portrait in logical pixels.
  double get portraitSize => _portraitSize;

  /// Where the portrait sits relative to the bubble.
  String get portraitPosition => _portraitPosition;

  /// Folder this assistant's portraits were imported from, if any.
  String? folderFor(String? assistantId) {
    if (assistantId == null || assistantId.isEmpty) return null;
    return _folders[assistantId];
  }

  Future<void> setPortraitSize(double value) async {
    final next = value.clamp(32, 200).toDouble();
    if (_portraitSize == next) return;
    _portraitSize = next;
    await _persistDisplay();
  }

  Future<void> setPortraitPosition(String value) async {
    if (!positions.contains(value) || _portraitPosition == value) return;
    _portraitPosition = value;
    await _persistDisplay();
  }

  Future<void> _persistDisplay() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _kDisplay,
        jsonEncode(<String, Object?>{
          'size': _portraitSize,
          'position': _portraitPosition,
        }),
      );
    } catch (_) {}
  }

  /// Imports every recognisable portrait in [folderPath].
  ///
  /// SillyTavern keeps `expressions/<char>/<emotion>.png`; people also hand-make
  /// folders. Files are matched by name (see [kEmotionFileAliases]) and the last
  /// match wins, so a folder can hold several takes per emotion. Returns how many
  /// emotions ended up bound.
  Future<int> importFolder(String assistantId, String folderPath) async {
    await load();
    final dir = Directory(folderPath);
    if (!dir.existsSync()) return 0;
    const imageExtensions = <String>{'png', 'jpg', 'jpeg', 'webp', 'gif'};
    final found = <StEmotion, String>{};
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return 0;
    }
    for (final entry in entries) {
      if (entry is! File) continue;
      final name = entry.path.split(RegExp(r'[/\\]')).last;
      final dot = name.lastIndexOf('.');
      if (dot <= 0) continue;
      final extension = name.substring(dot + 1).toLowerCase();
      if (!imageExtensions.contains(extension)) continue;
      final emotion = emotionForFileName(name);
      if (emotion == null) continue;
      found[emotion] = entry.path;
    }
    if (found.isEmpty) return 0;
    final next = <String, Map<String, String>>{..._byAssistant};
    final forThis = <String, String>{...(next[assistantId] ?? const <String, String>{})};
    for (final entry in found.entries) {
      forThis[entry.key.name] = entry.value;
    }
    next[assistantId] = forThis;
    _byAssistant = next;
    _folders = <String, String>{..._folders, assistantId: folderPath};
    await _persist();
    await _persistFolders();
    return found.length;
  }

  Future<void> _persistFolders() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kFolders, jsonEncode(_folders));
    } catch (_) {}
  }

  Map<String, String> forAssistant(String? assistantId) {
    if (assistantId == null || assistantId.isEmpty) {
      return const <String, String>{};
    }
    return Map<String, String>.unmodifiable(
      _byAssistant[assistantId] ?? const <String, String>{},
    );
  }

  Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final displayRaw = prefs.getString(_kDisplay);
      if (displayRaw != null && displayRaw.isNotEmpty) {
        final decoded = jsonDecode(displayRaw);
        if (decoded is Map) {
          final size = decoded['size'];
          if (size is num) {
            _portraitSize = size.toDouble().clamp(32, 200).toDouble();
          }
          final position = decoded['position'];
          if (position is String && positions.contains(position)) {
            _portraitPosition = position;
          }
        }
      }
      final foldersRaw = prefs.getString(_kFolders);
      if (foldersRaw != null && foldersRaw.isNotEmpty) {
        final decoded = jsonDecode(foldersRaw);
        if (decoded is Map) {
          _folders = <String, String>{
            for (final entry in decoded.entries)
              entry.key.toString(): entry.value.toString(),
          };
        }
      }
      final raw = prefs.getString(_kExpressions);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _byAssistant = <String, Map<String, String>>{
            for (final entry in decoded.entries)
              if (entry.value is Map)
                entry.key.toString(): <String, String>{
                  for (final item in (entry.value as Map).entries)
                    item.key.toString(): item.value.toString(),
                },
          };
        }
      }
    } catch (_) {
      _byAssistant = <String, Map<String, String>>{};
    }
    _loaded = true;
  }

  Future<void> setEmotion(
    String assistantId,
    StEmotion emotion,
    String? path,
  ) async {
    await load();
    final next = <String, Map<String, String>>{
      ..._byAssistant,
    };
    final forThis = <String, String>{...(next[assistantId] ?? const {})};
    if (path == null || path.isEmpty) {
      forThis.remove(emotion.name);
    } else {
      forThis[emotion.name] = path;
    }
    if (forThis.isEmpty) {
      next.remove(assistantId);
    } else {
      next[assistantId] = forThis;
    }
    _byAssistant = next;
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kExpressions, jsonEncode(_byAssistant));
    } catch (_) {}
  }
}
