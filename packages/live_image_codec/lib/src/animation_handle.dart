import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:live_image_codec/src/bindings.dart';
import 'package:live_image_codec/src/decoder.dart';
import 'package:live_image_codec/src/workers.dart';

/// An animated picture the native side holds, lent out one frame at a time.
///
/// [RustImageDecoder.decodeAnimation] hands back every frame as a
/// [Uint8List] on the Dart heap. For a 24-frame 480×270 emote that is 12 MiB
/// per picture, and Flutter's [ImageCache] cannot see any of it: the cache
/// accounts for the first `ui.Image` it was given and never learns about the
/// frames that followed, so a scrolling wall of animations grows the heap with
/// nothing evicting it.
///
/// A handle keeps the decoded sequence in Rust instead. Dart asks for the
/// frame it is about to show, copies it into one reused buffer, and uploads.
/// Resident pixels are then bounded by the decoder (`MAX_HELD_BYTES`, 96 MiB)
/// and by how many handles are open — not by how long the user scrolled.
///
/// The handle must be [close]d. Dropping the last reference also closes it
/// through a [Finalizer], but that waits for a GC pass; a widget that stops
/// showing the picture should close it right away.
final class RustAnimationHandle {
  RustAnimationHandle._(
    this._native,
    this._handle, {
    required this.frameCount,
    required this.width,
    required this.height,
  }) {
    _finalizer.attach(this, _Closer(_native, _handle), detach: this);
  }

  static final Finalizer<_Closer> _finalizer = Finalizer<_Closer>(
    _Closer.close,
  );

  final PliNative _native;
  final int _handle;
  Pointer<Uint8>? _scratch;
  int _scratchBytes = 0;

  /// How many frames the picture has.
  final int frameCount;

  /// Width of every frame in pixels.
  final int width;

  /// Height of every frame in pixels.
  final int height;

  /// Bytes per row of one frame (`width * 4`).
  int get stride => width * 4;

  /// Bytes of one frame (`stride * height`).
  int get frameBytes => stride * height;

  /// Whether there is more than one frame to show.
  bool get isAnimated => frameCount > 1;

  /// Decodes every frame of a GIF/APNG/WebP and keeps it behind a handle.
  ///
  /// Returns `null` when the bytes are not an animation this build decodes, or
  /// when the decoder's held-bytes ceiling is already reached — the caller then
  /// falls back to [RustImageDecoder.decodeAnimation].
  ///
  /// Synchronous: on the UI isolate use [openAsync].
  static RustAnimationHandle? open(
    Uint8List bytes, {
    int? maxWidth,
    int? maxHeight,
  }) {
    final opened = openAnimationRaw(
      bytes,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    if (opened == null) return null;
    return RustAnimationHandle._(
      RustImageDecoder.native!,
      opened.handle,
      frameCount: opened.frames,
      width: opened.width,
      height: opened.height,
    );
  }

  /// [open] on a background isolate, so a 24-frame decode does not hold the
  /// calling isolate for its ~30 ms.
  ///
  /// The frames live in the native library's heap, which every isolate shares,
  /// so a handle opened on a worker is usable here.
  static Future<RustAnimationHandle?> openAsync(
    Uint8List bytes, {
    int? maxWidth,
    int? maxHeight,
  }) async {
    final opened = await DecodeWorkers.openAnimation(
      bytes,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
    );
    if (opened == null) {
      // No worker could be started (a test, a sandboxed host): decode here.
      return open(bytes, maxWidth: maxWidth, maxHeight: maxHeight);
    }
    final native = RustImageDecoder.native;
    if (native == null) {
      return null;
    }
    return RustAnimationHandle._(
      native,
      opened.handle,
      frameCount: opened.frames,
      width: opened.width,
      height: opened.height,
    );
  }

  /// How long frame [index] stays on screen.
  Duration delay(int index) {
    final milliseconds = _native.animDelayMs(_handle, index);
    if (milliseconds < 0) throw StateError('frame $index is out of range');
    return Duration(milliseconds: milliseconds);
  }

  /// Copies frame [index] into [destination], which must hold [frameBytes].
  ///
  /// No allocation: one native scratch buffer is kept per handle and reused,
  /// so playing a sequence does not fault in fresh pages per frame.
  void frameInto(int index, Uint8List destination) {
    if (destination.length < frameBytes) {
      throw ArgumentError.value(
        destination.length,
        'destination',
        'needs $frameBytes bytes',
      );
    }
    final scratch = _scratchFor(frameBytes);
    final status = _native.animFrameInto(_handle, index, scratch, frameBytes);
    if (status != 0) {
      throw ImageCodecException(_error(_native, status));
    }
    destination.setAll(0, scratch.asTypedList(frameBytes));
  }

  Pointer<Uint8> _scratchFor(int bytes) {
    final kept = _scratch;
    if (kept != null && _scratchBytes >= bytes) return kept;
    if (kept != null) calloc.free(kept);
    final fresh = calloc<Uint8>(bytes);
    _scratch = fresh;
    _scratchBytes = bytes;
    return fresh;
  }

  void _releaseScratch() {
    final kept = _scratch;
    _scratch = null;
    _scratchBytes = 0;
    if (kept != null) calloc.free(kept);
  }

  /// Frame [index] as a fresh [Uint8List]; refuses to reuse memory, so prefer
  /// [frameInto] where the caller can hold a buffer.
  Uint8List frame(int index) {
    final pixels = Uint8List(frameBytes);
    frameInto(index, pixels);
    return pixels;
  }

  /// Drops the frames. Idempotent, so a [Finalizer] and an explicit call can
  /// both happen, and so can two callers that each believe they own it.
  void close() {
    if (_closed) return;
    _closed = true;
    _finalizer.detach(this);
    _releaseScratch();
    _native.animClose(_handle);
  }

  bool _closed = false;
}

/// Opens an animation without wrapping it, for a worker that only forwards the
/// handle: geometry is read here, on the isolate that did the decode.
///
/// Returns `null` when the bytes are not an animation or the decoder's
/// held-bytes ceiling is reached.
OpenedAnimation? openAnimationRaw(
  Uint8List bytes, {
  int? maxWidth,
  int? maxHeight,
}) {
  final native = RustImageDecoder.native;
  if (native == null) return null;
  final source = calloc<Uint8>(bytes.length);
  final info = calloc<PliAnimInfo>();
  try {
    source.asTypedList(bytes.length).setAll(0, bytes);
    final handle = native.animOpen(
      source,
      bytes.length,
      maxWidth ?? 0,
      maxHeight ?? 0,
    );
    if (handle == 0) return null;
    if (native.animInfo(handle, info) != 0) {
      native.animClose(handle);
      return null;
    }
    final ref = info.ref;
    return OpenedAnimation(
      handle: handle,
      frames: ref.frames,
      width: ref.width,
      height: ref.height,
    );
  } finally {
    calloc.free(source);
    calloc.free(info);
  }
}

/// Handed to the [Finalizer] so it can close without the object.
final class _Closer {
  const _Closer(this._native, this._handle);

  final PliNative _native;
  final int _handle;

  static void close(_Closer closer) => closer._native.animClose(closer._handle);
}

String _error(PliNative native, int status) {
  final pointer = native.lastError();
  if (pointer.address == 0) return 'decode failed ($status)';
  final message = pointer.cast<Utf8>().toDartString();
  return message.isEmpty ? 'decode failed ($status)' : message;
}

/// An animation opened on a worker: handle plus geometry.
final class OpenedAnimation {
  /// Wraps the result of a worker job.
  const OpenedAnimation({
    required this.handle,
    required this.frames,
    required this.width,
    required this.height,
  });

  /// The native handle, valid until closed.
  final int handle;

  /// Number of frames.
  final int frames;

  /// Width of one frame in pixels.
  final int width;

  /// Height of one frame in pixels.
  final int height;

  /// Takes ownership of the handle, so the caller can read frames from it.
  RustAnimationHandle toHandle() => RustAnimationHandle._(
    RustImageDecoder.native!,
    handle,
    frameCount: frames,
    width: width,
    height: height,
  );
}
