import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';
import 'package:live_ui/live_ui.dart';

/// One 2x2 frame of one colour.
AnimationFrame _frame(int red, int green, int blue, int delayMs) => AnimationFrame(
  pixels: Uint8List.fromList(
    List<int>.filled(2 * 2 * 4, 0)
      ..[0] = red
      ..[1] = green
      ..[2] = blue
      ..[3] = 255,
  ),
  delay: Duration(milliseconds: delayMs),
);

/// The production uploader needs the native library; the widget tests only
/// care about the schedule, so they upload a stub picture instead.
Future<ui.Image> _stubUpload(RgbaImage pixels) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(ui.Rect.fromLTWH(0, 0, pixels.width.toDouble(), pixels.height.toDouble()), ui.Paint());
  return recorder.endRecording().toImage(pixels.width, pixels.height);
}

void main() {
  testWidgets('a still picture is published once and never reschedules', (tester) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 2, 2), ui.Paint());
    final image = await recorder.endRecording().toImage(2, 2);
    final completer = RustImageCompleter(Future<Object>.value(image), scale: 2);

    final seen = <ImageInfo>[];
    completer.addListener(ImageStreamListener((info, _) => seen.add(info)));
    await tester.pump();

    expect(seen, hasLength(1));
    expect(seen.single.scale, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(seen, hasLength(1), reason: 'a still picture has no clock');
  });

  testWidgets('an animation advances with the container delays', (tester) async {
    final animation = RustAnimation(width: 2, height: 2, frames: [_frame(255, 0, 0, 40), _frame(0, 0, 255, 90)]);
    final completer = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(animation)),
      scale: 1,
      upload: _stubUpload,
    );

    final seen = <ImageInfo>[];
    final listener = ImageStreamListener((info, _) => seen.add(info));
    completer.addListener(listener);
    // The first pump drains the decode future, the second lets the upload's
    // engine callback land.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(seen, hasLength(1));

    await tester.pump(const Duration(milliseconds: 40));
    expect(seen, hasLength(2), reason: 'the second frame follows 40 ms later');

    await tester.pump(const Duration(milliseconds: 90));
    expect(seen, hasLength(3), reason: 'and loops back to the first after 90 ms');

    // Drop the listener: the loop stops, and the fake clock has no timer left
    // to complain about when the test ends.
    completer.removeListener(listener);
  });

  testWidgets('no listener, no uploads', (tester) async {
    final animation = RustAnimation(width: 2, height: 2, frames: [_frame(0, 255, 0, 40), _frame(255, 255, 255, 40)]);
    final completer = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(animation)),
      scale: 1,
      upload: _stubUpload,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    // Nothing was listening while the decode resolved: nothing was uploaded,
    // and the timer is not running yet either.
    final seen = <ImageInfo>[];
    final listener = ImageStreamListener((info, _) => seen.add(info));
    completer.addListener(listener);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    expect(seen, hasLength(1), reason: 'the first frame arrives with the listener');

    completer.removeListener(listener);
    await tester.pump(const Duration(milliseconds: 200));
    expect(seen, hasLength(1), reason: 'a hidden animation stops ticking');
  });
}
