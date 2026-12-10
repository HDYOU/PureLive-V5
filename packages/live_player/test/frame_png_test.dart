import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_player/live_player.dart';

Uint8List _rgba(int width, int height, {int alpha = 255}) {
  final bytes = Uint8List(width * height * 4);
  for (var i = 0; i < bytes.length; i += 4) {
    bytes[i] = 0x20;
    bytes[i + 1] = 0x80;
    bytes[i + 2] = 0xC0;
    bytes[i + 3] = alpha;
  }
  return bytes;
}

void main() {
  group('G01: the fvp snapshot encoder', () {
    test('a packed RGBA picture is left alone', () {
      final pixels = _rgba(4, 3);
      expect(packRgbaRows(pixels, width: 4, height: 3), same(pixels));
    });

    test('padded rows are unpacked row by row', () {
      // 4 wide is 16 bytes; the renderer padded every row to 32.
      final padded = Uint8List(32 * 2);
      for (var row = 0; row < 2; row++) {
        for (var i = 0; i < 16; i++) {
          padded[row * 32 + i] = row * 16 + i;
        }
      }
      final packed = packRgbaRows(padded, width: 4, height: 2);
      expect(packed, isNotNull);
      expect(packed!.length, 32);
      expect(packed.sublist(0, 16), [for (var i = 0; i < 16; i++) i]);
      expect(packed.sublist(16), [for (var i = 16; i < 32; i++) i]);
    });

    test('a truncated or impossible reply is never turned into a picture', () {
      expect(packRgbaRows(Uint8List(31), width: 4, height: 2), isNull);
      expect(packRgbaRows(Uint8List(0), width: 4, height: 2), isNull);
      // Fewer bytes a row than the picture needs.
      expect(packRgbaRows(Uint8List(12), width: 4, height: 2), isNull);
      expect(packRgbaRows(_rgba(4, 2), width: 0, height: 2), isNull);
    });

    test('the encoded bytes are a PNG the session accepts', () async {
      final png = await encodeRgbaPng(_rgba(8, 5), width: 8, height: 5);
      expect(png, isNotNull);
      final frame = VideoFrame.fromPng(png!);
      expect(frame, isNotNull);
      expect(frame!.width, 8);
      expect(frame.height, 5);
      expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
    });

    test('a size that does not match the bytes is refused, not encoded', () async {
      expect(await encodeRgbaPng(_rgba(8, 5), width: 9, height: 5), isNull);
      expect(await encodeRgbaPng(_rgba(8, 5), width: 0, height: 5), isNull);
    });

    test('the same bytes make a drawable picture without an encoder round trip', () async {
      final image = await rawRgbaImage(_rgba(8, 5), width: 8, height: 5);
      expect(image, isNotNull);
      expect(image!.width, 8);
      expect(image.height, 5);
      image.dispose();
    });

    test('a size that does not match the bytes makes no picture', () async {
      expect(await rawRgbaImage(_rgba(8, 5), width: 9, height: 5), isNull);
      expect(await rawRgbaImage(_rgba(8, 5), width: 0, height: 5), isNull);
    });
  });
}
