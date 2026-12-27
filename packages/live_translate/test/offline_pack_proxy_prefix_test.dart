import 'dart:io';

import 'package:live_translate/live_translate.dart';
import 'package:test/test.dart';

/// Every model file is fetched as `前缀 + 原地址`, so a blocked model host only
/// needs a new prefix, not a new build.
void main() {
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('offline_prefix_'));
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('the default prefix fronts the model host', () {
    final manager = OfflineModelPackManager(dir);
    final uri = manager.downloadUriFor(OfflineModelCatalog.sileroVad);

    expect(manager.proxyPrefix, OfflineModelPackManager.defaultProxyPrefix);
    expect(uri.toString(), startsWith('https://proxy.hyou.kdns.fr/https://hf-mirror.com/'));
  });

  test('an empty prefix fetches the address itself', () {
    final manager = OfflineModelPackManager(dir)..proxyPrefix = '  ';
    final uri = manager.downloadUriFor(OfflineModelCatalog.sileroVad);

    expect(uri.toString(), startsWith('https://hf-mirror.com/'));
  });

  test('a custom prefix is used once, with or without its trailing slash', () {
    for (final prefix in ['https://mirror.example/', 'https://mirror.example']) {
      final manager = OfflineModelPackManager(dir, proxyPrefix: prefix)..useChinaMirror = false;
      final uri = manager.downloadUriFor(OfflineModelCatalog.sileroVad);

      expect(uri.toString(), startsWith('https://mirror.example/https://huggingface.co/'));
    }
  });

  test('an address that already carries the prefix is not prefixed twice', () {
    final manager = OfflineModelPackManager(dir);
    final original = manager.downloadUriFor(OfflineModelCatalog.sileroVad);

    expect(manager.throughProxyPrefix(original), original);
  });
}
