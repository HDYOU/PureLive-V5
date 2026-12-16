import 'package:flutter/foundation.dart';

/// Where each animation was playing, keyed by its source.
///
/// `RustImageProvider`'s identity includes the decode box, so anything that
/// changes the box — a grid column widening by a pixel, a rotation, a
/// different `memCacheWidth` — asks for a *different* provider, gets a fresh
/// completer and, without this, would show a GIF from frame 0 again after
/// re-decoding all of it. power_image hit the same wall on Android and fixed
/// it by taking playback away from the widget lifecycle; here the phase is
/// remembered by source and handed to the next completer.
///
/// Entries are small (an index and a timestamp) and bounded: losing one only
/// means an animation restarts from the beginning, which is what every
/// implementation did before.
final class AnimationPhaseRegistry {
  /// Creates a registry; the app shares [instance], tests pass their own.
  new({this.maxEntries = 64, this.freshness = const Duration(seconds: 10)});

  /// The registry the app uses.
  static final AnimationPhaseRegistry instance = AnimationPhaseRegistry();

  /// How many sources are remembered before the oldest is dropped.
  final int maxEntries;

  /// How long a remembered phase stays worth resuming.
  ///
  /// A resize or a theme change swaps the completer within a frame or two and
  /// should carry on; coming back to a page a minute later should start the
  /// animation again rather than drop the viewer into the middle of it.
  final Duration freshness;

  final Map<String, _Phase> _phases = <String, _Phase>{};

  /// The frame index [key] was showing, or `null` if there is nothing to
  /// resume.
  int? resume(String key) {
    final phase = _phases[key];
    if (phase == null) return null;
    if (DateTime.now().difference(phase.seenAt) > freshness) {
      _phases.remove(key);
      return null;
    }
    return phase.index;
  }

  /// Records that [key] is showing frame [index].
  void remember(String key, int index) {
    // Re-insert so the map is in last-used order, oldest first.
    _phases.remove(key);
    _phases[key] = _Phase(index, DateTime.now());
    while (_phases.length > maxEntries) {
      _phases.remove(_phases.keys.first);
    }
  }

  /// Forgets everything; tests only.
  @visibleForTesting
  void clear() => _phases.clear();
}

/// One remembered position.
final class _Phase {
  const new(this.index, this.seenAt);

  final int index;
  final DateTime seenAt;
}
