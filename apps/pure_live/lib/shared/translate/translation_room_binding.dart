import 'package:live_core/live_core.dart';
import 'package:live_translate/live_translate.dart';

/// Lightweight live room binding exposed to `TranslationHost` without
/// cross-feature imports into `live_play/logic/`.
abstract interface class TranslationRoomBinding {
  /// Active room metadata (`identityKey`, `nick`, `title`).
  LiveRoom get room;

  /// Passive subtitle track source, if the active playback session exposes one.
  SubtitleTrackSource? get translationSubtitleSource;

  /// Active media input used to attach passive read-only FLV/HLS audio observers.
  Object? get translationMediaInput;
}

/// A room that can open its stream again when captions start needing audio.
///
/// Captions read the audio off the relay; a room already playing a direct line
/// only gains a relay by opening again with `PlaybackRequest.observeAudio`.
abstract interface class CaptionAudioRoom {
  /// Opens the current stream again through the relay.
  void reloadForCaptions();
}

/// Lightweight MultiView cell snapshot passed to `TranslationHost` without
/// cross-feature imports into `multiview/logic/`.
final class TranslationMultiviewState {
  /// Creates a MultiView lease snapshot.
  const new({
    required this.cells,
    required this.audioIndex,
    required this.mixAudio,
    required this.allMuted,
    this.focusedCellId,
  });

  /// Visible cells paired with their optional room identity keys.
  final List<({int id, String? roomKey})> cells;

  /// Index of the cell currently owning single-cell audio.
  final int audioIndex;

  /// Whether MultiView audio mixing is enabled.
  final bool mixAudio;

  /// Whether all MultiView cells are muted.
  final bool allMuted;

  /// Optional currently selected or focused cell ID.
  final int? focusedCellId;
}
