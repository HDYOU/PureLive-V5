import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pure_live/shared/danmaku/danmaku_overlay.dart';
import 'package:pure_live/shared/danmaku/emotes.dart';

// The flying layer's per-frame cost: a frame with messages waiting costs a
// constant number of comparisons on the lane index it already has, not a walk
// of the screen or a rebuild of the lanes' buckets.

LiveMessage _chat(String text, {String id = ''}) =>
    LiveMessage(type: LiveMessageType.chat, userName: 'u', message: text, color: LiveMessageColor.white, messageId: id);

const LiveMessage _local = LiveMessage(
  type: LiveMessageType.chat,
  userName: 'Pure Live',
  message: '本地',
  color: LiveMessageColor.white,
  isLocal: true,
  style: LiveMessageStyle(fontSize: 16, baseSpeed: 100, fontWeight: 500, showStroke: true, strokeWidth: 1),
);

final class _Layer {
  new(this.tester);

  final WidgetTester tester;
  final StreamController<LiveMessage> messages = StreamController.broadcast(sync: true);
  final StreamController<LiveRetraction> retractions = StreamController.broadcast(sync: true);

  Future<void> pump({
    DanmakuLook look = const DanmakuLook(),
    double width = 240,
    double height = 120,
    int? maxVisible = 48,
  }) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: width,
          height: height,
          child: DanmakuOverlay(
            messages: messages.stream,
            retractions: retractions.stream,
            look: look,
            maxVisible: maxVisible,
            emotes: EmoteTable.empty,
          ),
        ),
      ),
    ),
  );

  DanmakuOverlayState get state => tester.state(find.byType(DanmakuOverlay));

  Rect rect(LiveMessage message) => state.rectOf(message)!;

  /// Frames of a display at [hz] for [seconds].
  Future<void> run(double hz, double seconds) async {
    final frame = Duration(microseconds: (Duration.microsecondsPerSecond / hz).round());
    final frames = (seconds * hz).round();
    for (var i = 0; i < frames; i++) {
      await tester.pump(frame);
    }
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await messages.close();
    await retractions.close();
  }
}

void main() {
  testWidgets('a screen whose lanes are all taken rebuilds no lane index while messages wait', (tester) async {
    final layer = _Layer(tester);
    try {
      await layer.pump(look: const DanmakuLook(speed: 200));
      for (var i = 0; i < 8; i++) {
        layer.messages.add(_chat('第$i条'));
      }
      await tester.pump();
      final builds = layer.state.laneBuilds;
      expect(builds, 1, reason: 'the lanes are worked out once for the look in force');
      expect(layer.state.pendingCount, greaterThan(0), reason: 'the lanes took four of the eight at most');
      // Thirty frames with the queue full and every lane still holding its
      // message: the frame's early-out answers, and nothing is rebuilt.
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(layer.state.laneBuilds, builds, reason: 'a waiting frame may not rebuild the lanes or their buckets');
      // And the early-out must not starve them: as the lanes clear they enter.
      await layer.run(60, 3);
      expect(layer.state.pendingCount, 0, reason: 'the waiters enter as each lane clears its gap');
      expect(layer.state.flyingCount, lessThanOrEqualTo(8));
    } finally {
      await layer.close();
    }
  });

  testWidgets('the buckets follow the messages that leave: a lane emptied takes the next one', (tester) async {
    final layer = _Layer(tester);
    try {
      await layer.pump(look: const DanmakuLook(speed: 200));
      final first = _chat('先到的');
      layer.messages.add(first);
      await tester.pump();
      final builds = layer.state.laneBuilds;
      // It flies out; nothing is left in its lane's bucket.
      await layer.run(60, 3);
      expect(layer.state.rectOf(first), isNull);
      final next = _chat('后来的');
      layer.messages.add(next);
      await tester.pump();
      expect(layer.state.rectOf(next), isNotNull, reason: 'an emptied lane takes a message again');
      expect(layer.state.laneBuilds, builds, reason: 'a message leaving costs its own lanes, not a rebuild');
    } finally {
      await layer.close();
    }
  });

  testWidgets('a message composed here enters while the platform fills the screen', (tester) async {
    final layer = _Layer(tester);
    try {
      await layer.pump(look: const DanmakuLook(speed: 60), maxVisible: 1);
      layer.messages.add(_chat('平台的'));
      await tester.pump();
      expect(layer.state.flyingCount, 1);
      layer.messages.add(_local);
      await tester.pump();
      expect(layer.state.rectOf(_local), isNotNull, reason: 'the one the user just sent always gets a place');
      expect(layer.state.flyingCount, 2);
    } finally {
      await layer.close();
    }
  });

  testWidgets('holding a danmaku stands the frame still: no repaint per display frame', (tester) async {
    final layer = _Layer(tester);
    try {
      await layer.pump(look: const DanmakuLook(speed: 60));
      final one = _chat('按住我');
      layer.messages.add(one);
      await layer.run(60, 1);
      final rect = layer.rect(one);
      final at = Offset(math.min(rect.left + 4, 235), rect.center.dy);
      expect(layer.state.pinAt(at), isNotNull);
      await tester.pump();
      final paints = layer.state.paintCount;
      await layer.run(60, 1);
      expect(layer.state.paintCount - paints, lessThan(10), reason: 'a held danmaku does not move, so nothing repaints it');
      // Letting it go puts it back in the screen's moving ones.
      layer.state.unpin();
      await tester.pump();
      final after = layer.state.paintCount;
      await layer.run(60, 1);
      expect(layer.state.paintCount, greaterThan(after), reason: 'it flies on once released');
    } finally {
      await layer.close();
    }
  });
}
