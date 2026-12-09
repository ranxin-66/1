/// World Info book container and the scanning engine.
///
/// The engine mirrors SillyTavern's activation rules closely enough that
/// imported lorebooks behave the same: constant entries, primary/secondary key
/// logic, selective logic, recursion, groups, probability, sticky/cooldown/
/// delay, per-entry scan depth and token budget.
library;

import 'dart:math';

import 'world_info_entry.dart';

/// A named collection of entries (one lorebook file).
class WorldInfoBook {
  WorldInfoBook({
    required this.name,
    List<WorldInfoEntry>? entries,
    Map<String, dynamic>? extensions,
  })  : entries = entries ?? <WorldInfoEntry>[],
        extensions = extensions ?? <String, dynamic>{};

  String name;
  List<WorldInfoEntry> entries;
  Map<String, dynamic> extensions;

  bool get isEmpty => entries.isEmpty;

  /// Parses the CCv2 `character_book` object.
  factory WorldInfoBook.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'];
    final entries = <WorldInfoEntry>[];
    if (rawEntries is List) {
      var i = 0;
      for (final raw in rawEntries) {
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          map.putIfAbsent('id', () => i);
          entries.add(WorldInfoEntry.fromCharacterBookJson(map));
        }
        i++;
      }
    } else if (rawEntries is Map) {
      rawEntries.forEach((k, v) {
        if (v is Map) {
          entries.add(WorldInfoEntry.fromTavernJson(k.toString(), Map<String, dynamic>.from(v)));
        }
      });
    }
    return WorldInfoBook(
      name: (json['name'] ?? '').toString(),
      entries: entries,
      extensions: json['extensions'] is Map
          ? Map<String, dynamic>.from(json['extensions'] as Map)
          : <String, dynamic>{},
    );
  }

  /// Parses a native SillyTavern lorebook file (`entries` keyed by uid).
  factory WorldInfoBook.fromTavernJson(String name, Map<String, dynamic> json) {
    final entries = <WorldInfoEntry>[];
    final raw = json['entries'];
    if (raw is Map) {
      raw.forEach((k, v) {
        if (v is Map) {
          entries.add(WorldInfoEntry.fromTavernJson(k.toString(), Map<String, dynamic>.from(v)));
        }
      });
    } else if (raw is List) {
      for (final v in raw) {
        if (v is Map) {
          final map = Map<String, dynamic>.from(v);
          entries.add(WorldInfoEntry.fromTavernJson((map['uid'] ?? entries.length).toString(), map));
        }
      }
    }
    entries.sort((a, b) => a.displayIndex.compareTo(b.displayIndex));
    return WorldInfoBook(name: name, entries: entries);
  }

  Map<String, dynamic> toCharacterBookJson() => {
        'name': name,
        'entries': entries.map((e) => e.toCharacterBookJson()).toList(),
        if (extensions.isNotEmpty) 'extensions': extensions,
      };

  Map<String, dynamic> toTavernJson() {
    final map = <String, dynamic>{};
    for (final entry in entries) {
      map[entry.uid.toString()] = entry.toTavernJson();
    }
    return {'entries': map};
  }

  WorldInfoBook copy() => WorldInfoBook(
        name: name,
        entries: entries.map((e) => e.copyWith()).toList(),
        extensions: Map<String, dynamic>.from(extensions),
      );

  void reindex() {
    for (var i = 0; i < entries.length; i++) {
      entries[i].displayIndex = i;
    }
  }
}

/// Global scanner settings (a subset of SillyTavern's `power_user` knobs).
class WorldInfoSettings {
  const WorldInfoSettings({
    this.scanDepth = 2,
    this.minActivations = 0,
    this.maxRecursionSteps = 0, // 0 = recursion disabled
    this.tokenBudget = 0, // 0 = unlimited
    this.caseSensitive = false,
    this.matchWholeWords = false,
    this.recursive = true,
    this.maxDepth = 10000,
  });

  final int scanDepth;
  final int minActivations;
  final int maxRecursionSteps;
  final int tokenBudget;
  final bool caseSensitive;
  final bool matchWholeWords;
  final bool recursive;
  final int maxDepth;

  WorldInfoSettings copyWith({
    int? scanDepth,
    int? minActivations,
    int? maxRecursionSteps,
    int? tokenBudget,
    bool? caseSensitive,
    bool? matchWholeWords,
    bool? recursive,
  }) =>
      WorldInfoSettings(
        scanDepth: scanDepth ?? this.scanDepth,
        minActivations: minActivations ?? this.minActivations,
        maxRecursionSteps: maxRecursionSteps ?? this.maxRecursionSteps,
        tokenBudget: tokenBudget ?? this.tokenBudget,
        caseSensitive: caseSensitive ?? this.caseSensitive,
        matchWholeWords: matchWholeWords ?? this.matchWholeWords,
        recursive: recursive ?? this.recursive,
        maxDepth: maxDepth,
      );
}

/// One chat message as seen by the scanner.
class ScanMessage {
  const ScanMessage({required this.text, this.name = '', this.isUser = false});
  final String text;
  final String name;
  final bool isUser;
}

/// An entry that fired during a scan.
class WorldInfoActivation {
  WorldInfoActivation({
    required this.entry,
    required this.bookName,
    required this.reason,
    this.round = 0,
  });

  final WorldInfoEntry entry;
  final String bookName;

  /// `constant`, `key`, `secondary`, `vector` — useful for UI previews.
  final String reason;
  final int round;

  int get uid => entry.uid;
}

/// Result of a single scan.
class WorldInfoScanResult {
  WorldInfoScanResult({
    required this.activations,
    required this.byPosition,
    required this.usedTokens,
  });

  final List<WorldInfoActivation> activations;
  final Map<WorldInfoPosition, List<WorldInfoActivation>> byPosition;
  final int usedTokens;

  List<WorldInfoEntry> at(WorldInfoPosition position) =>
      (byPosition[position] ?? const <WorldInfoActivation>[])
          .map((a) => a.entry)
          .toList();

  /// Entries joined for a given position, highest `order` first.
  String textAt(WorldInfoPosition position, {String separator = '\n'}) =>
      at(position).map((e) => e.content).join(separator);
}

/// Tracks sticky/cooldown/delay state across messages of one chat.
class WorldInfoTracker {
  final Map<int, int> _lastActivatedAtDepth = {};
  final Map<int, int> _blockedUntilDepth = {};

  void reset() {
    _lastActivatedAtDepth.clear();
    _blockedUntilDepth.clear();
  }

  bool isBlocked(int uid, int depth) {
    final until = _blockedUntilDepth[uid];
    return until != null && depth < until;
  }

  void recordActivation(int uid, int depth) => _lastActivatedAtDepth[uid] = depth;

  void recordBlock(int uid, int untilDepth) => _blockedUntilDepth[uid] = untilDepth;

  int? lastActivated(int uid) => _lastActivatedAtDepth[uid];

  /// Drops bookkeeping for entries whose cooldown already expired.
  void pruneExpired(int depth) {
    _blockedUntilDepth.removeWhere((_, until) => depth >= until);
  }
}

/// Approximate token counter: ~4 characters per token for latin text, ~1.6 for
/// CJK. SillyTavern runs real tokenizers server side; this is deterministic and
/// good enough for budgeting.
int estimateTokens(String text) {
  if (text.isEmpty) return 0;
  var cjk = 0;
  var other = 0;
  for (final rune in text.runes) {
    final isCjk = (rune >= 0x3000 && rune <= 0x9FFF) ||
        (rune >= 0xF900 && rune <= 0xFAFF) ||
        (rune >= 0xFF00 && rune <= 0xFFEF);
    if (isCjk) {
      cjk++;
    } else {
      other++;
    }
  }
  return (cjk / 1.65 + other / 4.0).ceil();
}

/// The scanner itself.
class WorldInfoScanner {
  WorldInfoScanner({
    WorldInfoSettings settings = const WorldInfoSettings(),
    WorldInfoTracker? tracker,
    Random? random,
  })  : settings = settings,
        tracker = tracker ?? WorldInfoTracker(),
        _random = random ?? Random();

  WorldInfoSettings settings;
  WorldInfoTracker tracker;
  final Random _random;

  /// Scans [books] against [messages] (oldest first) and returns activations.
  ///
  /// [personaName] / [personaDescription] enable the per-entry persona matching
  /// toggles. [currentDepth] should be the number of messages already in the
  /// chat; it drives sticky/cooldown/delay bookkeeping.
  WorldInfoScanResult scan({
    required List<({WorldInfoBook book, bool isGlobal})> books,
    required List<ScanMessage> messages,
    int? currentDepth,
    String personaName = '',
    String personaDescription = '',
  }) {
    final depth = currentDepth ?? messages.length;
    final all = <(WorldInfoBook, WorldInfoEntry)>[];
    for (final b in books) {
      for (final e in b.book.entries) {
        if (e.isActive) all.add((b.book, e));
      }
    }

    final activated = <int, WorldInfoActivation>{};
    final injectionTexts = <String>[];

    // ---- Round 0: constant entries + key matching against chat text ----
    final coreText = _buildScanText(messages, settings.scanDepth, personaName, personaDescription);
    final coreBuffer = _buffer(coreText);

    for (final (book, entry) in all) {
      if (tracker.isBlocked(entry.uid, depth)) continue;

      // Delay: entry cannot fire until chat has at least `delay` messages.
      if (entry.delay > 0 && depth < entry.delay) continue;

      // Sticky continuation: keep firing for N messages after last activation.
      final last = tracker.lastActivated(entry.uid);
      if (entry.sticky > 0 && last != null && depth - last <= entry.sticky) {
        activated[entry.uid] = WorldInfoActivation(
          entry: entry,
          bookName: book.name,
          reason: 'sticky',
        );
        continue;
      }

      if (entry.constant) {
        if (_rollProbability(entry)) {
          activated[entry.uid] = WorldInfoActivation(
            entry: entry,
            bookName: book.name,
            reason: 'constant',
          );
          tracker.recordActivation(entry.uid, depth);
        }
        continue;
      }

      final keys = entry.effectiveKeys;
      if (keys.isEmpty) continue;

      if (!_matchesAny(coreBuffer, keys, entry)) continue;

      if (entry.selective) {
        final secondary = entry.effectiveSecondaryKeys;
        if (secondary.isNotEmpty &&
            !_matchSecondary(coreBuffer, secondary, entry.selectiveLogic, entry)) {
          continue;
        }
      }

      if (!_rollProbability(entry)) continue;

      activated[entry.uid] = WorldInfoActivation(
        entry: entry,
        bookName: book.name,
        reason: 'key',
      );
      tracker.recordActivation(entry.uid, depth);
      if (entry.cooldown > 0) tracker.recordBlock(entry.uid, depth + entry.cooldown);
    }

    // ---- Recursion rounds ----
    if (settings.recursive && settings.maxRecursionSteps > 0) {
      var round = 0;
      var changed = true;
      while (changed && round < settings.maxRecursionSteps) {
        changed = false;
        round++;
        injectionTexts
          ..clear()
          ..addAll(activated.values
              .where((a) => !a.entry.excludeRecursion)
              .map((a) => a.entry.content));
        if (injectionTexts.isEmpty) break;
        final recursionBuffer = _buffer(injectionTexts.join('\n'));

        for (final (book, entry) in all) {
          if (activated.containsKey(entry.uid)) continue;
          if (entry.excludeRecursion) continue;
          if (entry.delayUntilRecursion && round < settings.maxRecursionSteps) continue;
          if (entry.delay > 0 && depth < entry.delay) continue;
          if (tracker.isBlocked(entry.uid, depth)) continue;

          final keys = entry.effectiveKeys;
          if (keys.isEmpty) continue;
          if (!_matchesAny(recursionBuffer, keys, entry)) continue;
          if (entry.selective) {
            final secondary = entry.effectiveSecondaryKeys;
            if (secondary.isNotEmpty &&
                !_matchSecondary(recursionBuffer, secondary, entry.selectiveLogic, entry)) {
              continue;
            }
          }
          if (!_rollProbability(entry)) continue;

          activated[entry.uid] = WorldInfoActivation(
            entry: entry,
            bookName: book.name,
            reason: 'recursion',
            round: round,
          );
          tracker.recordActivation(entry.uid, depth);
          if (entry.cooldown > 0) tracker.recordBlock(entry.uid, depth + entry.cooldown);
          changed = true;
        }
      }
    }

    // ---- Group resolution: one winner per group ----
    final groups = <String, List<WorldInfoActivation>>{};
    for (final activation in activated.values) {
      final group = activation.entry.group.trim();
      if (group.isEmpty) continue;
      groups.putIfAbsent(group, () => []).add(activation);
    }
    for (final group in groups.values) {
      if (group.length <= 1) continue;
      final overrides = group.where((a) => a.entry.groupOverride).toList();
      List<WorldInfoActivation> pool;
      if (overrides.isNotEmpty) {
        pool = overrides;
      } else {
        final maxWeight = group.map((a) => a.entry.groupWeight).reduce(max);
        pool = group.where((a) => a.entry.groupWeight == maxWeight).toList();
        if (pool.length > 1) {
          // Weighted pick among equals keeps behaviour deterministic per call.
          pool = [pool[_random.nextInt(pool.length)]];
        }
      }
      // Drop the losers.
      for (final a in group) {
        if (!identical(a, pool.first)) activated.remove(a.uid);
      }
    }

    // ---- Budget + ordering ----
    final sorted = activated.values.toList()
      ..sort((a, b) {
        final byOrder = b.entry.order.compareTo(a.entry.order);
        if (byOrder != 0) return byOrder;
        return a.entry.displayIndex.compareTo(b.entry.displayIndex);
      });

    final kept = <WorldInfoActivation>[];
    var usedTokens = 0;
    for (final activation in sorted) {
      final cost = estimateTokens(activation.entry.content);
      if (settings.tokenBudget > 0 && usedTokens + cost > settings.tokenBudget) continue;
      usedTokens += cost;
      kept.add(activation);
    }

    // Minimum activations: pad with top-priority inactive constant-less entries.
    if (kept.length < settings.minActivations) {
      for (final (book, entry) in all) {
        if (kept.length >= settings.minActivations) break;
        if (activated.containsKey(entry.uid)) continue;
        if (entry.effectiveKeys.isEmpty) continue;
        if (entry.disable) continue;
        kept.add(WorldInfoActivation(entry: entry, bookName: book.name, reason: 'minActivations'));
      }
    }

    final byPosition = <WorldInfoPosition, List<WorldInfoActivation>>{};
    for (final activation in kept) {
      byPosition.putIfAbsent(activation.entry.position, () => []).add(activation);
    }

    // Clear cooldowns that expired so entries can fire again.
    _pruneBlocks(depth);

    return WorldInfoScanResult(
      activations: kept,
      byPosition: byPosition,
      usedTokens: usedTokens,
    );
  }

  void _pruneBlocks(int depth) {
    tracker.pruneExpired(depth);
  }

  String _buildScanText(
    List<ScanMessage> messages,
    int depth,
    String personaName,
    String personaDescription,
  ) {
    final slice = messages.length <= depth ? messages : messages.sublist(messages.length - depth);
    final buffer = StringBuffer();
    if (personaName.isNotEmpty) buffer.writeln(personaName);
    if (personaDescription.isNotEmpty) buffer.writeln(personaDescription);
    for (final m in slice) {
      if (m.name.isNotEmpty) {
        buffer.write(m.isUser ? '$m.name: ' : '$m.name: ');
      }
      buffer.writeln(m.text);
    }
    return buffer.toString();
  }

  _Buffer _buffer(String text) => _Buffer(text, caseSensitive: settings.caseSensitive);

  bool _matchesAny(_Buffer buffer, List<String> keys, WorldInfoEntry entry) {
    for (final key in keys) {
      if (buffer.contains(key, wholeWords: entry.matchWholeWords || settings.matchWholeWords, regex: entry.keyRelative)) {
        return true;
      }
    }
    return false;
  }

  bool _matchSecondary(
    _Buffer buffer,
    List<String> secondary,
    WorldInfoLogic logic,
    WorldInfoEntry entry,
  ) {
    final hits = secondary
        .map((k) => buffer.contains(k,
            wholeWords: entry.matchWholeWords || settings.matchWholeWords,
            regex: entry.secondaryRelative))
        .toList();
    final anyHit = hits.any((h) => h);
    final allHit = hits.every((h) => h);
    return switch (logic) {
      WorldInfoLogic.andAny => anyHit,
      WorldInfoLogic.notAll => !allHit,
      WorldInfoLogic.notAny => !anyHit,
      WorldInfoLogic.andAll => allHit,
    };
  }

  bool _rollProbability(WorldInfoEntry entry) {
    if (!entry.useProbability) return true;
    if (entry.probability >= 100) return true;
    if (entry.probability <= 0) return false;
    return _random.nextInt(100) < entry.probability;
  }
}

/// Case/word-aware substring matcher with an optional regex mode.
class _Buffer {
  _Buffer(this.raw, {this.caseSensitive = false})
      : _folded = caseSensitive ? raw : raw.toLowerCase();

  final String raw;
  final String _folded;
  final bool caseSensitive;

  bool contains(String key, {bool wholeWords = false, bool regex = false}) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return false;
    if (regex) {
      try {
        final re = RegExp(trimmed, caseSensitive: caseSensitive, multiLine: true);
        return re.hasMatch(raw);
      } catch (_) {
        // Fall through to literal matching on malformed regex.
      }
    }
    final needle = caseSensitive ? trimmed : trimmed.toLowerCase();
    if (!wholeWords) return _folded.contains(needle);
    final pattern = RegExp(
      '(?<![\\p{L}\\p{N}_])${RegExp.escape(needle)}(?![\\p{L}\\p{N}_])',
      caseSensitive: caseSensitive,
      unicode: true,
    );
    return pattern.hasMatch(caseSensitive ? raw : _folded);
  }
}
