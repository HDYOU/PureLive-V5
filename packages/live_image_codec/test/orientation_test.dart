import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

/// `rust/testdata/rotated_8x4.jpg`: 8 x 4 landscape (left half red, right half
/// blue) with EXIF `Orientation = 6`, i.e. "display rotated 90° clockwise".
void main() {
  final bytes = File('rust/testdata/rotated_8x4.jpg').readAsBytesSync();

  setUpAll(() {
    expect(RustImageDecoder.load(), isTrue);
  });

  test('probe reports the displayed, upright size', () {
    expect(RustImageDecoder.probe(bytes), (4, 8));
  });

  test('decode turns the pixels, not just the size', () {
    final image = RustImageDecoder.decodeRgba(bytes);
    expect((image.width, image.height), (4, 8));
    int channel(int x, int y, int channel) =>
        image.pixels[(y * image.width + x) * 4 + channel];
    // The stored left edge (red) is the displayed top edge.
    expect(channel(0, 0, 0), greaterThan(200));
    expect(channel(0, 0, 2), lessThan(60));
    // The stored right edge (blue) is the displayed bottom edge.
    expect(channel(0, 7, 2), greaterThan(200));
    expect(channel(0, 7, 0), lessThan(60));
  });
}
