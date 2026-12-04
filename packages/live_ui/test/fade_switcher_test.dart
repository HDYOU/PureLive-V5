import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:live_ui/live_ui.dart';

void main() {
  group('FadeSwitcher', () {
    Widget page(double opacity) => Directionality(
      textDirection: TextDirection.ltr,
      child: FadeSwitcher(
        child: KeyedSubtree(
          key: ValueKey(opacity),
          child: Opacity(
            opacity: opacity,
            child: const SizedBox(width: 100, height: 100, child: ColoredBox(color: Color(0xFF000000))),
          ),
        ),
      ),
    );

    testWidgets('a replaced child cross-fades instead of blinking', (tester) async {
      await tester.pumpWidget(page(0));
      expect(find.byType(ColoredBox), findsOneWidget);

      // The grid's cell takes the skeleton's place: both are in the tree for
      // the length of the fade, the new one rising from 0.
      await tester.pumpWidget(page(1));
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byType(FadeTransition), findsWidgets);
      final fading = tester.widgetList<FadeTransition>(find.byType(FadeTransition)).map((f) => f.opacity.value);
      expect(fading.where((value) => value > 0 && value < 1), isNotEmpty);

      // At rest one child paints, at full opacity (no layer of its own).
      await tester.pumpAndSettle();
      expect(find.byType(ColoredBox), findsOneWidget);
      expect(tester.widget<FadeTransition>(find.byType(FadeTransition).first).opacity.value, 1);

      // The fade is the grid's own length: short enough to read as the
      // picture arriving.
      expect(AppMotion.coverFade, const Duration(milliseconds: 180));
    });
  });
}
