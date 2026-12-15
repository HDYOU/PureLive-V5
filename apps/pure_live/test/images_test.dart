import 'package:flutter_test/flutter_test.dart';
import 'package:live_store/live_store.dart';
import 'package:pure_live/shared/images.dart';

import 'support.dart';

void main() {
  test('siteFromImageUrl guesses the platform from the URL host', () {
    expect(siteFromImageUrl('https://i0.hdslb.com/bfs/live/user_img/1.jpg'), 'bilibili');
    expect(siteFromImageUrl('https://dn-douyudc.douyucdn.cn/live/cover.jpg'), 'douyu');
    expect(siteFromImageUrl('https://huyatt-cdn.huya.com/xxx.jpg'), 'huya');
    expect(siteFromImageUrl('https://p16-sign.douyin.com/img/x.jpg'), 'douyin');
    expect(siteFromImageUrl('https://xhscdn.com/img.jpg'), 'xiaohongshu');
    expect(siteFromImageUrl('https://i.bgicdn.com/royal/cover.jpg'), 'royal');
    expect(siteFromImageUrl('https://img.strpst.com/thumbs/1700000000/1_webp'), 'stripchat');
    expect(siteFromImageUrl('https://img.doppiocdn.live/thumbs/1700000000/1_webp'), 'stripchat');
    expect(siteFromImageUrl('https://example.com/img.jpg'), isNull, reason: 'unrecognised host');
    expect(siteFromImageUrl('not a url'), isNull, reason: 'unparseable');
  });

  test('applyImageProxyUrl rewrites through each front; none keeps the URL', () {
    const url = 'https://i0.hdslb.com/bfs/live/user_img/1.jpg';
    expect(applyImageProxyUrl(ImageProxyProvider.none, url), url);
    expect(applyImageProxyUrl(ImageProxyProvider.wsrv, url),
      startsWith('https://wsrv.nl/?url='));
    expect(applyImageProxyUrl(ImageProxyProvider.wp, url), startsWith('https://i2.wp.com/'));
    expect(applyImageProxyUrl(ImageProxyProviderId.fromId('wsrv'), url),
      applyImageProxyUrl(ImageProxyProvider.wsrv, url));
    expect(ImageProxyProviderId.fromId('unknown'), ImageProxyProvider.none);
  });

  test('imageProxyUrl returns the original URL when the switch is off', () async {
    final store = await LiveStore.memory(cipher: FakeCipher());
    addTearDown(store.close);
    const url = 'https://i0.hdslb.com/bfs/live/user_img/1.jpg';
    expect(imageProxyUrl(store.settings, url), url, reason: 'default off');
    await store.settings.set(Settings.enableImageProxy, true);
    await store.settings.set(Settings.imageProxyGlobal, 'wsrv');
    expect(imageProxyUrl(store.settings, url),
      startsWith('https://wsrv.nl/?url='), reason: 'global provider');
    await store.settings.set(Settings.imageProxyGlobal, 'none');
    expect(imageProxyUrl(store.settings, url), url, reason: 'none global');
  });

  test('imageProxyUrl a per-site choice beats the global fallback', () async {
    final store = await LiveStore.memory(cipher: FakeCipher());
    addTearDown(store.close);
    const url = 'https://i0.hdslb.com/bfs/live/user_img/1.jpg';
    await store.settings.setAll({
      Settings.enableImageProxy: true,
      Settings.imageProxyGlobal: 'wp',
      Settings.imageProxySites: {'bilibili': 'wsrv'},
    });
    expect(imageProxyUrl(store.settings, url), startsWith('https://wsrv.nl/?url='));
    await store.settings.set(Settings.imageProxySites, <String, Object?>{});
    expect(imageProxyUrl(store.settings, url), startsWith('https://i2.wp.com/'));
  });
}
