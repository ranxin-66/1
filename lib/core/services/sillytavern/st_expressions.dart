/// Character expression (立绘) support.
///
/// SillyTavern's Expressions extension swaps a character portrait based on the
/// emotion of the latest reply. Kelivo cards do not ship those images, so the
/// user assigns one file per emotion here; the message renderer looks up the
/// speaker's map, guesses the emotion from the reply text, and shows the image.
library;

import 'dart:convert';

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

/// Picks the strongest emotion present in [text], or null when nothing matches.
StEmotion? detectEmotion(String text) {
  if (text.isEmpty) return null;
  final lower = text.toLowerCase();
  StEmotion? best;
  var bestHits = 0;
  for (final entry in kEmotionKeywords.entries) {
    var hits = 0;
    for (final keyword in entry.value) {
      if (lower.contains(keyword.toLowerCase())) hits++;
    }
    if (hits > bestHits) {
      bestHits = hits;
      best = entry.key;
    }
  }
  return best;
}

/// Per-assistant emotion → image path map.
class StExpressionStore {
  StExpressionStore._();

  static final StExpressionStore instance = StExpressionStore._();

  static const String _kExpressions = 'st_expressions_v1';

  Map<String, Map<String, String>> _byAssistant = <String, Map<String, String>>{};
  bool _loaded = false;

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
