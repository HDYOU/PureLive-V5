import 'package:flutter/widgets.dart';
import 'package:live_ui/src/theme/motion.dart';

/// Cross-fades [child] in when it is replaced (its key changes): a skeleton
/// becoming a card, a placeholder becoming a cover.
///
/// The grids mount their cells in batches (four a frame) and their covers
/// once the list rests; without this the swap reads as a blink — a grey block
/// turning into a picture. The fade is short enough to feel like the picture
/// arriving, and at rest it paints one child at full opacity (no layer).
class FadeSwitcher extends StatelessWidget {
  /// Cross-fades replaced children over [duration].
  const new({required this.child, this.duration = AppMotion.coverFade, super.key});

  /// What to show; a new key cross-fades the old one out.
  final Widget child;

  /// How long the cross-fade takes.
  final Duration duration;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: duration,
    switchInCurve: Curves.easeOut,
    switchOutCurve: Curves.easeIn,
    // The two children share the cell's box for the length of the fade instead
    // of one centring the other.
    layoutBuilder: (current, previous) => Stack(
      fit: StackFit.passthrough,
      alignment: Alignment.topLeft,
      children: [...previous, ?current],
    ),
    child: child,
  );
}
