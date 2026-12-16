import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// A picture that wants a share of the frame clock.
///
/// The clock reserves an upload slot before calling [render] and gives it back
/// when the returned future completes, so an implementation may do exactly one
/// upload per call and never has to throttle itself.
abstract interface class AnimationTicker {
  /// Uploads and publishes one frame.
  Future<void> render();
}

/// One frame clock for every animated picture on screen.
///
/// A grid of twenty animated emotes is twenty decoders wanting to publish at
/// the same moment, and each of them uploading on its own deadline is how a
/// phone ends up with twenty raster threads competing for one frame budget.
/// This clock is the single place that decides *when* uploads start, the way
/// power_image's `MultiFrameRenderCoordinator` does on the Android side:
///
/// * every due ticker is started from one VSync callback, so uploads land at
///   the start of a frame instead of in the middle of one;
/// * at most [maxUploads] are in flight at once — the rest stay queued in
///   arrival order and get the next free slot on a later VSync, so a slow
///   upload cannot build an unbounded queue or starve the images behind it;
/// * no frame is requested while nothing is due, so a screen with one emote
///   does not wake the engine sixty times a second for it.
///
/// Uploads are only *started* here. Frame timing stays with each picture
/// (`RustImageCompleter` arms a timer for its own container delay), because a
/// 90 ms GIF frame is not a whole number of VSyncs and rounding it would drift.
final class AnimationClock {
  /// Creates a clock; the app shares [instance], tests pass their own.
  new();

  /// The clock the app uses.
  static final AnimationClock instance = AnimationClock();

  /// How many uploads may be in flight at once, across every picture.
  ///
  /// Four is what a phone can start in one frame without pushing the engine's
  /// upload thread past the frame budget on the 2-core test machine; it also
  /// caps how much a burst of new cards can stall the rest.
  static const int maxUploads = 4;

  final List<AnimationTicker> _due = <AnimationTicker>[];
  int _uploads = 0;
  bool _frameRequested = false;

  /// Whether another upload may start now.
  bool get hasUploadSlot => _uploads < maxUploads;

  /// Number of uploads the clock has started and not seen complete.
  @visibleForTesting
  int get uploadsInFlight => _uploads;

  /// Asks for a frame for [ticker]: it will be rendered when a slot is free.
  void request(AnimationTicker ticker) {
    if (!_due.contains(ticker)) _due.add(ticker);
    _requestFrame();
  }

  /// Drops a queued [ticker] (it went off screen before its turn came).
  void cancel(AnimationTicker ticker) => _due.remove(ticker);

  /// Takes an upload slot outside the clock, for a prefetch: a frame the
  /// picture uploads ahead of its deadline still costs the same budget.
  void beginUpload() => _uploads++;

  /// Gives an upload slot back.
  void endUpload() {
    assert(_uploads > 0, 'endUpload without beginUpload');
    _uploads--;
  }

  void _requestFrame() {
    if (_frameRequested) return;
    _frameRequested = true;
    SchedulerBinding.instance.scheduleFrameCallback(_onFrame);
  }

  void _onFrame(Duration _) {
    _frameRequested = false;
    while (_due.isNotEmpty && hasUploadSlot) {
      final ticker = _due.removeAt(0);
      beginUpload();
      unawaited(
        ticker
            .render()
            .whenComplete(endUpload)
            // A frame that fails must not stop the clock: the picture has
            // already reported the error on its own stream.
            .catchError((Object _) {}),
      );
    }
    if (_due.isNotEmpty) _requestFrame();
  }

  /// Forgets every queued ticker and pending count; tests only.
  @visibleForTesting
  void reset() {
    _due.clear();
    _uploads = 0;
    _frameRequested = false;
  }
}
