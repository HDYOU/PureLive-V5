import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:live_image_codec/live_image_codec.dart';
import 'package:live_ui/src/widgets/rust_image_completer.dart';

/// The formats the Rust decoder takes over from Skia.
///
/// Everything here is decoded by `live_image_codec`: the formats both decoders
/// read (JPEG, PNG, BMP, TIFF, ICO, GIF, WebP, …) and the ones Skia does not
/// read at all (SVG, AVIF, JPEG XL, EXR, HDR, PNM, TGA, DDS, QOI).
///
/// Three of these can animate — GIF, APNG (a `.png` with an `acTL` chunk) and
/// WebP — and they are not special-cased here: the bytes decide inside one
/// background job, so a still `.webp` costs the still path and an animated one
/// becomes frames (see [RustImageCompleter]).
const Set<String> rustImageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.bmp',
  '.tif',
  '.tiff',
  '.svg',
  '.avif',
  '.jxl',
  '.exr',
  '.hdr',
  '.ico',
  '.qoi',
  '.pnm',
  '.tga',
  '.dds',
  '.gif',
  '.webp',
};

/// An [ImageProvider] that decodes with `live_image_codec` instead of Skia.
///
/// Same cache manager, cache key, headers and face as
/// `CachedNetworkImageProvider`, so the app's disk cache and its sliding
/// expiry are untouched; what changes is the decode: it happens on a
/// background isolate (`RustImageDecoder.decodeAsync`), several times faster
/// than the engine's codec on the cover path, and it reads the formats Skia
/// refuses.
///
/// [maxWidth]/[maxHeight] are Flutter's [ResizeImage] box and are honoured
/// while decoding, so a 1920×1080 cover shown at 720 px never allocates the
/// full 8 MB frame.
@immutable
final class RustImageProvider extends ImageProvider<RustImageProvider> {
  /// Loads [url] through [cacheManager] and decodes it with the Rust codec.
  const new(
    this.url, {
    this.cacheKey,
    this.cacheManager,
    this.headers,
    this.maxWidth,
    this.maxHeight,
    this.scale = 1.0,
  });

  /// Whether the Rust decoder should take this address at all.
  static bool handles(String url) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
    return rustImageExtensions.any(path.endsWith);
  }

  /// Image address.
  final String url;

  /// Cache key, so a cover and its avatar can share an address.
  final String? cacheKey;

  /// Disk cache; null uses cached_network_image's default manager.
  final BaseCacheManager? cacheManager;

  /// Request headers for the download.
  final Map<String, String>? headers;

  /// Box width to decode into, `null` for the natural width.
  final int? maxWidth;

  /// Box height to decode into, `null` for the natural height.
  final int? maxHeight;

  /// Scale of the decoded image, as [ImageInfo.scale].
  final double scale;

  @override
  Future<RustImageProvider> obtainKey(ImageConfiguration configuration) => SynchronousFuture<RustImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(RustImageProvider key, ImageDecoderCallback decode) => RustImageCompleter(
    _decode(key),
    scale: key.scale,
    // The phase travels with the source, not with this provider: `==` includes
    // the decode box, so a resized cell makes a new completer, and without the
    // key an animated picture would start over every time the grid re-laid out.
    phaseKey: key.cacheKey ?? key.url,
    informationCollector: () => <DiagnosticsNode>[DiagnosticsProperty<RustImageProvider>('Image provider', this)],
  );

  /// The picture, still or animated — the bytes decide, in one background job
  /// (`RustImageDecoder.decodeAnyHandleAsync`), so a `.gif` that turns out to be
  /// a still costs no more than a `.png` that turns out to be one.
  ///
  /// An animation comes back as a handle: its frames stay in Rust and the
  /// completer reads one at a time, which keeps a wall of emoji out of the Dart
  /// heap and out of `ImageCache`'s misleading byte count.
  Future<Object> _decode(RustImageProvider key) async {
    final bytes = await _read(key);
    try {
      final decoded = await RustImageDecoder.decodeAnyHandleAsync(
        bytes,
        maxWidth: key.maxWidth,
        maxHeight: key.maxHeight,
      );
      // A handle when the decoder had room, a whole sequence when it was at its
      // ceiling: the completer plays either, so both are passed straight on.
      // Uploading a still here is the only case that needs the engine.
      return switch (decoded) {
        RustAnimationHandle() || DecodedAnimation() => decoded,
        RgbaImage() => await RustImageDecoder.image(decoded),
        _ => throw StateError('unexpected decode result: $decoded'),
      };
    } on ImageCodecException {
      // A format this build does not read: let the engine try, as before.
      return await RustImageDecoder.decodeWithFlutter(bytes, targetWidth: key.maxWidth, targetHeight: key.maxHeight);
    }
  }

  /// The encoded bytes from the cache, downloading once when missing.
  ///
  /// The stream is the same one `cached_network_image` reads, so the sliding
  /// expiry of the app's cache manager keeps working unchanged.
  Future<Uint8List> _read(RustImageProvider key) async {
    final manager = key.cacheManager ?? DefaultCacheManager();
    await for (final response in manager.getFileStream(
      key.url,
      key: key.cacheKey,
      headers: key.headers,
      withProgress: false,
    )) {
      if (response is FileInfo) return await response.file.readAsBytes();
    }
    throw StateError('no cached file for ${key.url}');
  }

  @override
  bool operator ==(Object other) =>
      other is RustImageProvider &&
      (other.cacheKey ?? other.url) == (cacheKey ?? url) &&
      other.scale == scale &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight;

  @override
  int get hashCode => Object.hash(cacheKey ?? url, scale, maxWidth, maxHeight);

  @override
  String toString() =>
      'RustImageProvider("$url", scale: $scale, '
      'maxWidth: $maxWidth, maxHeight: $maxHeight)';
}
