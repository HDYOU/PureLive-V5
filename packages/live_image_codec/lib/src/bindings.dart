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

@Native<Pointer<Char> Function()>(symbol: 'pli_last_error', assetId: _assetId)
external Pointer<Char> _lastError();

@Native<Pointer<Char> Function()>(symbol: 'pli_version', assetId: _assetId)
external Pointer<Char> _version();

@Native<Uint32 Function()>(symbol: 'pli_threads', assetId: _assetId)
external int _threads();

@Native<Int32 Function(Uint32)>(symbol: 'pli_set_threads', assetId: _assetId)
external int _setThreads(int threads);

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
      setThreads = _setThreads;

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
}
