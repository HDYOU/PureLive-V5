import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:live_ui/src/widgets/fade_switcher.dart';

/// Shows [placeholder] until the enclosing scrollable comes to rest, then
/// [child].
///
/// A card that scrolls into the cache extent below the viewport during a
/// glide would otherwise start reading and decoding its cover in the frames
/// the glide spends there; four to eight of those at once are the hitch the
/// eye sees just before a list stops. The placeholder keeps the card's size
/// and its place, so nothing jumps when the child takes over.
///
/// Once the child is shown it stays: a scroll after that does not take a
/// decoded cover away. Outside a scrollable the child is shown at once.
class DeferWhileScrolling extends StatefulWidget {
  /// Shows [child] once the enclosing scrollable rests.
  const new({required this.child, required this.placeholder, super.key});

  /// What to show once the list rests (the cover).
  final Widget child;

  /// What to show while it moves (the same size, usually the cover
  /// placeholder).
  final Widget placeholder;

  @override
  State<DeferWhileScrolling> createState() => _DeferWhileScrollingState();
}

class _DeferWhileScrollingState extends State<DeferWhileScrolling> {
  ValueListenable<bool>? _scrolling;
  bool _showing = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = Scrollable.maybeOf(context)?.position.isScrollingNotifier;
    if (!identical(notifier, _scrolling)) {
      _scrolling?.removeListener(_onScroll);
      _scrolling = notifier;
      notifier?.addListener(_onScroll);
    }
    // A list that is not moving (a short one, one at rest, a card outside a
    // scrollable) shows the cover at once.
    if (!(_scrolling?.value ?? false)) _showing = true;
  }

  void _onScroll() {
    if (_showing || !mounted) return;
    if (!(_scrolling?.value ?? true)) setState(() => _showing = true);
  }

  @override
  void dispose() {
    _scrolling?.removeListener(_onScroll);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeSwitcher(
    child: KeyedSubtree(
      key: ValueKey(_showing),
      child: _showing ? widget.child : widget.placeholder,
    ),
  );
}
