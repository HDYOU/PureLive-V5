/// A stored translation and when it was last read.
final class TranslateCacheEntry {
  /// Creates an entry.
  const new({required this.text, required this.usedAt});

  /// The translated text.
  final String text;

  /// When [text] was last returned for its key (this drives the eviction).
  final DateTime usedAt;
}

/// Where the cache is kept between runs: a JSON document, or nothing when
/// the platform has no writable folder.
abstract interface class TranslateCacheStore {
  /// Reads the document, or null when there is none (or it is damaged).
  Future<Map<String, Object?>?> load();

  /// Writes [document].
  Future<void> save(Map<String, Object?> document);

  /// Removes the document (the user's "clear the cache").
  Future<void> delete();
}

/// The translations kept between requests and between runs.
///
/// A key is the target and the text, never the engine: an engine's answer
/// is an answer, and the fallback engine must not pay for the same sentence
/// twice. Entries unused for [retention] are dropped when the cache opens,
/// whenever it is read or written (so "unused for a period" is measured from
/// the last read, not from the write), and the whole cache can be cleared.
final class TranslateCache {
  /// Creates an empty cache.
  new({this.retention = const Duration(days: 30), this.capacity = 3000}) : _entries = {};

  /// Creates a cache from [document]; entries older than [retention] are
  /// dropped at once.
  static TranslateCache decode(
    Map<String, Object?> document, {
    Duration retention = const Duration(days: 30),
    int capacity = 3000,
    DateTime? now,
  }) {
    final cache = TranslateCache(retention: retention, capacity: capacity);
    final entries = document['entries'];
    if (entries is Map) {
      for (final MapEntry(:key, :value) in entries.entries) {
        if (key is! String || value is! Map) continue;
        final text = value['text'];
        final used = value['used'];
        if (text is! String || text.isEmpty || used is! num) continue;
        cache._entries[key] = TranslateCacheEntry(
          text: text,
          usedAt: DateTime.fromMillisecondsSinceEpoch(used.toInt()),
        );
      }
    }
    cache.evict(now: now);
    return cache;
  }

  /// How long an entry may stay unused before it is dropped.
  final Duration retention;

  /// The most entries kept; the least recently used go first.
  final int capacity;

  final Map<String, TranslateCacheEntry> _entries;

  /// Number of entries.
  int get length => _entries.length;

  /// The key of [text] for [target].
  static String keyOf(String text, String target) => '$target\u0000${text.trim()}';

  /// [text]'s translation, or null when it is unknown (or too old).
  String? get(String text, String target, {DateTime? now}) {
    final at = now ?? DateTime.now();
    final key = keyOf(text, target);
    final entry = _entries[key];
    if (entry == null) return null;
    if (at.difference(entry.usedAt) > retention) {
      _entries.remove(key);
      return null;
    }
    _entries[key] = TranslateCacheEntry(text: entry.text, usedAt: at);
    return entry.text;
  }

  /// Stores [translation] for [text].
  void put(String text, String target, String translation, {DateTime? now}) {
    final trimmed = translation.trim();
    if (trimmed.isEmpty) return;
    _entries[keyOf(text, target)] = TranslateCacheEntry(text: trimmed, usedAt: now ?? DateTime.now());
    _trim();
  }

  /// Drops entries unused for [retention] and, past [capacity], the least
  /// recently used.
  void evict({DateTime? now}) {
    final at = now ?? DateTime.now();
    _entries.removeWhere((_, entry) => at.difference(entry.usedAt) > retention);
    _trim();
  }

  void _trim() {
    if (_entries.length <= capacity) return;
    final sorted = _entries.entries.toList()..sort((a, b) => a.value.usedAt.compareTo(b.value.usedAt));
    for (var i = 0; i < sorted.length - capacity; i++) {
      _entries.remove(sorted[i].key);
    }
  }

  /// Removes every entry.
  void clear() => _entries.clear();

  /// Replaces this cache's entries with [other]'s (the loaded document).
  void restoreFrom(TranslateCache other) {
    _entries
      ..clear()
      ..addAll(other._entries);
  }

  /// Whether there is nothing to save.
  bool get isEmpty => _entries.isEmpty;

  /// The document [TranslateCacheStore.save] takes.
  Map<String, Object?> toJson() => {
    'version': 1,
    'entries': {
      for (final MapEntry(:key, :value) in _entries.entries)
        key: {'text': value.text, 'used': value.usedAt.millisecondsSinceEpoch},
    },
  };
}
