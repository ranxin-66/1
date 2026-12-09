import 'dart:convert';

import 'package:kst_bridge/kst_bridge.dart' as engine;

import '../models/world_book.dart';

/// Drop-in replacement for `WorldBookActivation.evaluate` that delegates the
/// matching to the `kst_core` tavern engine.
///
/// Same signature, same `state` shape, same returned `WorldBookEntry` objects —
/// so `message_builder_service.dart` only needs the class name swapped. What
/// changes underneath:
///
///   * secondary keys + selective logic (AND_ANY / NOT_ALL / NOT_ANY / AND_ALL)
///   * recursion with exclude / prevent / delay-until-recursion
///   * group mutual exclusion with weights
///   * per-entry probability
///   * token budget with deterministic ordering
///   * per-entry scan depth (instead of one context string per depth bucket)
///
/// Sticky / cooldown / delay bookkeeping keeps Kelivo's effect ledger, keyed by
/// the engine's stable uid, so existing conversations keep their state.
class TavernWorldBookActivation {
  /// Must match `WorldBookActivation.extrasKey` so existing conversations keep
  /// their persisted activation ledger.
  static const extrasKey = 'worldBook.activation';

  /// Scans are deterministic here unless a seed is injected, so repeated
  /// preparation of the same history is idempotent.
  static ({List<WorldBookEntry> entries, Map<String, dynamic> state}) evaluate({
    required List<WorldBook> books,
    required List<Map<String, dynamic>> scanMessages,
    required List<Map<String, dynamic>> history,
    Map<String, dynamic> previous = const {},
    engine.WorldInfoSettings settings =
        const engine.WorldInfoSettings(scanDepth: 4, maxRecursionSteps: 2),
    String personaName = '',
    String personaDescription = '',
  }) {
    // Content fingerprint: exact, dependency-free, and only ever compared for
    // equality (never displayed), so a base64 of the canonical JSON is enough.
    String fingerprint(Object value) =>
        base64Url.encode(utf8.encode(jsonEncode(value)));

    final count = history.length;
    final previousCount = previous['messageCount'] as int? ?? 0;
    final continuesHistory = previous['historyHash'] != null &&
        previousCount >= 0 &&
        previousCount <= count &&
        previous['historyHash'] == fingerprint(history.take(previousCount).toList());
    final oldEffects = continuesHistory ? (previous['effects'] as Map? ?? const {}) : const {};

    // ---- engine books + uid → original entry map ----
    final engineBooks = <({engine.WorldInfoBook book, bool isGlobal})>[];
    final byUid = <int, WorldBookEntry>{};
    final keyByUid = <int, String>{};
    final signatureByUid = <int, String>{};

    for (final book in books) {
      final converted = engine.bookFromKelivo(book.toJson());
      engineBooks.add((book: converted, isGlobal: true));
      for (var i = 0; i < converted.entries.length && i < book.entries.length; i++) {
        final engineEntry = converted.entries[i];
        final original = book.entries[i];
        byUid[engineEntry.uid] = original;
        keyByUid[engineEntry.uid] = jsonEncode([book.id, original.id]);
        signatureByUid[engineEntry.uid] = engineEntry.sticky > 0 || engineEntry.cooldown > 0
            ? fingerprint(original.toJson())
            : '';
      }
    }

    // ---- sticky / cooldown / delay, driven by Kelivo's effect ledger ----
    final tracker = engine.WorldInfoTracker();
    final effects = <String, dynamic>{};
    final pinned = <int>{};

    for (final book in books) {
      if (!book.enabled) continue;
      for (final entry in book.entries) {
        final converted = engine.entryFromKelivo(entry.toJson(), bookId: book.id);
        final uid = converted.uid;
        final key = keyByUid[uid]!;
        final signature = signatureByUid[uid]!;
        final raw = oldEffects[key];
        final effect = raw is Map && raw['signature'] == signature ? raw : null;
        final activatedAt = effect?['activatedAt'] as int?;
        if (activatedAt != null && activatedAt <= count) {
          final elapsed = count - activatedAt;
          if (elapsed <= entry.sticky) {
            pinned.add(uid);
            effects[key] = effect;
          } else if (elapsed <= entry.sticky + entry.cooldown) {
            effects[key] = effect;
            tracker.recordBlock(uid, count + (entry.sticky + entry.cooldown - elapsed));
          }
        }
      }
    }

    final scan = engine.WorldInfoScanner(settings: settings, tracker: tracker).scan(
      books: engineBooks,
      messages: engine.scanMessagesFromKelivo(scanMessages),
      currentDepth: count,
      personaName: personaName,
      personaDescription: personaDescription,
    );

    // ---- assemble the result in engine priority order ----
    final triggered = <WorldBookEntry>[];
    final seen = <int>{};
    for (final uid in pinned) {
      final entry = byUid[uid];
      if (entry == null) continue;
      triggered.add(entry);
      seen.add(uid);
    }
    for (final activation in scan.activations) {
      final entry = byUid[activation.uid];
      if (entry == null || !entry.enabled) continue;
      if (seen.add(activation.uid)) triggered.add(entry);
      final key = keyByUid[activation.uid]!;
      final signature = signatureByUid[activation.uid]!;
      if (signature.isNotEmpty) {
        effects[key] = {'signature': signature, 'activatedAt': count};
      }
    }

    triggered.sort((a, b) {
      final byPriority = b.priority.compareTo(a.priority);
      return byPriority != 0 ? byPriority : books.length.compareTo(0);
    });

    return (
      entries: triggered,
      state: {
        'messageCount': count,
        'historyHash': effects.isEmpty ? '' : fingerprint(history),
        'effects': effects,
      },
    );
  }
}
