import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Image;
import 'dart:ui' show Size;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show AppLifecycleState;
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver;
import 'package:fvp/mdk.dart' as mdk;
import 'package:live_media/live_media.dart';
import 'package:live_player/src/buffer_budget.dart';
import 'package:live_player/src/engine.dart';
import 'package:live_player/src/frame_png.dart';
import 'package:live_player/src/playback_stats.dart';

/// The platforms fvp runs on, for its decoder names.
enum FvpPlatform {
  /// Android.
  android,

  /// iOS.
  ios,

  /// Windows.
  windows,

  /// Linux.
  linux,

  /// macOS.
  macos,
}

/// The [FvpPlatform] of a Flutter [platform]; null on Fuchsia.
FvpPlatform? fvpPlatformOf(TargetPlatform platform) => switch (platform) {
  TargetPlatform.android => FvpPlatform.android,
  TargetPlatform.iOS => FvpPlatform.ios,
  TargetPlatform.windows => FvpPlatform.windows,
  TargetPlatform.linux => FvpPlatform.linux,
  TargetPlatform.macOS => FvpPlatform.macos,
  TargetPlatform.fuchsia => null,
};

/// How `FvpEngine` configures libmdk (the subset of the player settings the
/// second engine reads, G01). The mpv-only settings (output drivers, the
/// custom `hwdec` name, RTX VSR, compatibility mode) have no meaning here.
@immutable
final class FvpEngineConfig {
  /// Creates a configuration; the defaults are 3.x's default settings.
  const new({
    this.platform = FvpPlatform.android,
    this.hardwareDecoding = true,
    this.volumeGainDb = 0,
    this.prepareTimeoutMs = 8000,
    this.forceReopenOnResume = false,
    this.adaptiveBuffer = true,
  });

  /// The platform the decoder names are for.
  final FvpPlatform platform;

  /// 3.x's "硬件解码" (`enableCodec`): libmdk's hardware decoder first.
  final bool hardwareDecoding;

  /// "音量增强": gain in dB applied on top of the volume; 0 leaves the
  /// sound alone. libmdk has no mpv `volume-gain`, so the gain multiplies
  /// the volume of this engine instead.
  final int volumeGainDb;

  /// The largest [volumeGainDb] (mpv's own `volume-gain-max` is 12).
  static const maxVolumeGainDb = 12;

  /// How long an open's [mdk.Player.prepare] is waited for before the open
  /// is abandoned and the current picture kept. A line that stalls in prepare
  /// (a dead CDN, a slow network) then does not hold the player black; the
  /// session can retry or fail it.
  final int prepareTimeoutMs;

  /// When true, the fvp engine reopens the current source after the app
  /// returns from the background (the texture or decoder may have been
  /// dropped). Off by default.
  final bool forceReopenOnResume;

  /// When true, a source that stalls gets a larger buffering ceiling, one
  /// [BufferBudgetPolicy] step at a time, and gives it back after a quiet
  /// spell (see [BufferBudgetPolicy]). The start threshold never moves, so an
  /// open is not delayed by it.
  final bool adaptiveBuffer;
}

/// The video decoders libmdk tries, in order: when decoding by hardware the
/// platform's hardware decoders come first (each in the order that suits the
/// platform's own hardware), then FFmpeg's software decoders and the
/// stand-alone `dav1d` AV1 one, so a profile a hardware decoder rejects still
/// plays (3.x's own fvp adapter relied on the same fallback). Hardware
/// decoding off decodes with FFmpeg alone.
///
/// The Linux entry is device-dependent; the reference ordering picks it from
/// the device (Rockchip, a Raspberry Pi, or a generic desktop GPU), here the
/// generic desktop order (VAAPI, CUDA, VDPAU, ...) is used: `fvpVideoDecoders`
/// stays framework-agnostic, and a device-specific Linux build can override
/// it.
List<String> fvpVideoDecoders(FvpPlatform platform, {required bool hardwareDecoding}) {
  if (!hardwareDecoding) return const ['FFmpeg'];
  final hardware = switch (platform) {
    FvpPlatform.android => const ['AMediaCodec', 'MediaCodec', 'FFmpeg', 'dav1d'],
    FvpPlatform.ios => const ['VT', 'FFmpeg', 'dav1d'],
    FvpPlatform.macos => const ['VT', 'hap', 'FFmpeg', 'dav1d'],
    FvpPlatform.windows => const ['MFT:d3d=11', 'D3D11', 'DXVA', 'CUDA', 'hap', 'FFmpeg', 'dav1d'],
    // The generic desktop Linux order; a Rockchip or Pi build picks its own
    // (rockchip / rkmpp, or V4L2M2M / drm) ahead of these.
    FvpPlatform.linux => const ['VAAPI', 'CUDA', 'VDPAU', 'hap', 'FFmpeg', 'dav1d'],
  };
  return hardware;
}

/// The decoder a libmdk `decoder.video` [event] names, or null when the event
/// names none. libmdk reports the video decoder it actually opened as the
/// event's detail (`MediaCodec`, `FFmpeg`, `VT`, …); the same category also
/// reports the decoder's output size (`size`) and a decoder that failed to
/// open (`open`, with an error set), and those carry no name. The name is the
/// decoder in effect, so a hardware decoder that rejected the profile shows
/// the software fallback that replaced it.
String? fvpDecoderOf(mdk.MediaEvent event) {
  if (event.category != 'decoder.video' || event.error != 0) return null;
  final detail = event.detail.trim();
  if (detail.isEmpty || detail == 'size' || detail == 'open') return null;
  return detail;
}

/// The video description for the panel's copied text, in the shape mpv's
/// `video-codec` uses: `h264 (High), yuv420p, 1920x1080`. libmdk fills the
/// codec name, its profile number, the pixel format name and the coded size
/// from the same FFmpeg probe mpv reads, so the two engines describe one
/// source the same way; a part libmdk did not fill is left out rather than
/// guessed.
String? fvpVideoCodecDescription(mdk.VideoCodecParameters? codec) {
  if (codec == null) return null;
  final name = codec.codec.trim();
  if (name.isEmpty) return null;
  final profile = _profileName(name, codec.profile);
  final pixelFormat = codec.formatName?.trim() ?? '';
  final size = codec.width > 0 && codec.height > 0 ? '${codec.width}x${codec.height}' : '';
  final parts = [
    if (profile == null) name else '$name ($profile)',
    if (pixelFormat.isNotEmpty) pixelFormat,
    if (size.isNotEmpty) size,
  ];
  return parts.join(', ');
}

/// The audio description for the copied text, in the shape mpv's
/// `audio-codec` uses: `aac (LC), 48000 Hz, stereo, 160 kbps`.
String? fvpAudioCodecDescription(mdk.AudioCodecParameters? codec) {
  if (codec == null) return null;
  final name = codec.codec.trim();
  if (name.isEmpty) return null;
  final profile = _profileName(name, codec.profile);
  final sampleFormat = _sampleFormatName(codec);
  final channels = switch (codec.channels) {
    <= 0 => '',
    1 => 'mono',
    2 => 'stereo',
    final count => '$count channels',
  };
  final parts = [
    if (profile == null) name else '$name ($profile)',
    if (codec.sampleRate > 0) '${codec.sampleRate} Hz',
    if (channels.isNotEmpty) channels,
    ?sampleFormat,
    if (codec.bitRate > 0) '${(codec.bitRate / 1000).round()} kbps',
  ];
  return parts.join(', ');
}

/// FFmpeg's profile names for the codecs a live source carries; a number the
/// table does not know stays unnamed instead of being shown as a bare int.
String? _profileName(String codec, int profile) => switch ((codec.toLowerCase(), profile)) {
  ('h264', 66) => 'Constrained Baseline',
  ('h264', 77) => 'Main',
  ('h264', 88) => 'Extended',
  ('h264', 100) => 'High',
  ('h264', 110) => 'High 10',
  ('h264', 122) => 'High 4:2:2',
  ('h264', 244) => 'High 4:4:4',
  ('hevc', 1) => 'Main',
  ('hevc', 2) => 'Main 10',
  ('hevc', 3) => 'Main Still Picture',
  ('av1', 0) => 'Main',
  ('av1', 1) => 'High',
  ('av1', 2) => 'Professional',
  ('aac', 1) => 'Main',
  ('aac', 2) => 'LC',
  ('aac', 3) => 'SSR',
  ('aac', 4) => 'LTP',
  ('aac', 5) => 'HE-AAC',
  ('aac', 29) => 'HE-AACv2',
  _ => null,
};

/// FFmpeg's sample-format name (`fltp`, `s16`, …) from the three flags libmdk
/// reports, or null when the size it reports is not one of the known widths.
String? _sampleFormatName(mdk.AudioCodecParameters codec) {
  final bytes = codec.rawSampleSize;
  if (bytes <= 0) return null;
  final base = codec.isFloat
      ? switch (bytes) {
          4 => 'flt',
          8 => 'dbl',
          _ => null,
        }
      : switch (bytes) {
          1 => 'u8',
          2 => 's16',
          4 => 's32',
          8 => 's64',
          _ => null,
        };
  if (base == null) return null;
  return codec.isPlanar ? '${base}p' : base;
}

/// The decoder names libmdk opened that mean software decoding. mpv states
/// software with `hwdec-current=no`; libmdk names the decoder instead.
const Set<String> fvpSoftwareDecoders = {'ffmpeg', 'dav1d'};

/// libmdk's build as the panel's engine line: `libmdk 0.89.60`. `MDK_version`
/// packs major, minor and patch as `major*10000 + minor*100 + patch`, the
/// same number mpv prints as `mpv 0.41.0`; a value that does not fit the
/// scheme is shown as the bare number instead of a wrong version.
String fvpBuildName(int version) {
  if (version <= 0) return 'mdk-$version';
  final major = version ~/ 10000;
  final minor = (version % 10000) ~/ 100;
  final patch = version % 100;
  return 'libmdk $major.$minor.$patch';
}

/// The hardware decoders libmdk is asked for, as the panel's “请求解码” value:
/// mpv reports its `hwdec` name there, the fvp engine the ordered hardware
/// list. “硬件解码” off requests software only, which mirrors mpv's
/// `hwdec=no` and is therefore reported as no request rather than a list.
String? fvpRequestedDecoders(FvpEngineConfig config) {
  if (!config.hardwareDecoding) return null;
  final decoders = fvpVideoDecoders(config.platform, hardwareDecoding: true);
  final hardware = [
    for (final decoder in decoders)
      if (!fvpSoftwareDecoders.contains(decoder.toLowerCase())) decoder,
  ];
  return hardware.isEmpty ? null : hardware.join(',');
}

/// The request headers as libmdk's `avio.headers` value: one
/// `Name: value\r\n` line each; empty for none.
String fvpHeaderLines(Map<String, String> headers) =>
    [for (final MapEntry(:key, :value) in headers.entries) '$key: $value\r\n'].join();

/// The displayed size of a video stream: the sample aspect ratio applied to
/// the coded height, then a quarter turn swapped (3.x's
/// `resolveVideoParamsDisplaySize`, which mpv reports the same way).
({int width, int height})? fvpDisplaySizeOf({
  required int width,
  required int height,
  double par = 1,
  int rotation = 0,
}) {
  if (width <= 0 || height <= 0) return null;
  var displayWidth = width;
  var displayHeight = par > 0 && par != 1 ? (height / par).round() : height;
  if (displayHeight <= 0) displayHeight = height;
  if (rotation % 180 == 90) (displayWidth, displayHeight) = (displayHeight, displayWidth);
  return (width: displayWidth, height: displayHeight);
}

/// The median of [values]: the middle one for an odd count, the upper of the
/// two middle ones for an even count, and null for no values. The panel's
/// “网速” row takes a median because a speed sample can spike for one poll.
double? medianOf(List<double> values) {
  if (values.isEmpty) return null;
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

/// One libmdk player with its subscriptions and its per-instance state. The
/// engine keeps two of these: `_currentPlayer` (the picture being shown) and
/// `_nextPlayer` (a prepare in progress that takes over on success).
class _PlayerInstance {
  new(this.player, this.config, this.tag, {int bufferLevel = 0})
    : bufferPolicy = BufferBudgetPolicy(initialLevel: bufferLevel);

  /// The stall ladder this player's buffering ceiling follows. An immediate
  /// switch to another line or quality of the same source starts at the step
  /// the previous player reached, not back at the base.
  final BufferBudgetPolicy bufferPolicy;

  /// The libmdk player.
  final mdk.Player player;

  /// The engine's configuration.
  final FvpEngineConfig config;

  /// A log tag: `current` or `next`, so a line's own prepare and teardowns
  /// read in order in the logs.
  final String tag;

  final List<StreamSubscription<Object?>> subscriptions = [];
  bool hasSource = false;
  bool buffering = false;

  /// When the source entered its current buffering; null when it is not
  /// buffering. The length of the stall decides whether it counts.
  DateTime? bufferingSince;

  /// Whether a decoded frame has been shown. The buffering before the first
  /// frame is an open being slow, not a stall to buffer around.
  bool hasFrame = false;

  /// Whether the budget was already re-applied from the probed bit rate after
  /// the source loaded; the status flag can repeat, this must not.
  bool budgetAtLoad = false;
  bool audioOnly = false;
  bool externalAudio = false;

  /// Whether this source already reported its end, so a status flag that
  /// stays set does not emit [EngineCompleted] again on every later status.
  bool ended = false;

  ({int width, int height})? lastSize;
  double? lastFrameRate;
  bool mediaInfoReported = false;

  /// Recent read-throughput samples of `mediaInfo.bitRate`, in bits a
  /// second. libmdk updates the value to a realtime figure while playing,
  /// but a single sample bursts far above the link, so the engine reports a
  /// median over these instead of the latest one.
  final List<double> bitRates = [];

  /// Consecutive polls that read no bit rate at all (a stall, or a source
  /// that has not started reading yet), used to drop stale samples.
  int bitRateMisses = 0;

  /// The last median that was measurable. A stall clears the window (the
  /// reads are zero then), which is exactly when the bandwidth veto needs a
  /// figure, so it falls back to this.
  double? lastReadRate;

  /// The video decoder libmdk actually opened for this source, named by its
  /// `decoder.video` event (`MediaCodec`, `FFmpeg`, …); null until a decoder
  /// exists. This is the decoder in effect, not the one [FvpEngineConfig]
  /// asked for: a hardware decoder that rejected the profile leaves the
  /// software fallback here.
  String? decoder;

  /// The texture made for this player, held until its first frame is drawn
  /// (the picture already on screen stays up until then).
  int? pendingTextureId;

  /// Re-applies the persistent libmdk properties to [player].
  void configure({bool live = true}) {
    this
      // 网络与重连
      .._set('avio.reconnect', '1')
      .._set('avio.reconnect_delay_max', '7')
      .._set('avio.connection_timeout', '3000')
      .._set('avio.read_timeout', '5000')
      // 解封装兼容
      .._set('avformat.strict', 'experimental')
      .._set('avformat.safe', '0')
      .._set('avformat.rtsp_transport', 'tcp')
      .._set('avformat.extension_picky', '0')
      .._set('avformat.allowed_segment_extensions', 'ALL')
      // 直播缓冲低延迟
      .._set('avio.buffer_size', '262144')
      .._set('hls.live_start_index', '-3')
      // 禁用字幕，解决 thread.subtitle 报错
      .._set('subtitle.enabled', '0')
      .._set('subtitle.auto', '0')
      .._set('subtitle.render', '0')
      .._set('avformat.allowed_media_types', 'video,audio')
      // 解码与同步
      .._set('video.decoder', 'shader_resource=0')
      .._set('avsync', 'video')
      .._set('avsync.drift', '0')
      .._set('video.postprocess', '0')
      // 直播缓冲：基准档由这套阶梯下发（player.buffer.duration 与
      // player.buffer.size 因此不再写死，见 applyBufferBudget）。基准是
      // 2s 而不是之前的 800ms——800ms 在弱网上播一下卡一下。
      ..applyBufferBudget(live: live);
  }

  /// Applies the policy's current step to the native player, in both the
  /// duration and the byte ceiling: a duration alone does not hold the media
  /// when the byte cap is smaller than bit rate times duration.
  BufferBudget applyBufferBudget({required bool live, double? bitsPerSecond}) {
    final budget = bufferPolicy.budget(live: live, bitsPerSecond: bitsPerSecond);
    try {
      player
        ..setBufferRange(min: budget.minMs, max: budget.maxMs, drop: budget.drop)
        ..setProperty('player.buffer.size', '${budget.maxBytes}');
    } on Object catch (error) {
      // A property libmdk rejects leaves the previous budget in place; the
      // player still plays with whatever range it already had.
      debugPrint('[$tag] fvp buffer budget rejected: $error');
    }
    return budget;
  }

  /// Sets [name] on [player], and in debug reads it back.
  ///
  /// libmdk's `setProperty` returns nothing and drops a key it does not know,
  /// so a misspelled property would otherwise configure nothing at all without
  /// a trace. The read-back is debug only; release builds pay for one call.
  void _set(String name, String value) {
    player.setProperty(name, value);
    assert(() {
      final applied = player.getProperty(name);
      if (applied != value) {
        debugPrint('[$tag] libmdk ignored property $name=$value (read back ${applied ?? 'null'})');
      }
      return true;
    }(), 'The property is read back so a key libmdk does not know leaves a trace.');
  }

  /// Cancels this instance's stream subscriptions.
  void disposeSubscriptions() {
    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
    subscriptions.clear();
  }

  /// Releases this instance's player, dropping its texture and native
  /// resources. Errors are logged, never thrown: teardown must not fail.
  Future<void> safeDispose() async {
    disposeSubscriptions();
    pendingTextureId = null;
    try {
      // `disposeAsync` releases the texture itself (an updateTexture with
      // width -1), so there is no call of it here.
      await player.disposeAsync();
    } on Object catch (e, st) {
      debugPrint('[$tag] safeDispose disposeAsync error: $e\n$st');
    }
    debugPrint('[$tag] player disposed');
  }
}

/// The fvp (libmdk) [PlayerEngine]: the second engine of the player page
/// (`Settings.playbackEngine`, G01), drawn through a Flutter texture
/// ([TextureVideoHost]) instead of media_kit's `Video`.
///
/// - Every open prepares a **new** native player (`_nextPlayer`) with the
///   request headers, the proxy and the decoder order, then loads the media
///   with its external audio (a split stream's rendition,
///   `setMedia(type: audio)`) and prepares it at the start position.
/// - **On a successful prepare, the new player takes over atomically**: it
///   becomes [_currentPlayer], its streams are bound, its texture is created
///   and it starts playing, while the old [_currentPlayer] is released
///   asynchronously (its picture stays up until the switch is done, so a
///   line switch never shows a black gap). A failed or timed-out prepare
///   discards the new player and keeps the current one, throwing so the
///   session treats the line as failing.
/// - libmdk reports playback state, media status (buffering, end, invalid)
///   and events; the position is read four times a second, as the session
///   judges a live source by whether it moves.
/// - Audio-only mode disables the video track in the current player instead
///   of reopening, as mpv turns its video output off.
/// - Windows reports no presented frames here (`reportsFrames` false), so
///   the frame watchdog does not apply to this engine.
final class FvpEngine
    implements
        PlayerEngine,
        PlaybackRate,
        PlaybackStatsSource,
        VolumeGainControl,
        TextureVideoHost,
        VideoFrameCapture,
        VideoStillCapture {
  new _(this.config) {
    _initCurrentPlayer();
  }

  /// Creates the current native player and the app-lifecycle observer. Needs
  /// a Flutter binding and libmdk for this platform (the fvp plugin's build
  /// hook provides it).
  static Future<FvpEngine> create({FvpEngineConfig? config}) async {
    final resolved = config ?? const FvpEngineConfig();
    try {
      final engine = FvpEngine._(resolved);
      if (resolved.forceReopenOnResume) {
        // When the app returns from the background, libmdk's texture may have
        // been dropped; the observer reopens so the picture comes back.
        engine._lifecycleObserver.engine = engine;
        WidgetsBinding.instance.addObserver(engine._lifecycleObserver);
        engine._observerAdded = true;
      }
      return engine;
    } on Object catch (error, stack) {
      throw PlayerException(
        message: 'The fvp engine could not start: $error',
        type: PlayerErrorType.native,
        code: 'fvp_engine_create',
        error: error,
        stackTrace: stack,
      );
    }
  }

  /// The libmdk player currently showing the picture; null before the first
  /// open or after stop.
  _PlayerInstance? _currentPlayer;

  /// A prepare in progress that will become [_currentPlayer] on success;
  /// null while no open is pending.
  _PlayerInstance? _nextPlayer;

  /// Configuration.
  final FvpEngineConfig config;

  late final StreamController<EngineEvent> _events = StreamController.broadcast(sync: true);
  late final ValueNotifier<int?> _textureId = ValueNotifier<int?>(null);
  late final ValueNotifier<Size?> _frameSize = ValueNotifier<Size?>(null);

  Timer? _ticker;

  /// Ticks since the ticker started; the read-rate sample runs every other
  /// tick (2Hz), because reading `mediaInfo` builds lists across FFI and the
  /// bandwidth veto does not need more than that.
  int _tickerTicks = 0;
  Timer? _commitTimer;
  var _disposed = false;
  var _opens = 0; // A sequence number: a stale async open cannot clobber a newer state.
  var _volume = 1.0;

  /// This room's gain in dB; null falls back to [FvpEngineConfig.volumeGainDb].
  int? _gainDb;

  /// The speed the session asked for, re-applied to every player this engine
  /// creates (a new native player starts at 1x).
  var _rate = 1.0;
  EngineMedia? _lastMedia;

  /// The ceiling the last source settled on, and when it opened. An immediate
  /// re-open (another line, another quality, or the next room on the same
  /// network) starts from that step instead of the base; a source that
  /// starts later, or switches from live to a recording, starts at the base.
  int _stableBufferLevel = 0;
  DateTime? _lastOpenAt;

  /// How soon after the previous open a new one still counts as the same
  /// viewing session for the carried ceiling. It is the same 45s the session
  /// keeps a closed player around.
  static const bufferCarryWindow = Duration(seconds: 45);

  /// The players whose textures may still be on screen while their
  /// replacements render a first frame; released once a replacement's texture
  /// is shown. A list, not one, because a slow prepare can supersede a switch
  /// before it commits.
  final List<_PlayerInstance> _fadings = [];

  /// Instances whose open timed out while libmdk's prepare was still running.
  /// They are released once prepare settles, or by [dispose] when it never
  /// does.
  final Set<_PlayerInstance> _abandoned = {};

  final _lifecycleObserver = _TextureLifecycleObserver();
  var _observerAdded = false;
  String? _lastLoggedError;
  DateTime? _lastLoggedErrorAt;

  /// libmdk's build version as `libmdk 0.89.60`; null when it cannot be read.
  /// Fixed for a build, so it is read once.
  static final String? _mdkBuild = () {
    try {
      return fvpBuildName(mdk.version());
    } on Object {
      return null;
    }
  }();

  @override
  Stream<EngineEvent> get events => _events.stream;

  @override
  bool get reportsFrames => false;

  @override
  ValueListenable<int?> get textureId => _textureId;

  @override
  ValueListenable<Size?> get frameSize => _frameSize;

  void _add(EngineEvent event) {
    if (_disposed) return;
    try {
      _events.add(event);
    } on Object catch (error, stack) {
      // A listener threw synchronously inside a libmdk callback; swallowing it
      // keeps the exception out of the native event loop.
      debugPrint('[FvpEngine] event listener error: $error\n$stack');
    }
  }

  /// The settings that stay on a player between sources.
  void _initCurrentPlayer() {
    // Double insurance against the subtitle thread: disable all subtitle
    // tracks on the player instance (the property in configure() is the
    // first layer; this call is the second, after setMedia the 1st track
    // would otherwise be selected automatically).
    final ins = _PlayerInstance(mdk.Player(), config, 'current')
      ..configure()
      ..player.setActiveTracks(mdk.MediaType.subtitle, []);
    _currentPlayer = ins;
    debugPrint('[FvpEngine] init currentPlayer ok');
  }

  /// Binds [ins]'s streams to the engine's event stream. Safe to call again
  /// after a new player was created: it first cancels the previous bindings.
  void _bindCurrentPlayer(_PlayerInstance ins) {
    ins.disposeSubscriptions();
    ins.subscriptions
      ..add(
        ins.player.onStateChanged.listen((event) {
          if (_disposed) return;
          switch (event.newValue) {
            case mdk.PlaybackState.playing:
              _add(const EnginePlaying(playing: true));
            case mdk.PlaybackState.paused:
              _add(const EnginePlaying(playing: false));
            case mdk.PlaybackState.stopped || mdk.PlaybackState.notRunning || mdk.PlaybackState.running:
              break;
          }
        }),
      )
      ..add(
        ins.player.onMediaStatus.listen((event) {
          if (_disposed) return;
          _onStatus(ins, event.newValue);
        }),
      )
      ..add(
        ins.player.onEvent.listen((event) {
          if (_disposed) return;
          // The first decoded frame tells the picture's size when the probe
          // did not (libmdk fills `mediaInfo.video` at load), and it is the
          // moment the texture of a switch can be shown without a black gap.
          if (event.category == 'decoder.video') {
            // libmdk names the decoder it opened in the event's detail; the
            // same category also carries the decoder's output size and a
            // failed open, which name none.
            ins.decoder = fvpDecoderOf(event) ?? ins.decoder;
            ins.hasFrame = true;
            _emitSize(ins);
            _commitTexture(ins);
          }
          _logEvent(event, ins.tag);
        }),
      );
  }

  void _onStatus(_PlayerInstance ins, mdk.MediaStatus status) {
    if (status.test(mdk.MediaStatus.invalid) && ins.hasSource) {
      ins.hasSource = false;
      _stopTicker();
      try {
        ins.player.state = mdk.PlaybackState.stopped;
      } on Object {
        // The player may already be gone.
      }
      _add(
        const EngineError(
          PlayerException(
            message: 'libmdk rejected the source',
            type: PlayerErrorType.source,
            code: 'fvp_source_invalid',
          ),
        ),
      );
      return;
    }
    // `end` is a flag that stays set, so the status callbacks after it would
    // report the completion again.
    if (status.test(mdk.MediaStatus.end) && ins.hasSource && !ins.ended) {
      ins.ended = true;
      _add(const EngineCompleted());
    }
    final buffering = status.test(mdk.MediaStatus.buffering) || status.test(mdk.MediaStatus.stalled);
    if (buffering != ins.buffering) {
      ins.buffering = buffering;
      if (buffering) {
        ins.bufferingSince ??= DateTime.now();
      } else {
        final since = ins.bufferingSince;
        ins.bufferingSince = null;
        // A slow open is already handled by the prepare timeout and the
        // session; counting it here would raise the ceiling on the first
        // source of a weak link before anything ever played.
        // Audio-only media never emits `decoder.video`, so it would never
        // look started; its first `loaded` is the start of playback.
        if (since != null && (ins.hasFrame || ins.audioOnly)) {
          _noteBufferStall(ins, DateTime.now().difference(since));
        }
      }
      _add(EngineBuffering(buffering: buffering));
    }
    if (status.test(mdk.MediaStatus.loaded)) {
      _emitSize(ins);
      // The probe now knows the stream's bit rate: re-apply the base budget so
      // its byte ceiling really holds the base duration (1.25MB for a 4Mbps
      // stream is less than 2s, and the old fixed 1MB was less still).
      if (config.adaptiveBuffer && !ins.budgetAtLoad) {
        ins.budgetAtLoad = true;
        _applyAdaptiveBudget(ins);
      }
    }
  }

  /// Reports one finished stall to the player's ladder and applies the new
  /// step when it went up.
  ///
  /// A stall that the measured throughput says is bandwidth-bound does not
  /// raise the ceiling: more buffer cannot outrun a link slower than the
  /// stream, and the session's line switch and quality downgrade own that
  /// case (the policy answers with its [BufferBudgetPolicy.bandwidthLimited]
  /// flag instead).
  void _noteBufferStall(_PlayerInstance ins, Duration stall) {
    if (!config.adaptiveBuffer || _disposed) return;
    try {
      final escalated = ins.bufferPolicy.noteStall(
        at: DateTime.now(),
        stall: stall,
        live: _live,
        throughputBitsPerSecond: medianOf(ins.bitRates) ?? ins.lastReadRate,
        nominalBitsPerSecond: _nominalBitsPerSecond(ins),
      );
      if (escalated) {
        _applyAdaptiveBudget(ins);
      } else if (ins.bufferPolicy.bandwidthLimited) {
        debugPrint(
          '[${ins.tag}] fvp buffer budget held: ${stall.inMilliseconds}ms stall, throughput below the stream rate',
        );
      }
    } on Object catch (error) {
      debugPrint('[${ins.tag}] fvp buffer budget stall failed: $error');
    }
  }

  /// The step a re-open inherits: only an immediate one, and only from a
  /// source of the same kind, so a new room does not pay the previous room's
  /// latency forever (the policy decays it after a quiet spell anyway).
  int _carriedBufferLevel(EngineMedia media) {
    final previous = _lastMedia;
    final openedAt = _lastOpenAt;
    if (previous == null || openedAt == null) return 0;
    if (previous.onDemand != media.onDemand) return 0;
    return DateTime.now().difference(openedAt) > bufferCarryWindow ? 0 : _stableBufferLevel;
  }

  /// Whether the current source is live rather than a recording; a live one
  /// keeps latency bounded by dropping stale packets once its ceiling grew.
  bool get _live => !(_lastMedia?.onDemand ?? false);

  /// Sends the policy's step to [ins] and logs it, so the panel's buffer row
  /// and the log agree on the ceiling actually handed to libmdk.
  void _applyAdaptiveBudget(_PlayerInstance ins) {
    final nominal = _nominalBitsPerSecond(ins);
    final throughput = medianOf(ins.bitRates);
    final budget = ins.applyBufferBudget(live: _live, bitsPerSecond: nominal ?? throughput);
    _stableBufferLevel = ins.bufferPolicy.level;
    debugPrint('[${ins.tag}] fvp buffer budget -> $budget (level ${ins.bufferPolicy.level})');
  }

  /// The video stream's own bit rate, for the bandwidth check and the byte
  /// ceiling; null while libmdk has not probed it.
  double? _nominalBitsPerSecond(_PlayerInstance ins) {
    try {
      final info = ins.player.mediaInfo;
      final streams = info.video;
      if (streams == null || streams.isEmpty) return null;
      final videoBitRate = _mainVideoStream(streams).codec.bitRate;
      if (videoBitRate <= 0) return null;
      // The byte ceiling must hold the audio packets as well, however small
      // they are next to the video.
      final audioBitRate = info.audio == null || info.audio!.isEmpty ? 0 : info.audio!.first.codec.bitRate;
      return videoBitRate.toDouble() + math.max(0, audioBitRate).toDouble();
    } on Object {
      return null;
    }
  }

  /// Prints a libmdk event that carries an error code, so a failing source
  /// (a dropped connection, a refused line, a decode fault) is visible in
  /// the logs. The `error` field doubles as buffering progress when the
  /// category is `reader.buffering`, which is not an error and is skipped.
  void _logEvent(mdk.MediaEvent event, String tag) {
    if (event.error == 0) return;
    if (event.category == 'reader.buffering') return;
    final line = '[$tag] fvp error: code=${event.error} category=${event.category} detail=${event.detail}';
    // A line that keeps dropping its connection repeats the same fault; log
    // it once per two seconds instead of on every event.
    final now = DateTime.now();
    final last = _lastLoggedErrorAt;
    if (line == _lastLoggedError && last != null && now.difference(last) < const Duration(seconds: 2)) {
      _lastLoggedErrorAt = now;
      return;
    }
    _lastLoggedError = line;
    _lastLoggedErrorAt = now;
    debugPrint(line);
  }

  /// Reports the picture's size of [ins] once per open when it is known.
  void _emitSize(_PlayerInstance? ins) {
    if (_disposed) return;
    final target = ins ?? _currentPlayer;
    if (target == null) return;
    final ({int width, int height})? size;
    try {
      final streams = target.player.mediaInfo.video;
      if (streams == null || streams.isEmpty) return;
      final stream = _mainVideoStream(streams);
      size = fvpDisplaySizeOf(
        width: stream.codec.width,
        height: stream.codec.height,
        par: stream.codec.par,
        rotation: stream.rotation,
      );
    } on Object {
      return;
    }
    if (size == null || size == target.lastSize) {
      _emitFrameRate(target);
      return;
    }
    target.lastSize = size;
    _frameSize.value = Size(size.width.toDouble(), size.height.toDouble());
    _add(EngineVideoSize(size.width, size.height));
    _emitFrameRate(target);
  }

  /// Reports the source's frame rate once per open when it is known. libmdk
  /// fills `mediaInfo.video.codec.frameRate` as the video track is probed
  /// (the `loaded` status), so a line whose rate is missing from the first
  /// probe still reports it once the probe completes.
  void _emitFrameRate(_PlayerInstance target) {
    if (_disposed) return;
    final fps = _videoFrameRate(target);
    if (fps != null && fps != target.lastFrameRate) {
      target.lastFrameRate = fps;
      _add(EngineFrameRate(fps));
    }
  }

  int _durationMs(_PlayerInstance? ins) {
    try {
      return (ins ?? _currentPlayer)?.player.mediaInfo.duration ?? 0;
    } on Object {
      return 0;
    }
  }

  double? _videoFrameRate(_PlayerInstance target) {
    try {
      final streams = target.player.mediaInfo.video;
      return streams == null || streams.isEmpty ? null : _frameRateOf(_mainVideoStream(streams));
    } on Object {
      return null;
    }
  }

  /// The video stream that draws the picture: the first one with a coded
  /// size (a cover art or a broken probe has none), else the first stream.
  /// The size and the frame rate are read off the same stream, so a source
  /// with an extra video track does not report one's size and another's rate.
  mdk.VideoStreamInfo _mainVideoStream(List<mdk.VideoStreamInfo> streams) {
    for (final candidate in streams) {
      if (candidate.codec.width > 0 && candidate.codec.height > 0) return candidate;
    }
    return streams.first;
  }

  /// [stream]'s frame rate when it is a usable rate; null otherwise (the
  /// probe leaves 0, NaN or an infinite value behind).
  double? _frameRateOf(mdk.VideoStreamInfo? stream) {
    try {
      final fps = stream?.codec.frameRate;
      return fps != null && fps.isFinite && fps > 0 ? fps : null;
    } on Object {
      return null;
    }
  }

  /// A one-shot re-check of [ins]' frame rate, run a moment after a switch so
  /// a live source whose frameRate probe lands after prepare is still
  /// reported. [openSeq] guards against a newer open having taken over: only
  /// the instance still showing the picture (the current player) is re-checked.
  void _reopenFrameRateCheck(int openSeq, _PlayerInstance ins) {
    if (_disposed || openSeq != _opens) return;
    if (!identical(_currentPlayer, ins)) return;
    _emitFrameRate(ins);
  }

  /// The per-open properties of [ins]: headers, proxy and the decoder order.
  void _applyInstanceProperties(_PlayerInstance ins, EngineMedia media) {
    ins.player
      ..setProperty('avio.headers', media.headers.isEmpty ? '' : fvpHeaderLines(media.headers))
      ..setProperty('avio.http_proxy', media.proxyUrl)
      ..setProperty('avformat.http_proxy', media.proxyUrl)
      ..videoDecoders = fvpVideoDecoders(
        config.platform,
        hardwareDecoding: media.decoder == DecoderMode.hardware && config.hardwareDecoding,
      );
  }

  /// Whether this open was superseded, by a newer open, a stop or a dispose.
  bool _stale(int openSeq) => _disposed || openSeq != _opens;

  /// Drops the next player's reference only when it is still [ins]: a newer
  /// open may already have put its own instance there, and clearing it would
  /// leave that player unreachable (and never released).
  void _dropNext(_PlayerInstance ins) {
    if (identical(_nextPlayer, ins)) _nextPlayer = null;
  }

  /// Shows [ins]'s texture once it has a frame; only then is the picture it
  /// replaced released, so a switch never shows a black or a freed texture.
  void _commitTexture(_PlayerInstance ins) {
    if (_disposed || !identical(_currentPlayer, ins)) return;
    final id = ins.pendingTextureId;
    if (id == null) return;
    ins.pendingTextureId = null;
    _textureId.value = id;
    _commitTimer?.cancel();
    _commitTimer = null;
    _releaseFadings();
  }

  /// Releases the players kept only for their textures while a switch
  /// committed. Their pictures cannot be on screen any more: the new texture
  /// replaced them.
  void _releaseFadings() {
    if (_fadings.isEmpty) return;
    final released = _fadings.toList();
    _fadings.clear();
    for (final fading in released) {
      unawaited(fading.safeDispose());
    }
  }

  /// 【核心 open 双播放器逻辑】
  ///
  /// 1. 创建 nextPlayer（预加载实例），设置媒体，带超时执行 prepare。
  /// 2. prepare 成功：原子切换——旧 current 保留到新画面出帧再释放，
  ///    next 升级为 current，绑定事件、创建 texture、开始输出画面。
  /// 3. prepare 失败 / 超时 / 被更新的 open 取代：销毁 nextPlayer，
  ///    current 保持原样，失败则抛出异常让会话判定该线路失败。
  @override
  Future<void> open(EngineMedia media) async {
    final openSeq = ++_opens;
    final carriedLevel = _carriedBufferLevel(media);
    _stableBufferLevel = carriedLevel;
    _lastMedia = media;
    _lastOpenAt = DateTime.now();
    if (_disposed) return;

    debugPrint('[FvpEngine][seq=$openSeq] open start uri=${media.uri}');
    // 1. 创建 nextPlayer（预加载实例）。
    final nextIns = _PlayerInstance(mdk.Player(), config, 'next', bufferLevel: carriedLevel)
      ..configure(live: !media.onDemand)
      ..player.setActiveTracks(mdk.MediaType.subtitle, []);
    _nextPlayer = nextIns;
    _commitTimer?.cancel();
    _commitTimer = null;

    try {
      // 设置 headers/proxy/decoder。
      _applyInstanceProperties(nextIns, media);
      nextIns.player.media = media.uri.toString();
      final audio = media.audio;
      nextIns.externalAudio = audio != null;
      if (audio != null) {
        // A split stream's sound (A17.6): an external audio source of this
        // player, fetched with the same headers and proxy as the video.
        nextIns.player.setMedia(audio.uri.toString(), mdk.MediaType.audio);
      }
      final start = math.max(0, media.start?.inMilliseconds ?? 0);

      // 带超时的 prepare：超时则放弃该线路，current 维持原样。The native
      // prepare keeps running after a timeout, so the instance is not torn
      // down here: it is released once prepare settles (below).
      final prepared = nextIns.player.prepare(position: start);
      final settled = Completer<void>();
      unawaited(
        prepared.then((_) {}, onError: (Object _) {}).whenComplete(() {
          if (!settled.isCompleted) settled.complete();
        }),
      );

      final int prepareRet;
      try {
        prepareRet = await prepared.timeout(Duration(milliseconds: config.prepareTimeoutMs));
      } on TimeoutException {
        debugPrint('[FvpEngine][seq=$openSeq] next prepare timeout');
        // Not disposed here: the native prepare is still running. The engine
        // holds the instance until its prepare settles, and a dispose of the
        // engine releases whatever never settled.
        _dropNext(nextIns);
        _abandoned.add(nextIns);
        unawaited(
          settled.future.then((_) {
            _abandoned.remove(nextIns);
            return nextIns.safeDispose();
          }),
        );
        throw const _PrepareTimeout();
      }

      if (_stale(openSeq)) {
        debugPrint('[FvpEngine][seq=$openSeq] open discarded, newer open arrived');
        await nextIns.safeDispose();
        _dropNext(nextIns);
        return;
      }

      if (prepareRet < 0) {
        throw PlayerException(
          message: 'libmdk could not prepare the source ($prepareRet)',
          type: PlayerErrorType.source,
          code: 'fvp_open_${prepareRet.clamp(-99, -1)}',
        );
      }

      // ---------------- prepare 成功：执行切换 ----------------
      debugPrint('[FvpEngine][seq=$openSeq] next prepare success, start switch');
      final oldCurrent = _currentPlayer;

      // nextPlayer 设置音视频轨道。
      await _setInstanceVideoTrack(nextIns, enabled: !media.audioOnly);
      if (_stale(openSeq)) {
        await nextIns.safeDispose();
        _dropNext(nextIns);
        return;
      }
      nextIns.hasSource = true;

      // 画面：只有真的有视频轨才建纹理；没有视频的源（电台、纯音频直播）
      // 按 audio-only 处理，而不是让整条线路判失败。
      var hasVideo = false;
      if (!media.audioOnly) {
        try {
          hasVideo = nextIns.player.mediaInfo.video?.isNotEmpty ?? false;
        } on Object {
          hasVideo = false;
        }
      }
      int? textureId;
      if (hasVideo) {
        textureId = await _createInstanceTexture(nextIns, openSeq);
        if (_stale(openSeq)) {
          await nextIns.safeDispose();
          _dropNext(nextIns);
          return;
        }
        if (textureId < 0) {
          throw PlayerException(
            message: 'libmdk could not create the video texture (updateTexture returned $textureId)',
            type: PlayerErrorType.native,
            code: 'fvp_texture_failed',
          );
        }
        nextIns.pendingTextureId = textureId;
      }

      // 状态迁移：先绑定事件，新旧 current 交接，旧画面留在屏上。
      _bindCurrentPlayer(nextIns);
      if (oldCurrent != null) {
        _fadings.add(oldCurrent);
        // A third player would only exist through a switch rate no source
        // produces; release the oldest so a stuck picture cannot pile up.
        while (_fadings.length > 2) {
          unawaited(_fadings.removeAt(0).safeDispose());
        }
      }
      _currentPlayer = nextIns;
      _dropNext(nextIns);
      if (!hasVideo) {
        // No picture in the new source: take the old one down now (its
        // texture belonged to the player being released).
        nextIns.audioOnly = true;
        _textureId.value = null;
        _releaseFadings();
      }
      debugPrint('[FvpEngine][seq=$openSeq] switch done');

      // 新实例开始播放：音量/倍速在起播前就位，避免起播瞬间满音量。
      _gainDb = media.volumeGainDb?.clamp(-FvpEngineConfig.maxVolumeGainDb, FvpEngineConfig.maxVolumeGainDb);
      _applyVolume(nextIns);
      if (_rate != 1) nextIns.player.playbackRate = _rate;
      nextIns.player.state = mdk.PlaybackState.playing;
      if (textureId != null && textureId >= 0 && nextIns.pendingTextureId != null) {
        // Some hardware decoders send no `decoder.video` event: show the new
        // picture anyway once a frame had its chance to arrive.
        _commitTimer = Timer(const Duration(milliseconds: 400), () => _commitTexture(nextIns));
      }

      // 上报时长、帧率。
      final duration = _durationMs(nextIns);
      if (media.onDemand && duration > 0) {
        _add(EngineDuration(Duration(milliseconds: duration)));
      }
      // Report the frame rate now if the probe already filled it; a live
      // source's frameRate often lands after prepare, so a delayed re-check
      // below picks it up once the probe completes.
      _emitFrameRate(nextIns);
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 800)).then((_) => _reopenFrameRateCheck(openSeq, nextIns)),
      );

      _emitSize(nextIns);
      _startTicker();
    } on _PrepareTimeout {
      // The instance is released once its prepare settles, not here.
      throw PlayerException(
        message: 'nextPlayer prepare timeout ${config.prepareTimeoutMs}ms',
        type: PlayerErrorType.source,
        code: 'fvp_prepare_timeout',
      );
    } on PlayerException {
      // nextPlayer 失败，销毁 next，保留 currentPlayer。
      debugPrint('[FvpEngine][seq=$openSeq] next prepare failed, keep current, error rethrow');
      await nextIns.safeDispose();
      _dropNext(nextIns);
      rethrow;
    } on Object catch (error, stack) {
      debugPrint('[FvpEngine][seq=$openSeq] next prepare unknown error $error');
      await nextIns.safeDispose();
      _dropNext(nextIns);
      throw PlayerException(
        message: 'libmdk could not open the source: $error',
        type: PlayerErrorType.source,
        code: 'fvp_open_failed',
        error: error,
        stackTrace: stack,
      );
    }
  }

  /// Reopens the source after the app returns from the background, when
  /// libmdk has dropped its texture and decoder. Re-calling [open] prepares
  /// a fresh native player and re-creates the texture, so a new frame is
  /// pulled through the decoder instead of the last frozen one.
  Future<void> _onAppResumed() async {
    final media = _lastMedia;
    final current = _currentPlayer;
    if (_disposed || current == null || !current.hasSource || media == null) return;
    // An open already in flight knows better than a reopen started here.
    if (_nextPlayer != null) return;
    // A recording resumes where it stopped; a live line has no position to
    // seek to and reopens from its own start.
    final reopened = media.onDemand
        ? media.copyWith(start: Duration(milliseconds: math.max(0, current.player.position)))
        : media;
    try {
      await open(reopened);
    } on Object {
      // A failed reopen keeps the last picture state; the next open
      // recovers it.
    }
  }

  /// Creates the texture of [ins]'s picture (libmdk sizes it to the video's
  /// own frame, so the view keeps the aspect ratio) and returns its id (-1
  /// when it could not be made). The engine shows it once the player draws a
  /// frame; the caller decides whether a missing texture fails the open.
  Future<int> _createInstanceTexture(_PlayerInstance ins, int openSeq) async {
    final id = await ins.player.updateTexture();
    if (_disposed || openSeq != _opens) {
      // A newer open took over while the texture was being made: drop it
      // without showing it.
      if (id >= 0) {
        try {
          await ins.player.updateTexture(width: -1);
        } on Object {
          // The player may already have dropped it.
        }
      }
      return -1;
    }
    if (id >= 0) debugPrint('[${ins.tag}] textureId=$id');
    return id;
  }

  /// Turns [ins]' video track off or on without reopening, as mpv turns its
  /// video output off (`audio-only` mode).
  Future<void> _setInstanceVideoTrack(_PlayerInstance ins, {required bool enabled}) async {
    if (enabled == !ins.audioOnly) return;
    // Turning video off drops the picture, and back on re-reports its size
    // even when it is the same as before.
    if (!enabled) {
      ins
        ..lastSize = null
        ..lastFrameRate = null
        ..mediaInfoReported = false;
    }
    ins.player.setActiveTracks(mdk.MediaType.video, enabled ? const [0] : const []);
    ins.audioOnly = !enabled;
  }

  /// Reports the position of the current source four times a second (mpv's
  /// `time-pos` stream, which the session uses to tell moving playback from
  /// a stall).
  void _startTicker() {
    _stopTicker();
    _tickerTicks = 0;
    _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final ins = _currentPlayer;
      if (_disposed || ins == null || !ins.hasSource) return;
      try {
        _add(EnginePosition(Duration(milliseconds: ins.player.position)));
      } on Object {
        _stopTicker();
        return;
      }
      // Sample the read throughput here, not only when readStats is polled:
      // the panel is closed most of the time, and the bandwidth veto needs a
      // fresh median exactly then. Every other tick (2Hz) is enough, and
      // reading `mediaInfo` builds lists across FFI, so 4Hz is waste.
      if (_tickerTicks.isEven) {
        try {
          _sampleReadRate(ins, ins.player.mediaInfo.bitRate);
        } on Object {
          // A player without media info yet; the next tick tries again.
        }
      }
      _tickerTicks++;
      // A quiet spell gives the extra buffer back, one step per quiet period.
      // While a stall is in progress it is not quiet, however long it lasts:
      // lowering the ceiling then would shrink the buffer exactly when the
      // source needs it.
      if (config.adaptiveBuffer && !ins.buffering && ins.bufferPolicy.noteHealthy(DateTime.now())) {
        _applyAdaptiveBudget(ins);
      }
    });
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
  }

  @override
  Future<void> play() async {
    final ins = _currentPlayer;
    if (_disposed || ins == null) return;
    ins.player.state = mdk.PlaybackState.playing;
  }

  @override
  Future<void> pause() async {
    final ins = _currentPlayer;
    if (_disposed || ins == null) return;
    ins.player.state = mdk.PlaybackState.paused;
  }

  @override
  Future<void> stop() async {
    _opens++;
    _lastMedia = null;
    _stopTicker();
    _commitTimer?.cancel();
    _commitTimer = null;
    if (_disposed) return;
    // 停止 next 预加载。The view stops drawing the texture before the player
    // that owns it is released.
    await _nextPlayer?.safeDispose();
    _nextPlayer = null;
    _textureId.value = null;
    _releaseFadings();

    final curr = _currentPlayer;
    if (curr != null) {
      // Nothing of this source is followed any more: a lingering status or
      // decoder event must not re-report buffering, an end or a size.
      curr.disposeSubscriptions();
      curr.player.state = mdk.PlaybackState.stopped;
      curr
        ..hasSource = false
        ..lastSize = null
        ..pendingTextureId = null;
      _textureId.value = null;
      try {
        await curr.player.updateTexture(width: -1);
      } on Object {
        // The player may already have dropped the texture.
      }
    }
    _frameSize.value = null;
    debugPrint('[FvpEngine] stop');
  }

  @override
  Future<void> seek(Duration position) async {
    final ins = _currentPlayer;
    if (_disposed || ins == null || !ins.hasSource) return;
    await ins.player.seek(position: math.max(0, position.inMilliseconds));
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume.clamp(0, 1).toDouble();
    _applyVolume(_currentPlayer);
  }

  @override
  Future<void> setVolumeGainDb(int? decibels) async {
    _gainDb = decibels?.clamp(-FvpEngineConfig.maxVolumeGainDb, FvpEngineConfig.maxVolumeGainDb);
    _applyVolume(_currentPlayer);
  }

  /// libmdk multiplies the source volume; the gain is folded into it (mpv
  /// keeps them apart). A null gain falls back to the configured default, as
  /// `EngineMedia.volumeGainDb` does on mpv.
  void _applyVolume(_PlayerInstance? ins) {
    if (_disposed || ins == null) return;
    final db = (_gainDb ?? config.volumeGainDb).clamp(
      -FvpEngineConfig.maxVolumeGainDb,
      FvpEngineConfig.maxVolumeGainDb,
    );
    final gain = math.pow(10, db / 20).toDouble();
    ins.player.volume = (_volume * gain).clamp(0, 8).toDouble();
  }

  @override
  Future<void> setRate(double rate) async {
    if (_disposed) return;
    _rate = rate.isFinite ? rate.clamp(0.25, 4).toDouble() : 1.0;
    final ins = _currentPlayer;
    if (ins == null) return;
    ins.player.playbackRate = _rate;
  }

  @override
  Future<void> setAudioOnly({required bool enabled}) async {
    final ins = _currentPlayer;
    if (_disposed || ins == null || !ins.hasSource) return;
    await _setInstanceVideoTrack(ins, enabled: !enabled);
    if (enabled) {
      // Video off: libmdk may release the texture, and the view shows its own
      // fill instead of holding a freed id.
      ins.pendingTextureId = null;
      _textureId.value = null;
      return;
    }
    _emitSize(ins);
    final id = await _createInstanceTexture(ins, _opens);
    if (id < 0) return;
    ins.pendingTextureId = id;
    _commitTexture(ins);
  }

  @override
  Future<PlaybackStats> readStats() async {
    final ins = _currentPlayer;
    if (_disposed || ins == null) return const PlaybackStats();
    try {
      final info = ins.player.mediaInfo;
      // A diagnostic of the libmdk media info, once per open. The panel polls
      // readStats each second, so the flag keeps it from spamming. libmdk's
      // MediaInfo carries FFI byte lists, so its own toString (which formats
      // every field) is what can be logged, not jsonEncode of the object.
      if (ins.hasSource && !ins.mediaInfoReported) {
        ins.mediaInfoReported = true;
        debugPrint('fvp mediaInfo: $info');
      }
      final video = info.video?.isEmpty ?? true ? null : _mainVideoStream(info.video!);
      final audio = info.audio?.isEmpty ?? true ? null : info.audio!.first;

      // Seconds of media held in libmdk's cache; the panel's "缓冲" row.
      int? bufferedMs;
      try {
        bufferedMs = ins.player.buffered();
      } on Object {
        bufferedMs = null;
      }
      final bufferSeconds = bufferedMs == null || bufferedMs <= 0 ? null : bufferedMs / 1000;

      // The download speed in bytes a second, for the panel's "网速" row.
      // libmdk updates `mediaInfo.bitRate` to a realtime read throughput in
      // bits a second while playing, but one poll can burst far above the
      // link (a 1.2 Mbps source once read 3.3 Gbps), so the engine reports
      // the median of the last few polls instead of the newest one.
      final bitrate = medianOf(ins.bitRates);
      final downloadBytesPerSecond = bitrate == null ? null : bitrate / 8.0;

      // libmdk's build version (the integer `MDK_version`); shown as
      // "mdk-N" next to the engine name where it is available. There is no
      // FFmpeg version to read. It never changes for a build, so it is read
      // once rather than on every poll.
      final mdkBuild = _mdkBuild;

      // The source's frame rate; libmdk fills it as the video track is
      // probed. Emit an event when it first appears or changes.
      final fps = _frameRateOf(video);
      if (fps != null && fps != ins.lastFrameRate) {
        ins.lastFrameRate = fps;
        _add(EngineFrameRate(fps));
      }

      return PlaybackStats(
        width: video?.codec.width,
        height: video?.codec.height,
        videoFormat: video?.codec.codec,
        // The copied text describes the source the way mpv's `video-codec`
        // and `audio-codec` do, so the same stream reads the same from both
        // engines.
        videoCodec: fvpVideoCodecDescription(video?.codec),
        encoder: _encoderMetadata(video) ?? _encoderMetadata(audio),
        sampleRate: audio?.codec.sampleRate,
        channels: audio?.codec.channels,
        audioBitrate: audio?.codec.bitRate,
        audioCodec: fvpAudioCodecDescription(audio?.codec),
        bufferSeconds: bufferSeconds,
        downloadBytesPerSecond: downloadBytesPerSecond,
        frameRate: fps,
        decodedFrames: _decodedFrames(ins, fps),
        // The panel's “实际解码” row: the decoder libmdk opened, named by its
        // `decoder.video` event (as `MediaCodec` or `FFmpeg`), null until the
        // first one exists.
        hardwareDecoder: ins.decoder,
        // libmdk names the decoder it opened where mpv says `no` for
        // software, so the names that mean software are declared here and the
        // panel can tell a hardware fallback from a deliberate one.
        softwareDecoders: fvpSoftwareDecoders,
        // mpv's `hwdec` reports what was asked for; here that is the hardware
        // decoder order, kept so the panel's “请求解码” row can show the
        // request next to the decoder that actually opened.
        requestedHardwareDecoder: fvpRequestedDecoders(config),
        // The picture is drawn into this engine's own Flutter texture, not by
        // mpv's video output (mpv's `current-vo`), which is what the copied
        // “视频输出” line reports.
        videoOutput: 'texture',
        mpvVersion: mdkBuild,
      );
    } on Object {
      return const PlaybackStats();
    }
  }

  /// Whether a snapshot is already running. libmdk serialises `snapshot`
  /// through one completer per player, so a second request would cancel the
  /// first; one at a time keeps a menu that is pressed twice from exporting
  /// nothing.
  var _capturingFrame = false;

  /// How long a native snapshot may take before the room reports “no frame”.
  /// The renderer answers from its own render thread, which is also the thread
  /// showing video; a stalled source must not hold the menu.
  static const captureTimeout = Duration(seconds: 4);

  @override
  Future<Uint8List?> captureVideoFrame() async {
    final pixels = await _captureRgba();
    if (pixels == null) return null;
    final bytes = await encodeRgbaPng(pixels.rgba, width: pixels.width, height: pixels.height);
    return _disposed ? null : bytes;
  }

  @override
  Future<ui.Image?> captureVideoStill() async {
    final pixels = await _captureRgba();
    if (pixels == null) return null;
    // One copy and one upload, no encoder: the room swaps this in for the
    // texture on the frame the fingers land.
    return await rawRgbaImage(pixels.rgba, width: pixels.width, height: pixels.height);
  }

  /// The current picture as packed RGBA, or null when this generation cannot
  /// supply one. Both the export (PNG) and the zoom still build on it.
  Future<({Uint8List rgba, int width, int height})?> _captureRgba() async {
    final ins = _currentPlayer;
    if (_disposed || ins == null || !ins.hasSource || ins.audioOnly || _capturingFrame) return null;
    final opens = _opens;
    _capturingFrame = true;
    try {
      // libmdk draws the frame it last rendered into the callback and hands
      // back RGBA with an `width * 4` stride. Asking for the displayed size
      // (a quarter turn already applied) exports the picture as the room shows
      // it, without danmaku, controls or the zoom transform.
      final size = _frameSize.value;
      final width = size == null ? 0 : size.width.round();
      final height = size == null ? 0 : size.height.round();
      final raw = await ins.player
          .snapshot(width: width > 0 ? width : null, height: height > 0 ? height : null)
          .timeout(captureTimeout, onTimeout: () => null);
      if (raw == null || raw.isEmpty) return null;
      // The source, the player or the engine may have been replaced while the
      // renderer was busy; a late frame must not be exported as this one.
      if (_disposed || opens != _opens || !identical(_currentPlayer, ins)) return null;
      final pixels = _snapshotPixels(raw, width, height);
      if (pixels == null) return null;
      return pixels;
    } on Object catch (error) {
      debugPrint('[capture] fvp snapshot failed: $error');
      return null;
    } finally {
      _capturingFrame = false;
    }
  }

  /// The packed RGBA picture of one `snapshot` reply, with the size it turned
  /// out to be: the requested size when [raw] holds exactly that many rows,
  /// else the coded size of the video track (libmdk falls back to it when the
  /// renderer cannot scale), or null when the reply is neither.
  ({Uint8List rgba, int width, int height})? _snapshotPixels(Uint8List raw, int width, int height) {
    if (width > 0 && height > 0) {
      final packed = packRgbaRows(raw, width: width, height: height);
      if (packed != null) return (rgba: packed, width: width, height: height);
    }
    try {
      final streams = _currentPlayer?.player.mediaInfo.video;
      if (streams == null || streams.isEmpty) return null;
      final coded = _mainVideoStream(streams).codec;
      final packed = packRgbaRows(raw, width: coded.width, height: coded.height);
      if (packed == null) return null;
      return (rgba: packed, width: coded.width, height: coded.height);
    } on Object {
      return null;
    }
  }

  /// How many samples [readRateWindow] keeps for the median.
  static const readRateWindow = 5;

  /// libmdk's read throughput in bits a second, as the median of the last
  /// [readRateWindow] polls; null until two samples are in.
  ///
  /// A source measured against a rate-capped link tracks its real speed
  /// roughly, but individual polls land anywhere between a third and several
  /// times the truth — a 1.2 Mbps file served at 2.4 Mbps reported 3.3 Gbps
  /// for one poll — so the newest sample alone is unusable for a row that
  /// updates once a second. A zero reading (a stall, a reconnect, or a source
  /// that has not started reading) is not a speed, so enough consecutive
  /// misses drop the old samples and the row falls back to “—”.
  double? _sampleReadRate(_PlayerInstance ins, int bitRate) {
    final samples = ins.bitRates;
    if (bitRate <= 0) {
      if (++ins.bitRateMisses >= readRateWindow) samples.clear();
    } else {
      ins.bitRateMisses = 0;
      samples.add(bitRate.toDouble());
      if (samples.length > readRateWindow) samples.removeAt(0);
    }
    if (samples.length < 2) return null;
    final median = medianOf(samples);
    if (median != null) ins.lastReadRate = median;
    return median;
  }

  /// How many video frames the source has moved past, for the panel's “已解码”
  /// row. libmdk keeps no frame counters — its renderer only drops frames when
  /// it falls behind and does not count them — so the figure is derived the
  /// way mpv's `estimated-frame-number` is: the media time the source has
  /// played times its probed rate. A source with no known rate reports none,
  /// and [PlaybackStats.droppedFrames] stays empty: libmdk never says how many
  /// frames it dropped.
  int? _decodedFrames(_PlayerInstance ins, double? fps) {
    if (fps == null) return null;
    try {
      final position = ins.player.position;
      if (position <= 0) return 0;
      return (position * fps / 1000).round();
    } on Object {
      return null;
    }
  }

  /// The encoder tag the source streamer wrote into a track's metadata
  /// (OBS writes `obs-output module …` on the video track). Some sources spell
  /// the key uppercase, and many carry no encoder tag at all, so both case
  /// variants are read and a missing tag is null.
  String? _encoderMetadata(mdk.StreamInfo? stream) {
    if (stream == null) return null;
    final metadata = stream.metadata;
    final encoder = metadata['encoder'] ?? metadata['ENCODER'];
    return encoder == null || encoder.isEmpty ? null : encoder;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _opens++;
    if (_observerAdded) {
      WidgetsBinding.instance.removeObserver(_lifecycleObserver);
      _observerAdded = false;
    }
    _stopTicker();
    _commitTimer?.cancel();
    _commitTimer = null;

    await _nextPlayer?.safeDispose();
    _nextPlayer = null;
    for (final fading in _fadings) {
      await fading.safeDispose();
    }
    _fadings.clear();
    // A prepare that never settled leaves an instance here; the process is
    // going away, so it is released rather than leaked.
    for (final abandoned in _abandoned) {
      await abandoned.safeDispose();
    }
    _abandoned.clear();
    await _currentPlayer?.safeDispose();
    _currentPlayer = null;

    _textureId.dispose();
    _frameSize.dispose();
    await _events.close();
    debugPrint('[FvpEngine] dispose complete');
  }
}

/// An [EngineFactory] creating [FvpEngine]s with [config].
EngineFactory fvpEngineFactory([FvpEngineConfig? config]) =>
    () => FvpEngine.create(config: config);

/// A prepare that did not answer within [FvpEngineConfig.prepareTimeoutMs].
/// Distinct from [PlayerException] so an open can tell a timed-out instance
/// (its native prepare is still running) from a failed one, which is safe to
/// dispose at once.
final class _PrepareTimeout implements Exception {
  const new();
}

/// Watches the app's lifecycle and asks [FvpEngine] to reopen its source when
/// it comes back to the foreground.
final class _TextureLifecycleObserver extends WidgetsBindingObserver {
  FvpEngine? _engine;

  /// Watches [engine]'s lifecycle.
  set engine(FvpEngine engine) => _engine = engine;

  /// The engine this observer watches.
  FvpEngine? get engine => _engine;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_engine?._onAppResumed());
  }
}
