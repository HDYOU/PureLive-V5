import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pure_live/app/services.dart';

/// Persisted phone/desktop background; TV keeps its existing wallpaper settings.
@immutable
final class CustomBackgroundConfig {
  /// Default is disabled and does not change the theme.
  const new({this.kind = 'none', this.file = '', this.color = 0xff172136, this.mask = 0.7, this.fit = 'cover'});

  /// Reads imported settings without allowing arbitrary local paths.
  factory fromJson(Map<String, Object?> value) {
    final kind = value['kind'];
    final file = value['file'];
    final color = value['color'];
    final mask = value['mask'];
    return .new(
      kind: const {'none', 'image', 'color'}.contains(kind) ? kind! as String : 'none',
      file: file is String && CustomBackgroundFiles.ownedName.hasMatch(file) ? file : '',
      color: color is int && color >= 0 && color <= 0xffffffff ? color | 0xff000000 : 0xff172136,
      mask: mask is num && mask.isFinite ? mask.toDouble().clamp(0, 1) : 0.7,
      fit: fits.contains(value['fit']) ? value['fit']! as String : 'cover',
    );
  }

  /// Shared supported image fitting modes for validation, UI and translations.
  static const Set<String> fits = {'cover', 'contain', 'fill'};

  /// none, image or color.
  final String kind;

  /// Only an app-owned basename, never the user's original file path.
  final String file;

  /// Opaque ARGB colour.
  final int color;

  /// Theme-coloured scrim preserving readable page contents.
  final double mask;

  /// Image fitting mode.
  final String fit;

  /// Stable settings representation.
  Map<String, Object?> toJson() => {'kind': kind, 'file': file, 'color': color, 'mask': mask, 'fit': fit};
}

/// Owned, bounded, static PNG copies; originals and unrelated files are untouched.
final class CustomBackgroundFiles {
  /// Uses only this application support folder.
  const new(this.folder);

  /// Private background directory.
  final Future<Directory> folder;

  /// The only filenames eligible for loading or deletion.
  static final RegExp ownedName = RegExp(r'^background-[0-9a-f]+\.png$');

  /// Encoded input limit, before decoding.
  static const int maxBytes = 20 * 1024 * 1024;

  /// Copies the first frame, at most 2560 pixels along either edge.
  Future<String> importImage(File source) async {
    if (await source.length() > maxBytes) throw const FormatException('Image too large');
    final collected = await source
        .openRead(0, maxBytes + 1)
        .fold(BytesBuilder(copy: false), (buffer, chunk) => buffer..add(chunk));
    final bytes = collected.takeBytes();
    if (bytes.isEmpty || bytes.length > maxBytes) throw const FormatException('Image too large or empty');
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      if (width <= 0 || height <= 0 || width * height > 80000000 || math.max(width, height) > 32768) {
        throw const FormatException('Image dimensions too large');
      }
      final factor = math.min(1, math.min(2560 / math.max(width, height), math.sqrt(6000000 / (width * height))));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (width * factor).floor()),
        targetHeight: math.max(1, (height * factor).floor()),
      );
      image = (await codec.getNextFrame()).image;
      final encoded = await image.toByteData(format: ui.ImageByteFormat.png);
      if (encoded == null) throw const FormatException('Image not decodable');
      final dir = await folder;
      await dir.create(recursive: true);
      final name = 'background-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}.png';
      await File(p.join(dir.path, name)).writeAsBytes(encoded.buffer.asUint8List(), flush: true);
      return name;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  /// Resolves only app-owned copies; a backup without its picture falls back.
  Future<File?> resolve(String name) async {
    if (!ownedName.hasMatch(name)) return null;
    final file = File(p.join((await folder).path, name));
    return file.existsSync() ? file : null;
  }

  /// Deletes only obsolete owned copies after settings have been saved.
  Future<void> keepOnly(String name) async {
    final dir = await folder;
    if (!dir.existsSync()) return;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || !ownedName.hasMatch(p.basename(entity.path)) || p.basename(entity.path) == name) continue;
      try {
        await entity.delete();
      } on FileSystemException {
        /* A later replacement can retry. */
      }
    }
  }
}

/// Flattens the stored picture and its scrim into one raster of exactly
/// [pixels]: the wallpaper layer then paints a single 1:1 blit per frame.
///
/// The room's flying danmaku repaint every refresh, and Impeller keeps no
/// raster cache, so a filtered upscale of a multi-megapixel picture plus a
/// full-screen translucent rectangle under it were paid on every one of those
/// frames. Baking once turns that into one unfiltered screen-sized copy, and
/// decodes the source no larger than the screen needs either.
Future<ui.Image> bakeCustomBackground({
  required File file,
  required Size pixels,
  required BoxFit fit,
  required Color scrim,
}) async {
  final width = math.max(1, pixels.width.round());
  final height = math.max(1, pixels.height.round());
  final bytes = await file.readAsBytes();
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? source;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final sourceWidth = descriptor.width;
    final sourceHeight = descriptor.height;
    if (sourceWidth <= 0 || sourceHeight <= 0) throw const FormatException('Image not decodable');
    // Cover needs the whole screen at source resolution; the other fittings
    // never show it larger than 1:1, and never enlarge the source either.
    final scale = math.min(1, math.max(width / sourceWidth, height / sourceHeight));
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (sourceWidth * scale).round()),
      targetHeight: math.max(1, (sourceHeight * scale).round()),
    );
    source = (await codec.getNextFrame()).image;
    final sourceSize = Size(source.width.toDouble(), source.height.toDouble());
    final screen = Size(width.toDouble(), height.toDouble());
    final fitted = applyBoxFit(fit, sourceSize, screen);
    final recorder = ui.PictureRecorder();
    Canvas(recorder)
      ..drawImageRect(
        source,
        Alignment.center.inscribe(fitted.source, Offset.zero & sourceSize),
        Alignment.center.inscribe(fitted.destination, Offset.zero & screen),
        Paint()..filterQuality = FilterQuality.medium,
      )
      ..drawRect(Offset.zero & screen, Paint()..color = scrim);
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(width, height);
    } finally {
      picture.dispose();
    }
  } finally {
    source?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

/// Image selection is supplied by native plugins, and replaceable in tests.
final customBackgroundPickerProvider = Provider<Future<File?> Function()>(
  (ref) =>
      () async => null,
);

/// Private static image store.
final Provider<CustomBackgroundFiles> customBackgroundFilesProvider = Provider(
  (ref) => CustomBackgroundFiles(
    Future.value(Directory(p.join(ref.watch(appServicesProvider).dataRoot.path, 'custom_background'))),
  ),
);

final FutureProviderFamily<File?, String> _imageProvider = FutureProvider.family<File?, String>(
  (ref, name) => ref.watch(customBackgroundFilesProvider).resolve(name),
);

/// The colour a picture box paints around the video: black, or clear while the
/// custom wallpaper shows through the letterbox (A11.12).
Color playerGroundOf(BuildContext context) =>
    CustomBackgroundFrame.visibleOf(context) ? OnVideoColors.clear : OnVideoColors.ground;

/// Paints under the navigator; panels/dialogs retain their accessible surfaces.
class CustomBackgroundFrame extends ConsumerStatefulWidget {
  /// Wraps every phone and desktop page; never owns media decoders.
  const new({required this.child, super.key});

  /// Whether a valid background is currently visible below this context.
  static bool activeOf(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_BackgroundScope>() != null;

  /// Whether the wallpaper is painted right now: one is configured and no page
  /// below asked it off ([CustomBackgroundHider]).
  static bool visibleOf(BuildContext context) {
    final scope = _BackgroundScope.of(context);
    return scope != null && scope.hidden.value == 0;
  }

  /// Application navigator and floating layers.
  final Widget child;

  @override
  ConsumerState<CustomBackgroundFrame> createState() => _CustomBackgroundFrameState();
}

class _CustomBackgroundFrameState extends ConsumerState<CustomBackgroundFrame> {
  /// How many mounted [CustomBackgroundHider]s asked for the picture to stay
  /// off; the frame paints the plain page colour while it is not 0.
  final ValueNotifier<int> _hidden = ValueNotifier<int>(0);

  /// A rebuild for [_hidden] is already queued for the end of this frame.
  bool _hiddenPending = false;

  void _hiddenChanged() {
    // The counter moves while a page builds (the room asks in
    // `didChangeDependencies`), where this frame cannot rebuild itself now.
    if (!mounted || _hiddenPending) return;
    _hiddenPending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _hiddenPending = false;
      if (mounted) setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _hidden.addListener(_hiddenChanged);
  }

  @override
  void dispose() {
    _hidden.removeListener(_hiddenChanged);
    _hidden.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final config = CustomBackgroundConfig.fromJson(watchSetting(ref, Settings.customBackground));
    final file = config.kind == 'image' ? ref.watch(_imageProvider(config.file)).asData?.value : null;
    if (config.kind == 'none' || (config.kind == 'image' && file == null)) return widget.child;
    final theme = Theme.of(context);
    final tokens = LiveColorTokens.of(context);
    final dark = theme.brightness == Brightness.dark;
    final barAlpha = GlassMetrics.surfaceAlpha(blur: true, dark: dark, pureBlack: tokens.isPureBlack);
    // Keep bright wallpapers legible under Light Paper, Dark Theater, and OLED.
    final veilAlpha = config.kind == 'image' ? math.max(config.mask, tokens.isPureBlack ? 0.45 : 0.35) : config.mask;
    return Theme(
      data: theme.copyWith(
        scaffoldBackgroundColor: OnVideoColors.clear,
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: tokens.surface.withValues(alpha: barAlpha),
          surfaceTintColor: OnVideoColors.clear,
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
      ),
      child: _BackgroundScope(
        hidden: _hidden,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (theme.scaffoldBackgroundColor.a > 0) ColoredBox(color: theme.scaffoldBackgroundColor),
            if (_hidden.value == 0)
              Positioned.fill(
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: config.kind == 'color'
                      ? Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(color: Color(config.color)),
                            ColoredBox(color: theme.colorScheme.surface.withValues(alpha: config.mask)),
                          ],
                        )
                      : _BakedBackground(
                          file: file!,
                          fit: BoxFit.values.asNameMap()[config.fit]!,
                          scrim: tokens.canvas.withValues(alpha: veilAlpha),
                        ),
                ),
              ),
            ),
            widget.child,
          ],
        ),
      ),
    );
  }
}

final class _BackgroundScope extends InheritedWidget {
  const new({required this.hidden, required super.child});

  /// How many [CustomBackgroundHider]s asked the wallpaper to stay off.
  final ValueNotifier<int> hidden;

  static _BackgroundScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BackgroundScope>();

  @override
  bool updateShouldNotify(_BackgroundScope oldWidget) => false;
}

/// Keeps the custom wallpaper off while [enabled] and this widget is mounted
/// (`Settings.liveRoomBackground`): the frame then paints the plain page
/// colour, so the flying danmaku does not rasterise over a screen-sized
/// picture. Nesting counts, and the last one to go restores it.
class CustomBackgroundHider extends StatefulWidget {
  /// Creates the hider of [child].
  const new({required this.child, this.enabled = true, super.key});

  /// The page that stays off the wallpaper.
  final Widget child;

  /// Whether to ask the frame for the plain colour.
  final bool enabled;

  @override
  State<CustomBackgroundHider> createState() => _CustomBackgroundHiderState();
}

class _CustomBackgroundHiderState extends State<CustomBackgroundHider> {
  /// The counter of the frame above, if it is painting one.
  ValueNotifier<int>? _scope;

  /// The counter this widget is counted on, while it is.
  ValueNotifier<int>? _hidden;

  void _sync() {
    final next = widget.enabled ? _scope : null;
    if (identical(next, _hidden)) return;
    final previous = _hidden;
    _hidden = next;
    if (previous != null) previous.value--;
    if (next != null) next.value++;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scope = _BackgroundScope.of(context)?.hidden;
    _sync();
  }

  @override
  void didUpdateWidget(CustomBackgroundHider oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    final hidden = _hidden;
    _hidden = null;
    if (hidden != null) hidden.value--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The scope above may only start painting after this page was built (the
    // wallpaper is picked in settings), and a null scope registers no
    // dependency, so it is looked up again here; the frame rebuilds itself at
    // the end of the frame, never during this build.
    _scope = _BackgroundScope.of(context)?.hidden;
    _sync();
    return widget.child;
  }
}

/// The stored picture flattened once per screen size and appearance.
///
/// [RawImage] on the baked copy is one 1:1 blit; while a window resize settles
/// the previous copy is stretched instead of re-baking on every step.
class _BakedBackground extends StatefulWidget {
  const new({required this.file, required this.fit, required this.scrim});

  /// The app-owned picture.
  final File file;

  /// How it fills the screen.
  final BoxFit fit;

  /// The theme scrim baked over it.
  final Color scrim;

  @override
  State<_BakedBackground> createState() => _BakedBackgroundState();
}

class _BakedBackgroundState extends State<_BakedBackground> {
  /// How long a size change may keep changing before the copy is remade.
  static const Duration settle = Duration(milliseconds: 120);

  ui.Image? _baked;
  Size? _bakedPixels;
  Size? _target;
  Timer? _pending;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.maybeOf(context);
    final target = media == null
        ? null
        : Size(media.size.width * media.devicePixelRatio, media.size.height * media.devicePixelRatio);
    if (target == _target) return;
    _target = target;
    _schedule();
  }

  @override
  void didUpdateWidget(_BakedBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path || oldWidget.fit != widget.fit || oldWidget.scrim != widget.scrim) {
      _schedule();
    }
  }

  void _schedule() {
    _pending?.cancel();
    // The first copy is not worth a visible gap; later ones wait out a drag.
    if (_baked == null) {
      unawaited(_bake());
      return;
    }
    _pending = Timer(settle, () => unawaited(_bake()));
  }

  Future<void> _bake() async {
    final pixels = _target;
    if (pixels == null) return;
    final generation = ++_generation;
    ui.Image? baked;
    try {
      baked = await bakeCustomBackground(
        file: widget.file,
        pixels: pixels,
        fit: widget.fit,
        scrim: widget.scrim,
      );
    } on Object {
      // Unreadable or undecodable: the previous copy, or nothing, stays.
      return;
    }
    if (!mounted || generation != _generation) {
      baked.dispose();
      return;
    }
    final previous = _baked;
    setState(() {
      _baked = baked;
      _bakedPixels = pixels;
    });
    previous?.dispose();
  }

  @override
  void dispose() {
    _pending?.cancel();
    _generation++;
    _baked?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final baked = _baked;
    if (baked == null) return const SizedBox.shrink();
    return RepaintBoundary(
      child: RawImage(
        image: baked,
        fit: _bakedPixels == _target ? BoxFit.fill : BoxFit.cover,
        filterQuality: FilterQuality.none,
      ),
    );
  }
}

/// A bounded navigation surface over the static custom wallpaper (`DS-111`).
/// Harmonizes directly with [FrostedSurface] (`sigma: 14`) and `LiveColorTokens`
/// across Light Paper, Dark Theater, and OLED Pure Black.
class CustomBackgroundSurface extends StatelessWidget {
  /// Clips the blur to this surface; an absent or missing wallpaper adds no filter.
  const new({required this.child, super.key});

  /// Navigation content including its own safe areas.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final active = CustomBackgroundFrame.activeOf(context);
    final tokens = LiveColorTokens.of(context);
    if (!active) return ColoredBox(color: tokens.surface, child: child);
    return FrostedSurface(
      radius: 0,
      borderRadius: BorderRadius.zero,
      border: false,
      elevated: false,
      surfaceColor: tokens.surface,
      child: child,
    );
  }
}
