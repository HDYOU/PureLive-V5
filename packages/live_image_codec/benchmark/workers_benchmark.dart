// What a decode does to the isolate that asks for it.
//
//   python3 benchmark/make_corpus.py
//   flutter test benchmark/workers_benchmark.dart
//
// Two columns per file, each measured on the test's own isolate (which stands
// in for the UI isolate):
//   * `inline`  — `decodeRgba` on the caller: the isolate is busy for the whole
//     decode, so a 1 ms timer cannot tick once;
//   * `worker`  — `decodeRgbaAsync`: the decode runs on a `DecodeWorkers`
//     isolate, the caller only receives the finished buffer.
//
// `stall` is the longest stretch the isolate spent without running a timer —
// the number that turns into dropped frames. `ticks` counts the 1 ms timer
// ticks that did happen while the call was outstanding.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

final class _Run {
  const _Run(this.milliseconds, this.ticks, this.stall);

  final double milliseconds;
  final int ticks;
  final double stall;
}

/// Runs [body] while a 1 ms timer watches from the same isolate.
Future<_Run> _watch(Future<void> Function() body) async {
  var ticks = 0;
  var stall = 0.0;
  final stopwatch = Stopwatch()..start();
  var last = stopwatch.elapsedMicroseconds;
  final timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
    final now = stopwatch.elapsedMicroseconds;
    final gap = (now - last) / 1000;
    if (gap > stall) stall = gap;
    last = now;
    ticks++;
  });
  await body();
  stopwatch.stop();
  timer.cancel();
  final tail = (stopwatch.elapsedMicroseconds - last) / 1000;
  if (tail > stall) stall = tail;
  return _Run(stopwatch.elapsedMicroseconds / 1000, ticks, stall);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final corpus = Directory('benchmark/corpus');

  tearDownAll(DecodeWorkers.shutdown);

  test('benchmark: decode off the calling isolate', () async {
    expect(RustImageDecoder.load(), isTrue, reason: '$RustImageDecoder');
    // This file measures the worker path; `flutter test` defaults to inline.
    DecodeWorkers.workers = 1;
    // A first decode faults in the library's pages and starts rayon; get that
    // out of the way so `inline` is not flattered by a cold worker.
    await _watch(() async {});
    // On a 2-core box leaving every core to rayon starves the receiving
    // isolate; `LIVE_IMAGE_CODEC_THREADS=1` shows the difference.
    final threads =
        int.tryParse(Platform.environment['LIVE_IMAGE_CODEC_THREADS'] ?? '') ??
        0;
    RustImageDecoder.configure(threads: threads);

    final names =
        corpus
            .listSync()
            .whereType<File>()
            .map((file) => file.uri.pathSegments.last)
            .where(
              (name) =>
                  name.endsWith('.jpg') ||
                  name.endsWith('.png') ||
                  name.endsWith('.webp') ||
                  name.endsWith('.gif'),
            )
            .toList()
          ..sort();

    // ignore: avoid_print
    print(
      'file                            inline ms  stall ms   worker ms  stall ms'
      '   ticks',
    );
    var inlineTotal = 0.0;
    var workerTotal = 0.0;
    for (final name in names) {
      final bytes = File('${corpus.path}/$name').readAsBytesSync();
      await RustImageDecoder.decodeRgbaAsync(bytes); // warm the worker pool
      final inline = await _watch(() async {
        RustImageDecoder.decodeRgba(bytes);
      });
      final worker = await _watch(() async {
        await RustImageDecoder.decodeRgbaAsync(bytes);
      });
      inlineTotal += inline.milliseconds;
      workerTotal += worker.milliseconds;
      // ignore: avoid_print
      print(
        '${name.padRight(30)}'
        '${inline.milliseconds.toStringAsFixed(2).padLeft(10)}'
        '${inline.stall.toStringAsFixed(2).padLeft(10)}'
        '${worker.milliseconds.toStringAsFixed(2).padLeft(12)}'
        '${worker.stall.toStringAsFixed(2).padLeft(10)}'
        '${worker.ticks.toString().padLeft(8)}',
      );
    }
    // ignore: avoid_print
    print(
      '${'total'.padRight(30)}'
      '${inlineTotal.toStringAsFixed(2).padLeft(10)}'
      '${''.padLeft(10)}'
      '${workerTotal.toStringAsFixed(2).padLeft(12)}',
    );
  });
}
