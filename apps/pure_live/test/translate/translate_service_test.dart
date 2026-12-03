import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:live_net/live_net.dart';
import 'package:pure_live/features/translate/translate_cache.dart';
import 'package:pure_live/features/translate/translate_engines.dart';
import 'package:pure_live/features/translate/translate_scope.dart';
import 'package:pure_live/features/translate/translate_service.dart';

final class _FakeHttp implements LiveHttp {
  final List<LiveRequest> requests = [];

  @override
  Future<LiveResponse> send(LiveRequest request) async {
    requests.add(request);
    final texts = (request.url.queryParametersAll['q'] ?? const []).toList();
    final answer = [
      for (final text in texts)
        [
          ['译文:$text', text],
        ],
    ];
    return LiveResponse(status: 200, bytes: utf8.encode(jsonEncode(answer)), url: request.url);
  }

  @override
  Future<LiveStreamedResponse> open(LiveRequest request) => throw UnimplementedError();

  @override
  void close() {}
}

void main() {
  test('a burst of lines becomes one request, and the cache answers the rest', () async {
    final http = _FakeHttp();
    final service = TranslateService(http: http, cache: TranslateCache(), onPersist: () {})
      ..configure(const TranslateConfig(enabled: true, engines: TranslateEngineSettings(bing: false)));
    final first = await Future.wait([
      service.translate('안녕하세요', TranslateScope.danmaku),
      service.translate('こんにちは', TranslateScope.danmaku),
    ]);
    expect(first, ['译文:안녕하세요', '译文:こんにちは']);
    expect(http.requests, hasLength(1));
    // The same texts come back from the cache, no second request.
    final again = await service.translateAll(['안녕하세요', 'こんにちは'], TranslateScope.danmaku);
    expect(again, first);
    final requests = http.requests;
    expect(requests, hasLength(1));
    expect(service.cache.length, 2);
  });

  test('the target language and a switched-off scope are never sent', () async {
    final http = _FakeHttp();
    final service = TranslateService(http: http, cache: TranslateCache(), onPersist: () {});
    const config = TranslateConfig(
      enabled: true,
      scopes: {TranslateScope.danmaku},
      engines: TranslateEngineSettings(bing: false),
    );
    service.configure(config);
    expect(await service.translate('今天天气不错', TranslateScope.danmaku), isNull);
    expect(await service.translate('안녕하세요', TranslateScope.title), isNull);
    expect(http.requests, isEmpty);
  });
}
