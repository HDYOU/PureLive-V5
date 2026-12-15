import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_image_codec/live_image_codec.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    if (!RustImageDecoder.load()) {
      // ignore: avoid_print
      print('native library missing: ${RustImageDecoder.loadError}');
    }
  });

  test('rasterises SVG through resvg', () async {
    // 8x4, left half red, right half blue, no text: rendered straight into the
    // buffer the Dart side allocated from `probe`.
    final bytes = File('rust/testdata/tiny_8x4.svg').readAsBytesSync();
    expect(RustImageDecoder.isAvailable, isTrue);

    expect(RustImageDecoder.probe(Uint8List.fromList(bytes)), (8, 4));
    final image = RustImageDecoder.decodeRgba(bytes);
    expect((image.width, image.height), (8, 4));
    expect(image.pixels.sublist(0, 4), [255, 0, 0, 255]);
    expect(image.pixels.sublist(7 * 4, 7 * 4 + 4), [0, 0, 255, 255]);

    // Half size is a re-render at 4x2, and it still lands on the same colours.
    final small = RustImageDecoder.decodeRgba(bytes, maxDimension: 4);
    expect((small.width, small.height), (4, 2));
    expect(small.pixels.sublist(0, 4), [255, 0, 0, 255]);

    // And a ui.Image comes out of it like any other format.
    final decoded = await RustImageDecoder.decode(bytes);
    expect((decoded.width, decoded.height), (8, 4));
    decoded.dispose();
  });
}
