import 'package:flutter_test/flutter_test.dart';
import 'package:live_ui/live_ui.dart';

void main() {
  test('the Rust decoder claims pictures and animations, and nothing else', () {
    for (final name in [
      'https://cdn.test/cover.jpg',
      'https://cdn.test/avatar.png',
      'https://cdn.test/logo.svg',
      'https://cdn.test/photo.AVIF',
      // GIF, APNG and WebP are decoded frame by frame now, so all are claimed:
      // whether there is a second frame is decided inside the decode job.
      'https://cdn.test/emote.gif',
      'https://cdn.test/anim.webp',
      'https://cdn.test/badge.webp?x=1',
    ]) {
      expect(RustImageProvider.handles(name), isTrue, reason: name);
    }
    for (final name in ['https://cdn.test/image', 'https://cdn.test/no-extension?id=1']) {
      expect(RustImageProvider.handles(name), isFalse, reason: name);
    }
  });

  test('two providers with the same box and key are one cache entry', () {
    const a = RustImageProvider('https://cdn.test/a.png', cacheKey: 'k', maxWidth: 40);
    const b = RustImageProvider('https://cdn.test/a.png', cacheKey: 'k', maxWidth: 40);
    const c = RustImageProvider('https://cdn.test/a.png', cacheKey: 'k', maxHeight: 40);
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(c));
  });
}
