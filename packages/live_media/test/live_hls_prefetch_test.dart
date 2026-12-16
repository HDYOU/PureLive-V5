import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:live_core/live_core.dart';
import 'package:live_media/live_media.dart';
import 'package:test/test.dart';

void main() {
  test('on-demand HLS and ordinary FLV keep their direct transport', () async {
    final opener = MediaOpener();
    addTearDown(opener.close);
    for (final (format, demand, site) in [
      (StreamFormat.hls, true, 'soop'),
      (StreamFormat.flv, false, 'soop'),
      (StreamFormat.hls, false, 'bilibili'),
    ]) {
      final input = await opener.open(
        LineSource(LivePlayLine('https://media.example.test/live', format: format)),
        site: site,
        onDemand: demand,
      );
      expect(input.route, MediaRoute.direct);
      expect(input.onDemand, demand);
      await input.close();
    }
  });

  for (final site in ['soop', 'twitch', 'youtube', 'royal', 'stripchat']) {
    test('issue240: $site starts bounded parallel HLS reads before the serial engine asks', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final started = Completer<void>();
      final release = Completer<void>();
      final headers = <String?>[];
      var active = 0;
      var peak = 0;
      final subscription = upstream.listen((request) async {
        final response = request.response;
        if (request.uri.path.endsWith('.m3u8')) {
          response.write(
            '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:10\n'
            '#EXTINF:2,\n10.ts\n#EXTINF:2,\n11.ts\n#EXTINF:2,\n12.ts\n#EXTINF:2,\n13.ts\n',
          );
        } else if (request.uri.path.endsWith('/10.ts')) {
          response.add([1, 2, 3]);
        } else {
          headers.add(request.headers.value('x-purelive-fixture'));
          active++;
          if (active > peak) peak = active;
          if (active == 3 && !started.isCompleted) started.complete();
          await release.future;
          active--;
          response.add([1, 2, 3]);
        }
        await response.close().catchError((Object _) {});
      });
      final opener = MediaOpener();
      final client = HttpClient();
      MediaInput? input;
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        client.close(force: true);
        await input?.close();
        await opener.close();
        await subscription.cancel();
        await upstream.close(force: true);
      });
      input = await opener.open(
        LineSource(
          LivePlayLine(
            'http://127.0.0.1:${upstream.port}/live.m3u8',
            format: StreamFormat.hls,
            headers: const {'x-purelive-fixture': 'generated'},
          ),
        ),
        site: site,
      );
      final response = await (await client.getUrl(input.uri)).close();
      final playlist = await utf8.decoder.bind(response).join();
      // The existing window waits for a selected variant to deliver a
      // segment and reload; probing an unselected rendition must not prefetch.
      final first = const LineSplitter()
          .convert(playlist)
          .firstWhere((line) => line.isNotEmpty && !line.startsWith('#'));
      await (await (await client.getUrl(input.uri.resolve(first))).close()).drain<void>();
      await (await (await client.getUrl(input.uri)).close()).drain<void>();
      await started.future.timeout(const Duration(seconds: 2));
      expect(peak, 3);
      expect(input.route, MediaRoute.hlsRelay);
      expect(input.private, isTrue);
      expect(input.proxyUrl, isEmpty);
      expect(headers, everyElement('generated'));
      await input.close();
      expect(input.isUsable, isFalse);
      final stopped = headers.length;
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(headers, hasLength(stopped));
    });
  }

  test('issue241: a three-segment window that slides on keeps serving the next segment', () async {
    // RoyalCams' own shape: #EXT-X-TARGETDURATION 2, three segments listed,
    // and the oldest dropped at every step. A serial engine (mpv, libmdk)
    // reads one segment, and by the time it reloads, the segment it needs is
    // gone from the upstream playlist -- the app then froze for seconds per
    // step. The window must still list it and serve its held bytes.
    var base = 100;
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final subscription = upstream.listen((request) async {
      final response = request.response;
      final path = request.uri.path;
      if (path.endsWith('.m3u8')) {
        response.write('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:$base\n');
        for (var i = 0; i < 3; i++) {
          response.write('#EXTINF:2,\n${base + i}.ts\n');
        }
      } else {
        final sequence = int.tryParse(path.substring(path.lastIndexOf('/') + 1).replaceAll('.ts', ''));
        // The CDN drops a segment as soon as it leaves the window.
        if (sequence == null || sequence < base) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.add([sequence % 256]);
        }
      }
      await response.close().catchError((Object _) {});
    });
    final opener = MediaOpener();
    final client = HttpClient();
    MediaInput? input;
    addTearDown(() async {
      client.close(force: true);
      await input?.close();
      await opener.close();
      await subscription.cancel();
      await upstream.close(force: true);
    });
    Future<List<String>> playlist() async {
      final response = await (await client.getUrl(input!.uri)).close();
      return const LineSplitter().convert(await utf8.decoder.bind(response).join());
    }

    // The relay's own names for the listed segments, in order.
    Future<List<String>> entries() async => [
      for (final line in await playlist())
        if (line.isNotEmpty && !line.startsWith('#')) line,
    ];

    Future<List<int>> body(String name) async {
      final response = await (await client.getUrl(input!.uri.resolve(name))).close();
      final bytes = <int>[];
      await for (final chunk in response) {
        bytes.addAll(chunk);
      }
      return bytes;
    }

    input = await opener.open(
      LineSource(LivePlayLine('http://127.0.0.1:${upstream.port}/chunks.m3u8', format: StreamFormat.hls)),
      site: 'royal',
    );
    expect(input.route, MediaRoute.hlsRelay);

    final first = await entries();
    expect(first, hasLength(3));
    // The engine plays the first segment and reloads; that second serve is
    // what starts the prefetch.
    expect(await body(first.first), [100]);
    await playlist();
    await Future<void>.delayed(const Duration(milliseconds: 800));
    // Now the upstream window turns over twice.
    base = 103;
    await Future<void>.delayed(const Duration(seconds: 2));
    // Upstream no longer lists 101 (and answers it 404), yet the reader still
    // gets it from the window -- this is what stops the freeze.
    expect(await playlist(), containsAll(first.skip(1)));
    expect(await body(first[1]), [101]);
    expect(await body(first[2]), [102]);
  });

  for (final site in ['royal', 'stripchat']) {
    test('issue241[$site]: a reader that stops reloading while its cache fills keeps its segments', () async {
      // mpv and libmdk pause their demuxer when the cache is full, which is
      // several seconds for these 2 s segments. The window must outlive that
      // pause: with the ordinary three idle polls it ended the prefetch and
      // dropped the segment the reader was about to need.
      var base = 200;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = upstream.listen((request) async {
        final response = request.response;
        final path = request.uri.path;
        if (path.endsWith('.m3u8')) {
          response.write('#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXT-X-MEDIA-SEQUENCE:$base\n');
          for (var i = 0; i < 3; i++) {
            response.write('#EXTINF:2,\n${base + i}.ts\n');
          }
        } else {
          final sequence = int.tryParse(path.substring(path.lastIndexOf('/') + 1).replaceAll('.ts', ''));
          if (sequence == null || sequence < base) {
            response.statusCode = HttpStatus.notFound;
          } else {
            response.add([sequence % 256]);
          }
        }
        await response.close().catchError((Object _) {});
      });
      final opener = MediaOpener();
      final client = HttpClient();
      MediaInput? input;
      addTearDown(() async {
        client.close(force: true);
        await input?.close();
        await opener.close();
        await subscription.cancel();
        await upstream.close(force: true);
      });
      Future<List<String>> entries() async {
        final response = await (await client.getUrl(input!.uri)).close();
        return [
          for (final line in const LineSplitter().convert(await utf8.decoder.bind(response).join()))
            if (line.isNotEmpty && !line.startsWith('#')) line,
        ];
      }

      Future<List<int>> body(String name) async {
        final response = await (await client.getUrl(input!.uri.resolve(name))).close();
        final bytes = <int>[];
        await for (final chunk in response) {
          bytes.addAll(chunk);
        }
        return bytes;
      }

      input = await opener.open(
        LineSource(LivePlayLine('http://127.0.0.1:${upstream.port}/chunks.m3u8', format: StreamFormat.hls)),
        site: site,
      );
      final first = await entries();
      expect(await body(first.first), [200]);
      // The second serve starts the prefetch; then the reader goes quiet for
      // longer than three polls while its cache fills.
      await entries();
      await Future<void>.delayed(const Duration(seconds: 5));
      base = 203;
      await Future<void>.delayed(const Duration(seconds: 2));
      final next = await entries();
      expect(next, containsAll(first.skip(1)));
      expect(await body(first[1]), [201]);
    });
  }
}
