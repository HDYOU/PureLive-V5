import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:live_ui/src/scope.dart';
import 'package:live_ui/src/widgets/image_request_scope.dart';
import 'package:live_ui/src/widgets/rust_image_provider.dart';
import 'package:octo_image/octo_image.dart';

/// A cached network image the way 3.x's cards and avatars loaded theirs:
/// the cache manager, headers and cache epoch of [LiveUiScope], a decode
/// width, no fade, and the old picture kept while a new address loads.
///
/// Static formats are decoded by `live_image_codec` on a background isolate
/// ([RustImageProvider]); animated ones (GIF, WebP) stay with Flutter's codec,
/// which is also the fallback when [LiveUiConfig.rustImageDecoding] is off.
class LiveNetworkImage extends StatefulWidget {
  /// Loads [url] (non-empty).
  const new({
    required this.url,
    required this.placeholder,
    required this.error,
    this.memCacheWidth,
    this.memCacheHeight,
    this.imageBuilder,
    this.fit = BoxFit.cover,
    this.filterQuality = FilterQuality.low,
    this.deferWhileFlinging = false,
    super.key,
  });

  /// Image address.
  final String url;

  /// Shown while loading.
  final WidgetBuilder placeholder;

  /// Shown when loading fails.
  final WidgetBuilder error;

  /// Decoded width in physical pixels.
  final int? memCacheWidth;

  /// Decoded height in physical pixels.
  final int? memCacheHeight;

  /// Optional loaded-image presentation using the same managed provider.
  /// Placeholder/error behavior and request ownership remain shared here.
  final ImageWidgetBuilder? imageBuilder;

  /// How the image fills its box.
  final BoxFit fit;

  /// How the decoded picture is scaled to the box (a tiny decode drawn
  /// large with [FilterQuality.medium] reads as a soft blur).
  final FilterQuality filterQuality;

  /// When true, defers acquiring requests and decoding new images while an
  /// ancestor [Scrollable] recommends deferred loading (fast ballistic flings),
  /// loading as soon as scrolling slows down or settles.
  final bool deferWhileFlinging;

  @override
  State<LiveNetworkImage> createState() => _LiveNetworkImageState();
}

class _LiveNetworkImageState extends State<LiveNetworkImage> {
  LiveUiConfig _config = const LiveUiConfig();
  LiveImageRequestFactory? _factory;
  LiveImageRequestHandle? _lease;
  OctoImage? _lastManagedImage;
  String _url = '';
  String _diskKey = '';
  bool _elementActive = true;
  bool _managedActive = false;
  bool _needsSync = true;
  bool _retryUsed = false;
  bool _deferred = false;
  bool _startedLoading = false;
  ScrollPosition? _deferredPosition;
  int _requestGeneration = 0;
  int _childGeneration = 0;
  Timer? _retryTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRequest();
  }

  @override
  void didUpdateWidget(LiveNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncRequest();
  }

  @override
  void deactivate() {
    _elementActive = false;
    _needsSync = true;
    _deferred = false;
    _unwatchDeferredScroll();
    _release();
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _elementActive = true;
    _needsSync = true;
  }

  @override
  void dispose() {
    _elementActive = false;
    _deferred = false;
    _unwatchDeferredScroll();
    _release();
    super.dispose();
  }

  void _watchDeferredScroll() {
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null || identical(position, _deferredPosition)) return;
    _unwatchDeferredScroll();
    _deferredPosition = position;
    position.addListener(_onDeferredScroll);
    position.isScrollingNotifier.addListener(_onDeferredScroll);
  }

  void _unwatchDeferredScroll() {
    final position = _deferredPosition;
    if (position == null) return;
    _deferredPosition = null;
    position.removeListener(_onDeferredScroll);
    position.isScrollingNotifier.removeListener(_onDeferredScroll);
  }

  void _onDeferredScroll() {
    if (!mounted || !_elementActive || !_deferred) return;
    if (Scrollable.recommendDeferredLoadingForContext(context)) return;
    _unwatchDeferredScroll();
    _deferred = false;
    _startedLoading = true;
    _needsSync = true;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _elementActive && _needsSync) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _release() {
    _cancelRetry();
    final lease = _lease;
    _lease = null;
    if (_managedActive || lease != null) _requestGeneration++;
    _managedActive = false;
    lease?.dispose();
  }

  void _syncRequest() {
    _needsSync = false;
    final config = LiveUiScope.of(context);
    final factory = config.imageRequestFactory;
    final diskKey = config.imageCacheKey(widget.url);
    final changed = factory != _factory || widget.url != _url || diskKey != _diskKey;
    final wasActive = _managedActive;
    final previous = _lease;
    _config = config;
    _factory = factory;
    _url = widget.url;
    _diskKey = diskKey;
    if (changed) {
      _cancelRetry();
      _requestGeneration++;
      _retryUsed = false;
      _startedLoading = false;
    }
    if (widget.deferWhileFlinging &&
        !_startedLoading &&
        _elementActive &&
        Scrollable.recommendDeferredLoadingForContext(context)) {
      _deferred = true;
      _release();
      _watchDeferredScroll();
      return;
    }
    _deferred = false;
    _unwatchDeferredScroll();
    if (factory == null) {
      _release();
      _lastManagedImage = null;
      _startedLoading = true;
      return;
    }
    final active =
        _elementActive &&
        LiveImageRequestScope.isActiveOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    if (!active) {
      _release();
      return;
    }
    _startedLoading = true;
    if (previous != null && !changed) return;
    // Acquire before releasing a replacement so a shared URL never briefly
    // loses its only consumer when this widget changes its request identity.
    _lease = factory(url: widget.url, cacheKey: diskKey);
    _managedActive = true;
    _requestGeneration++;
    if (!wasActive) {
      _childGeneration++;
      _retryUsed = false;
    }
    previous?.dispose();
  }

  bool _current(LiveImageRequestHandle lease, int generation) =>
      mounted && _elementActive && _managedActive && identical(_lease, lease) && _requestGeneration == generation;

  void _scheduleRetry(
    LiveImageRequestHandle lease,
    int generation,
    Object error,
    String cacheKey,
    Map<String, String>? headers,
  ) {
    if (!_current(lease, generation) || _retryUsed || !lease.canRetry(error)) return;
    _retryUsed = true;
    final provider = _provider(cacheKey, headers);
    _retryTimer = Timer(const Duration(seconds: 1), () {
      _retryTimer = null;
      if (_current(lease, generation)) unawaited(_retry(lease, generation, provider));
    });
  }

  Future<void> _retry(LiveImageRequestHandle lease, int generation, ImageProvider<Object> provider) async {
    // ImageProvider.evict touches decoded/pending memory only. In particular,
    // do not use CachedNetworkImage.evictFromCache: that also deletes disk data.
    await provider.evict();
    final inner = provider is ResizeImage ? provider.imageProvider : null;
    if (inner != null) await inner.evict();
    if (!_current(lease, generation)) return;
    final next = _factory!(url: widget.url, cacheKey: _diskKey);
    setState(() {
      _lease = next;
      _requestGeneration++;
      _childGeneration++;
    });
    // Keep the one-retry budget for this activation; a second retired error
    // must not become a loop, and real transport failures never enter here.
    lease.dispose();
  }

  /// The provider this widget resolves: the Rust one for the still formats
  /// it reads, cached_network_image's (through [ResizeImage]) otherwise.
  ImageProvider<Object> _provider(String cacheKey, Map<String, String>? headers) {
    final manager = _config.imageCacheManager;
    if (_config.rustImageDecoding && RustImageProvider.handles(widget.url)) {
      return RustImageProvider(
        widget.url,
        cacheKey: cacheKey,
        cacheManager: manager,
        headers: headers,
        maxWidth: widget.memCacheWidth,
        maxHeight: widget.memCacheHeight,
      );
    }
    final provider = CachedNetworkImageProvider(
      widget.url,
      cacheKey: cacheKey,
      cacheManager: manager,
      headers: headers,
    );
    return ResizeImage.resizeIfNeeded(widget.memCacheWidth, widget.memCacheHeight, provider);
  }

  @override
  Widget build(BuildContext context) {
    if (_needsSync) _syncRequest();
    if (_deferred) return widget.placeholder(context);
    final lease = _lease;
    if (_factory != null && (!_managedActive || lease == null)) {
      // Retain the exact managed descriptor and its rendered frame through a
      // tab transition. Never resolve a canonical/unowned replacement here.
      return TickerMode(enabled: false, child: _lastManagedImage ?? widget.placeholder(context));
    }
    final baseHeaders = _config.imageHeaders?.call(widget.url);
    final headers = lease == null ? baseHeaders : <String, String>{...?baseHeaders, ...lease.headers};
    final cacheKey = lease?.cacheKey ?? _config.imageCacheKey(widget.url);
    final generation = _requestGeneration;
    final provider = _provider(cacheKey, headers);
    final image = OctoImage(
      key: _factory == null ? null : ValueKey(_childGeneration),
      image: provider,
      // The decode size lives in the provider for the Rust path, so the
      // resize must not be applied twice.
      imageBuilder: widget.imageBuilder == null ? null : (context, _) => widget.imageBuilder!(context, provider),
      fit: widget.fit,
      filterQuality: widget.filterQuality,
      gaplessPlayback: true,
      fadeInDuration: Duration.zero,
      fadeOutDuration: Duration.zero,
      placeholderBuilder: (context) => widget.placeholder(context),
      errorBuilder: (context, error, _) {
        if (lease != null) {
          _scheduleRetry(lease, generation, error, cacheKey, headers);
        }
        return widget.error(context);
      },
    );
    if (_factory == null) return image;
    _lastManagedImage = image;
    return TickerMode(enabled: true, child: image);
  }
}
