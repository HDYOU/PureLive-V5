import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

/// Encodes one RGBA8888 picture as PNG, for an engine that hands over raw
/// pixels instead of an encoded frame (libmdk's `Player.snapshot` returns
/// RGBA with a `width * 4` stride).
///
/// Returns null when [rgba] is not exactly [width] × [height] × 4 bytes, when
/// either side is not positive, or when the platform's encoder fails: the
/// caller then reports “no frame” rather than exporting garbage.
Future<Uint8List?> encodeRgbaPng(Uint8List rgba, {required int width, required int height}) async {
  if (width <= 0 || height <= 0) return null;
  if (rgba.length != width * height * 4) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    descriptor = ui.ImageDescriptor.raw(buffer, width: width, height: height, pixelFormat: ui.PixelFormat.rgba8888);
    codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    try {
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      return data == null ? null : Uint8List.view(data.buffer, data.offsetInBytes, data.lengthInBytes);
    } finally {
      frame.image.dispose();
    }
  } on Object catch (error) {
    debugPrint('[frame_png] RGBA encode failed: $error');
    return null;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// Bytes a snapshot's rows start at when every row is padded to a stride
/// instead of packed: the renderer may align rows (a 4- or 8-byte boundary,
/// or a GPU row pitch), so a reply of `stride * height` bytes is repacked
/// before encoding and a packed reply is returned as is.
///
/// Returns null when [bytes] is neither packed ([width] × [height] × 4) nor a
/// whole number of padded rows, so a truncated reply never becomes a picture.
Uint8List? packRgbaRows(Uint8List bytes, {required int width, required int height}) {
  if (width <= 0 || height <= 0) return null;
  final packed = width * 4;
  if (bytes.length == packed * height) return bytes;
  if (bytes.length % height != 0) return null;
  final stride = bytes.length ~/ height;
  if (stride < packed || stride % 4 != 0) return null;
  final out = Uint8List(packed * height);
  for (var row = 0; row < height; row++) {
    out.setRange(row * packed, (row + 1) * packed, bytes, row * stride);
  }
  return out;
}

/// The same picture as a drawable image, without the PNG round trip.
///
/// The zoom gesture replaces the live texture with this still the moment the
/// fingers land, so the path has to fit in a frame: encoding 1080p to PNG and
/// decoding it again costs hundreds of milliseconds on the UI isolate, while
/// this is one copy and one upload. Returns null on a malformed reply or when
/// the platform refuses the descriptor, so the caller keeps the live picture.
Future<ui.Image?> rawRgbaImage(Uint8List rgba, {required int width, required int height}) async {
  if (width <= 0 || height <= 0) return null;
  if (rgba.length != width * height * 4) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    descriptor = ui.ImageDescriptor.raw(buffer, width: width, height: height, pixelFormat: ui.PixelFormat.rgba8888);
    codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    // The caller owns the picture and disposes it; the codec's other frames
    // (there is only ever one) are released with it.
    return frame.image;
  } on Object catch (error) {
    debugPrint('[frame_png] RGBA image failed: $error');
    return null;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
