import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/image_cache.dart';
import 'package:pure_live/app/image_downloads.dart';

const Key _imageKey = ValueKey('real-cache-decode-image');
const Key _placeholderKey = ValueKey('real-cache-decode-placeholder');
const Key _errorKey = ValueKey('real-cache-decode-error');
const _originalPng = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

void main() {
  for (final canvasFixture in [false, true]) {
    testWidgets(
      canvasFixture
          ? 'real owned cache paints a Canvas-generated 2x2 PNG without tabs'
          : 'real owned cache paints the Popular 68-byte grayscale 1x1 PNG without tabs',
      (tester) async {
        final previousManager = AppImageCache.manager;
        final previousOverrides = HttpOverrides.current;
        HttpServer? server;
        StreamSubscription<HttpRequest>? serving;
        IsolateImageFileService? service;
        BaseCacheManager? manager;
        Uint8List? bytes;
        var requests = 0;
        var responsesClosed = 0;
        String? url;
        final expectedSize = canvasFixture ? 2 : 1;
        try {
          HttpOverrides.global = null;
          expect(HttpOverrides.current, isNull, reason: 'the smoke must use the production worker transport');
          await tester.runAsync(() async {
            bytes = canvasFixture ? await _canvasPng() : base64Decode(_originalPng);
            server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
            final port = server!.port;
            url = 'http://127.0.0.1:$port/fixture.png';
            serving = server!.listen((request) {
              requests++;
              unawaited(() async {
                try {
                  request.response
                    ..statusCode = HttpStatus.ok
                    ..contentLength = bytes!.length;
                  request.response.headers
                    ..contentType = ContentType('image', 'png')
                    ..set(HttpHeaders.cacheControlHeader, 'max-age=3600');
                  request.response.add(bytes!);
                  await request.response.close();
                  responsesClosed++;
                } on Object {
                  // A failed smoke must still be able to dispose its transport.
                }
              }());
            });
            service = IsolateImageFileService(
              directiveFor: (_) => 'DIRECT',
              maxConcurrentDownloads: 1,
              connectTimeout: const Duration(seconds: 2),
            );
            AppImageCache.manager = null;
            manager = AppImageCache.install(
              () => Config(
                'widget-decode-$port',
                repo: NonStoringObjectProvider(),
                fileSystem: MemoryCacheSystem(),
                fileService: service!,
              ),
            );
          });
          expect(AppImageCache.imageRequestFactory, isNotNull);
          // Real image loading must first resolve in the real async zone;
          // delaying there after a fake-zone resolve cannot repair its future.
          await tester.runAsync(() async {
            await tester.pumpWidget(
              LiveUiScope(
                config: LiveUiConfig(
                  imageCacheManager: manager,
                  imageRequestFactory: AppImageCache.imageRequestFactory,
                ),
                child: MaterialApp(
                  home: Scaffold(
                    body: Center(
                      child: SizedBox(
                        width: 251,
                        height: 100,
                        child: LiveNetworkImage(
                          key: _imageKey,
                          url: url!,
                          memCacheWidth: 251,
                          placeholder: (_) => const SizedBox.expand(key: _placeholderKey),
                          error: (_) => const SizedBox.expand(key: _errorKey),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          });

          Finder rawImages() => find.descendant(
            of: find.byKey(_imageKey, skipOffstage: false),
            matching: find.byType(RawImage, skipOffstage: false),
            skipOffstage: false,
          );
          bool paints() {
            for (final element in rawImages().evaluate()) {
              final raw = element.widget as RawImage;
              final object = element.findRenderObject();
              if (raw.image != null &&
                  raw.image!.width == expectedSize &&
                  raw.image!.height == expectedSize &&
                  object is RenderBox &&
                  object.hasSize &&
                  !object.size.isEmpty) {
                return true;
              }
            }
            return false;
          }

          var turns = 0;
          while (turns < 6 && !paints()) {
            turns++;
            await tester.runAsync(() async {
              await tester.pump(const Duration(seconds: 1));
              await Future<void>.delayed(const Duration(seconds: 1));
              await tester.pump();
            });
          }

          final cache = <String, Object?>{};
          await tester.runAsync(() async {
            final file = await manager!.getFileFromCache(url!);
            cache['fileInfo'] = file != null;
            if (file != null) {
              cache['exists'] = file.file.existsSync();
              final stored = await file.file.readAsBytes();
              cache['bytes'] = stored.length;
              cache['bytesMatchFixture'] = _sameBytes(stored, bytes!);
              cache['firstBytes'] = stored.take(12).toList();
            }
          });
          final raw = <Map<String, Object?>>[];
          for (final element in rawImages().evaluate()) {
            final image = element.widget as RawImage;
            final object = element.findRenderObject();
            raw.add({
              'width': image.image?.width,
              'height': image.image?.height,
              'renderSize': object is RenderBox && object.hasSize ? [object.size.width, object.size.height] : null,
            });
          }
          final diagnostic = {
            'fixture': canvasFixture ? 'canvas-2x2' : 'popular-gray-1x1',
            'fixtureBytes': bytes!.length,
            'expectedSize': [expectedSize, expectedSize],
            'turns': turns,
            'requests': requests,
            'responsesClosed': responsesClosed,
            'service': {'active': service!.activeDownloads, 'pending': service!.pendingRequests},
            'managerConcurrent': manager is CacheManager ? (manager! as CacheManager).webHelper.concurrentCalls : null,
            'imageCache': {
              'pending': tester.binding.imageCache.pendingImageCount,
              'live': tester.binding.imageCache.liveImageCount,
              'size': tester.binding.imageCache.currentSize,
            },
            'cacheFile': cache,
            'rawImages': raw,
            'placeholder': find.byKey(_placeholderKey, skipOffstage: false).evaluate().isNotEmpty,
            'error': find.byKey(_errorKey, skipOffstage: false).evaluate().isNotEmpty,
          };
          printOnFailure('real-cache-decode ${jsonEncode(diagnostic)}');
          expect(
            paints(),
            isTrue,
            reason: 'real cache FileInfo must reach a drawable RawImage\n${jsonEncode(diagnostic)}',
          );
          expect(requests, 1);
          expect(cache['bytesMatchFixture'], isTrue);
          expect(tester.takeException(), isNull);
        } finally {
          try {
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(seconds: 1));
            // FCM CacheStore schedules housekeeping at 10s and does not cancel
            // that Timer in dispose. Let it finish with the memory repo open.
            await tester.pump(const Duration(seconds: 10));
            await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
            await tester.pump();
            var closed = false;
            Object? closeError;
            StackTrace? closeStack;
            final closing = manager?.dispose() ?? service?.dispose() ?? Future<void>.value();
            unawaited(
              closing.then<void>(
                (_) {
                  closed = true;
                },
                onError: (Object error, StackTrace stack) {
                  closeError = error;
                  closeStack = stack;
                  closed = true;
                },
              ),
            );
            // Drive both fake-zone continuations and the real worker mailbox;
            // never await a fake-created disposal Future from addTearDown.
            for (var turn = 0; turn < 3 && !closed; turn++) {
              await tester.pump(const Duration(seconds: 1));
              await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
              await tester.pump();
            }
            expect(closed, isTrue, reason: 'owned cache disposal must settle while the test clock is still driven');
            if (closeError != null) Error.throwWithStackTrace(closeError!, closeStack!);
          } finally {
            try {
              await tester.runAsync(() async {
                await serving?.cancel();
                await server?.close(force: true);
              });
            } finally {
              AppImageCache.manager = previousManager;
              HttpOverrides.global = previousOverrides;
            }
          }
        }
      },
    );
  }

  testWidgets(
    'a CDN-rewritten picture (LiveUiConfig.imageUrl) still paints',
    (tester) async {
      final previousManager = AppImageCache.manager;
      final previousOverrides = HttpOverrides.current;
      HttpServer? server;
      IsolateImageFileService? service;
      BaseCacheManager? manager;
      final bytes = base64Decode(_originalPng);
      const cdnImageKey = ValueKey('cdn-img');
      const cdnPlaceholderKey = ValueKey('cdn-ph');
      const cdnErrorKey = ValueKey('cdn-er');
      try {
        HttpOverrides.global = null;
        await tester.runAsync(() async {
          server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final port = server!.port;
          // The "CDN front" is the same loopback server under a /cdn path.
          server!.listen((request) {
            unawaited(() async {
              try {
                request.response
                  ..statusCode = HttpStatus.ok
                  ..contentLength = bytes.length;
                request.response.headers.contentType = ContentType('image', 'png');
                request.response.add(bytes);
                await request.response.close();
              } on Object {
                // A failed smoke must still be able to dispose its transport.
              }
            }());
          });
          final url = 'http://127.0.0.1:$port/fixture.png';
          service = IsolateImageFileService(
            directiveFor: (_) => 'DIRECT',
            maxConcurrentDownloads: 1,
            connectTimeout: const Duration(seconds: 2),
          );
          AppImageCache.manager = null;
          manager = AppImageCache.install(
            () => Config(
              'widget-cdn-$port',
              repo: NonStoringObjectProvider(),
              fileSystem: MemoryCacheSystem(),
              fileService: service!,
            ),
          );
          await tester.pumpWidget(
            LiveUiScope(
              config: LiveUiConfig(
                imageCacheManager: manager,
                // The CDN front rewrites the picture through the loopback
                // server's /cdn path, mirroring the app's gimg0/sogou front.
                imageUrl: (picture, [site]) => 'http://127.0.0.1:$port/cdn/${Uri.encodeComponent(picture)}',
              ),
              child: MaterialApp(
                home: Scaffold(
                  body: Center(
                    child: SizedBox(
                      width: 100,
                      height: 100,
                      child: LiveNetworkImage(
                        key: cdnImageKey,
                        url: url,
                        placeholder: (_) => const SizedBox.expand(key: cdnPlaceholderKey),
                        error: (_) => const SizedBox.expand(key: cdnErrorKey),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        });
        var turns = 0;
        bool paints() {
          for (final element in find
              .descendant(of: find.byKey(cdnImageKey, skipOffstage: false), matching: find.byType(RawImage, skipOffstage: false), skipOffstage: false)
              .evaluate()) {
            final object = element.findRenderObject();
            final raw = element.widget as RawImage;
            if (raw.image != null && raw.image!.width == 1 && object is RenderBox && object.hasSize && !object.size.isEmpty) return true;
          }
          return false;
        }
        while (turns < 6 && !paints()) {
          turns++;
          await tester.runAsync(() async {
            await tester.pump(const Duration(seconds: 1));
            await Future<void>.delayed(const Duration(seconds: 1));
            await tester.pump();
          });
        }
        final diagnostic = {
          'turns': turns,
          'placeholder': find.byKey(cdnPlaceholderKey, skipOffstage: false).evaluate().isNotEmpty,
          'error': find.byKey(cdnErrorKey, skipOffstage: false).evaluate().isNotEmpty,
          'live': tester.binding.imageCache.liveImageCount,
        };
        printOnFailure('cdn-rewrite-paint ${jsonEncode(diagnostic)}');
        expect(paints(), isTrue, reason: 'a CDN-rewritten picture must reach a drawable RawImage\n${jsonEncode(diagnostic)}');
        expect(find.byKey(cdnErrorKey, skipOffstage: false).evaluate().isEmpty, isTrue, reason: 'no error widget may stay on screen\n${jsonEncode(diagnostic)}');
        expect(tester.takeException(), isNull);
      } finally {
        try {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 10));
          await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
          await tester.pump();
          var closed = false;
          Object? closeError;
          StackTrace? closeStack;
          final closing = manager?.dispose() ?? service?.dispose() ?? Future<void>.value();
          unawaited(
            closing.then<void>(
              (_) {
                closed = true;
              },
              onError: (Object error, StackTrace stack) {
                closeError = error;
                closeStack = stack;
                closed = true;
              },
            ),
          );
          for (var turn = 0; turn < 3 && !closed; turn++) {
            await tester.pump(const Duration(seconds: 1));
            await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
            await tester.pump();
          }
          expect(closed, isTrue);
          if (closeError != null) Error.throwWithStackTrace(closeError!, closeStack!);
        } finally {
          await tester.runAsync(() async {
            if (server != null) await server?.close(force: true);
          });
          AppImageCache.manager = previousManager;
          HttpOverrides.global = previousOverrides;
        }
      }
    },
  );
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<Uint8List> _canvasPng() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff2864a0), ui.BlendMode.src);
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(2, 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('Canvas PNG encoding returned no bytes');
    return Uint8List.fromList(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  } finally {
    image?.dispose();
    picture.dispose();
  }
}
