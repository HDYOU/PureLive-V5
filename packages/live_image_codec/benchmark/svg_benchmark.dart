// Benchmark of our `resvg` path against `flutter_svg` on the same SVG, in the
// same process, at the same output sizes.
//
//   python3 benchmark/make_corpus.py
//   flutter test benchmark/svg_benchmark.dart
//
// The two do different things, so four numbers per size:
//   * `rust native` — the raw `pli_decode_into` call with a preallocated buffer:
//                     usvg parse + tiny-skia rasterise, no Dart allocation;
//   * `rust`        — `RustImageDecoder.decodeRgba`: the same plus the result
//                     copied into a fresh `Uint8List` (bitmap in hand);
//   * `rust image`  — `RustImageDecoder.decode`: the same plus the upload that
//                     makes a `ui.Image`;
//   * `svg parse`   — `vg.loadPicture`: the whole vector_graphics compile step
//                     (XML, CSS, transform baking), no pixels yet;
//   * `svg raster`  — `picture.toImage`: Skia recording the picture into a
//                     bitmap of that size, parse excluded;
//   * `svg total`   — parse + rasterise, i.e. what a first frame pays.
//
// flutter_svg's cheap path in an app is neither of the last two: it keeps the
// `ui.Picture` and lets the raster thread draw it, so it never materialises a
// bitmap at all. This benchmark compares "get pixels of size N", which is what
// a cache of covers needs.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';
import 'package:vector_graphics/vector_graphics.dart' as vg;

final class _Row {
  const _Row(
    this.size,
    this.rustNative,
    this.rust,
    this.rustImage,
    this.parse,
    this.raster,
  );

  final int size;
  final double rustNative;
  final double rust;
  final double rustImage;
  final double parse;
  final double raster;

  double get total => parse + raster;
}

double _median(List<double> samples) {
  samples.sort();
  return samples[samples.length ~/ 2];
}

/// The raw native call, with buffers allocated once outside the loop.
double _timeNative(
  PliNative native,
  Uint8List bytes,
  int size,
  int iterations,
) {
  final source = calloc<Uint8>(bytes.length)
    ..asTypedList(bytes.length).setAll(0, bytes);
  final info = calloc<PliImageInfo>();
  try {
    native.probe(source, bytes.length, info);
    final target = calloc<Uint8>(size * size * 4);
    try {
      return _medianOf(iterations, () {
        final result = native.decodeInto(
          source,
          bytes.length,
          target,
          size * size * 4,
          size,
          info,
        );
        if (result != 0) {
          throw StateError('decode failed: $result');
        }
      });
    } finally {
      calloc.free(target);
    }
  } finally {
    calloc
      ..free(source)
      ..free(info);
  }
}

double _medianOf(int iterations, void Function() body) {
  for (var warm = 0; warm < 3; warm++) {
    body();
  }
  final samples = <double>[];
  for (var i = 0; i < iterations; i++) {
    final watch = Stopwatch()..start();
    body();
    watch.stop();
    samples.add(watch.elapsedMicroseconds / 1000);
  }
  return _median(samples);
}

Future<double> _medianAsync(
  int iterations,
  Future<void> Function() body,
) async {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('resvg vs flutter_svg', () async {
    final file = File('benchmark/corpus/logo_512x512.svg');
    if (!file.existsSync()) {
      // ignore: avoid_print
      print('corpus missing: run python3 benchmark/make_corpus.py');
      return;
    }
    expect(RustImageDecoder.load(), isTrue);
    final svg = file.readAsStringSync();
    final bytes = Uint8List.fromList(svg.codeUnits);

    final path = RustImageDecoder.libraryPath;
    final native = path == null
        ? PliNative() // a code asset: the hook built `rust/`
        : PliNative.open(DynamicLibrary.open(path));

    final rows = <_Row>[];
    // 512 px is the document's own size; `fit()` never enlarges, so anything
    // above that would measure a 512 render over and over.
    for (final size in [128, 256, 512]) {
      final rustNative = _timeNative(native, bytes, size, 21);
      final rust = _medianOf(21, () {
        RustImageDecoder.decodeRgba(bytes, maxDimension: size);
      });
      final rustImage = await _medianAsync(15, () async {
        final image = await RustImageDecoder.decode(bytes, maxDimension: size);
        image.dispose();
      });
      final parse = (await _medianAsync(15, () async {
        final info = await vg.vg.loadPicture(SvgStringLoader(svg), null);
        info.picture.dispose();
      }));
      final info = await vg.vg.loadPicture(SvgStringLoader(svg), null);
      final raster = await _medianAsync(15, () async {
        final image = await info.picture.toImage(size, size);
        image.dispose();
      });
      info.picture.dispose();
      rows.add(_Row(size, rustNative, rust, rustImage, parse, raster));
    }

    // Are the two even drawing the same picture? Compare at full size, where
    // both should be exact except for antialiasing on the edges.
    final mine = RustImageDecoder.decodeRgba(bytes);
    final info = await vg.vg.loadPicture(SvgStringLoader(svg), null);
    final theirs = await info.picture.toImage(512, 512);
    final raw = (await theirs.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    theirs.dispose();
    info.picture.dispose();
    var sum = 0;
    var worst = 0;
    for (var i = 0; i < raw.lengthInBytes; i++) {
      final delta = (mine.pixels[i] - raw.getUint8(i)).abs();
      sum += delta;
      if (delta > worst) worst = delta;
    }
    // ignore: avoid_print
    print(
      '\npixel diff at 512x512 vs flutter_svg: mean '
      '${(sum / raw.lengthInBytes).toStringAsFixed(2)}, max $worst',
    );

    String cell(Object value, int width) => value.toString().padLeft(width);
    // ignore: avoid_print
    print(
      '${'size'.padRight(6)}${cell('rust native', 12)}${cell('rust', 9)}'
      '${cell('rust image', 11)}${cell('svg parse', 11)}'
      '${cell('svg raster', 12)}${cell('svg total', 11)}${cell('total x', 9)}',
    );
    for (final row in rows) {
      // ignore: avoid_print
      print(
        '${'${row.size}px'.padRight(6)}'
        '${cell(row.rustNative.toStringAsFixed(2), 12)}'
        '${cell(row.rust.toStringAsFixed(2), 9)}'
        '${cell(row.rustImage.toStringAsFixed(2), 11)}'
        '${cell(row.parse.toStringAsFixed(2), 11)}'
        '${cell(row.raster.toStringAsFixed(2), 12)}'
        '${cell(row.total.toStringAsFixed(2), 11)}'
        '${cell((row.total / row.rustNative).toStringAsFixed(2), 9)}',
      );
    }
  });
}
