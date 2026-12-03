import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_media/live_media.dart';
import 'package:live_player/live_player.dart';

import 'support/fake_engine.dart';

class _Surface extends StatefulWidget {
  const new({required this.attached, required this.detached});
  final VoidCallback attached;
  final VoidCallback detached;
  @override
  State<_Surface> createState() => _SurfaceState();
}

class _SurfaceState extends State<_Surface> {
  @override
  void initState() {
    super.initState();
    widget.attached();
  }

  @override
  void dispose() {
    widget.detached();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Row(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: ColoredBox(color: Color(0xFFFF0000))),
      Expanded(child: ColoredBox(color: Color(0xFF0000FF))),
    ],
  );
}

void main() {
  testWidgets('horizontal reflection changes video pixels while retaining its surface and control direction', (
    tester,
  ) async {
    var attached = 0;
    var detached = 0;
    final mirrored = ValueNotifier(false);
    final surface = _Surface(attached: () => attached++, detached: () => detached++);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 100,
            height: 60,
            child: RepaintBoundary(
              key: const ValueKey('video-frame'),
              child: ValueListenableBuilder<bool>(
                valueListenable: mirrored,
                builder: (context, value, _) => Stack(
                  fit: StackFit.expand,
                  children: [
                    VideoReflection(mirrored: value, child: surface),
                    const Positioned(left: 2, top: 2, width: 8, height: 8, child: ColoredBox(color: Color(0xFF00FF00))),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    Future<ByteData> pixels() async => (await tester.runAsync(() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('video-frame')));
      final image = await boundary.toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!;
    }))!;
    List<int> rgba(ByteData bytes, int x, int y) {
      final offset = (y * 100 + x) * 4;
      return [for (var n = 0; n < 4; n++) bytes.getUint8(offset + n)];
    }

    await tester.pump();
    final initial = await pixels();
    expect(rgba(initial, 20, 30), [255, 0, 0, 255]);
    expect(rgba(initial, 80, 30), [0, 0, 255, 255]);
    mirrored.value = true;
    await tester.pump();
    final reflected = await pixels();
    expect(rgba(reflected, 20, 30), [0, 0, 255, 255]);
    expect(rgba(reflected, 80, 30), [255, 0, 0, 255]);
    expect(rgba(reflected, 5, 5), [0, 255, 0, 255], reason: 'the overlay is outside the reflected video');
    expect(attached, 1);
    expect(detached, 0);
    mirrored.value = false;
    await tester.pump();
    expect(rgba(await pixels(), 20, 30), [255, 0, 0, 255]);
    expect(attached, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(detached, 1);
    mirrored.dispose();
  });

  testWidgets('the texture engine (fvp) reflects its picture the same way', (tester) async {
    final engine = TextureFakeEngine();
    final session = PlaybackSession(engine: () async => engine, opener: MediaOpener());
    await session.open(
      PlaybackRequest(
        site: 'douyu',
        plan: PlaybackPlan.of(LivePlayUrlResolution.lines(const [LivePlayLine('https://a.example/1.flv')])),
      ),
    );
    Future<void> pump({required bool mirrored}) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: LiveVideoView(session: session, mirrored: mirrored, fit: BoxFit.cover),
      ),
    );
    await pump(mirrored: false);
    engine.frameSize.value = const Size(1920, 1080);
    engine.textureId.value = 7;
    await tester.pump();

    Transform reflection() =>
        tester.widget<Transform>(find.ancestor(of: find.byType(Texture), matching: find.byType(Transform)).first);

    // Unmirrored: the picture is drawn as it is.
    expect(reflection().transform.entry(0, 0), 1);

    await pump(mirrored: true);
    // fvp draws into a texture that Flutter paints itself, so the same flip
    // media_kit's Video gets mirrors the picture around the box.
    expect(reflection().transform.entry(0, 0), -1);
    expect(reflection().transform.entry(1, 1), 1, reason: 'horizontal only: the picture is not upside down');

    await pump(mirrored: false);
    expect(reflection().transform.entry(0, 0), 1);
    expect(tester.widget<Texture>(find.byType(Texture)).textureId, 7, reason: 'the texture itself is never rebuilt');

    await session.stop();
    await tester.pump();
    await session.dispose();
  });
}
