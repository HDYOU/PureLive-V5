// Benchmark of the Rust decoder against Flutter's own (Skia) codec, on the
// same files, in the same process, with warm buffers.
//
//   python3 benchmark/make_corpus.py
//   bash tools/build_native.sh
//   flutter test benchmark/decode_benchmark.dart
//
// Three numbers per file:
//   * `rust decode` — the raw `pli_decode_into` call: JPEG/PNG/… to RGBA8, no
//     Dart copy, buffers reused (what a release build pays);
//   * `rust image`  — `RustImageDecoder.decode`: the same, plus the upload
//     through `ui.ImageDescriptor.raw`;
//   * `flutter`     — `ui.instantiateImageCodec` + frame, the engine's codec.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

final class _Row {
  const _Row(
    this.name,
    this.bytes,
    this.rustDecode,
    this.rustImage,
    this.flutter,
  );

  final String name;
  final int bytes;
  final double rustDecode;
  final double rustImage;
  final double flutter;
}

double _median(List<double> samples) {
  samples.sort();
  return samples[samples.length ~/ 2];
}

Future<double> _time(int iterations, Future<void> Function() body) async {
  // A first big decode faults in megabytes of pages and starts the rayon
  // pool; the median only becomes meaningful once that is done.
  for (var warm = 0; warm < 3; warm++) {
    await body();
  }
  final samples = <double>[];
  for (var i = 0; i < iterations; i++) {
    final watch = Stopwatch()..start();
    await body();
    watch.stop();
    samples.add(watch.elapsedMicroseconds / 1000);
  }
  return _median(samples);
}

/// The raw native call, with no Dart copy in the way.
double _timeNative(PliNative native, Uint8List bytes, int iterations) {
  final source = calloc<Uint8>(bytes.length)
    ..asTypedList(bytes.length).setAll(0, bytes);
  final info = calloc<PliImageInfo>();
  try {
    native.probe(source, bytes.length, info);
    final size = info.ref.width * info.ref.height * 4;
    final target = calloc<Uint8>(size);
    try {
      final samples = <double>[];
      for (var i = 0; i < iterations + 3; i++) {
        final watch = Stopwatch()..start();
        final result = native.decodeInto(
          source,
          bytes.length,
          target,
          size,
          0,
          info,
        );
        watch.stop();
        if (result != 0) return double.nan;
        if (i >= 3) samples.add(watch.elapsedMicroseconds / 1000);
      }
      return _median(samples);
    } finally {
      calloc.free(target);
    }
  } finally {
    calloc
      ..free(source)
      ..free(info);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Rust decoder vs Flutter codec', () async {
    final corpus = Directory('benchmark/corpus');
    if (!corpus.existsSync()) {
      // ignore: avoid_print
      print('corpus missing: run python3 benchmark/make_corpus.py');
      return;
    }
    expect(
      RustImageDecoder.load(),
      isTrue,
      reason: 'run tools/build_native.sh first',
    );
    final path = RustImageDecoder.libraryPath;
    expect(path, isNotNull);
    final native = PliNative(DynamicLibrary.open(path!));
    print(
      'rust workers: ${RustImageDecoder.threads}, cpus: ${Platform.numberOfProcessors}',
    );
    final files = corpus.listSync().whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final rows = <_Row>[];
    for (final file in files) {
      final name = file.uri.pathSegments.last;
      final bytes = file.readAsBytesSync();
      // Only formats both decoders know make a fair comparison.
      try {
        (await RustImageDecoder.decodeWithFlutter(bytes)).dispose();
        RustImageDecoder.decodeRgba(bytes);
      } on Object {
        print('skipped $name: one of the two decoders cannot read it');
        continue;
      }
      final rustDecode = _timeNative(native, bytes, 11);
      if (rustDecode.isNaN) continue;
      final rustImage = await _time(11, () async {
        final image = await RustImageDecoder.decode(bytes);
        image.dispose();
      });
      final flutter = await _time(11, () async {
        final image = await RustImageDecoder.decodeWithFlutter(bytes);
        image.dispose();
      });
      rows.add(_Row(name, bytes.length, rustDecode, rustImage, flutter));
    }
    String cell(Object value, int width) => value.toString().padLeft(width);
    print(
      '${'file'.padRight(30)}${cell('KiB', 9)}${cell('rust decode', 13)}'
      '${cell('rust image', 12)}${cell('flutter', 10)}${cell('decode x', 10)}${cell('image x', 9)}',
    );
    var totalDecode = 0.0;
    var totalImage = 0.0;
    var totalFlutter = 0.0;
    for (final row in rows) {
      totalDecode += row.rustDecode;
      totalImage += row.rustImage;
      totalFlutter += row.flutter;
      print(
        '${row.name.padRight(30)}${cell((row.bytes / 1024).toStringAsFixed(1), 9)}'
        '${cell(row.rustDecode.toStringAsFixed(2), 13)}${cell(row.rustImage.toStringAsFixed(2), 12)}'
        '${cell(row.flutter.toStringAsFixed(2), 10)}'
        '${cell((row.flutter / row.rustDecode).toStringAsFixed(2), 10)}'
        '${cell((row.flutter / row.rustImage).toStringAsFixed(2), 9)}',
      );
    }
    print(
      '${'total'.padRight(30)}${cell('', 9)}${cell(totalDecode.toStringAsFixed(2), 13)}'
      '${cell(totalImage.toStringAsFixed(2), 12)}${cell(totalFlutter.toStringAsFixed(2), 10)}'
      '${cell((totalFlutter / totalDecode).toStringAsFixed(2), 10)}'
      '${cell((totalFlutter / totalImage).toStringAsFixed(2), 9)}',
    );
    expect(rows, isNotEmpty);

    // The cover path the app uses: decode straight to 720 px.
    final cover = files.firstWhere(
      (file) => file.path.contains('cover_1920x1080'),
    );
    final coverBytes = cover.readAsBytesSync();
    final rust = await _time(11, () async {
      final image = await RustImageDecoder.decode(
        coverBytes,
        maxDimension: 720,
      );
      image.dispose();
    });
    final engine = await _time(11, () async {
      final image = await RustImageDecoder.decodeWithFlutter(
        coverBytes,
        targetWidth: 720,
      );
      image.dispose();
    });
    print('');
    print(
      'cover path, 1920x1080 to 720 px: rust ${rust.toStringAsFixed(2)} ms, '
      'flutter ${engine.toStringAsFixed(2)} ms (${(engine / rust).toStringAsFixed(2)}x)',
    );
    expect(ui.PlatformDispatcher.instance, isNotNull);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
