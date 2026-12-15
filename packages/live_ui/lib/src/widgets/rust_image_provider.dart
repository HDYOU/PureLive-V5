import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:live_image_codec/live_image_codec.dart';

/// The formats the Rust decoder takes over from Skia.
///
/// Everything here is a single picture: the ones both decoders read (JPEG,
/// PNG, BMP, TIFF, ICO, …) and the ones Skia does not read at all (SVG, AVIF,
/// JPEG XL, EXR, HDR, PNM, TGA, DDS, QOI). Animated containers are absent on
/// purpose — a still first frame would be a regression, and the Rust decoder
/// returns one image — so GIF and WebP stay with the engine. APNG (a `.png`
/// with an `acTL` chunk) is the one animated thing this list still claims.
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
  ImageStreamCompleter loadImage(RustImageProvider key, ImageDecoderCallback decode) => OneFrameImageStreamCompleter(
    _decode(key),
    informationCollector: () => <DiagnosticsNode>[DiagnosticsProperty<RustImageProvider>('Image provider', this)],
  );

  Future<ImageInfo> _decode(RustImageProvider key) async {
    final bytes = await _read(key);
    final image = await RustImageDecoder.decodeAsync(bytes, maxWidth: key.maxWidth, maxHeight: key.maxHeight);
    return ImageInfo(image: image, scale: key.scale);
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
