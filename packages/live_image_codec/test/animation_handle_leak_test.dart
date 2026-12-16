import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

/// The decoder keeps every open animation's frames in one process-wide heap and
/// refuses new ones past its ceiling (96 MiB). A handle that is never closed is
/// therefore not just a leak: enough of them and *every* animation falls back to
/// Dart-heap frames, which is what a session that "uses more and more memory and
/// stops animating" looks like from the outside.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    if (!RustImageDecoder.load()) {
      fail('native library not available: ${RustImageDecoder.loadError}');
    }
  });

  test('closing a handle gives its frames back to the ceiling', () {
    // 24 frames of 480x270 RGBA = 12.15 MiB, so the ceiling holds eight.
    final bytes = File('benchmark/corpus/anim_480x270.gif').readAsBytesSync();

    final opened = <RustAnimationHandle>[];
    while (true) {
      final handle = RustAnimationHandle.open(bytes);
      if (handle == null) break;
      opened.add(handle);
      expect(opened.length, lessThan(64), reason: 'the ceiling never refused');
    }
    expect(opened, isNotEmpty, reason: 'nothing could be opened at all');
    expect(
      RustAnimationHandle.open(bytes),
      isNull,
      reason: 'the ceiling is full',
    );

    for (final handle in opened) {
      handle.close();
      // Closing twice is what a Finalizer plus an explicit close looks like.
      handle.close();
    }

    final reopened = <RustAnimationHandle>[];
    for (var i = 0; i < opened.length; i++) {
      final handle = RustAnimationHandle.open(bytes);
      expect(
        handle,
        isNotNull,
        reason: 'handle $i of ${opened.length} was not reclaimed',
      );
      reopened.add(handle!);
    }
    for (final handle in reopened) {
      handle.close();
    }

    // Leave the process as it was found: the ceiling empty.
    final last = RustAnimationHandle.open(bytes);
    expect(last, isNotNull);
    last!.close();
  });
}
