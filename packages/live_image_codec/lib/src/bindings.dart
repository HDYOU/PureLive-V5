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

/// The C entry points of `live_image_codec`.
///
/// The library is decode-only: `pli_probe`, `pli_decode_into` and
/// `pli_decode_alloc` all return RGBA8, never an encoded file.
final class PliNative {
  /// Looks the symbols up in [library].
  PliNative(this.library)
    : probe = library
          .lookupFunction<
            Int32 Function(Pointer<Uint8>, IntPtr, Pointer<PliImageInfo>),
            int Function(Pointer<Uint8>, int, Pointer<PliImageInfo>)
          >('pli_probe'),
      decodeInto = library
          .lookupFunction<
            Int32 Function(
              Pointer<Uint8>,
              IntPtr,
              Pointer<Uint8>,
              IntPtr,
              Uint32,
              Pointer<PliImageInfo>,
            ),
            int Function(
              Pointer<Uint8>,
              int,
              Pointer<Uint8>,
              int,
              int,
              Pointer<PliImageInfo>,
            )
          >('pli_decode_into'),
      lastError = library
          .lookupFunction<Pointer<Char> Function(), Pointer<Char> Function()>(
            'pli_last_error',
          ),
      version = library
          .lookupFunction<Pointer<Char> Function(), Pointer<Char> Function()>(
            'pli_version',
          ),
      threads = library.lookupFunction<Uint32 Function(), int Function()>(
        'pli_threads',
      ),
      setThreads = library
          .lookupFunction<Int32 Function(Uint32), int Function(int)>(
            'pli_set_threads',
          );

  /// The loaded library.
  final DynamicLibrary library;

  /// Reads the size from the header only.
  final int Function(Pointer<Uint8>, int, Pointer<PliImageInfo>) probe;

  /// Decodes into a caller-owned RGBA8 buffer.
  final int Function(
    Pointer<Uint8>,
    int,
    Pointer<Uint8>,
    int,
    int,
    Pointer<PliImageInfo>,
  )
  decodeInto;

  /// Last error of this thread.
  final Pointer<Char> Function() lastError;

  /// Build marker.
  final Pointer<Char> Function() version;

  /// Worker count.
  final int Function() threads;

  /// Sets the worker count (`0` keeps the machine's own).
  final int Function(int) setThreads;
}
