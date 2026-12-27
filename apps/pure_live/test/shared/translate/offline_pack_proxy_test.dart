import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/platform/offline_translate.dart';
import 'package:pure_live/shared/translate/translation_offline_controller.dart';

/// The ML Kit pack download is made by Play services, which only ever looks at
/// the process route — so the app pushes its own relay into that route for the
/// duration of one download. These tests pin the directive parsing and the
/// order of the channel calls that do it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('proxyEndpointOf', () {
    test('reads the app relay out of a findProxy directive', () {
      expect(proxyEndpointOf('PROXY 127.0.0.1:7890; DIRECT'), (host: '127.0.0.1', port: 7890));
      expect(proxyEndpointOf('PROXY  10.0.0.2:1080 ;DIRECT'), (host: '10.0.0.2', port: 1080));
      expect(proxyEndpointOf('PROXY [::1]:7890; DIRECT'), (host: '::1', port: 7890));
    });

    test('a direct or unusable directive yields no endpoint', () {
      expect(proxyEndpointOf('DIRECT'), isNull);
      expect(proxyEndpointOf(''), isNull);
      expect(proxyEndpointOf('PROXY 127.0.0.1'), isNull);
      expect(proxyEndpointOf('PROXY 127.0.0.1:0'), isNull);
      expect(proxyEndpointOf('PROXY 127.0.0.1:70000'), isNull);
      expect(proxyEndpointOf('PROXY :7890; DIRECT'), isNull);
    });
  });

  group('TranslationOfflineController language pack download', () {
    late List<MethodCall> calls;

    void mockChannel() {
      calls = [];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('pure_live/offline_translate'),
        (call) async {
          calls.add(call);
          return switch (call.method) {
            'isSupported' => true,
            'listInstalled' => <String>['ja'],
            'setDownloadProxy' => true,
            _ => null,
          };
        },
      );
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('pure_live/offline_translate'),
          null,
        );
        debugDefaultTargetPlatformOverride = null;
      });
    }

    TranslationOfflineController controller(String Function(Uri uri)? proxyResolver) => TranslationOfflineController(
      modelRootDir: Directory.systemTemp.createTempSync('offline_pack_proxy'),
      proxyResolver: proxyResolver,
      onChanged: () {},
    );

    test('routes the pack through the app relay and clears it afterwards', () async {
      mockChannel();
      await controller((_) => 'PROXY 127.0.0.1:7890; DIRECT').downloadLanguage('ja');

      expect(calls.map((c) => c.method).take(2), ['setDownloadProxy', 'downloadModel']);
      expect(calls.first.arguments, {'host': '127.0.0.1', 'port': 7890});
      expect(calls[1].arguments, {'lang': 'ja'});

      await pumpEventQueue();
      expect(calls.last.method, 'setDownloadProxy');
      expect(calls.last.arguments, {'host': null, 'port': null});
    });

    test('a direct proxy still resets the route instead of leaving a stale one', () async {
      mockChannel();
      await controller((_) => 'DIRECT').downloadLanguage('ja');

      expect(calls.first.method, 'setDownloadProxy');
      expect(calls.first.arguments, {'host': null, 'port': null});
      expect(calls.map((c) => c.method), contains('downloadModel'));
    });

    test('no resolver at all leaves the download on the system route', () async {
      mockChannel();
      await controller(null).downloadLanguage('ja');

      expect(calls.first.method, 'setDownloadProxy');
      expect(calls.first.arguments, {'host': null, 'port': null});
    });
  });
}
