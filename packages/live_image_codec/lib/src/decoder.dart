import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:live_image_codec/src/bindings.dart';
import 'package:live_image_codec/src/workers.dart';

/// A picture decoded to tightly packed RGBA8.
final class RgbaImage {
  /// Creates a decoded picture.
  const RgbaImage({
    required this.pixels,
    required this.width,
    required this.height,
  });

  /// `width * height * 4` bytes, row-major, no padding.
  final Uint8List pixels;

  /// Width in pixels.
  final int width;

  /// Height in pixels.
  final int height;
}

/// One frame of an animated picture: RGBA8 pixels and how long it stays.
final class AnimationFrame {
  /// Creates a frame.
  const AnimationFrame({required this.pixels, required this.delay});

  /// `width * height * 4` bytes, row-major, no padding.
  final Uint8List pixels;

  /// How long this frame is shown, taken from the container.
  final Duration delay;
}

/// An animated picture decoded in one go: every frame at one size.
///
/// A still picture goes through [RustImageDecoder.decode] instead; this type
/// exists for the frames a GIF or APNG carries, which the still path throws
/// away (`image`'s still decode keeps frame 0).
final class RustAnimation {
  /// Creates an animation.
  const RustAnimation({
    required this.width,
    required this.height,
    required this.frames,
  });

  /// Width of every frame in pixels.
  final int width;

  /// Height of every frame in pixels.
  final int height;

  /// Frames in playback order; a single-frame GIF arrives as one frame.
  final List<AnimationFrame> frames;

  /// Whether there is more than one frame to show.
  bool get isAnimated => frames.length > 1;
}

/// What [RustImageDecoder.decodeAny] found in the bytes.
sealed class DecodedImage {
  const DecodedImage();
}

/// A still picture: exactly one frame.
final class DecodedStill extends DecodedImage {
  /// Wraps the decoded pixels.
  const DecodedStill(this.image);

  /// The picture.
  final RgbaImage image;
}

/// An animated picture: two frames or more.
final class DecodedAnimation extends DecodedImage {
  /// Wraps the decoded frames.
  const DecodedAnimation(this.animation);

  /// The frames.
  final RustAnimation animation;
}

/// Thrown when the Rust decoder refuses a file.
final class ImageCodecException implements Exception {
  /// Creates the exception with the library's own message.
  const ImageCodecException(this.message);

  /// What the decoder said.
  final String message;

  @override
  String toString() => 'ImageCodecException: $message';
}

/// Native memory of one decode, released once.
///
/// Internal to the package: [DecodeWorkers] copies the pixels straight out of
/// it into a [TransferableTypedData] instead of going through
/// [RustImageDecoder.decodeRgba], which would copy them into the Dart heap
/// first. Not exported by `live_image_codec.dart`.
final class NativeDecode {
  NativeDecode({
    required this.pixels,
    required this.width,
    required this.height,
    required void Function() onDispose,
  }) : _onDispose = onDispose;

  final Uint8List pixels;
  final int width;
  final int height;
  final void Function() _onDispose;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _onDispose();
  }
}

/// Decodes [bytes] into native memory (see [NativeDecode]).
///
/// Internal to the package, for [DecodeWorkers]: the pixels stay where Rust
/// wrote them until the caller copies or uploads them.
NativeDecode decodeToNative(
  Uint8List bytes, {
  int? maxDimension,
  int? maxWidth,
  int? maxHeight,
}) => RustImageDecoder._allocate(
  bytes,
  maxDimension: maxDimension,
  maxWidth: maxWidth,
  maxHeight: maxHeight,
);

/// Decodes pictures with the Rust `live_image_codec` library
/// (`rust/`, `BENCHMARK.md`): every format `image` reads, sampled straight
/// into an RGBA8 buffer at the size the caller wants, rows in parallel.
///
/// [decode] hands the buffer to the engine as it is
/// ([ui.ImageDescriptor.raw]), so the only copy left is the engine's own
/// upload — no intermediate picture, no re-decode. [decodeWithFlutter] is the
/// fallback when the library is missing (tests, an unsupported platform) or
/// refuses a file.
///
/// Everything here is synchronous and holds the calling isolate for the whole
/// decode — 5.6 ms for a 1920×1080 cover, ~18 ms for a 3000×2000 photo, 53 ms
/// for a CMYK scan. **On the UI isolate use [decodeAsync] / [decodeRgbaAsync]**,
/// which run the decode on a [DecodeWorkers] background isolate and hand the
/// pixels over without a copy. The synchronous entry points stay for
/// benchmarks, isolates that are already in the background, and tests.
abstract final class RustImageDecoder {
  static PliNative? _native;
  static Object? _loadError;

  /// The pixels of the last decode, kept to decode the next one into: the
  /// pages are already mapped, so a grid scrolling through covers does not
  /// fault in megabytes per picture.
  static Pointer<Uint8>? _pooled;
  static int _pooledLength = 0;

  /// The encoded bytes of the last decode, kept for the same reason.
  static Pointer<Uint8>? _pooledSource;
  static int _pooledSourceLength = 0;
  static String? _libraryPath;

  /// The bound library, for the entry points that build on it
  /// ([RustAnimationHandle]).
  static PliNative? get native {
    load();
    return _native;
  }

  /// The worker count of the Rust pool once loaded, else `null`.
  static int? get threads => _native?.threads();

  /// Whether a native library is bound.
  static bool get isAvailable => _native != null;

  /// Why [load] failed, or `null`.
  static Object? get loadError => _loadError;

  /// The file the library was loaded from (`null` for a process build, or
  /// before [load]).
  static String? get libraryPath => _libraryPath;

  /// Binds the native library, once. [path] overrides the search (a test, a
  /// packaged desktop build); an empty [path] keeps the built-in order:
  /// `LIVE_IMAGE_CODEC_LIB`, `native/<os>-<arch>/`, `rust/target/release/`,
  /// the process itself.
  static bool load({String? path}) {
    if (_native != null) return true;
    try {
      final (native, libraryPath) = _open(path);
      _native = native;
      _libraryPath = libraryPath;
      _loadError = null;
      return true;
    } on Object catch (error) {
      _loadError = error;
      _native = null;
      return false;
    }
  }

  /// Releases the buffer kept for the next decode (a desktop window closing,
  /// a memory-pressure callback).
  static void clearPool() {
    final pooled = _pooled;
    _pooled = null;
    _pooledLength = 0;
    if (pooled != null) calloc.free(pooled);
    final source = _pooledSource;
    _pooledSource = null;
    _pooledSourceLength = 0;
    if (source != null) calloc.free(source);
  }

  /// Sets the worker count of the Rust rayon pool (`0` leaves rayon's
  /// default). Applies to this isolate and to every [DecodeWorkers] worker,
  /// before or after they start.
  static void configure({int threads = 0}) {
    if (threads < 0) return;
    DecodeWorkers.configure(threads: threads);
    final native = _native;
    if (native == null) return;
    native.setThreads(threads);
  }

  /// The size [bytes] is displayed at, from the header alone.
  ///
  /// Honours EXIF orientation: a portrait phone photo stored as 4032 x 3024
  /// with orientation 6 reports 3024 x 4032, which is also the size [decode]
  /// produces.
  static (int, int) probe(Uint8List bytes) {
    final native = _require();
    final source = _source(bytes.length);
    final info = calloc<PliImageInfo>();
    try {
      source.asTypedList(bytes.length).setAll(0, bytes);
      final code = native.probe(source, bytes.length, info);
      if (code != 0) throw ImageCodecException(_error(native, code));
      return (info.ref.width, info.ref.height);
    } finally {
      calloc.free(info);
    }
  }

  /// Decodes [bytes] to a copy of the RGBA8 pixels, scaled down to fit the box
  /// `maxWidth` x `maxHeight` ([maxDimension] is that box on both sides, and
  /// `null` everywhere keeps the size).
  ///
  /// The copy is for callers that keep the pixels; [decode] avoids it.
  static RgbaImage decodeRgba(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) {
    final decoded = _allocate(
      bytes,
      maxDimension: maxDimension,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    try {
      // Measured against `Uint8List(length)..setRange(...)`: no difference, so
      // the cost is the 1 MB allocation itself, not the copy.
      return RgbaImage(
        pixels: Uint8List.fromList(decoded.pixels),
        width: decoded.width,
        height: decoded.height,
      );
    } finally {
      decoded.dispose();
    }
  }

  /// Decodes [bytes] on a background isolate and returns the pixels.
  ///
  /// Same result as [decodeRgba], without the decode — or the buffer — ever
  /// touching the calling isolate: the worker's buffer is moved here as
  /// [TransferableTypedData]. This is the call UI code should make.
  static Future<RgbaImage> decodeRgbaAsync(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) => DecodeWorkers.decode(
    bytes,
    maxDimension: maxDimension,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );

  /// [decode] with the decode on a background isolate; only the engine upload
  /// runs on the calling isolate, and it is asynchronous anyway.
  static Future<ui.Image> decodeAsync(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) async {
    RgbaImage image;
    try {
      image = await DecodeWorkers.decode(
        bytes,
        maxDimension: maxDimension,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
    } on ImageCodecException {
      // Unsupported by this build, or no library at all: let the engine try.
      return decodeWithFlutter(
        bytes,
        targetWidth: maxWidth ?? maxDimension,
        targetHeight: maxHeight,
      );
    }
    return _upload(image.pixels, image.width, image.height);
  }

  /// Decodes [bytes] into a [ui.Image] at most [maxDimension] on its longest
  /// side, falling back to Flutter's own codec when the library is
  /// unavailable or refuses the file.
  ///
  /// The decode runs on the calling isolate; on the UI isolate use
  /// [decodeAsync] instead.
  static Future<ui.Image> decode(Uint8List bytes, {int? maxDimension}) async {
    NativeDecode decoded;
    try {
      if (!load())
        return await decodeWithFlutter(bytes, targetWidth: maxDimension);
      decoded = _allocate(bytes, maxDimension: maxDimension);
    } on ImageCodecException {
      // Unsupported by this build: let the engine try.
      return decodeWithFlutter(bytes, targetWidth: maxDimension);
    }
    try {
      return await _upload(decoded.pixels, decoded.width, decoded.height);
    } finally {
      decoded.dispose();
    }
  }

  /// Whether [bytes] are a GIF or APNG this build decodes frame by frame.
  ///
  /// Reads the header only; a PNG needs its `acTL` chunk before the first
  /// `IDAT`, which is what makes an APNG an animation.
  static bool isAnimation(Uint8List bytes) {
    final native = _native;
    if (native == null) return false;
    final source = _source(bytes.length);
    source.asTypedList(bytes.length).setAll(0, bytes);
    return native.animIsAnimated(source, bytes.length) != 0;
  }

  /// Decodes every frame of a GIF/APNG, scaled into the box
  /// `maxWidth` x `maxHeight` (never enlarged).
  ///
  /// Synchronous, like [decodeRgba]: on the UI isolate use
  /// [decodeAnimationAsync].
  static RustAnimation decodeAnimation(
    Uint8List bytes, {
    int? maxWidth,
    int? maxHeight,
  }) {
    final native = _require();
    final source = _source(bytes.length);
    final out = calloc<PliAnimation>();
    try {
      source.asTypedList(bytes.length).setAll(0, bytes);
      final animation = native.animDecode(
        source,
        bytes.length,
        maxWidth ?? 0,
        maxHeight ?? 0,
      );
      if (animation == nullptr) {
        throw ImageCodecException(_error(native, -2));
      }
      try {
        final ref = animation.ref;
        final frames = ref.frames;
        final width = ref.width;
        final height = ref.height;
        if (frames == 0 || ref.data == nullptr) {
          throw const ImageCodecException('animation has no frames');
        }
        // One allocation: `frames` little-endian u32 delays, then the pixels.
        final buffer = ref.data.asTypedList(ref.len);
        final delays = ByteData.sublistView(buffer, 0, frames * 4);
        final frameBytes = ref.stride * height;
        final base = frames * 4;
        return RustAnimation(
          width: width,
          height: height,
          frames: List<AnimationFrame>.generate(frames, (index) {
            final start = base + index * frameBytes;
            return AnimationFrame(
              pixels: Uint8List.fromList(
                Uint8List.sublistView(buffer, start, start + frameBytes),
              ),
              delay: Duration(
                milliseconds: delays.getUint32(index * 4, Endian.little),
              ),
            );
          }, growable: false),
        );
      } finally {
        native.animFree(animation);
      }
    } finally {
      calloc.free(out);
    }
  }

  /// Decodes [bytes] whichever they are: a still picture becomes
  /// [DecodedStill], a GIF/APNG becomes [DecodedAnimation].
  ///
  /// The check is the container's own (a magic number, an `acTL` chunk), so a
  /// still PNG costs one header scan and is decoded by the still path.
  static DecodedImage decodeAny(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) {
    if (isAnimation(bytes)) {
      return DecodedAnimation(
        decodeAnimation(bytes, maxWidth: maxWidth, maxHeight: maxHeight),
      );
    }
    return DecodedStill(
      decodeRgba(
        bytes,
        maxDimension: maxDimension,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      ),
    );
  }

  /// [decodeAny] on a background isolate: the one call an image widget makes,
  /// because only the bytes themselves say whether there is a second frame.
  static Future<DecodedImage> decodeAnyAsync(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) async {
    final decoded = await DecodeWorkers.decodeAny(
      bytes,
      maxDimension: maxDimension,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    return decoded is RustAnimation
        ? DecodedAnimation(decoded)
        : DecodedStill(decoded as RgbaImage);
  }

  /// [decodeAny] where an animation comes back as a [RustAnimationHandle].
  ///
  /// Use this on the UI isolate: the frames never enter the Dart heap, the
  /// picture is read one frame at a time through the handle, and
  /// `ImageCache`'s byte budget is not misled by frames it cannot see. A still
  /// picture comes back as an [RgbaImage], ready to upload.
  static Future<Object> decodeAnyHandleAsync(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) => DecodeWorkers.decodeAnyToHandle(
    bytes,
    maxDimension: maxDimension,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );

  /// [decodeAnimation] on a background isolate; nothing but the engine upload
  /// then touches the calling isolate.
  static Future<RustAnimation> decodeAnimationAsync(
    Uint8List bytes, {
    int? maxWidth,
    int? maxHeight,
  }) => DecodeWorkers.decodeAnimation(
    bytes,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );

  /// Flutter's own decoder (Skia): the baseline the benchmark compares to.
  static Future<ui.Image> decodeWithFlutter(
    Uint8List bytes, {
    int? targetWidth,
    int? targetHeight,
  }) async {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: targetWidth,
      targetHeight: targetHeight,
    );
    final frame = await codec.getNextFrame();
    return frame.image;
  }

  /// Decodes into native memory, released by [NativeDecode.dispose].
  static NativeDecode _allocate(
    Uint8List bytes, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) {
    final native = _require();
    final source = _source(bytes.length);
    final info = calloc<PliImageInfo>();
    try {
      source.asTypedList(bytes.length).setAll(0, bytes);
      final probed = native.probe(source, bytes.length, info);
      if (probed != 0) throw ImageCodecException(_error(native, probed));
      final (width, height) = _fit(
        info.ref.width,
        info.ref.height,
        maxDimension: maxDimension,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
      final target = _buffer(width * height * 4);
      final result = native.decodeInto(
        source,
        bytes.length,
        target,
        width * height * 4,
        width > height ? width : height,
        info,
      );
      if (result != 0) throw ImageCodecException(_error(native, result));
      final decodedWidth = info.ref.width;
      final decodedHeight = info.ref.height;
      final pixels = target.asTypedList(decodedWidth * decodedHeight * 4);
      return NativeDecode(
        pixels: pixels,
        width: decodedWidth,
        height: decodedHeight,
        onDispose: () => calloc.free(info),
      );
    } on Object {
      calloc.free(info);
      rethrow;
    }
  }

  /// The shared input buffer: the encoded bytes are still copied in, but the
  /// pages are already mapped, so a grid of covers does not page in megabytes
  /// of source on every decode.
  static Pointer<Uint8> _source(int size) {
    final pooled = _pooledSource;
    if (pooled != null && _pooledSourceLength >= size) return pooled;
    if (pooled != null) calloc.free(pooled);
    final grown = calloc<Uint8>(size);
    _pooledSource = grown;
    _pooledSourceLength = size;
    return grown;
  }

  /// The shared output buffer, grown to [size] bytes once and reused.
  static Pointer<Uint8> _buffer(int size) {
    final pooled = _pooled;
    if (pooled != null && _pooledLength >= size) return pooled;
    if (pooled != null) calloc.free(pooled);
    final grown = calloc<Uint8>(size);
    _pooled = grown;
    _pooledLength = size;
    return grown;
  }

  /// Uploads decoded pixels to the engine (`ui.ImageDescriptor.raw`): one
  /// copy, the engine's, no re-decode. What [decodeRgba] callers want after
  /// they are done inspecting the bytes.
  static Future<ui.Image> image(RgbaImage pixels) =>
      _upload(pixels.pixels, pixels.width, pixels.height);

  /// Uploads RGBA8 to the engine through [ui.ImageDescriptor.raw]: one copy,
  /// the engine's, and no PNG/JPEG re-decode.
  static Future<ui.Image> _upload(
    Uint8List pixels,
    int width,
    int height,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    // The descriptor owns the buffer, and the codec owns a reference to the
    // descriptor's data rather than to the descriptor: both are handed back
    // here. Without the codec dispose, playing a 24-frame emote left 24 codecs
    // (and their native copies) waiting for a GC pass, every loop.
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        final frame = await codec.getNextFrame();
        return frame.image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  }

  static PliNative _require() {
    final native = _native;
    if (native != null) return native;
    if (load()) return _native!;
    throw ImageCodecException(
      'native library not loaded: ${_loadError ?? 'unknown error'}',
    );
  }

  static String _error(PliNative native, int code) {
    final pointer = native.lastError();
    final message = pointer.address == 0
        ? ''
        : pointer.cast<Utf8>().toDartString();
    return message.isEmpty ? 'decode failed ($code)' : '$message ($code)';
  }

  /// The size [decode] produces for a [width] x [height] picture inside the
  /// box `maxWidth` x `maxHeight` (`maxDimension` is the same box on both
  /// sides). Never upscales.
  ///
  /// This is Flutter's [ResizeImage] semantics, which the app's image widgets
  /// pass down; a `memCacheHeight` alone must not shrink the width.
  static (int, int) fitInto(
    int width,
    int height, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) {
    final boxWidth = maxWidth ?? maxDimension;
    final boxHeight = maxHeight ?? maxDimension;
    var scale = 1.0;
    if (boxWidth != null && boxWidth > 0 && width > boxWidth) {
      scale = boxWidth / width;
    }
    if (boxHeight != null && boxHeight > 0 && height * scale > boxHeight) {
      scale = boxHeight / height;
    }
    if (scale >= 1.0) return (width, height);
    return (
      (width * scale).round().clamp(1, width),
      (height * scale).round().clamp(1, height),
    );
  }

  /// The same rounding the Rust side applies, so the buffer always fits.
  static (int, int) _fit(
    int width,
    int height, {
    int? maxDimension,
    int? maxWidth,
    int? maxHeight,
  }) => fitInto(
    width,
    height,
    maxDimension: maxDimension,
    maxWidth: maxWidth,
    maxHeight: maxHeight,
  );

  /// Binds the code asset `hook/build.dart` registered, or a library file.
  ///
  /// Order: explicit [path], `LIVE_IMAGE_CODEC_LIB`, the Native Assets code
  /// asset, then the file `tools/build_native.sh` leaves behind (and the
  /// process itself, where the library is linked in).
  static (PliNative, String?) _open(String? path) {
    if (path != null && path.isNotEmpty) {
      return (PliNative.open(DynamicLibrary.open(path)), path);
    }
    final fromEnvironment = Platform.environment['LIVE_IMAGE_CODEC_LIB'];
    if (fromEnvironment != null && fromEnvironment.isNotEmpty) {
      final opened = DynamicLibrary.open(fromEnvironment);
      return (PliNative.open(opened), fromEnvironment);
    }
    // Native Assets: the hook compiled `rust/` and the symbols are resolvable
    // without a path. A missing asset throws on first use, so probe it once.
    try {
      final native = PliNative();
      native.version();
      return (native, null);
    } on Object {
      // No hook ran (plain `dart test`, an unsupported host): fall through.
    }
    if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
      for (final candidate in _developmentPaths()) {
        if (File(candidate).existsSync()) {
          return (PliNative.open(DynamicLibrary.open(candidate)), candidate);
        }
      }
    }
    if (Platform.isIOS || Platform.isMacOS) {
      return (PliNative.open(DynamicLibrary.process()), null);
    }
    return (PliNative.open(DynamicLibrary.open(_libraryName())), null);
  }

  static String _libraryName() => Platform.isWindows
      ? 'live_image_codec.dll'
      : Platform.isMacOS
      ? 'liblive_image_codec.dylib'
      : 'liblive_image_codec.so';

  /// Where the library can be on disk: the packaged bundle first (a release
  /// build without the Native Assets manifest — `bundle/lib/`, which is what
  /// the executable's `$ORIGIN/lib` RPATH covers — and the bundle root), then
  /// `tools/build_native.sh`'s output, walking up from the current directory
  /// and from the test runner.
  static Iterable<String> _developmentPaths() sync* {
    final name = _libraryName();
    final executable = File(Platform.resolvedExecutable).parent.path;
    yield '$executable/$name';
    yield '$executable/lib/$name';
    yield '$executable/../lib/$name';
    final roots = <String>{Directory.current.path, executable};
    for (final root in roots) {
      var directory = Directory(root);
      for (var depth = 0; depth < 6; depth++) {
        yield '${directory.path}/rust/target/release/$name';
        yield '${directory.path}/packages/live_image_codec/rust/target/release/$name';
        yield '${directory.path}/native/${_abi()}/$name';
        final parent = directory.parent;
        if (parent.path == directory.path) break;
        directory = parent;
      }
    }
  }

  static String _abi() {
    final version = Platform.version;
    final arch = version.contains('arm64') || version.contains('aarch64')
        ? 'arm64'
        : 'x64';
    final os = Platform.isMacOS
        ? 'macos'
        : Platform.isWindows
        ? 'windows'
        : 'linux';
    return '$os-$arch';
  }
}
