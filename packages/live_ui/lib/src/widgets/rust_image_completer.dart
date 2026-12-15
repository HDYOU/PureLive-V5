import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:live_image_codec/live_image_codec.dart';

/// An [ImageStreamCompleter] that shows a picture the Rust decoder produced,
/// and keeps showing it frame by frame when there is more than one.
///
/// A multi-frame codec cannot be built from decoded pixels: a `ui.Codec` comes
/// either from encoded bytes ([ui.instantiateImageCodec]) or from one raw
/// buffer ([ui.ImageDescriptor.raw], which yields exactly one frame). So the
/// frames that arrive already decoded have no codec to drive them and this
/// class schedules them itself: one [Timer] per frame delay, one upload per
/// displayed frame.
///
/// Timing comes from the container. GIF delays are 1/100 s, and the decoder
/// has already clamped both "0" (browsers read it as "as fast as sensible")
/// and anything beyond a second; nothing is re-timed here.
///
/// Nothing uploads while no one is listening: a completer that scrolls out of
/// view stops its timer and resumes at the same frame when it comes back.
///
/// Turns decoded RGBA8 into a `ui.Image`: [RustImageDecoder.image] in
/// production, a stub in tests that must not load the native library.
typedef RgbaUploader = Future<ui.Image> Function(RgbaImage pixels);

/// Shows one decoded picture, animating it when it has several frames.
final class RustImageCompleter extends ImageStreamCompleter {
  /// Starts a completer for one decode.
  ///
  /// The future resolves to either a `ui.Image` (a still picture, uploaded
  /// already) or a [DecodedAnimation], whose frames are uploaded one at a time
  /// as they are shown. [upload] overrides [RustImageDecoder.image], which is
  /// what tests use to keep the native library out of the way.
  new(this._decoded, {required this.scale, this.informationCollector, RgbaUploader? upload})
    : _upload = upload ?? RustImageDecoder.image {
    unawaited(_load());
  }

  /// Passed to [reportError], so a failure names the widget that wanted it.
  final InformationCollector? informationCollector;

  final RgbaUploader _upload;

  /// Scale of the picture, as [ImageInfo.scale].
  final double scale;

  final Future<Object> _decoded;

  /// Frames of an animation, `null` while it is a still picture.
  List<AnimationFrame>? _frames;

  int _width = 0;
  int _height = 0;

  /// Index of the frame currently displayed.
  int _index = 0;

  Timer? _timer;

  /// Whether a frame has been published at least once.
  bool _published = false;

  /// Set while a frame is being uploaded, so a short delay cannot stack two
  /// uploads of the same frame on top of each other.
  bool _uploading = false;

  /// Set once the stream itself is gone: nothing may publish afterwards.
  bool _closed = false;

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
      final animation = (decoded as DecodedAnimation).animation;
      if (!animation.isAnimated) {
        // A one-frame GIF: upload it like a still rather than arming a timer
        // that would only ever show the same pixels again.
        final image = await _upload(
          RgbaImage(pixels: animation.frames.first.pixels, width: animation.width, height: animation.height),
        );
        if (_closed) {
          image.dispose();
          return;
        }
        setImage(ImageInfo(image: image, scale: scale));
        return;
      }
      _frames = animation.frames;
      _width = animation.width;
      _height = animation.height;
      if (hasListeners) await _show(_index);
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

  /// Uploads frame [index], publishes it, then schedules the next one.
  Future<void> _show(int index) async {
    final frames = _frames;
    if (frames == null || _closed || _uploading || !hasListeners) return;
    _uploading = true;
    try {
      final frame = frames[index];
      final image = await _upload(RgbaImage(pixels: frame.pixels, width: _width, height: _height));
      if (_closed || !hasListeners) {
        image.dispose();
        return;
      }
      setImage(ImageInfo(image: image, scale: scale));
      _published = true;
      _schedule(frame.delay);
    } finally {
      _uploading = false;
    }
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    if (_closed) return;
    _timer = Timer(delay, () {
      _timer = null;
      final frames = _frames;
      if (frames == null) return;
      _index = (_index + 1) % frames.length;
      unawaited(_show(_index));
    });
  }

  @override
  void addListener(ImageStreamListener listener) {
    super.addListener(listener);
    if (_closed || _frames == null || _timer != null || _uploading) return;
    // Back in view: the new listener already got the frame we last published,
    // so only the clock has to start again.
    if (_published) {
      _schedule(_frames![_index].delay);
    } else {
      unawaited(_show(_index));
    }
  }

  @override
  void removeListener(ImageStreamListener listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void onDisposed() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
    super.onDisposed();
  }
}
