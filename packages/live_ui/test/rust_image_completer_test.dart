import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';
import 'package:live_ui/live_ui.dart';
import 'package:live_ui/src/widgets/animation_clock.dart';
import 'package:live_ui/src/widgets/animation_phase.dart';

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

/// Two frames: red for 40 ms, then blue for 90 ms.
RustAnimation _blink() => RustAnimation(width: 2, height: 2, frames: [_frame(255, 0, 0, 40), _frame(0, 0, 255, 90)]);

/// The production uploader needs the native library; the widget tests only
/// care about the schedule, so they upload a stub picture instead — one painted
/// in the frame's own colour, so a published frame can be told apart.
Future<ui.Image> _stubUpload(RgbaImage pixels) {
  final r = pixels.pixels[0];
  final g = pixels.pixels[1];
  final b = pixels.pixels[2];
  final a = pixels.pixels[3];
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    ui.Rect.fromLTWH(0, 0, pixels.width.toDouble(), pixels.height.toDouble()),
    ui.Paint()..color = ui.Color.fromARGB(a, r, g, b),
  );
  return recorder.endRecording().toImage(pixels.width, pixels.height);
}

/// Counts uploads and how many were in flight at once.
final class _Uploads {
  new(this.clock);

  final AnimationClock clock;
  int total = 0;
  int peak = 0;
  final List<List<int>> colours = <List<int>>[];

  Future<ui.Image> call(RgbaImage pixels) {
    total++;
    peak = peak < clock.uploadsInFlight ? clock.uploadsInFlight : peak;
    colours.add(<int>[pixels.pixels[0], pixels.pixels[1], pixels.pixels[2], pixels.pixels[3]]);
    return _stubUpload(pixels);
  }
}

/// Lets the decode future, the frame callback and the engine upload land.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}

void main() {
  testWidgets('a still picture is published once and never reschedules', (tester) async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawRect(const ui.Rect.fromLTWH(0, 0, 2, 2), ui.Paint());
    final image = await recorder.endRecording().toImage(2, 2);
    final completer = RustImageCompleter(
      Future<Object>.value(image),
      scale: 2,
      clock: AnimationClock(),
      phases: AnimationPhaseRegistry(),
    );

    final seen = <ImageInfo>[];
    completer.addListener(ImageStreamListener((info, _) => seen.add(info)));
    await tester.pump();

    expect(seen, hasLength(1));
    expect(seen.single.scale, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(seen, hasLength(1), reason: 'a still picture has no clock');
  });

  testWidgets('an animation advances with the container delays', (tester) async {
    final clock = AnimationClock();
    final uploads = _Uploads(clock);
    final completer = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(_blink())),
      scale: 1,
      upload: uploads.call,
      clock: clock,
      phases: AnimationPhaseRegistry(),
    );

    final seen = <ImageInfo>[];
    final listener = ImageStreamListener((info, _) => seen.add(info));
    completer.addListener(listener);
    await _settle(tester);
    expect(seen, hasLength(1));
    expect(uploads.colours.first, [255, 0, 0, 255]);

    await tester.pump(const Duration(milliseconds: 40));
    await _settle(tester);
    expect(seen, hasLength(2), reason: 'the second frame follows 40 ms later');

    await tester.pump(const Duration(milliseconds: 90));
    await _settle(tester);
    expect(seen, hasLength(3), reason: 'and loops back to the first after 90 ms');

    // Drop the listener: the loop stops, and the fake clock has no timer left
    // to complain about when the test ends.
    completer.removeListener(listener);
  });

  testWidgets('no listener, no uploads', (tester) async {
    final clock = AnimationClock();
    final uploads = _Uploads(clock);
    final completer = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(_blink())),
      scale: 1,
      upload: uploads.call,
      clock: clock,
      phases: AnimationPhaseRegistry(),
    );
    await _settle(tester);
    // Nothing was listening while the decode resolved: nothing was uploaded,
    // and no clock is running either.
    final seen = <ImageInfo>[];
    final listener = ImageStreamListener((info, _) => seen.add(info));
    completer.addListener(listener);
    await _settle(tester);
    expect(seen, hasLength(1), reason: 'the first frame arrives with the listener');

    completer.removeListener(listener);
    final atPause = uploads.total;
    await tester.pump(const Duration(milliseconds: 200));
    expect(seen, hasLength(1), reason: 'a hidden animation stops ticking');
    expect(uploads.total, atPause, reason: 'and it uploads nothing while hidden');
  });

  testWidgets('the next frame is uploaded before its deadline', (tester) async {
    final clock = AnimationClock();
    final uploads = _Uploads(clock);
    final completer = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(_blink())),
      scale: 1,
      upload: uploads.call,
      clock: clock,
      phases: AnimationPhaseRegistry(),
    );

    final seen = <ImageInfo>[];
    final listener = ImageStreamListener((info, _) => seen.add(info));
    completer.addListener(listener);
    await _settle(tester);

    // Frame 0 is on screen and frame 1 is already uploaded: the 40 ms deadline
    // only has to publish it.
    expect(seen, hasLength(1));
    expect(uploads.total, 2, reason: 'the frame after the visible one is prefetched');
    expect(uploads.colours.last, [0, 0, 255, 255]);

    await tester.pump(const Duration(milliseconds: 40));
    await _settle(tester);
    expect(seen, hasLength(2));
    expect(uploads.total, 3, reason: 'publishing the prefetched frame uploads nothing');

    completer.removeListener(listener);
  });

  testWidgets('a burst of animations uploads at most four frames at once', (tester) async {
    final clock = AnimationClock();
    final uploads = _Uploads(clock);
    final completers = <RustImageCompleter>[];
    final listeners = <ImageStreamListener>[];
    final seen = <int>[];

    for (var i = 0; i < 6; i++) {
      final completer = RustImageCompleter(
        Future<Object>.value(DecodedAnimation(_blink())),
        scale: 1,
        upload: uploads.call,
        clock: clock,
        phases: AnimationPhaseRegistry(),
      );
      completers.add(completer);
      final listener = ImageStreamListener((info, _) => seen.add(i));
      listeners.add(listener);
      completer.addListener(listener);
    }
    await _settle(tester);

    expect(seen, hasLength(6), reason: 'every picture gets its first frame');
    expect(uploads.peak, lessThanOrEqualTo(AnimationClock.maxUploads));
    expect(uploads.peak, AnimationClock.maxUploads, reason: 'the cap is actually reached');

    for (var i = 0; i < completers.length; i++) {
      completers[i].removeListener(listeners[i]);
    }
  });

  testWidgets('a rebuilt completer resumes the animation where it stopped', (tester) async {
    final clock = AnimationClock();
    final phases = AnimationPhaseRegistry();
    final firstUploads = _Uploads(clock);
    final first = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(_blink())),
      scale: 1,
      phaseKey: 'https://cdn.test/emote.gif',
      upload: firstUploads.call,
      clock: clock,
      phases: phases,
    );

    final before = <ImageInfo>[];
    final listenerA = ImageStreamListener((info, _) => before.add(info));
    first.addListener(listenerA);
    await _settle(tester);
    await tester.pump(const Duration(milliseconds: 40));
    await _settle(tester);
    expect(before, hasLength(2), reason: 'frame 1 is on screen');

    // The grid re-laid out: the provider (and so the completer) is replaced.
    first.removeListener(listenerA);

    final secondUploads = _Uploads(clock);
    final second = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(_blink())),
      scale: 1.5,
      phaseKey: 'https://cdn.test/emote.gif',
      upload: secondUploads.call,
      clock: clock,
      phases: phases,
    );
    final after = <ImageInfo>[];
    final listenerB = ImageStreamListener((info, _) => after.add(info));
    second.addListener(listenerB);
    await _settle(tester);

    expect(after, hasLength(1));
    expect(secondUploads.colours.first, [
      0,
      0,
      255,
      255,
    ], reason: 'the new completer starts at the frame the old one was showing');
    second.removeListener(listenerB);
  });

  testWidgets('a handle keeps the frames out of Dart and drives the same '
      'clock', (tester) async {
    if (!RustImageDecoder.load(path: '../live_image_codec/native/linux-x64/liblive_image_codec.so')) {
      markTestSkipped('native library not built: ${RustImageDecoder.loadError}');
      return;
    }
    final bytes = File('../live_image_codec/rust/testdata/anim_4x4.gif').readAsBytesSync();
    final handle = RustAnimationHandle.open(bytes)!;
    addTearDown(handle.close);

    final clock = AnimationClock();
    final uploads = _Uploads(clock);
    final completer = RustImageCompleter(
      Future<Object>.value(handle),
      scale: 1,
      upload: uploads.call,
      clock: clock,
      phases: AnimationPhaseRegistry(),
    );
    final listener = ImageStreamListener((_, _) {});
    completer.addListener(listener);
    await _settle(tester);
    expect(uploads.colours.first, [255, 0, 0, 255], reason: 'frame 0');
    // 40 ms later the handle is asked for frame 1 only, not for the sequence.
    await tester.pump(const Duration(milliseconds: 40));
    await _settle(tester);
    expect(uploads.colours.map((colour) => colour.join(',')), contains('0,0,255,255'));
    expect(uploads.total, lessThanOrEqualTo(3), reason: 'one frame at a time');
    completer.removeListener(listener);
  });

  testWidgets('disposing a completer closes its handle', (tester) async {
    if (!RustImageDecoder.load(path: '../live_image_codec/native/linux-x64/liblive_image_codec.so')) {
      markTestSkipped('native library not built: ${RustImageDecoder.loadError}');
      return;
    }
    final bytes = File('../live_image_codec/rust/testdata/anim_4x4.gif').readAsBytesSync();
    final handle = RustAnimationHandle.open(bytes)!;
    var closedWhileOpen = 0;
    final clock = AnimationClock();
    final completer = RustImageCompleter(
      Future<Object>.value(handle),
      scale: 1,
      upload: _stubUpload,
      clock: clock,
      phases: AnimationPhaseRegistry(),
    );
    final listener = ImageStreamListener((_, _) {});
    completer.addListener(listener);
    await _settle(tester);
    closedWhileOpen = handle.frameCount;
    expect(closedWhileOpen, 2);
    // Disposal goes through ImageStreamCompleter's own lifecycle; calling it
    // twice must not close the handle twice either.
    completer
      ..onDisposed()
      ..onDisposed();
    // Reading a closed handle throws instead of touching freed memory.
    expect(() => handle.frame(0), throwsA(isA<ImageCodecException>()));
  });

  testWidgets('a stream disposed while its decode is in flight still gives the '
      'handle back', (tester) async {
    if (!RustImageDecoder.load(path: '../live_image_codec/native/linux-x64/liblive_image_codec.so')) {
      markTestSkipped('native library not built: ${RustImageDecoder.loadError}');
      return;
    }
    final bytes = File('../live_image_codec/rust/testdata/anim_4x4.gif').readAsBytesSync();
    final handle = RustAnimationHandle.open(bytes)!;
    final openedBefore = RustImageCompleter.debugSourcesOpened;
    final closedBefore = RustImageCompleter.debugSourcesClosed;

    // A tile that scrolls off releases its listener before the bytes arrive:
    // the stream is disposed first, the decode lands afterwards. The frames
    // must be handed back, not attached to a stream that will never close them.
    final gate = Completer<Object>();
    final completer = RustImageCompleter(
      gate.future,
      scale: 1,
      upload: _stubUpload,
      clock: AnimationClock(),
      phases: AnimationPhaseRegistry(),
    );
    final listener = ImageStreamListener((_, _) {});
    completer
      ..addListener(listener)
      ..removeListener(listener);
    gate.complete(handle);
    await _settle(tester);

    expect(RustImageCompleter.debugSourcesOpened - openedBefore, 1);
    expect(
      RustImageCompleter.debugSourcesClosed - closedBefore,
      1,
      reason: 'the handle arrived after disposal and was never closed',
    );
    expect(() => handle.frame(0), throwsA(isA<ImageCodecException>()));
  });

  testWidgets('a one-frame animation whose upload throws still gives its '
      'frames back', (tester) async {
    final openedBefore = RustImageCompleter.debugSourcesOpened;
    final closedBefore = RustImageCompleter.debugSourcesClosed;
    final still = RustAnimation(width: 2, height: 2, frames: <AnimationFrame>[_frame(255, 0, 0, 40)]);
    final completer = RustImageCompleter(
      Future<Object>.value(DecodedAnimation(still)),
      scale: 1,
      upload: (_) => throw StateError('upload refused'),
      clock: AnimationClock(),
      phases: AnimationPhaseRegistry(),
    );
    Object? reported;
    completer.addListener(ImageStreamListener((_, _) {}, onError: (error, _) => reported = error));
    await _settle(tester);

    expect(reported, isA<StateError>());
    expect(RustImageCompleter.debugSourcesOpened - openedBefore, 1);
    expect(RustImageCompleter.debugSourcesClosed - closedBefore, 1, reason: 'the frames were dropped by the throw');
  });

  testWidgets('a stale phase restarts from the first frame', (tester) async {
    final phases = AnimationPhaseRegistry(freshness: Duration.zero)..remember('https://cdn.test/emote.gif', 1);
    expect(phases.resume('https://cdn.test/emote.gif'), isNull);
  });
}
