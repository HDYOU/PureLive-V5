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

  test('decodes JPEG XL through zenjxl-decoder', () async {
    // 8x4 lossless, left half red, right half blue, no alpha: the path that
    // renders straight into the caller's buffer.
    final bytes = File('rust/testdata/tiny_8x4.jxl').readAsBytesSync();
    expect(RustImageDecoder.isAvailable, isTrue);

    expect(RustImageDecoder.probe(Uint8List.fromList(bytes)), (8, 4));
    final image = RustImageDecoder.decodeRgba(bytes);
    expect((image.width, image.height), (8, 4));
    expect(image.pixels.sublist(0, 4), [255, 0, 0, 255]);
    expect(image.pixels.sublist(7 * 4, 7 * 4 + 4), [0, 0, 255, 255]);

    // Half size goes through the shared resizer instead.
    final small = RustImageDecoder.decodeRgba(bytes, maxDimension: 4);
    expect((small.width, small.height), (4, 2));
    expect(small.pixels.sublist(0, 4), [255, 0, 0, 255]);
  });
}
