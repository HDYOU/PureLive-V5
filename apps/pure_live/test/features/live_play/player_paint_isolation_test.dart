// The player page draws three things over the picture that move on their own
// clock: the control bars (a 200 ms fade, a clock that ticks once a second),
// the flying danmaku (up to 60 frames a second) and the chat list (lines
// arriving at 200 a second in a busy room). Each of them owns one paint layer,
// so one layer's frame never rebuilds the other two and never touches the
// picture between them.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_danmaku/live_danmaku.dart';
import 'package:live_player/live_player.dart';
import 'package:live_ui/live_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/app/services.dart';
import 'package:pure_live/features/live_play/danmaku/chat_list.dart';
import 'package:pure_live/features/live_play/live_play_page.dart';
import 'package:pure_live/features/live_play/logic/room_orientation.dart';
import 'package:pure_live/routes/app_navigator.dart';
import 'package:pure_live/routes/route_args.dart';
import 'package:pure_live/routes/route_path.dart';

import '../../support.dart';
import 'live_play_support.dart';

const ValueKey<String> _bars = ValueKey<String>('live-play-controls-paint');
const ValueKey<String> _flying = ValueKey<String>('live-play-danmaku-paint');
const ValueKey<String> _list = ValueKey<String>('live-play-chat');

final class _Room {
  new(this.services, this.danmaku);

  final AppServices services;
  final FakeDanmaku danmaku;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() async {
    await tester.pump();
    await Future<void>.delayed(const Duration(seconds: 1));
    await tester.pump();
  });
  await tester.pump();
}

Future<_Room> _pump(WidgetTester tester, {Size size = const Size(400, 900)}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  RoomOrientationChoice.clearSession();
  final services = (await tester.runAsync(testServices))!;
  await tester.runAsync(loadStrings);
  final previous = AppNavigator.toast;
  AppNavigator.toast = (_) {};
  addTearDown(() => AppNavigator.toast = previous);
  final platform = FakeSite(liveRoom(startedAt: DateTime.now().subtract(const Duration(minutes: 30))));
  final danmaku = FakeDanmaku();
  await tester.runAsync(() async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appServicesProvider.overrideWithValue(services),
          sitesProvider.overrideWithValue(SiteRegistry({platform.id: () => platform})),
          danmakuProvider.overrideWithValue(DanmakuRegistry({platform.id: () => danmaku})),
          playbackSessionFactoryProvider.overrideWithValue(({config}) => fakeSession(FakeEngine())),
        ],
        child: MaterialApp(
          theme: const LiveTheme().light,
          home: LivePlayPage(
            route: RouteArgs(
              RoutePath.kLivePlay,
              arguments: LiveRoom(platform: platform.id, roomId: '6', nick: '主播'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await Future<void>.delayed(const Duration(seconds: 1));
    await tester.pump();
  });
  await tester.pump();
  danmaku.emit(const DanmakuReady());
  await _settle(tester);
  return _Room(services, danmaku);
}

Future<void> _close(WidgetTester tester, _Room room) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
  await tester.pump(const Duration(seconds: 5));
  await tester.runAsync(room.services.close);
}

int _sent = 0;

void _chat(FakeDanmaku danmaku, int count) {
  for (var i = 0; i < count; i++) {
    danmaku.emit(
      DanmakuReceived(
        LiveMessage(
          type: LiveMessageType.chat,
          userName: '观众${_sent % 9}',
          message: '第 $_sent 条',
          color: LiveMessageColor.white,
        ),
      ),
    );
    _sent++;
  }
}

/// How many times the element carrying [key] was rebuilt while [body] ran.
Future<int> _builds(WidgetTester tester, Key key, Future<void> Function() body) async {
  var count = 0;
  debugOnRebuildDirtyWidget = (element, _) {
    if (element.widget.key == key) count++;
  };
  try {
    await body();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return count;
}

void main() {
  testWidgets('the bars, the flying danmaku and the chat list each own a layer', (tester) async {
    final room = await _pump(tester);
    try {
      // The list replaces its empty state with its first line.
      _chat(room.danmaku, 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      for (final key in [_bars, _flying, _list]) {
        expect(find.byKey(key), findsOneWidget, reason: '$key exists');
      }
      // A layer is what makes the frame of one invisible to the others.
      final painters = {
        for (final entry in {_bars: _bars, _flying: _flying, _list: _list}.entries)
          entry.value: tester.renderObject(find.byKey(entry.key)),
      };
      for (final entry in painters.entries) {
        expect(
          entry.value.debugNeedsPaint,
          isFalse,
          reason: '${entry.key} starts painted',
        );
      }
      expect(
        find.descendant(of: find.byKey(_bars), matching: find.byKey(_flying)),
        findsNothing,
        reason: 'the bars do not sandwich the flying danmaku in their layer',
      );
      expect(
        find.descendant(of: find.byKey(_flying), matching: find.byKey(_list)),
        findsNothing,
        reason: 'the on-picture list is not inside the flying frame',
      );
      expect(find.byType(ChatList), findsOneWidget);
    } finally {
      await _close(tester, room);
    }
  });

  testWidgets('a busy room repaints the flying frame, not the bars next to it', (tester) async {
    final room = await _pump(tester);
    try {
      final bars = await _builds(tester, _bars, () async {
        for (var f = 0; f < 30; f++) {
          _chat(room.danmaku, 4);
          await tester.pump(const Duration(microseconds: 16667));
        }
      });
      expect(bars, 0, reason: 'the bars keep their layer while danmaku fly under them');
    } finally {
      await _close(tester, room);
    }
  });

  testWidgets('the lines arriving do not rebuild the flying frame or the bars', (tester) async {
    final room = await _pump(tester);
    try {
      final flying = await _builds(tester, _flying, () async {
        for (var f = 0; f < 30; f++) {
          _chat(room.danmaku, 4);
          await tester.pump(const Duration(microseconds: 16667));
        }
      });
      final bars = await _builds(tester, _bars, () async {
        for (var f = 0; f < 30; f++) {
          _chat(room.danmaku, 4);
          await tester.pump(const Duration(microseconds: 16667));
        }
      });
      expect(flying, 0, reason: 'the flying frame is not rebuilt by the list');
      expect(bars, 0, reason: 'the bars are not rebuilt by the list');
    } finally {
      await _close(tester, room);
    }
  });

  testWidgets('the picture itself is under none of the three layers', (tester) async {
    final room = await _pump(tester);
    try {
      _chat(room.danmaku, 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      for (final key in [_bars, _flying, _list]) {
        expect(
          find.ancestor(of: find.byType(LiveVideoView), matching: find.byKey(key)),
          findsNothing,
          reason: 'the picture is not painted again with $key',
        );
      }
      // The video keeps a layer of its own too: a frame of it never carries
      // the bars or the danmaku above it.
      final video = find.ancestor(of: find.byType(LiveVideoView), matching: find.byType(RepaintBoundary)).first;
      expect(find.descendant(of: video, matching: find.byKey(_flying)), findsNothing);
    } finally {
      await _close(tester, room);
    }
  });
}
