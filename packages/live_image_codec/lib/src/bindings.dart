import 'dart:ffi';

/// Geometry of a decoded picture, mirroring the Rust `PliImageInfo`.
final class PliImageInfo extends Struct {
  /// Creates the struct (FFI allocates it).
  external factory PliImageInfo();

  /// Width in pixels.
  @Uint32()
  external int width;

  /// Height in pixels.
  @Uint32()
  external int height;

  /// Bytes per row.
  @Uint32()
  external int stride;

  /// Pixel layout (`0` = RGBA8).
  @Uint32()
  external int format;
}

/// One decoded animation, mirroring the Rust `PliAnimation`.
final class PliAnimation extends Struct {
  /// Creates the struct (FFI allocates it).
  external factory PliAnimation();

  /// Delays (`frames` × `u32`, little-endian) followed by the frame pixels.
  external Pointer<Uint8> data;

  /// Length of [data] in bytes.
  @IntPtr()
  external int len;

  /// Number of frames in [data].
  @Uint32()
  external int frames;

  /// Width of one frame in pixels.
  @Uint32()
  external int width;

  /// Height of one frame in pixels.
  @Uint32()
  external int height;

  /// Bytes per row of one frame.
  @Uint32()
  external int stride;
}

/// Geometry of an animation held open by `pli_anim_open`, mirroring the Rust
/// `PliAnimInfo`.
final class PliAnimInfo extends Struct {
  /// Creates the struct (FFI allocates it).
  external factory PliAnimInfo();

  /// Number of frames.
  @Uint32()
  external int frames;

  /// Width of one frame in pixels.
  @Uint32()
  external int width;

  /// Height of one frame in pixels.
  @Uint32()
  external int height;

  /// Bytes per row of one frame.
  @Uint32()
  external int stride;
}

/// `int pli_probe(const uint8_t*, size_t, PliImageInfo*)`.
typedef ProbeNative = Int32 Function(
  Pointer<Uint8>,
  IntPtr,
  Pointer<PliImageInfo>,
);

/// The Dart view of [ProbeNative].
typedef ProbeDart = int Function(Pointer<Uint8>, int, Pointer<PliImageInfo>);

/// `int pli_decode_into(const uint8_t*, size_t, uint8_t*, size_t, uint32_t,
/// PliImageInfo*)`.
typedef DecodeIntoNative = Int32 Function(
  Pointer<Uint8>,
  IntPtr,
  Pointer<Uint8>,
  IntPtr,
  Uint32,
  Pointer<PliImageInfo>,
);

/// The Dart view of [DecodeIntoNative].
typedef DecodeIntoDart = int Function(
  Pointer<Uint8>,
  int,
  Pointer<Uint8>,
  int,
  int,
  Pointer<PliImageInfo>,
);

/// `const char* f(void)` — the error and version getters.
typedef CharGetterNative = Pointer<Char> Function();

/// The Dart view of [CharGetterNative].
typedef CharGetterDart = Pointer<Char> Function();

/// `uint32_t pli_threads(void)`.
typedef ThreadsNative = Uint32 Function();

/// The Dart view of [ThreadsNative].
typedef ThreadsDart = int Function();

/// `int pli_set_threads(uint32_t)`.
typedef SetThreadsNative = Int32 Function(Uint32);

/// The Dart view of [SetThreadsNative].
typedef SetThreadsDart = int Function(int);

/// The asset id: `package:<package>/<name>`, the [CodeAsset] id that
/// `hook/build.dart` registers for the crate.
const String _assetId = 'package:live_image_codec/live_image_codec';

@Native<Int32 Function(Pointer<Uint8>, IntPtr, Pointer<PliImageInfo>)>(
  symbol: 'pli_probe',
  assetId: _assetId,
)
external int _probe(Pointer<Uint8> data, int length, Pointer<PliImageInfo> out);

@Native<
  Int32 Function(
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
    Uint32,
    Pointer<PliImageInfo>,
  )
>(symbol: 'pli_decode_into', assetId: _assetId)
external int _decodeInto(
  Pointer<Uint8> data,
  int length,
  Pointer<Uint8> destination,
  int capacity,
  int maxDimension,
  Pointer<PliImageInfo> out,
);

@Native<Int32 Function(Pointer<Uint8>, IntPtr)>(
  symbol: 'pli_anim_is_animated',
  assetId: _assetId,
)
external int _animIsAnimated(Pointer<Uint8> data, int length);

@Native<Pointer<PliAnimation> Function(Pointer<Uint8>, IntPtr, Uint32, Uint32)>(
  symbol: 'pli_anim_decode',
  assetId: _assetId,
)
external Pointer<PliAnimation> _animDecode(
  Pointer<Uint8> data,
  int length,
  int maxWidth,
  int maxHeight,
);

@Native<Void Function(Pointer<PliAnimation>)>(
  symbol: 'pli_anim_free',
  assetId: _assetId,
)
external void _animFree(Pointer<PliAnimation> animation);

@Native<Uint64 Function(Pointer<Uint8>, IntPtr, Uint32, Uint32)>(
  symbol: 'pli_anim_open',
  assetId: _assetId,
)
external int _animOpen(
  Pointer<Uint8> data,
  int length,
  int maxWidth,
  int maxHeight,
);

@Native<Int32 Function(Uint64, Pointer<PliAnimInfo>)>(
  symbol: 'pli_anim_info',
  assetId: _assetId,
)
external int _animInfo(int handle, Pointer<PliAnimInfo> out);

@Native<Int32 Function(Uint64, Uint32)>(
  symbol: 'pli_anim_delay_ms',
  assetId: _assetId,
)
external int _animDelayMs(int handle, int index);

@Native<Int32 Function(Uint64, Uint32, Pointer<Uint8>, IntPtr)>(
  symbol: 'pli_anim_frame_into',
  assetId: _assetId,
)
external int _animFrameInto(
  int handle,
  int index,
  Pointer<Uint8> destination,
  int capacity,
);

@Native<Void Function(Uint64)>(symbol: 'pli_anim_close', assetId: _assetId)
external void _animClose(int handle);

@Native<Pointer<Char> Function()>(symbol: 'pli_last_error', assetId: _assetId)
external Pointer<Char> _lastError();

@Native<Pointer<Char> Function()>(symbol: 'pli_version', assetId: _assetId)
external Pointer<Char> _version();

@Native<Uint32 Function()>(symbol: 'pli_threads', assetId: _assetId)
external int _threads();

@Native<Int32 Function(Uint32)>(symbol: 'pli_set_threads', assetId: _assetId)
external int _setThreads(int threads);

/// `int pli_anim_is_animated(const uint8_t*, size_t)`.
typedef AnimIsAnimatedNative = Int32 Function(Pointer<Uint8>, IntPtr);

/// The Dart view of [AnimIsAnimatedNative].
typedef AnimIsAnimatedDart = int Function(Pointer<Uint8>, int);

/// `PliAnimation* pli_anim_decode(const uint8_t*, size_t, uint32_t, uint32_t)`.
typedef AnimDecodeNative = Pointer<PliAnimation> Function(
  Pointer<Uint8>,
  IntPtr,
  Uint32,
  Uint32,
);

/// The Dart view of [AnimDecodeNative].
typedef AnimDecodeDart = Pointer<PliAnimation> Function(
  Pointer<Uint8>,
  int,
  int,
  int,
);

/// `void pli_anim_free(PliAnimation*)`.
typedef AnimFreeNative = Void Function(Pointer<PliAnimation>);

/// The Dart view of [AnimFreeNative].
typedef AnimFreeDart = void Function(Pointer<PliAnimation>);

/// `uint64_t pli_anim_open(const uint8_t*, size_t, uint32_t, uint32_t)`.
typedef AnimOpenNative = Uint64 Function(
  Pointer<Uint8>,
  IntPtr,
  Uint32,
  Uint32,
);

/// The Dart view of [AnimOpenNative].
typedef AnimOpenDart = int Function(Pointer<Uint8>, int, int, int);

/// `int pli_anim_info(uint64_t, PliAnimInfo*)`.
typedef AnimInfoNative = Int32 Function(Uint64, Pointer<PliAnimInfo>);

/// The Dart view of [AnimInfoNative].
typedef AnimInfoDart = int Function(int, Pointer<PliAnimInfo>);

/// `int pli_anim_delay_ms(uint64_t, uint32_t)`.
typedef AnimDelayMsNative = Int32 Function(Uint64, Uint32);

/// The Dart view of [AnimDelayMsNative].
typedef AnimDelayMsDart = int Function(int, int);

/// `int pli_anim_frame_into(uint64_t, uint32_t, uint8_t*, size_t)`.
typedef AnimFrameIntoNative = Int32 Function(
  Uint64,
  Uint32,
  Pointer<Uint8>,
  IntPtr,
);

/// The Dart view of [AnimFrameIntoNative].
typedef AnimFrameIntoDart = int Function(int, int, Pointer<Uint8>, int);

/// `void pli_anim_close(uint64_t)`.
typedef AnimCloseNative = Void Function(Uint64);

/// The Dart view of [AnimCloseNative].
typedef AnimCloseDart = void Function(int);

/// Binds the symbols of an opened library.
PliNative _bind(DynamicLibrary library) => PliNative._(
  library: library,
  probe: library.lookupFunction<ProbeNative, ProbeDart>('pli_probe'),
  decodeInto: library.lookupFunction<DecodeIntoNative, DecodeIntoDart>(
    'pli_decode_into',
  ),
  lastError: library.lookupFunction<CharGetterNative, CharGetterDart>(
    'pli_last_error',
  ),
  version: library.lookupFunction<CharGetterNative, CharGetterDart>(
    'pli_version',
  ),
  threads: library.lookupFunction<ThreadsNative, ThreadsDart>('pli_threads'),
  setThreads: library.lookupFunction<SetThreadsNative, SetThreadsDart>(
    'pli_set_threads',
  ),
  animIsAnimated: library
      .lookupFunction<AnimIsAnimatedNative, AnimIsAnimatedDart>(
        'pli_anim_is_animated',
      ),
  animDecode: library.lookupFunction<AnimDecodeNative, AnimDecodeDart>(
    'pli_anim_decode',
  ),
  animFree: library.lookupFunction<AnimFreeNative, AnimFreeDart>(
    'pli_anim_free',
  ),
  animOpen: library.lookupFunction<AnimOpenNative, AnimOpenDart>(
    'pli_anim_open',
  ),
  animInfo: library.lookupFunction<AnimInfoNative, AnimInfoDart>(
    'pli_anim_info',
  ),
  animDelayMs: library.lookupFunction<AnimDelayMsNative, AnimDelayMsDart>(
    'pli_anim_delay_ms',
  ),
  animFrameInto: library.lookupFunction<AnimFrameIntoNative, AnimFrameIntoDart>(
    'pli_anim_frame_into',
  ),
  animClose: library.lookupFunction<AnimCloseNative, AnimCloseDart>(
    'pli_anim_close',
  ),
);

/// The C entry points of `live_image_codec`.
///
/// The library is decode-only: [probe] reads a header and [decodeInto] writes
/// RGBA8. Nothing here produces an encoded file.
///
/// Two ways in: [PliNative.new] resolves the symbols through the Native Assets
/// code asset that `hook/build.dart` registers (no file path, no build step to
/// remember), and [PliNative.open] takes an explicitly opened library — a
/// packaged desktop build, a cross-compiled artifact, `LIVE_IMAGE_CODEC_LIB`.
final class PliNative {
  /// Binds through the Native Assets code asset.
  PliNative()
    : library = null,
      probe = _probe,
      decodeInto = _decodeInto,
      lastError = _lastError,
      version = _version,
      threads = _threads,
      setThreads = _setThreads,
      animIsAnimated = _animIsAnimated,
      animDecode = _animDecode,
      animFree = _animFree,
      animOpen = _animOpen,
      animInfo = _animInfo,
      animDelayMs = _animDelayMs,
      animFrameInto = _animFrameInto,
      animClose = _animClose;

  /// Binds an explicitly opened library.
  factory PliNative.open(DynamicLibrary opened) => _bind(opened);

  const PliNative._({
    required this.library,
    required this.probe,
    required this.decodeInto,
    required this.lastError,
    required this.version,
    required this.threads,
    required this.setThreads,
    required this.animIsAnimated,
    required this.animDecode,
    required this.animFree,
    required this.animOpen,
    required this.animInfo,
    required this.animDelayMs,
    required this.animFrameInto,
    required this.animClose,
  });

  /// The opened library, or `null` when bound through Native Assets.
  final DynamicLibrary? library;

  /// Reads the size from the header only.
  final ProbeDart probe;

  /// Decodes into a caller-owned RGBA8 buffer.
  final DecodeIntoDart decodeInto;

  /// Last error of this thread.
  final CharGetterDart lastError;

  /// Build marker.
  final CharGetterDart version;

  /// Worker count.
  final ThreadsDart threads;

  /// Sets the worker count (`0` keeps the machine's own).
  final SetThreadsDart setThreads;

  /// Whether the bytes are a GIF/APNG this build decodes.
  final AnimIsAnimatedDart animIsAnimated;

  /// Decodes every frame of a GIF/APNG.
  final AnimDecodeDart animDecode;

  /// Frees a [PliAnimation].
  final AnimFreeDart animFree;

  /// Decodes every frame of an animation and keeps it behind a handle.
  final AnimOpenDart animOpen;

  /// Geometry of an open animation.
  final AnimInfoDart animInfo;

  /// Delay that follows the frame at an index.
  final AnimDelayMsDart animDelayMs;

  /// Copies one frame of an open animation into a buffer.
  final AnimFrameIntoDart animFrameInto;

  /// Drops an open animation.
  final AnimCloseDart animClose;
}
