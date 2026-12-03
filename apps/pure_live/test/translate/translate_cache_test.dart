import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/features/translate/translate_cache.dart';

void main() {
  test('entries are dropped after the retention without a read', () {
    final cache = TranslateCache();
    final now = DateTime(2026);
    cache.put('안녕', 'zh-Hans', '你好', now: now);
    expect(cache.get('안녕', 'zh-Hans', now: now.add(const Duration(days: 29))), '你好');
    // The read above refreshed the entry.
    expect(cache.get('안녕', 'zh-Hans', now: now.add(const Duration(days: 40))), '你好');
    // Unread for the retention, it is gone.
    expect(cache.get('안녕', 'zh-Hans', now: now.add(const Duration(days: 80))), isNull);
  });

  test('the least recently used go past the capacity', () {
    final cache = TranslateCache(capacity: 2);
    final now = DateTime(2026);
    cache
      ..put('a', 'zh-Hans', '甲', now: now)
      ..put('b', 'zh-Hans', '乙', now: now.add(const Duration(seconds: 1)))
      ..put('c', 'zh-Hans', '丙', now: now.add(const Duration(seconds: 2)));
    expect(cache.get('a', 'zh-Hans', now: now.add(const Duration(seconds: 3))), isNull);
    expect(cache.get('c', 'zh-Hans', now: now.add(const Duration(seconds: 3))), '丙');
  });

  test('the document round-trips, and clear empties it', () {
    final cache = TranslateCache()..put('hola', 'zh-Hans', '你好');
    final restored = TranslateCache.decode(cache.toJson());
    expect(restored.get('hola', 'zh-Hans'), '你好');
    restored.clear();
    final size = restored.length;
    expect(size, 0);
  });
}
