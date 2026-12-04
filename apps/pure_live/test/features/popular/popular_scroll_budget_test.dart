import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_core/live_core.dart';
import 'package:live_net/live_net.dart';
import 'package:live_ui/live_ui.dart';
import 'package:pure_live/shared/rooms/room_feed.dart';
import 'package:pure_live/shared/rooms/room_grid.dart';

/// A cell that mounts its card inside the frame's budget, as `RoomGridCard`
/// does.
class _BudgetCell extends StatefulWidget {
  const new({required this.budget, super.key});

  final GridCellBudget budget;

  @override
  State<_BudgetCell> createState() => _BudgetCellState();
}

class _BudgetCellState extends State<_BudgetCell> {
  bool _mounted = false;

  @override
  Widget build(BuildContext context) {
    if (!_mounted && !widget.budget.take(() {
      if (mounted) setState(() {});
    })) {
      return const Text('skeleton', textDirection: TextDirection.ltr);
    }
    _mounted = true;
    return const SizedBox(height: 40, child: Text('card', textDirection: TextDirection.ltr));
  }
}

LiveRoom _room(int n, {int heat = 0}) => LiveRoom(
  platform: 'douyu',
  roomId: '$n',
  title: 'title $n',
  nick: 'anchor $n',
  popularity: '$heat',
  audienceMetricType: AudienceMetricType.popularity,
  liveStatus: LiveStatus.live,
);

/// Answers the chunks it was given, then nothing more.
final class _Chunks implements RoomSource {
  new(this.chunks);

  final List<RoomChunk> chunks;
  int requests = 0;

  @override
  Future<RoomChunk> next(CancelToken cancel) async =>
      requests < chunks.length ? chunks[requests++] : const RoomChunk([], hasMore: false);

  @override
  RoomSource restart() => _Chunks(chunks);
}

/// The list the page reads: filtered once per fetch, not once per rebuild.
///
/// A page that rebuilds three or four times while a glide settles used to
/// run the visibility filter over every fetched room each time; the getter
/// now answers the same list until the feed's rooms change.
void main() {
  group('RoomFeed.rooms', () {
    test('answers one list until the rooms change', () async {
      final feed = RoomFeed(
        platform: 'douyu',
        source: _Chunks([
          RoomChunk([_room(1), _room(2)], hasMore: true),
          RoomChunk([_room(3)], hasMore: false),
        ]),
        visible: (_) => true,
      );
      addTearDown(feed.dispose);
      await feed.open(count: 2);
      final first = feed.rooms;
      expect(first.map((room) => room.roomId), ['1', '2']);
      // Three rebuilds of one page read one list.
      expect(feed.rooms, same(first));
      expect(feed.rooms, same(first));

      final revision = feed.revision;
      await feed.ensure(3);
      expect(feed.revision, greaterThan(revision));
      final next = feed.rooms;
      expect(next.map((room) => room.roomId), ['1', '2', '3']);
      expect(next, isNot(same(first)));
      expect(feed.rooms, same(next));
      // The rooms the first page answered are the same objects: the grid
      // hands a card that only moved (or that stayed) the widget it built.
      expect(feed.rooms.first, same(first.first));
    });

    test('a visibility change is another list', () async {
      var showEven = true;
      final feed = RoomFeed(
        platform: 'douyu',
        source: _Chunks([RoomChunk([_room(1), _room(2)], hasMore: false)]),
        visible: (room) => showEven || room.roomId == '1',
      );
      addTearDown(feed.dispose);
      await feed.open(count: 2);
      final both = feed.rooms;
      expect(both.length, 2);
      showEven = false;
      feed.visibilityChanged();
      final one = feed.rooms;
      expect(one.length, 1);
      expect(one, isNot(same(both)));
    });
  });

  group('GridCellBudget', () {
    test('a frame mounts four cells', () {
      expect(gridCellsPerFrame, 4);
      final budget = GridCellBudget();
      var asked = 0;
      for (var i = 0; i < 4; i++) {
        expect(budget.take(() => asked++), isTrue);
      }
      // The fifth is over the frame's budget and comes back for the next.
      expect(budget.take(() => asked++), isFalse);
      expect(budget.take(() => asked++), isFalse);
    });

    testWidgets('the cells over the budget mount on the next frames', (tester) async {
      final budget = GridCellBudget();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Column(
            children: [
              for (var i = 0; i < 12; i++) _BudgetCell(key: ValueKey('cell-$i'), budget: budget),
            ],
          ),
        ),
      );
      // One frame mounts four cards; the other eight show the skeleton.
      expect(find.text('card'), findsNWidgets(4));
      expect(find.text('skeleton'), findsNWidgets(8));
      await tester.pump();
      expect(find.text('card'), findsNWidgets(8));
      expect(find.text('skeleton'), findsNWidgets(4));
      await tester.pump();
      expect(find.text('card'), findsNWidgets(12));
      expect(find.text('skeleton'), findsNothing);
      // A cell that mounted once stays mounted: the budget is only for cells
      // entering the list.
      await tester.pump();
      expect(find.text('card'), findsNWidgets(12));
    });
  });

  group('DeferWhileScrolling', () {
    Widget harness() => Directionality(
      textDirection: TextDirection.ltr,
      // A lazy list, as the grid is: a card is built when it enters the
      // cache extent below the viewport, which is exactly when its cover
      // would start decoding.
      child: ListView.builder(
        key: const ValueKey('list'),
        itemCount: 30,
        itemBuilder: (context, i) => SizedBox(
          key: ValueKey('item-$i'),
          height: 200,
          child: DeferWhileScrolling(
            placeholder: Text('placeholder $i', textDirection: TextDirection.ltr),
            child: Text('cover $i', textDirection: TextDirection.ltr),
          ),
        ),
      ),
    );

    testWidgets('a cover waits for the list to rest', (tester) async {
      await tester.pumpWidget(harness());
      // At rest: the covers on screen are shown.
      expect(find.text('cover 0'), findsOneWidget);
      expect(find.text('placeholder 0'), findsNothing);
      // Item 5 is below the cache extent: not built yet.
      expect(find.text('cover 5'), findsNothing);

      // A drag still in the air builds the cards entering below the viewport,
      // and their covers wait: decoding several there is the hitch the eye
      // sees just before the list stops.
      final gesture = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('list'))));
      await gesture.moveBy(const Offset(0, -500));
      // Held still before the finger leaves: no fling carries the list past
      // the item this test watches.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('placeholder 5'), findsOneWidget);
      expect(find.text('cover 5'), findsNothing);

      // Once it rests the cover is built, and a later scroll does not take
      // it away.
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('cover 5'), findsOneWidget);
      expect(find.text('placeholder 5'), findsNothing);

      // A frame later it is still the cover: the placeholder does not come
      // back between frames.
      await tester.pump();
      expect(find.text('cover 5'), findsOneWidget);
      expect(find.text('placeholder 5'), findsNothing);
    });

    testWidgets('outside a scrollable the child is shown at once', (tester) async {
      await tester.pumpWidget(
        const Directionality(
          textDirection: TextDirection.ltr,
          child: DeferWhileScrolling(
            placeholder: Text('placeholder', textDirection: TextDirection.ltr),
            child: Text('cover', textDirection: TextDirection.ltr),
          ),
        ),
      );
      expect(find.text('cover'), findsOneWidget);
      expect(find.text('placeholder'), findsNothing);
    });
  });
}
