import 'package:flutter_test/flutter_test.dart';
import 'package:pure_live/shared/rooms/room_grid.dart';

void main() {
  testWidgets('a frame mounts at most four grid cells; the rest wait one frame', (tester) async {
    final budget = GridCellBudget();
    final woken = <int>[];

    bool ask(int cell) {
      return budget.take(() => woken.add(cell));
    }

    expect([for (var i = 0; i < 8; i++) ask(i)], [true, true, true, true, false, false, false, false]);
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(woken, [4, 5, 6, 7]);

    // A new frame has four more places.
    expect([for (var i = 8; i < 12; i++) ask(i)], [true, true, true, true]);
    expect([for (var i = 12; i < 14; i++) ask(i)], [false, false]);
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(woken, [4, 5, 6, 7, 12, 13]);
  });
}
