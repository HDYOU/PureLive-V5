// W05: pictures stay cached while they are used (a use pushes the deadline
// out again), covers keep the short lifetime, everything else two days.
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_net/live_net.dart';
import 'package:live_ui/live_ui.dart';
import 'package:pure_live/app/image_cache.dart';

/// A repository that keeps its objects in a map: the sliding deadline has to
/// be visible to the next read, which a non-storing provider cannot show.
final class _MemoryRepository extends CacheInfoRepository {
  final Map<String, CacheObject> objects = {};

  @override
  Future<bool> exists() async => true;

  @override
  Future<bool> open() async => true;

  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) async {
    objects[cacheObject.key] = cacheObject;
    return cacheObject.id ?? 1;
  }

  @override
  Future<CacheObject> insert(CacheObject cacheObject, {bool setTouchedToNow = true}) async {
    objects[cacheObject.key] = cacheObject;
    return cacheObject;
  }

  @override
  Future<CacheObject?> get(String key) async => objects[key];

  @override
  Future<int> delete(int id) async => 0;

  @override
  Future<int> deleteAll(Iterable<int> ids) async => 0;

  @override
  Future<int> update(CacheObject cacheObject, {bool setTouchedToNow = true}) async {
    objects[cacheObject.key] = cacheObject;
    return 1;
  }

  @override
  Future<List<CacheObject>> getAllObjects() async => objects.values.toList();

  @override
  Future<List<CacheObject>> getObjectsOverCapacity(int capacity) async => const [];

  @override
  Future<List<CacheObject>> getOldObjects(Duration maxAge) async => const [];

  @override
  Future<bool> close() async => true;

  @override
  Future<void> deleteDataFile() async => objects.clear();
}

final class _NoProxy implements ProxyPolicy {
  const new();

  @override
  ProxyRoute routeFor(String site, Uri url) => const DirectRoute();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('W05: covers keep 30 minutes, every other picture two days', () {
    expect(imageCacheStalePeriod('https://x.example/a.jpg'), const Duration(days: 2));
    expect(imageCacheStalePeriod('https://x.example/a.jpg$coverImageCacheKeySuffix'), const Duration(minutes: 30));
    expect(coverImageStalePeriod, const Duration(minutes: 30));
    expect(imageStalePeriod, const Duration(days: 2));
    final config = appImageCacheConfig(const _NoProxy(), repo: _MemoryRepository(), fileSystem: MemoryCacheSystem());
    expect(config.stalePeriod, const Duration(days: 2), reason: 'the longest deadline a new file gets');
    expect(config.maxNrOfCacheObjects, 320);
  });

  test('W05: a read pushes the deadline out; a stale entry is left alone', () async {
    final repo = _MemoryRepository();
    final files = MemoryCacheSystem();
    final previous = AppImageCache.manager;
    addTearDown(() => AppImageCache.manager = previous);
    AppImageCache.manager = null;
    final manager = AppImageCache.install(() => appImageCacheConfig(const _NoProxy(), repo: repo, fileSystem: files));
    addTearDown(() async {
      AppImageCache.manager = previous;
      await manager.dispose();
    });
    await (await files.createFile('plain.jpg')).writeAsBytes(const [1]);
    await (await files.createFile('cover.jpg')).writeAsBytes(const [1]);
    await (await files.createFile('stale.jpg')).writeAsBytes(const [1]);
    final now = DateTime.now();
    await repo.insert(
      CacheObject(
        'https://x.example/plain.jpg',
        relativePath: 'plain.jpg',
        validTill: now.add(const Duration(hours: 1)),
      ),
    );
    await repo.insert(
      CacheObject(
        'https://x.example/cover.jpg',
        key: 'https://x.example/cover.jpg$coverImageCacheKeySuffix',
        relativePath: 'cover.jpg',
        validTill: now.add(const Duration(days: 2)),
      ),
    );
    await repo.insert(
      CacheObject(
        'https://x.example/stale.jpg',
        relativePath: 'stale.jpg',
        validTill: now.subtract(const Duration(minutes: 1)),
      ),
    );

    final plain = (await manager.getFileFromCache('https://x.example/plain.jpg'))!;
    expect(plain.validTill.isAfter(now.add(const Duration(days: 1, hours: 23))), isTrue, reason: 'two days from use');
    expect(repo.objects['https://x.example/plain.jpg']!.validTill, plain.validTill);

    final cover = (await manager.getFileFromCache('https://x.example/cover.jpg$coverImageCacheKeySuffix'))!;
    final coverLeft = cover.validTill.difference(DateTime.now());
    expect(coverLeft.inMinutes, inInclusiveRange(28, 30), reason: 'a cover download is cut to its 30 minutes');
    expect(cover.validTill, repo.objects['https://x.example/cover.jpg$coverImageCacheKeySuffix']!.validTill);

    final stale = (await manager.getFileFromCache('https://x.example/stale.jpg'))!;
    expect(stale.validTill.isBefore(now), isTrue, reason: 'stale stays stale, the caller downloads again');
  });
}
