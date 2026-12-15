import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

/// A real PNG, encoded by the engine: the decoder gets exactly the bytes a
/// platform would serve.
Future<Uint8List> samplePng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()
      ..shader = ui.Gradient.linear(
        ui.Offset.zero,
        ui.Offset(width.toDouble(), height.toDouble()),
        [const ui.Color(0xFF0000FF), const ui.Color(0xFFFFFF00)],
      ),
  );
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('fitInto', () {
    test('a single side is a box, not a longest-side limit', () {
      // What Flutter's ResizeImage does with `memCacheHeight: 48`: an emoticon
      // 400x100 becomes 192x48, not 48x12.
      expect(RustImageDecoder.fitInto(400, 100, maxHeight: 48), (192, 48));
      expect(RustImageDecoder.fitInto(100, 400, maxWidth: 50), (50, 200));
    });

    test('both sides never upscale and keep the aspect ratio', () {
      expect(RustImageDecoder.fitInto(1920, 1080, maxWidth: 720), (720, 405));
      expect(
        RustImageDecoder.fitInto(1920, 1080, maxWidth: 720, maxHeight: 200),
        (356, 200),
      );
      expect(RustImageDecoder.fitInto(64, 64, maxWidth: 512), (64, 64));
      expect(RustImageDecoder.fitInto(64, 64), (64, 64));
      expect(RustImageDecoder.fitInto(64, 64, maxDimension: 32), (32, 32));
    });
  });

  setUpAll(() {
    if (!RustImageDecoder.load()) {
      // ignore: avoid_print
      print('native library missing: ${RustImageDecoder.loadError}');
    }
  });

  test('decodes the same pixels Flutter decodes, into RGBA8', () async {
    expect(
      RustImageDecoder.isAvailable,
      isTrue,
      reason: 'build it with tools/build_native.sh',
    );
    final bytes = await samplePng(64, 32);
    final decoded = RustImageDecoder.decodeRgba(bytes);
    expect((decoded.width, decoded.height), (64, 32));
    expect(decoded.pixels.length, 64 * 32 * 4);

    final reference = await RustImageDecoder.decodeWithFlutter(bytes);
    final rgba = (await reference.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    ))!.buffer.asUint8List();
    expect(
      decoded.pixels,
      rgba,
      reason: 'same picture, same bytes, no colour shift',
    );
  });

  test('gives the engine a ui.Image at the requested size', () async {
    final bytes = await samplePng(64, 32);
    final image = await RustImageDecoder.decode(bytes, maxDimension: 16);
    expect((image.width, image.height), (16, 8));
    final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(rgba, isNotNull);
  });

  test('reports the decoder message for garbage', () {
    expect(
      () => RustImageDecoder.decodeRgba(Uint8List.fromList([1, 2, 3, 4])),
      throwsA(isA<ImageCodecException>()),
    );
  });

  test('runs a parallel pool', () {
    expect(RustImageDecoder.threads, greaterThan(0));
  });
}
