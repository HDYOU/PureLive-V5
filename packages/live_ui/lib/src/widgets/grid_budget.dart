import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:live_ui/src/theme/motion.dart';
import 'package:live_ui/src/widgets/fade_switcher.dart';

/// At most this many grid cells mount their card in one frame; the rest show
/// the cell's skeleton and mount on the next frames.
///
/// Cells enter a list a row at a time — two to six on one frame, exactly where
/// a list comes to rest. Each card reads its providers, subscribes a cover and
/// lays its text out; four at a time keeps that under a frame on a mid-range
/// tablet, and the skeletons read as the cards arriving rather than a stutter.
const int gridCellsPerFrame = 4;

/// The grids' cache extent, in logical pixels: enough to build the next row
/// before it enters the viewport, and few enough that a glide does not pay
/// for rows it never reaches (a tablet's row is about 260 high, a phone's
/// 200).
const double gridCacheExtent = 150;

/// The grids' cache extent as the scroll views take it.
const ScrollCacheExtent gridScrollCacheExtent = ScrollCacheExtent.pixels(gridCacheExtent);

/// The cells one frame may mount ([gridCellsPerFrame]); a cell over it shows
/// its skeleton and asks again on the next frame.
///
/// One budget per grid (a page state owns it), not one per cell: the point is
/// how many cells mount together, on the frame the list stops.
final class GridCellBudget {
  /// A budget of [limit] cells a frame.
  new({this.limit = gridCellsPerFrame});

  /// The cells one frame may mount.
  final int limit;

  int _used = 0;
  bool _resetScheduled = false;
  final Set<VoidCallback> _waiting = {};

  /// Uses one of the frame's cells; false when the frame is full, in which
  /// case [again] runs after the next frame starts (the cell shows its
  /// skeleton now and asks again there).
  bool take(VoidCallback again) {
    if (!_resetScheduled) {
      _resetScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _resetScheduled = false;
        _used = 0;
        if (_waiting.isEmpty) return;
        final waiting = _waiting.toList();
        _waiting.clear();
        // Marking the denied cells dirty is what starts the next frame; each
        // of them asks the budget again when it builds.
        for (final wake in waiting) {
          wake();
        }
      });
    }
    if (_used >= limit) {
      _waiting.add(again);
      return false;
    }
    _used++;
    return true;
  }
}

/// Mounts [child] inside the frame's budget, showing [placeholder] until it
/// is admitted, and cross-fades the swap ([AppMotion.coverFade]).
///
/// The child widget is built here, so a cell over the budget never builds it
/// (its providers are not read, its cover is not subscribed).
class GridCellGate extends StatefulWidget {
  /// Mounts [child] within [budget].
  const new({required this.budget, required this.placeholder, required this.child, super.key});

  /// The grid's budget; null mounts at once.
  final GridCellBudget? budget;

  /// The cell's skeleton, the size of the card and without animation.
  final Widget placeholder;

  /// The cell's card.
  final Widget child;

  @override
  State<GridCellGate> createState() => _GridCellGateState();
}

class _GridCellGateState extends State<GridCellGate> {
  bool _admitted = false;

  @override
  Widget build(BuildContext context) {
    if (!_admitted) {
      final budget = widget.budget;
      if (budget != null &&
          !budget.take(() {
            if (mounted) setState(() {});
          })) {
        return FadeSwitcher(
          child: KeyedSubtree(key: const ValueKey('grid-cell-placeholder'), child: widget.placeholder),
        );
      }
      _admitted = true;
    }
    return FadeSwitcher(
      child: KeyedSubtree(key: const ValueKey('grid-cell-card'), child: widget.child),
    );
  }
}
