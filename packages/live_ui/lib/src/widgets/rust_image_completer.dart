import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:live_image_codec/live_image_codec.dart';
import 'package:live_ui/src/widgets/animation_clock.dart';
import 'package:live_ui/src/widgets/animation_phase.dart';

/// An [ImageStreamCompleter] that shows a picture the Rust decoder produced,
/// and keeps showing it frame by frame when there is more than one.
///
/// A multi-frame codec cannot be built from decoded pixels: a `ui.Codec` comes
/// either from encoded bytes ([ui.instantiateImageCodec]) or from one raw
/// buffer ([ui.ImageDescriptor.raw], which yields exactly one frame). So the
/// frames that arrive already decoded have no codec to drive them and this
/// class schedules them itself.
///
/// Timing comes from the container. GIF delays are 1/100 s, and the decoder
/// has already clamped both "0" (browsers read it as "as fast as sensible")
/// and anything beyond a second; nothing is re-timed here.
///
/// Four things keep a grid of twenty animations from fighting itself:
///
/// * uploads start on the shared [AnimationClock]'s VSync, at most
///   [AnimationClock.maxUploads] at a time, instead of on twenty private
///   timers;
/// * the next frame is uploaded while the current one is on screen, so a
///   deadline publishes a ready picture instead of waiting for an upload;
/// * nothing is uploaded while nothing is listening, and the prefetched frame
///   is dropped when the last listener leaves — a picture that scrolled away
///   should not hold a `ui.Image`;
/// * the position is remembered by `phaseKey`, so a rebuild that swaps the
///   completer (`ImageProvider` equality includes the decode box) resumes
///   instead of restarting at frame 0.
///
/// Frames are read from wherever the decoder left them: a
/// [RustAnimationHandle] keeps them in Rust and is asked for one frame at a
/// time ([_HandleSource]), a [DecodedAnimation] brings them along on the Dart
/// heap ([_HeapSource]). The handle is what `ImageCache` cannot account for
/// — it charges the first `ui.Image` and never learns about the frames behind
/// it — so production goes through
/// [RustImageDecoder.decodeAnyHandleAsync] and a grid of emoji costs the
/// decoder's own ceiling instead of an unbounded heap.
///
/// Turns decoded RGBA8 into a `ui.Image`: [RustImageDecoder.image] in
/// production, a stub in tests that must not load the native library.
typedef RgbaUploader = Future<ui.Image> Function(RgbaImage pixels);

/// Shows one decoded picture, animating it when it has several frames.
final class RustImageCompleter extends ImageStreamCompleter implements AnimationTicker {
  /// Starts a completer for one decode.
  ///
  /// The future resolves to either a `ui.Image` (a still picture, uploaded
  /// already) or a [DecodedAnimation], whose frames are uploaded one at a time
  /// as they are shown. [upload] overrides [RustImageDecoder.image], which is
  /// what tests use to keep the native library out of the way; [clock],
  /// [phases] and [phaseKey] are likewise for tests and for the provider.
  new(
    this._decoded, {
    required this.scale,
    this.phaseKey,
    this.informationCollector,
    RgbaUploader? upload,
    AnimationClock? clock,
    AnimationPhaseRegistry? phases,
  }) : _upload = upload ?? RustImageDecoder.image,
       _clock = clock ?? AnimationClock.instance,
       _phases = phases ?? AnimationPhaseRegistry.instance {
    unawaited(_load());
  }

  /// Passed to [reportError], so a failure names the widget that wanted it.
  final InformationCollector? informationCollector;

  /// Identity of the source, so a rebuilt completer resumes where this one
  /// stopped; `null` keeps the position to this instance.
  final String? phaseKey;

  final RgbaUploader _upload;
  final AnimationClock _clock;
  final AnimationPhaseRegistry _phases;

  /// Scale of the picture, as [ImageInfo.scale].
  final double scale;

  final Future<Object> _decoded;

  /// Frames of an animation, `null` while it is a still picture.
  _AnimationSource? _frames;

  /// Index of the frame currently displayed.
  int _index = 0;

  /// Timer for the current frame's delay; `null` while paused.
  Timer? _deadline;

  /// Whether a frame has been published at least once.
  bool _published = false;

  /// The next frame, already uploaded and waiting for its deadline.
  ui.Image? _ready;
  int _readyIndex = -1;

  /// The same, while the upload is still running, so a deadline that arrives
  /// early can wait for it instead of uploading the frame a second time.
  Future<ui.Image>? _prefetching;
  int _prefetchIndex = -1;

  /// Set when [render] took the in-flight prefetch for itself, so the prefetch
  /// must not keep it as "the next frame" as well.
  bool _prefetchClaimed = false;

  /// Set once the stream itself is gone: nothing may publish afterwards.
  bool _closed = false;

  /// Test-only: animation sources taken over and given back.
  ///
  /// A handle whose source is never disposed is 12 MiB of native memory held
  /// until the library's ceiling is full, which is exactly the leak this pair
  /// is meant to catch: every path that takes a source must give it back.
  @visibleForTesting
  static int debugSourcesOpened = 0;

  /// Test-only counterpart of [debugSourcesOpened].
  @visibleForTesting
  static int debugSourcesClosed = 0;

  Future<void> _load() async {
    try {
      final decoded = await _decoded;
      if (decoded is ui.Image) {
        if (_closed) {
          decoded.dispose();
          return;
        }
        setImage(ImageInfo(image: decoded, scale: scale));
        return;
      }
      final source = _sourceFor(decoded);
      // The stream may have gone away while this decode was still in flight — a
      // tile that scrolled off releases its listener before the bytes arrive.
      // Frames attached after that are never closed: `onDisposed` already ran,
      // so the handle would hold its native frames for the whole session.
      if (_closed) {
        _disposeSource(source);
        return;
      }
      if (!source.isAnimated) {
        // A one-frame GIF: upload it like a still rather than arming a timer
        // that would only ever show the same pixels again.
        final ui.Image image;
        try {
          image = await _upload(source.rgbaAt(0));
        } finally {
          // Also when the upload throws: the frames are of no use afterwards.
          _disposeSource(source);
        }
        if (_closed) {
          image.dispose();
          return;
        }
        setImage(ImageInfo(image: image, scale: scale));
        return;
      }
      _frames = source;
      final key = phaseKey;
      if (key != null) {
        final resume = _phases.resume(key);
        if (resume != null) _index = resume % source.frameCount;
      }
      if (hasListeners) _clock.request(this);
    } on Object catch (error, stack) {
      if (_closed) return;
      reportError(
        context: ErrorDescription('while decoding a picture with Rust'),
        exception: error,
        stack: stack,
        informationCollector: informationCollector,
      );
    }
  }

  /// Uploads frame [_index] and publishes it, then arms its delay.
  ///
  /// Called by the clock with an upload slot already reserved; a prefetched
  /// frame makes the whole call one engine upload away from synchronous.
  @override
  Future<void> render() async {
    final frames = _frames;
    if (_closed || frames == null) return;
    final wanted = _index;
    try {
      final image = await _takeReady(wanted);
      if (_closed) {
        image.dispose();
        return;
      }
      setImage(ImageInfo(image: image, scale: scale));
      _published = true;
      _rememberPhase();
      _armDelay(frames.delay(wanted));
      unawaited(_prefetch());
    } on Object catch (error, stack) {
      if (_closed) return;
      reportError(
        context: ErrorDescription('while uploading a frame decoded with Rust'),
        exception: error,
        stack: stack,
        informationCollector: informationCollector,
      );
    }
  }

  /// The uploaded picture for frame [index]: the prefetched one when it is
  /// there, the one still uploading, or a fresh upload.
  Future<ui.Image> _takeReady(int index) async {
    if (_readyIndex == index && _ready != null) {
      final ready = _ready!;
      _ready = null;
      _readyIndex = -1;
      return ready;
    }
    if (_prefetchIndex == index && _prefetching != null) {
      // The deadline came before the upload finished: wait for it rather than
      // uploading the same frame twice, and tell the prefetch it was used.
      _prefetchClaimed = true;
      return await _prefetching!;
    }
    return await _upload(_pixelsOf(index));
  }

  /// Uploads frame `_index + 1` ahead of its deadline, if a slot is free.
  ///
  /// Without a free slot nothing is lost: the deadline uploads inline, which is
  /// what this class did before the prefetch existed.
  Future<void> _prefetch() async {
    final frames = _frames;
    if (_closed || frames == null || _ready != null || _prefetching != null) return;
    if (!hasListeners || !_clock.hasUploadSlot) return;
    final next = (_index + 1) % frames.frameCount;
    _clock.beginUpload();
    final upload = _upload(_pixelsOf(next));
    _prefetching = upload;
    _prefetchIndex = next;
    try {
      final image = await upload;
      if (_prefetchClaimed) {
        // A deadline took it while it was uploading: `render` owns it now.
        return;
      }
      if (_closed || !hasListeners || _ready != null) {
        image.dispose();
        return;
      }
      _ready = image;
      _readyIndex = next;
    } on Object catch (_) {
      // A prefetch nobody has asked for yet may fail quietly; the deadline
      // retries it and reports there.
    } finally {
      _prefetching = null;
      _prefetchIndex = -1;
      _prefetchClaimed = false;
      _clock.endUpload();
    }
  }

  /// Arms the timer for the frame currently shown.
  void _armDelay(Duration delay) {
    _deadline?.cancel();
    if (_closed) return;
    _deadline = Timer(delay, () {
      _deadline = null;
      final frames = _frames;
      if (_closed || frames == null || !hasListeners) return;
      _index = (_index + 1) % frames.frameCount;
      _clock.request(this);
    });
  }

  RgbaImage _pixelsOf(int index) => _frames!.rgbaAt(index);

  /// Wraps what the decoder handed over, and counts it for the leak test.
  static _AnimationSource _sourceFor(Object decoded) {
    final source = switch (decoded) {
      DecodedAnimation(:final animation) => _HeapSource(animation),
      RustAnimationHandle() => _HandleSource(decoded),
      _ => throw StateError('not an animation: $decoded'),
    };
    debugSourcesOpened++;
    return source;
  }

  /// Gives a source back exactly once, whatever route it leaves by.
  static void _disposeSource(_AnimationSource source) {
    source.dispose();
    debugSourcesClosed++;
  }

  void _rememberPhase() {
    final key = phaseKey;
    if (key == null || _frames == null) return;
    _phases.remember(key, _index);
  }

  /// Stops the clock and gives back everything nobody is looking at.
  void _pause() {
    _deadline?.cancel();
    _deadline = null;
    _clock.cancel(this);
    _ready?.dispose();
    _ready = null;
    _readyIndex = -1;
    _rememberPhase();
  }

  @override
  void addListener(ImageStreamListener listener) {
    super.addListener(listener);
    final frames = _frames;
    if (_closed || frames == null || _deadline != null) return;
    if (_published) {
      // Back in view: the new listener already got the frame we last
      // published, so only the clock has to start again.
      _armDelay(frames.delay(_index));
    } else {
      _clock.request(this);
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners) _pause();
  }

  @override
  void onDisposed() {
    _closed = true;
    _pause();
    // The handle's frames are 12 MiB a picture for a 24-frame emote: give them
    // back with the stream, not when the GC gets round to a `ui.Image`.
    final frames = _frames;
    _frames = null;
    if (frames != null) _disposeSource(frames);
    super.onDisposed();
  }
}

/// Where the frames of an animation live.
///
/// Two implementations, so the completer's timing logic is the same whether the
/// decoder handed over a handle ([RustAnimationHandle], frames in Rust) or a
/// whole sequence ([RustAnimation], frames on the Dart heap — tests, and the
/// fallback when the decoder is at its ceiling).
abstract interface class _AnimationSource {
  int get frameCount;

  int get width;

  int get height;

  bool get isAnimated;

  Duration delay(int index);

  RgbaImage rgbaAt(int index);

  void dispose();
}

/// Frames kept in Rust, read one at a time.
final class _HandleSource implements _AnimationSource {
  new(this._handle);

  final RustAnimationHandle _handle;

  @override
  int get frameCount => _handle.frameCount;

  @override
  int get width => _handle.width;

  @override
  int get height => _handle.height;

  @override
  bool get isAnimated => _handle.isAnimated;

  @override
  Duration delay(int index) => _handle.delay(index);

  /// Copies just this frame out of the native sequence.
  ///
  /// A fresh list each time, not one reused buffer: the engine's
  /// `ImmutableBuffer.fromUint8List` copies through a completion callback, so a
  /// prefetch and the frame on screen can be copying at the same time and a
  /// shared buffer would let one overwrite the other's pixels.
  @override
  RgbaImage rgbaAt(int index) => RgbaImage(pixels: _handle.frame(index), width: _handle.width, height: _handle.height);

  @override
  void dispose() => _handle.close();
}

/// Frames that arrived on the Dart heap.
final class _HeapSource implements _AnimationSource {
  new(this._animation);

  final RustAnimation _animation;

  @override
  int get frameCount => _animation.frames.length;

  @override
  int get width => _animation.width;

  @override
  int get height => _animation.height;

  @override
  bool get isAnimated => _animation.isAnimated;

  @override
  Duration delay(int index) => _animation.frames[index].delay;

  @override
  RgbaImage rgbaAt(int index) =>
      RgbaImage(pixels: _animation.frames[index].pixels, width: _animation.width, height: _animation.height);

  @override
  void dispose() {}
}
