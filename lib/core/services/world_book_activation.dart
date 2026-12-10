import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/world_book.dart';

/// Timed effects use actual chat messages, excluding synthetic injections and
/// tool calls. A repeated preparation of the same history is idempotent.
///
/// ## SillyTavern parity
///
/// Matching used to look at primary keys only. A lorebook imported from
/// SillyTavern routinely relies on the rest of the entry's settings, so the
/// engine now also honours:
///
///   * **secondary keys** with the four selective logics (AND_ANY / NOT_ALL /
///     NOT_ANY / AND_ALL)
///   * **whole-word matching** (Unicode-aware word boundaries)
///   * **activation probability**, rolled deterministically per message so the
///     same history always produces the same prompt
///   * **inclusion groups**, where at most one entry per group can be active,
///     with `groupOverride` / `groupWeight` deciding the winner
class WorldBookActivation {
  static const extrasKey = 'worldBook.activation';

  static ({List<WorldBookEntry> entries, Map<String, dynamic> state}) evaluate({
    required List<WorldBook> books,
    required List<Map<String, dynamic>> scanMessages,
    required List<Map<String, dynamic>> history,
    Map<String, dynamic> previous = const {},
    /// Extra matching passes over the already-activated entries' text.
    /// SillyTavern defaults to 2; 0 disables recursion.
    int maxRecursionSteps = 2,
  }) {
    String fingerprint(Object value) =>
        sha256.convert(utf8.encode(jsonEncode(value))).toString();
    final count = history.length;
    final previousCount = previous['messageCount'] as int? ?? 0;
    // Content hashes allow branches with cloned message IDs to inherit effects.
    // Rewinding or changing the evaluated prefix invalidates those effects.
    final continuesHistory =
        previous['historyHash'] != null &&
        previousCount >= 0 &&
        previousCount <= count &&
        previous['historyHash'] ==
            fingerprint(history.take(previousCount).toList());
    final oldEffects = continuesHistory
        ? (previous['effects'] as Map? ?? const {})
        : const {};
    final effects = <String, dynamic>{};
    final triggered = <({WorldBookEntry entry, int seq})>[];
    final contextCache = <int, String>{};
    var seq = 0;

    String contextFor(int depth) => contextCache.putIfAbsent(depth, () {
      final parts = scanMessages.reversed
          .where((m) => m['role'] == 'user' || m['role'] == 'assistant')
          .map((m) => (m['content'] ?? '').toString().trim())
          .where((text) => text.isNotEmpty)
          .take(depth)
          .toList()
          .reversed;
      return parts.join('\n');
    });

    for (final book in books) {
      if (!book.enabled) continue;
      for (final entry in book.entries) {
        final order = seq++;
        if (!entry.enabled || entry.content.trim().isEmpty) continue;
        final key = jsonEncode([book.id, entry.id]);
        final signature = entry.sticky > 0 || entry.cooldown > 0
            ? fingerprint(entry.toJson())
            : '';
        final raw = oldEffects[key];
        final effect = raw is Map && raw['signature'] == signature ? raw : null;
        final activatedAt = effect?['activatedAt'] as int?;
        var active = false;
        if (activatedAt != null && activatedAt <= count) {
          final elapsed = count - activatedAt;
          if (elapsed <= entry.sticky) {
            active = true;
            effects[key] = effect;
          } else if (elapsed <= entry.sticky + entry.cooldown) {
            effects[key] = effect;
            continue;
          }
        }
        if (!active) {
          if (count < entry.delay) continue;
          final context = contextFor(entry.scanDepth.clamp(1, 200));
          if (!matches(entry, context)) continue;
          // Probability only gates *new* activations; a sticky entry that is
          // already running must not be re-rolled every message.
          if (!_rollProbability(entry, key, count)) continue;
          active = true;
          if (entry.sticky > 0 || entry.cooldown > 0) {
            effects[key] = {'signature': signature, 'activatedAt': count};
          }
        }
        if (active) triggered.add((entry: entry, seq: order));
      }
    }

    // Recursion: activated entries feed their own text back into the scan, so a
    // lorebook can chain ("the ledger" activates an entry that mentions "the
    // keeper", which then activates). Bounded by [maxRecursionSteps].
    if (maxRecursionSteps > 0) {
      final activatedIds = <String>{for (final t in triggered) t.entry.id};
      for (var round = 0; round < maxRecursionSteps; round++) {
        final seed = triggered.map((t) => t.entry.content).join('\n');
        if (seed.trim().isEmpty) break;
        var added = false;
        for (final book in books) {
          if (!book.enabled) continue;
          for (final entry in book.entries) {
            if (activatedIds.contains(entry.id)) continue;
            if (!entry.enabled || entry.content.trim().isEmpty) continue;
            // Entries that opt out of recursion must never be pulled in by it.
            if (entry.preventRecursion) continue;
            if (!matches(entry, seed)) continue;
            final key = jsonEncode([book.id, entry.id]);
            if (!_rollProbability(entry, key, count)) continue;
            triggered.add((entry: entry, seq: seq++));
            activatedIds.add(entry.id);
            added = true;
          }
        }
        if (!added) break;
      }
    }

    // Inclusion groups: at most one entry survives per group.
    final groupWinners = <String, ({WorldBookEntry entry, int seq})>{};
    final kept = <({WorldBookEntry entry, int seq})>[];
    for (final item in triggered) {
      final group = item.entry.group.trim();
      if (group.isEmpty) {
        kept.add(item);
        continue;
      }
      final current = groupWinners[group];
      if (current == null || _beats(item, current)) {
        groupWinners[group] = item;
      }
    }
    kept.addAll(groupWinners.values);

    kept.sort((a, b) {
      final priority = b.entry.priority.compareTo(a.entry.priority);
      return priority != 0 ? priority : a.seq.compareTo(b.seq);
    });
    return (
      entries: kept.map((item) => item.entry).toList(),
      state: {
        'messageCount': count,
        'historyHash': effects.isEmpty ? '' : fingerprint(history),
        'effects': effects,
      },
    );
  }

  /// Whether [challenger] should replace [current] inside the same group.
  ///
  /// `groupOverride` wins outright; otherwise the heavier weight wins, and ties
  /// keep the entry that appears first in the book (matching SillyTavern).
  static bool _beats(
    ({WorldBookEntry entry, int seq}) challenger,
    ({WorldBookEntry entry, int seq}) current,
  ) {
    if (challenger.entry.groupOverride != current.entry.groupOverride) {
      return challenger.entry.groupOverride;
    }
    if (challenger.entry.groupWeight != current.entry.groupWeight) {
      return challenger.entry.groupWeight > current.entry.groupWeight;
    }
    return challenger.seq < current.seq;
  }

  /// Deterministic probability roll, stable for a given entry and message.
  ///
  /// SillyTavern rolls a real die, which makes the same chat produce different
  /// prompts on every regeneration. Hashing (entry, message index) keeps the
  /// roll uniform while staying reproducible — regenerating a reply or opening
  /// the prompt preview shows the same set of entries.
  static bool _rollProbability(WorldBookEntry entry, String key, int count) {
    if (!entry.useProbability) return true;
    if (entry.probability >= 100) return true;
    if (entry.probability <= 0) return false;
    final digest = sha256.convert(utf8.encode('$key#$count'));
    final value = (digest.bytes[0] << 8) | digest.bytes[1];
    return value % 100 < entry.probability;
  }

  static bool matches(WorldBookEntry entry, String context) {
    if (!entry.enabled) return false;
    if (entry.constantActive) return true;
    if (entry.keywords.isEmpty) return false;
    if (!entry.keywords.any((key) => _hits(key, entry, context))) return false;
    if (entry.secondaryKeywords.isEmpty) return true;

    final hits = entry.secondaryKeywords
        .map((key) => _hits(key, entry, context))
        .toList(growable: false);
    final any = hits.any((hit) => hit);
    final all = hits.every((hit) => hit);
    return switch (entry.selectiveLogic) {
      WorldBookEntry.logicNotAll => !all,
      WorldBookEntry.logicNotAny => !any,
      WorldBookEntry.logicAndAll => all,
      _ => any,
    };
  }

  static bool _hits(String rawKeyword, WorldBookEntry entry, String context) {
    final keyword = rawKeyword.trim();
    if (keyword.isEmpty) return false;
    if (entry.useRegex) {
      try {
        return RegExp(
          keyword,
          caseSensitive: entry.caseSensitive,
        ).hasMatch(context);
      } on FormatException {
        // One invalid expression must not suppress the other keywords.
        return false;
      }
    }
    if (!entry.matchWholeWords) {
      return entry.caseSensitive
          ? context.contains(keyword)
          : context.toLowerCase().contains(keyword.toLowerCase());
    }
    // Whole-word: no letter/digit/underscore may touch either side.
    final pattern = RegExp(
      '(?<![\\p{L}\\p{N}_])${RegExp.escape(keyword)}(?![\\p{L}\\p{N}_])',
      caseSensitive: entry.caseSensitive,
      unicode: true,
    );
    return pattern.hasMatch(context);
  }
}
