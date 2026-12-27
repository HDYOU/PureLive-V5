import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:live_player/src/mpv_engine.dart';
import 'package:live_player/src/screen_wake.dart';
import 'package:live_player/src/session.dart';
import 'package:live_player/src/state.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Whether the native video texture can be capped at the displayed size:
/// media_kit's desktop controller and the patched Android controller both
/// resize their buffers, while web draws into a `<video>` element of its own.
bool get textureSizeCapSupported =>
    defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.windows;

/// A stable video-only reflection layer. Keeping it mounted in both states
/// preserves an owned native surface while controls and text stay outside.
class VideoReflection extends StatelessWidget {
  /// Creates a horizontal video reflection.
  const new({required this.child, this.mirrored = false, super.key});

  /// The native video subtree, without UI controls.
  final Widget child;

  /// Whether left and right are reflected around the video's center.
  final bool mirrored;

  @override
  Widget build(BuildContext context) => Transform.flip(flipX: mirrored, child: child);
}

/// The video of a [PlaybackSession] (3.x's `getVideoWidget`): black until
/// the session has an mpv engine, then media_kit's `Video` with [fit] and
/// no controls. Background pause and resume stay with the app's lifecycle
/// policy, not with the widget (3.x).
///
/// [outputSize] makes the native video buffer follow the pixels the picture
/// actually covers — fitted to the box, scaled by the device pixel ratio and
/// rounded to [_LiveVideoViewState._outputQuantum] — so a 4K stream shown in a
/// phone-sized box no longer decodes and uploads 4K frames into a texture that
/// is then thrown away (3.x did this on Windows only).
///
/// [keepScreenOn] keeps the screen on while the session plays or buffers
/// (F.1a: media_kit's own keep-on is off; [ScreenWake] counts the views, so
/// a change of the setting applies at once).
class LiveVideoView extends StatefulWidget {
  /// Creates the view.
  const new({
    required this.session,
    this.fit = BoxFit.contain,
    this.mirrored = false,
    this.outputSize = false,
    this.fill = const Color(0xFF000000),
    this.keepScreenOn = true,
    this.alignment = Alignment.center,
    this.standalonePlaceholder,
    super.key,
  });

  /// The session to show.
  final PlaybackSession session;

  /// How the video fills the box (3.x's `videoFitIndex`).
  final BoxFit fit;

  /// Reflects only video content, preserving the native source and its owner.
  final bool mirrored;

  /// Cap the native video buffer at the displayed size.
  final bool outputSize;

  /// What fills the box around the video: black, or transparent over a
  /// backdrop (a portrait stream's ambient background).
  final Color fill;

  /// Keep the screen on while it plays (the live room's "屏幕常亮").
  final bool keepScreenOn;

  /// Where the video sits in a box of another shape: the middle, or the top
  /// where a panel covers the lower part (the portrait room, A07.17 c3).
  final Alignment alignment;

  /// Optional custom placeholder rendered inside the room frame when mpv is
  /// displaying video in its own standalone OS window (`usesStandaloneWindow`).
  final WidgetBuilder? standalonePlaceholder;

  @override
  State<LiveVideoView> createState() => _LiveVideoViewState();
}

class _LiveVideoViewState extends State<LiveVideoView> {
  /// A requested output edge is kept a multiple of this apart from the exact
  /// one, so a dragged window does not resize the native buffers per frame.
  static const double _outputQuantum = 64;

  /// Below this a buffer is upscaled blur; above it a texture costs more than
  /// it can ever show.
  static const double _minOutputEdge = 64;
  static const double _maxOutputEdge = 4096;

  /// Slack over the displayed pixels: the surface is scaled down instead of
  /// up whenever the box moves by a pixel, and the edges stay sharp.
  static const double _outputHeadroom = 1.25;

  /// How long a smaller request waits before it reaches the native side.
  static const Duration _shrinkDelay = Duration(milliseconds: 600);

  StreamSubscription<PlaybackState>? _subscription;
  Timer? _resize;

  /// The physical buffer size asked of the native side; null while none is.
  Size? _requested;

  /// Set once the platform said it cannot resize a texture: it is not asked
  /// again for this view.
  bool _outputSizeFailed = false;
  bool _awake = false;

  @override
  void initState() {
    super.initState();
    _listen();
    _syncWake();
  }

  @override
  void didUpdateWidget(LiveVideoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      unawaited(_subscription?.cancel());
      _listen();
    }
    _syncWake();
  }

  /// Holds the screen on while [LiveVideoView.keepScreenOn] and the session
  /// plays or buffers.
  void _syncWake() {
    final status = widget.session.state.status;
    final want = widget.keepScreenOn && (status == PlaybackStatus.playing || status == PlaybackStatus.buffering);
    if (want == _awake) return;
    _awake = want;
    want ? ScreenWake.hold() : ScreenWake.release();
  }

  void _listen() {
    // Rebuild only when the engine appears or goes away.
    var engine = widget.session.engine;
    _subscription = widget.session.states.listen((_) {
      _syncWake();
      final next = widget.session.engine;
      if (!identical(next, engine) && mounted) {
        engine = next;
        _resize?.cancel();
        _requested = null;
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _resize?.cancel();
    unawaited(_subscription?.cancel());
    if (_awake) ScreenWake.release();
    super.dispose();
  }

  void _scheduleResize(VideoController controller, Size box, double ratio) {
    if (_outputSizeFailed || box.isEmpty || !box.isFinite) return;
    final target = _targetOutput(controller.player, box, ratio);
    if (target == _requested) return;
    final previous = _requested;
    _requested = target;
    _resize?.cancel();
    // Growing applies at once: waiting would leave a soft picture in a box that
    // is already bigger. Shrinking waits for the box to settle.
    final grow = previous == null || target.width * target.height >= previous.width * previous.height;
    if (grow) {
      unawaited(_applySize(controller, target, force: previous == null));
      return;
    }
    _resize = Timer(_shrinkDelay, () => unawaited(_applySize(controller, target)));
  }

  Future<void> _applySize(VideoController controller, Size size, {bool force = false}) async {
    try {
      await controller.setSize(width: size.width.round(), height: size.height.round(), force: force);
    } on Object catch (error) {
      // A platform without texture resizing (web) keeps the source size; the
      // request is not repeated.
      _outputSizeFailed = true;
      _requested = null;
      debugPrint('LiveVideoView: output size unavailable: $error');
    }
  }

  /// The buffer a box of [box] at [ratio] needs.
  ///
  /// The picture is fitted first — a `contain` stream in a box of another shape
  /// covers less than the box — then widened by [_outputHeadroom], kept inside
  /// the decoded source, and stepped to [_outputQuantum] on its long edge so the
  /// aspect ratio stays exact (a buffer of another shape would be letterboxed
  /// twice, once by the decoder and once by [LiveVideoView.fit]).
  Size _targetOutput(Player player, Size box, double ratio) {
    final sourceWidth = player.state.width ?? 0;
    final sourceHeight = player.state.height ?? 0;
    if (sourceWidth <= 0 || sourceHeight <= 0) {
      // Nothing decoded yet: ask for the box and correct it on the first frame.
      return _stepped(box.width * ratio, box.height * ratio);
    }
    final source = Size(sourceWidth.toDouble(), sourceHeight.toDouble());
    final fitted = applyBoxFit(widget.fit, source, box).destination;
    // A `cover` picture overflows the box; only what the box shows is worth a
    // pixel.
    // Plain comparisons: a `dart:math` import in this file's import block would
    // sit in the same lines another branch is editing (fix-player), and the CI
    // merge would conflict on them.
    final shown = Size(
      fitted.width < box.width ? fitted.width : box.width,
      fitted.height < box.height ? fitted.height : box.height,
    );
    var width = shown.width * ratio * _outputHeadroom;
    var height = shown.height * ratio * _outputHeadroom;
    if (width > source.width) {
      width = source.width;
      height = width * shown.height / shown.width;
    }
    if (height > source.height) {
      height = source.height;
      width = height * shown.width / shown.height;
    }
    return _stepped(width, height);
  }

  /// [width]×[height] with the long edge stepped and both edges limited.
  static Size _stepped(double width, double height) {
    if (width <= 0 || height <= 0) return Size.zero;
    final long = width > height ? width : height;
    final raw = (long / _outputQuantum).round() * _outputQuantum;
    final stepped = raw < _minOutputEdge ? _minOutputEdge : (raw > _maxOutputEdge ? _maxOutputEdge : raw);
    final factor = stepped / long;
    return Size((width * factor).roundToDouble(), (height * factor).roundToDouble());
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.session.engine;
    if (engine is! MpvEngine) return ColoredBox(color: widget.fill, child: const SizedBox.expand());
    if (engine.config.usesStandaloneWindow) {
      return ColoredBox(
        color: widget.fill,
        child: widget.standalonePlaceholder?.call(context) ?? const _StandaloneWindowPlaceholder(),
      );
    }
    final video = VideoReflection(
      mirrored: widget.mirrored,
      child: Video(
        // VideoState binds player streams in initState. A replacement engine
        // must not inherit the old player's width/height visibility listeners.
        key: ObjectKey(engine.controller),
        controller: engine.controller,
        controls: null,
        fit: widget.fit,
        fill: widget.fill,
        alignment: widget.alignment,
        pauseUponEnteringBackgroundMode: false,
        // F.1a: [ScreenWake] keeps the screen on, as the setting says.
        wakelock: false,
      ),
    );
    if (!widget.outputSize) return video;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        _scheduleResize(engine.controller, constraints.biggest, ratio);
        return video;
      },
    );
  }
}

/// Default in-room placeholder while mpv renders into an independent desktop window.
class _StandaloneWindowPlaceholder extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final chinese = (Localizations.maybeLocaleOf(context)?.languageCode ?? 'zh').toLowerCase().startsWith('zh');
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: DecoratedBox(
          key: const ValueKey('standalone-mpv-placeholder'),
          decoration: BoxDecoration(
            color: const Color(0xCC181A1F),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0x33FFFFFF)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  chinese ? '已在独立 mpv 窗口中播放' : 'Playing in standalone mpv window',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFF5F7FA),
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    decoration: TextDecoration.none,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  chinese
                      ? '视频画面由独立 mpv 窗口渲染；可在播放器内核设置中切回内嵌播放。'
                      : 'Video renders in the standalone mpv window; switch back in player kernel settings.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xB8E6EBF2),
                    fontSize: 12,
                    fontWeight: FontWeight.w400,
                    decoration: TextDecoration.none,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
