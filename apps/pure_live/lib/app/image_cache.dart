import 'dart:io';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:live_net/live_net.dart';
import 'package:live_store/live_store.dart';
import 'package:live_ui/live_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pure_live/app/image_downloads.dart';

/// The platform name image requests are routed under
/// ([ProxyPolicy.routeFor]); the app proxy does not tell platforms apart.
const String imageProxySite = 'image';

/// The disk cache of covers, avatars and emoticons (3.x
/// `CustomImageCacheManager.key`, `pureLiveImagesV2`): its database name and
/// its folder under the temporary directory. Not flutter_cache_manager's
/// default (`libCachedImageData`), whose client ignores the app proxy.
const String appImageCacheKey = 'pureLiveImages';

/// The folder of [appImageCacheKey] under [temporary] (flutter_cache_manager's
/// `IOFileSystem` layout).
Directory appImageCacheFolder(Directory temporary) => Directory(p.join(temporary.path, appImageCacheKey));

/// flutter_cache_manager's download service (3.x
/// `CustomImageCacheManager._createManager`): on an isolate of its own
/// (R01.3), through the app proxy of [proxy], read for each image so a
/// changed setting applies to the next one; idle connections close after
/// 30 s. The directive is [ProxyRoute.directive] as is: Android resolves
/// anything else in it as a host name.
FileService imageFileService(ProxyPolicy proxy) =>
    IsolateImageFileService(directiveFor: (url) => proxy.routeFor(imageProxySite, url).directive);

/// How long a cached picture stays fresh when it is not used again: covers
/// go stale quickly on the platforms (3.x's 30 minutes), every other picture
/// (avatars, emoticons, area artwork) keeps two days.
const Duration coverImageStalePeriod = Duration(minutes: 30);

/// The lifetime of every other cached picture, from its last use.
const Duration imageStalePeriod = Duration(days: 2);

/// The lifetime of the file cached under [key]: covers, which live_ui marks
/// with [coverImageCacheKeySuffix], keep the short one.
Duration imageCacheStalePeriod(String key) =>
    key.endsWith(coverImageCacheKeySuffix) ? coverImageStalePeriod : imageStalePeriod;

/// The image cache's rules (W05): each use of a cached file pushes its
/// deadline out again (see [_OwnedImageCacheManager]), [imageStalePeriod] is
/// the longest of those deadlines, at most 320 files, downloads through
/// [proxy]. [repo] and [fileSystem] replace the on-disk ones in tests.
Config appImageCacheConfig(ProxyPolicy proxy, {CacheInfoRepository? repo, FileSystem? fileSystem}) {
  const stalePeriod = imageStalePeriod;
  const maxNrOfCacheObjects = 320;
  final fileService = imageFileService(proxy);
  if (repo == null || fileSystem == null) {
    return Config(
      appImageCacheKey,
      stalePeriod: stalePeriod,
      maxNrOfCacheObjects: maxNrOfCacheObjects,
      fileService: fileService,
    );
  }
  return Config(
    appImageCacheKey,
    stalePeriod: stalePeriod,
    maxNrOfCacheObjects: maxNrOfCacheObjects,
    repo: repo,
    fileSystem: fileSystem,
    fileService: fileService,
  );
}

/// The app's image cache manager (Q02.1): live_ui's covers and avatars
/// (`LiveUiConfig.imageCacheManager`), the flying danmaku's emoticons and
/// the data page's clearing all use it.
abstract final class AppImageCache {
  /// The manager; null until [install] (tests and widgets outside the app
  /// fall back to their defaults).
  static BaseCacheManager? manager;

  /// The meta key set once flutter_cache_manager's default cache, which
  /// earlier versions filled, was emptied.
  static const String legacyClearedKey = 'images.legacyCacheCleared';

  /// The manager, created from [config] the first time.
  static BaseCacheManager install(Config Function() config) => manager ??= _create(config());

  static BaseCacheManager _create(Config config) {
    final service = config.fileService;
    return service is IsolateImageFileService ? _OwnedImageCacheManager(config, service) : CacheManager(config);
  }

  /// The optional UI ownership bridge belongs to the currently installed
  /// manager, so tests or a replaced manager cannot retain a stale downloader.
  static LiveImageRequestFactory? get imageRequestFactory {
    final current = manager;
    return current is _OwnedImageCacheManager ? current.acquireImage : null;
  }

  /// Empties the old default cache with [clearLegacy] unless [meta] says it
  /// was done; a failure is tried again at the next start.
  static Future<void> clearLegacyOnce(MetaStore meta, Future<void> Function() clearLegacy) async {
    if (await meta.get(legacyClearedKey) != null) return;
    try {
      await clearLegacy();
      await meta.set(legacyClearedKey, '1');
    } on Object {
      // Left for the next start.
    }
  }
}

/// Managed widgets have their own Flutter memory key, while every disk/cache
/// operation still uses the established canonical key. An unmanaged consumer
/// explicitly pins that same key until its stream or download finishes, so
/// leaving a page cannot pause an independently visible shared image.
final class _OwnedImageCacheManager extends CacheManager {
  new(super.config, this._downloads);

  final IsolateImageFileService _downloads;

  String _canonical(String url, String? key) => IsolateImageFileService.canonicalManagedKey(key) ?? key ?? url;

  LiveImageRequestHandle acquireImage({required String url, required String cacheKey}) =>
      _ImageRequestHandle(_downloads.acquire(url: url, key: cacheKey));

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    final canonical = _canonical(url, key);
    final managed = IsolateImageFileService.isManagedKey(key);
    final pin = managed ? null : _downloads.acquire(url: url, key: canonical);
    try {
      yield* super.getFileStream(
        url,
        key: canonical,
        headers: pin == null ? headers : {...?headers, ...pin.headers},
        withProgress: withProgress,
      );
    } finally {
      pin?.dispose();
    }
  }

  @override
  Future<FileInfo> downloadFile(String url, {String? key, Map<String, String>? authHeaders, bool force = false}) async {
    final canonical = _canonical(url, key);
    final pin = _downloads.acquire(url: url, key: canonical);
    try {
      final info = await super.downloadFile(
        url,
        key: canonical,
        authHeaders: {...?authHeaders, ...pin.headers},
        force: force,
      );
      // The download service stores every file with the longest lifetime;
      // the entry takes its own one right away (covers the short one).
      return await _slide(canonical, info);
    } finally {
      pin.dispose();
    }
  }

  /// A cache read is a use: a fresh file's deadline moves to
  /// [imageCacheStalePeriod] from now, so a picture that keeps being shown
  /// never has to be downloaded again. A file that already went stale is
  /// returned as is, for the caller to download again.
  @override
  Future<FileInfo?> getFileFromCache(String key, {bool ignoreMemCache = false}) async {
    final canonical = _canonical(key, key);
    final info = await super.getFileFromCache(canonical, ignoreMemCache: ignoreMemCache);
    if (info == null) return null;
    return await _slide(canonical, info);
  }

  /// Rewrites the cache entry behind [info] to expire [imageCacheStalePeriod]
  /// from now (a cover's download is shortened to its 30 minutes by the same
  /// call). The database is only written when the deadline moves by at least
  /// a minute, so a grid rebuilding does not turn into a write storm.
  Future<FileInfo> _slide(String key, FileInfo info) async {
    final now = DateTime.now();
    if (!info.validTill.isAfter(now)) return info;
    final until = now.add(imageCacheStalePeriod(key));
    try {
      final object = await store.retrieveCacheData(key);
      if (object == null) return info;
      if (until.difference(object.validTill).abs() < const Duration(minutes: 1)) return info;
      await store.putFile(object.copyWith(validTill: until));
      return FileInfo(info.file, FileSource.Cache, until, info.originalUrl);
    } on Object {
      // A read must not fail because the bookkeeping did.
      return info;
    }
  }

  @override
  Future<FileInfo?> getFileFromMemory(String key) => super.getFileFromMemory(_canonical(key, key));

  @override
  Future<void> removeFile(String key) => super.removeFile(_canonical(key, key));

  @override
  Future<void> dispose() async {
    await _downloads.dispose();
    await super.dispose();
  }
}

final class _ImageRequestHandle implements LiveImageRequestHandle {
  new(this._lease);

  final ImageDownloadLease _lease;

  @override
  String get cacheKey => _lease.cacheKey;

  @override
  Map<String, String> get headers => _lease.headers;

  @override
  bool canRetry(Object error) => _lease.canRetry(error);

  @override
  void dispose() => _lease.dispose();
}
