import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

/// `rust/testdata/anim_4x4.gif`: 4x4, red for 40 ms then blue for 90 ms.
Uint8List gif() => File('rust/testdata/anim_4x4.gif').readAsBytesSync();

/// `rust/testdata/anim_4x4.png`: 4x4 APNG, green for 50 ms then white.
Uint8List apng() => File('rust/testdata/anim_4x4.png').readAsBytesSync();

/// `rust/testdata/anim_4x4.webp`: 4x4 lossless animated WebP, red for 40 ms
/// then half-transparent blue for 90 ms.
Uint8List webp() => File('rust/testdata/anim_4x4.webp').readAsBytesSync();

/// `rust/testdata/still_4x4.webp`: a still WebP with no `ANIM` chunk — the
/// negative case for the WebP sniffing.
Uint8List stillWebp() => File('rust/testdata/still_4x4.webp').readAsBytesSync();

/// A still 4x4 PNG, encoded by the engine: the negative case.
Future<Uint8List> stillPng() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 4),
    ui.Paint()..color = const ui.Color(0xFF00FF00),
  );
  final image = await recorder.endRecording().toImage(4, 4);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    if (!RustImageDecoder.load()) {
      fail('native library not available: ${RustImageDecoder.loadError}');
    }
  });

  group('isAnimation', () {
    test('a GIF and an APNG are animations, a still PNG is not', () async {
      expect(RustImageDecoder.isAnimation(gif()), isTrue);
      expect(RustImageDecoder.isAnimation(apng()), isTrue);
      expect(
        RustImageDecoder.isAnimation(await stillPng()),
        isFalse,
        reason: 'a still PNG has no acTL chunk',
      );
    });

    test('an animated WebP is one, a still WebP is not', () {
      expect(RustImageDecoder.isAnimation(webp()), isTrue);
      expect(RustImageDecoder.isAnimation(stillWebp()), isFalse);
    });
  });

  group('decodeAnimation', () {
    test('returns every GIF frame with its delay', () {
      final animation = RustImageDecoder.decodeAnimation(gif());
      expect(animation.isAnimated, isTrue);
      expect(animation.frames.length, 2);
      expect((animation.width, animation.height), (4, 4));
      final first = animation.frames[0];
      expect(first.delay, const Duration(milliseconds: 40));
      expect(first.pixels.sublist(0, 4), [255, 0, 0, 255]);
      final second = animation.frames[1];
      expect(second.delay, const Duration(milliseconds: 90));
      expect(second.pixels.sublist(0, 4), [0, 0, 255, 255]);
    });

    test('decodes an APNG and honours the target box', () {
      final animation = RustImageDecoder.decodeAnimation(
        apng(),
        maxWidth: 2,
        maxHeight: 2,
      );
      expect(animation.frames.length, 2);
      expect((animation.width, animation.height), (2, 2));
      expect(animation.frames[0].pixels.length, 2 * 2 * 4);
      expect(animation.frames[0].delay, const Duration(milliseconds: 50));
      expect(animation.frames[1].delay, const Duration(milliseconds: 120));
    });

    test('decodes an animated WebP through wpd, composited', () {
      final animation = RustImageDecoder.decodeAnimation(webp());
      expect(animation.frames.length, 2);
      expect((animation.width, animation.height), (4, 4));
      expect(animation.frames[0].pixels.sublist(0, 4), [255, 0, 0, 255]);
      expect(animation.frames[0].delay, const Duration(milliseconds: 40));
      expect(animation.frames[1].pixels.sublist(0, 4), [0, 0, 255, 128]);
      expect(animation.frames[1].delay, const Duration(milliseconds: 90));
    });

    test('refuses bytes that are not an animation', () async {
      final bytes = await stillPng();
      expect(
        () => RustImageDecoder.decodeAnimation(bytes),
        throwsA(isA<ImageCodecException>()),
      );
    });
  });

  group('decodeAny', () {
    test('a GIF becomes frames, a still PNG becomes one picture', () async {
      final animation = RustImageDecoder.decodeAny(gif());
      expect(animation, isA<DecodedAnimation>());
      expect((animation as DecodedAnimation).animation.frames.length, 2);

      final still = RustImageDecoder.decodeAny(await stillPng());
      expect(still, isA<DecodedStill>());
      expect((still as DecodedStill).image.width, 4);
    });

    test('the worker decides the same way, in one job', () async {
      DecodeWorkers.workers = 1;
      addTearDown(DecodeWorkers.shutdown);
      expect(
        await RustImageDecoder.decodeAnyAsync(gif()),
        isA<DecodedAnimation>(),
      );
      final png = await stillPng();
      expect(await RustImageDecoder.decodeAnyAsync(png), isA<DecodedStill>());
    });
  });

  group('decodeAnimationAsync', () {
    test('goes through the worker when one is allowed', () async {
      // The widget tester's fake clock never delivers an isolate's messages,
      // so the worker has to be asked for explicitly.
      DecodeWorkers.workers = 1;
      addTearDown(DecodeWorkers.shutdown);
      final animation = await RustImageDecoder.decodeAnimationAsync(gif());
      expect(animation.frames.length, 2);
      expect(animation.frames[1].delay, const Duration(milliseconds: 90));
      expect(animation.frames[1].pixels.sublist(0, 4), [0, 0, 255, 255]);
    });
  });
}
