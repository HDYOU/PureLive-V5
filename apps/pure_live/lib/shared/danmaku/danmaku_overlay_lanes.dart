part of 'danmaku_overlay.dart';

extension _DanmakuLanes on DanmakuOverlayState {
  /// Lets waiting messages in: the stale ones go, then at most [DanmakuOverlayState.perFrame]
  /// enter, in their order. The lanes and the counting are taken once for the
  /// frame, not once per waiting message.
  bool _enter() {
    // Nothing waits, or nothing that waits has its pictures yet: a busy room
    // would otherwise walk the queue every frame for nothing.
    if (_pending.isEmpty || _unready >= _pending.length) return false;
    assert(_remotes == _items.where((item) => !item.local).length, 'the platform count drifted');
    // The look's geometry is the frame's, not each waiting message's: worked
    // out once, then handed to every place.
    final look = widget.look;
    final lane = look.lane;
    final top = math.max(look.topMargin, widget.topClearance).clamp(0, _size.height).toDouble();
    final usable = (_size.height * look.area.clamp(0, 1)).clamp(0, _size.height - top - look.bottomMargin).toDouble();
    final lanes = (usable / lane).floor();
    // The screen is full, or every lane's last message has yet to clear its
    // gap, and nothing else waits: the scaffolding below (the blocked lanes,
    // the held set, the per-lane buckets) has no answer to give. The lane
    // index already knows when that changes, so it is asked instead of it.
    if (_scrollWaiters == _pending.length) {
      if (widget.maxVisible case final limit? when _remotes >= limit) return false;
      if (!_lanesStale && _laneLast.length == lanes && _media < _earliestFree()) return false;
    }
    // The top lanes held by standing gifts or top-fixed remote messages: the
    // same set every frame, cleared instead of built.
    final held = _heldScratch..clear();
    for (final item in _items) {
      if (!item.local && item.fixed == LiveMessagePlacement.top) held.add(item.lane);
    }
    // Scrolling lanes overlapped by remote fixed items, computed once per frame
    // when top/bottom fixed styles are active.
    List<bool>? blockedFixedLanes;
    void markBlockedLanes(_Flying item) {
      final blocked = blockedFixedLanes;
      if (blocked == null || lanes <= 0) return;
      final first = math.max(0, ((item.y - top) / lane).floor() - 1);
      final last = math.min(lanes - 1, ((item.y + item.picture.height - top) / lane).ceil());
      for (var i = first; i <= last; i++) {
        if (item.y < top + (i + 1) * lane && item.y + item.picture.height > top + i * lane) {
          blocked[i] = true;
        }
      }
    }

    if ((look.topEnabled || look.bottomEnabled) && lanes > 0) {
      blockedFixedLanes = _blockedLanes(lanes);
      for (final item in _items) {
        if (!item.local && item.fixed != null) markBlockedLanes(item);
      }
    }
    // The lanes' scrolling messages, bucketed once for the frame: asking one
    // lane whether it can take a message then costs that lane's messages, not
    // the whole screen's.
    final buckets = _laneBuckets(lanes, top: top, lane: lane);
    final placed = <_Waiting>{};
    var entered = 0;
    var lanesFull = false;
    for (final waiting in _pending) {
      if (entered >= DanmakuOverlayState.perFrame) break;
      if (!waiting.local && (!widget.running || lanesFull && waiting.placement == LiveMessagePlacement.scroll)) {
        continue;
      }
      if (!waiting.ready) continue;
      if (waiting.local) {
        if (!_placeLocal(waiting)) {
          continue;
        }
      } else {
        final shown = _place(
          waiting,
          lanes: lanes,
          lane: lane,
          top: top,
          held: held,
          blockedFixedLanes: blockedFixedLanes,
          buckets: buckets,
          onRemoteFixedPlaced: markBlockedLanes,
        );
        if (!shown) {
          if (waiting.placement == LiveMessagePlacement.scroll) lanesFull = true;
          continue;
        }
      }
      placed.add(waiting);
      entered++;
    }
    if (placed.isNotEmpty) {
      _pending.removeWhere(placed.contains);
      for (final waiting in placed) {
        if (waiting.remoteScroll) _scrollWaiters--;
      }
    }
    return entered > 0;
  }

  /// The first time some lane may take its next scrolling message: an empty
  /// lane answers now, so a screen with any free lane returns zero.
  Duration _earliestFree() {
    final freeAt = _laneFreeAt;
    if (freeAt.isEmpty) return Duration.zero;
    var earliest = freeAt.first;
    for (var i = 1; i < freeAt.length; i++) {
      final free = freeAt[i];
      if (free < earliest) earliest = free;
    }
    return earliest;
  }

  /// The lanes blocked by fixed items, cleared from the kept buffer when it is
  /// big enough: a frame with a message to place would otherwise hand a fresh
  /// list to the garbage collector every time.
  List<bool> _blockedLanes(int lanes) {
    final scratch = _blockedScratch;
    while (scratch.length < lanes) {
      scratch.add(false);
    }
    scratch.fillRange(0, lanes, false);
    return scratch;
  }

  /// Each lane's scrolling messages of this frame, in screen order: built by
  /// walking the screen once, into lists that are kept and cleared between
  /// frames (a lane that has none keeps an empty list).
  List<List<_Flying>> _laneBuckets(int lanes, {required double top, required double lane}) {
    final buckets = _laneScratch;
    while (buckets.length < lanes) {
      buckets.add(<_Flying>[]);
    }
    // Every kept bucket is emptied, not just the lanes this frame uses: one
    // left holding a message would keep its picture alive for nothing.
    for (final bucket in buckets) {
      if (bucket.isNotEmpty) bucket.clear();
    }
    for (final item in _items) {
      if (item.local || item.fixed != null) continue;
      final first = math.max(0, ((item.y - top) / lane).floor());
      final last = math.min(lanes - 1, ((item.y + item.picture.height - top) / lane).ceil());
      for (var i = first; i <= last; i++) {
        if (!item.overlapsVertically(top + i * lane, top + (i + 1) * lane)) continue;
        buckets[i].add(item);
      }
    }
    return buckets;
  }

  /// [lanes], [lane] and [top] are the frame's spine (worked out once in
  /// [_enter]); [held] the top lanes held by standing gifts or top-fixed
  /// messages.
  bool _place(
    _Waiting waiting, {
    required int lanes,
    required double lane,
    required double top,
    required Set<int> held,
    required List<bool>? blockedFixedLanes,
    required List<List<_Flying>> buckets,
    required void Function(_Flying item) onRemoteFixedPlaced,
  }) {
    final look = widget.look;
    if (widget.maxVisible case final limit? when _remotes >= limit) return false;
    if (lanes <= 0) return false;
    _syncLanes(lanes, top: top, lane: lane);
    final gift = waiting.gift;
    if (gift == LiveGiftTier.precious) {
      return _placeHeld(waiting, top: top, lanes: lanes, held: held, onPlaced: onRemoteFixedPlaced);
    }
    if (gift == null && waiting.placement != LiveMessagePlacement.scroll) {
      return _placeRemoteFixed(waiting, top: top, lanes: lanes, held: held, onPlaced: onRemoteFixedPlaced);
    }
    // A08.12: a gift takes the lanes clear of the bars while there are any.
    var firstLane = 0;
    var lastLane = lanes - 1;
    if (gift != null) {
      final clear = widget.giftClearance;
      final from = math.max(0, ((clear.top - top) / lane).ceil());
      final until = math.min(lanes - 1, ((_size.height - clear.bottom - top) / lane).floor() - 1);
      if (from <= until) (firstLane, lastLane) = (from, until);
    }
    final now = _media;
    final width = _size.width;
    final baseSpeed = look.speed;
    final minSafeTail = width - DanmakuOverlayState.laneGap;
    // PR #346 + #355 + D03.1: the highest lane that can take it now wins, top
    // first, so a lane is reused as soon as its last message is its width plus
    // [DanmakuOverlayState.laneGap] in and the stream packs from the top down
    // instead of leaving a diagonal staircase. Full per-frame vertical
    // overlap, tail-gap, pinned-item, and anti-rear-end speed protection are
    // unchanged.
    int? chosen;
    var speed = baseSpeed;
    final isStackedBilingual = gift == null && waiting.stacked;
    final lanesNeeded = isStackedBilingual ? math.min(2, math.max(1, lastLane - firstLane + 1)) : 1;
    final lastStartLane = lastLane - (lanesNeeded - 1);
    for (var i = firstLane; i <= lastStartLane; i++) {
      // Newly enabled fixed styles keep a readable lane clear of scrolling.
      // The legacy gift-only allocation remains unchanged by default.
      if (blockedFixedLanes != null) {
        var anyBlocked = false;
        for (var k = 0; k < lanesNeeded; k++) {
          if (blockedFixedLanes[i + k]) {
            anyBlocked = true;
            break;
          }
        }
        if (anyBlocked) continue;
      }
      final laneTop = top + i * lane;
      final laneBottom = top + (i + lanesNeeded) * lane;
      var blocked = false;
      var occupied = false;
      var laneSpeed = baseSpeed;
      // Only the messages overlapping this band are asked, and the buckets
      // hold exactly those: a screen full of danmaku costs the lane its own
      // few, not a walk of everything on screen for every lane.
      for (var band = i; band < i + lanesNeeded && band < lanes && !blocked; band++) {
        for (final item in buckets[band]) {
          // A message taller than a band is in both buckets: asked once is
          // enough, the answer cannot differ.
          if (!item.overlapsVertically(laneTop, laneBottom)) continue;
          occupied = true;
          // D03.4 & #355: a pinned danmaku (or its paused trailing follower)
          // blocks any overlapping lane until released.
          if (item.isPinned || item.speed <= 0) {
            blocked = true;
            break;
          }
          final tail = item.laneTail(now, width);
          if (tail > minSafeTail) {
            blocked = true;
            break;
          }
          // Keep >= laneGap clearance all the way until the item ahead exits.
          if (laneSpeed > item.speed && tail > 0 && minSafeTail > 0) {
            laneSpeed = math.min(laneSpeed, item.speed * minSafeTail / tail);
          }
        }
      }
      // D03.1: the topmost lane that has room takes it, occupied or not; only
      // a lane that is still taken (or pinned) sends the message further down.
      if (!blocked) {
        chosen = i;
        if (occupied) speed = laneSpeed;
        break;
      }
    }
    if (chosen == null) return false;
    final _Rendered picture;
    if (gift != null) {
      picture = _renderGift(waiting);
    } else {
      final color =
          widget.color ??
          waiting.marked ??
          Color.fromARGB(255, waiting.message.color.r, waiting.message.color.g, waiting.message.color.b);
      picture = _render(waiting.segments, _Ink.of(look, color), look.emoteSize);
    }
    final bandHeight = lane * lanesNeeded;
    final y = top + chosen * lane + (bandHeight - picture.height) / 2;
    final item = _Flying(waiting.message, picture, chosen, y, speed, now, reverse: look.reverse);
    _items.add(item);
    _remotes++;
    // The index keeps the item in every lane it stands in; the span goes on
    // the item, so taking it off the screen is O(1) rather than a walk of the
    // whole index for each message that leaves.
    item.laneSpan = item.spanOf(top: top, lane: lane, lanes: lanes);
    final freeAt = _freeAt(item);
    final tail = item.laneTail(now, width);
    final firstBand = item.laneSpan.$1;
    final endBand = firstBand + item.laneSpan.$2;
    for (var i = firstBand; i < endBand; i++) {
      final current = _laneLast[i];
      if (current == null || tail > current.laneTail(now, width)) {
        _laneLast[i] = item;
        _laneFreeAt[i] = freeAt;
      }
      // The buckets are this frame's answer to "who is in this lane": a
      // message placed a moment ago is in one too, or the next one of the
      // frame would take the same lane it just took.
      buckets[i].add(item);
    }
    return true;
  }

  /// Fixed remote styles share capacity, pause, retraction and hit testing
  /// with flying chat, without changing the original message or local style.
  bool _placeRemoteFixed(
    _Waiting waiting, {
    required double top,
    required int lanes,
    required Set<int> held,
    required void Function(_Flying item) onPlaced,
  }) {
    final look = widget.look;
    final laneHeight = look.lane;
    final lower = math.max(top, widget.giftClearance.top);
    final upper = math.min(top + lanes * laneHeight, _size.height - widget.giftClearance.bottom);
    final count = ((upper - lower) / laneHeight).floor();
    if (count <= 0) return false;
    final bottom = waiting.placement == LiveMessagePlacement.bottom;
    int? chosen;
    double? rowTop;
    // No more than three rows per edge even on a very tall screen.
    for (var i = 0; i < math.min(3, count); i++) {
      final y = bottom ? upper - (i + 1) * laneHeight : lower + i * laneHeight;
      final occupied = _items.any((item) => !item.local && item.y < y + laneHeight && item.y + item.picture.height > y);
      if (!occupied) {
        chosen = i;
        rowTop = y;
        break;
      }
    }
    if (chosen == null) return false;
    final color =
        widget.color ??
        waiting.marked ??
        Color.fromARGB(255, waiting.message.color.r, waiting.message.color.g, waiting.message.color.b);
    final picture = _render(waiting.segments, _Ink.of(look, color), look.emoteSize);
    final y = rowTop! + (laneHeight - picture.height) / 2;
    final item = _Flying(
      waiting.message,
      picture,
      chosen,
      y,
      0,
      _media,
      fixed: waiting.placement,
      stay: Duration(seconds: look.fixedSeconds.clamp(3, 15)),
    );
    _items.add(item);
    _remotes++;
    _countFixed();
    if (waiting.placement == LiveMessagePlacement.top) held.add(chosen);
    onPlaced(item);
    return true;
  }

  /// When a lane's last message is far enough in that the lane may take the
  /// next one: it needs its own width plus [DanmakuOverlayState.laneGap] of travel, whatever the
  /// screen's width.
  Duration _freeAt(_Flying item) {
    final speed = item.speed;
    if (speed <= 0) return item.start;
    final px = item.picture.width + DanmakuOverlayState.laneGap;
    return item.start + Duration(microseconds: (px / speed * Duration.microsecondsPerSecond).round());
  }

  /// Builds the lane index for [lanes], when it is missing or stale.
  void _syncLanes(int lanes, {required double top, required double lane}) {
    if (!_lanesStale && _laneLast.length == lanes) return;
    _lanesStale = false;
    _laneBuilds++;
    _laneLast = List<_Flying?>.filled(lanes, null);
    _laneFreeAt = List<Duration>.filled(lanes, Duration.zero);
    final now = _media;
    final width = _size.width;
    for (final item in _items) {
      if (item.local || item.fixed != null) continue;
      // The same span the item is written with when it enters and cleared with
      // when it leaves: one definition for all three, so no lane keeps an item
      // that is no longer on screen.
      final span = item.spanOf(top: top, lane: lane, lanes: lanes);
      item.laneSpan = span;
      final tail = item.laneTail(now, width);
      final freeAt = _freeAt(item);
      for (var i = span.$1; i < span.$1 + span.$2; i++) {
        final current = _laneLast[i];
        if (current == null || tail > current.laneTail(now, width)) {
          _laneLast[i] = item;
          _laneFreeAt[i] = freeAt;
        }
      }
    }
  }

  /// A precious gift (A08.12): it stands centred in the first free place
  /// from the top, below the top bar ([DanmakuOverlay.giftClearance]) while
  /// that leaves a place, for [DanmakuOverlayState.giftHold]; it waits while every place is
  /// taken. The places are the lanes' height, inside the display range.
  bool _placeHeld(
    _Waiting waiting, {
    required double top,
    required int lanes,
    required Set<int> held,
    required void Function(_Flying item) onPlaced,
  }) {
    final lane = widget.look.lane;
    final end = top + lanes * lane;
    var start = math.max(top, widget.giftClearance.top);
    var places = ((end - start) / lane).floor();
    if (places <= 0) {
      start = top;
      places = lanes;
    }
    int? chosen;
    for (var i = 0; i < places; i++) {
      if (!held.contains(i)) {
        chosen = i;
        break;
      }
    }
    if (chosen == null) return false;
    final picture = _renderGift(waiting);
    final y = start + chosen * lane + (lane - picture.height) / 2;
    final item = _Flying(
      waiting.message,
      picture,
      chosen,
      y,
      widget.look.speed,
      _media,
      fixed: LiveMessagePlacement.top,
    );
    _items.add(item);
    _remotes++;
    _countFixed();
    held.add(chosen);
    onPlaced(item);
    return true;
  }

  /// A danmaku composed on this device (U.2k) flies in its own style (3.x
  /// `sendDanmaku`): size, weight, font, italic, spacing, opacity, outline
  /// colour and width, glow; scrolling at its own speed, or held at the top
  /// or bottom for its time. It always gets a place: it is what the user just
  /// sent.
  bool _placeLocal(_Waiting waiting) {
    final message = waiting.message;
    final style = message.style!;
    final look = widget.look;
    final color = Color.fromARGB(255, message.color.r, message.color.g, message.color.b);
    final picture = _render(
      waiting.segments,
      _Ink.local(style, color),
      (style.fontSize * 1.3).clamp(16, 48).toDouble(),
      opacity: style.opacity,
    );
    final height = style.fontSize * 1.4;
    final now = _free;
    final width = _size.width;
    final top = math.max(look.topMargin, widget.topClearance).clamp(0, _size.height).toDouble();
    final lanes = ((_size.height - top - look.bottomMargin) / height).floor().clamp(1, 1 << 20);
    final fixed = style.placement == LiveMessagePlacement.scroll ? null : style.placement;
    // The first free lane from its edge; the first one when all are taken.
    var lane = 0;
    for (var i = 0; i < lanes; i++) {
      final taken = _items.any(
        (item) =>
            item.local &&
            item.fixed == fixed &&
            item.lane == i &&
            (fixed != null || item.right(now, width) >= width - 16),
      );
      if (!taken) {
        lane = i;
        break;
      }
    }
    final inset = (height - picture.height) / 2;
    final y = fixed == LiveMessagePlacement.bottom
        ? _size.height - look.bottomMargin - (lane + 1) * height + inset
        : top + lane * height + inset;
    _items.add(
      _Flying(
        message,
        picture,
        lane,
        y,
        style.baseSpeed,
        now,
        local: true,
        fixed: fixed,
        stay: Duration(milliseconds: style.fixedDurationMs),
      ),
    );
    _countFixed();
    return true;
  }
}

/// A message waiting for a lane.
final class _Waiting {
  new(
    this.message,
    this.segments,
    this.at, {
    required this.local,
    this.gift,
    this.marked,
    this.placement = LiveMessagePlacement.scroll,
  });

  final LiveMessage message;
  final List<ChatSegment> segments;

  /// When it arrived (on the free clock).
  final Duration at;

  /// Composed on this device.
  final bool local;

  /// A platform's gift of this tier (A08.12); null for anything else.
  final LiveGiftTier? gift;

  /// The colour the marked-user lookup gave when it arrived (asked once):
  /// it adds the `★` to the words and is the ink's colour.
  final Color? marked;

  /// Independently selected remote presentation; local messages use their style.
  final LiveMessagePlacement placement;

  /// Whether the pictures it draws (emoticons) are there; asked once when it
  /// arrives and again when a load finishes, never per frame.
  bool ready = false;

  /// The platform's scrolling chat: the only waiting kind a full screen or a
  /// busy set of lanes holds back, so the only kind a frame may skip for.
  bool get remoteScroll => !local && placement == LiveMessagePlacement.scroll;

  /// A stacked bilingual message (two rows tall): worked out once when it is
  /// first asked, not on every frame it waits for a lane.
  late final bool stacked = segments.any((segment) => segment is ChatTextSegment && segment.text.contains('\n'));
}

final class _Flying {
  new(
    this.message,
    this.picture,
    this.lane,
    this.y,
    this.speed,
    this.start, {
    this.local = false,
    this.reverse = false,
    this.fixed,
    this.stay = DanmakuOverlayState.giftHold,
  });

  final LiveMessage message;
  final _Rendered picture;
  final int lane;
  final double y;

  /// Pixels a second: the look's when it entered, or its own (U.2k).
  final double speed;

  /// Composed on this device: it runs on the free clock.
  final bool local;

  /// Enter from the left, keeping the recorded glyphs unmirrored.
  final bool reverse;

  /// Held at the top or bottom (a local danmaku), else scrolling.
  final LiveMessagePlacement? fixed;

  /// How long a held one stays.
  final Duration stay;

  /// When it entered (this frame's time on its clock): it starts at the
  /// right edge. Moved on by the time it stood pinned ([unpin]).
  Duration start;

  /// The time on its clock when a finger pinned it (D03.4); null while it
  /// flies.
  Duration? _pinnedAt;

  /// Whether this item is currently pinned/paused in place.
  bool get isPinned => _pinnedAt != null;

  /// Whether this item's vertical span overlaps `[top, bottom)`.
  bool overlapsVertically(double top, double bottom) => y < bottom && y + picture.height > top;

  /// The lanes this item stands in — `($first, $count)` — given the frame's
  /// geometry: worked out once when it enters and kept, so the lane index can
  /// be updated and cleared for it without looking at the rest of the index.
  (int, int) laneSpan = (0, 0);

  /// Works [laneSpan] out for a screen whose first lane starts at [top] and is
  /// [lane] high, with [lanes] of them.
  (int, int) spanOf({required double top, required double lane, required int lanes}) {
    final first = math.max(0, ((y - top) / lane).floor()).clamp(0, lanes - 1);
    final last = math.min(lanes - 1, ((y + picture.height - top) / lane).ceil() - 1).clamp(first, lanes - 1);
    return (first, last - first + 1);
  }

  /// Whether it changes on screen by itself: it scrolls, or a playing
  /// emoticon in it does.
  bool get moves => fixed == null || picture.animatedSlots.isNotEmpty;

  /// Stands where it is from [now] on its clock.
  void pin(Duration now) => _pinnedAt ??= now;

  /// Flies on at [now] from where it stood: the time it stood does not count.
  void unpin(Duration now) {
    final at = _pinnedAt;
    if (at == null) return;
    _pinnedAt = null;
    if (now > at) start += now - at;
  }

  double left(Duration now, double width) {
    if (fixed != null) return (width - picture.width) / 2;
    final travel = ((_pinnedAt ?? now) - start).inMicroseconds * speed / Duration.microsecondsPerSecond;
    return reverse ? travel - picture.width : width - travel;
  }

  double right(Duration now, double width) => left(now, width) + picture.width;

  /// Progress in the original lane coordinate system, identical in both
  /// directions, so spacing and speed changes cannot cause overtaking.
  double laneTail(Duration now, double width) =>
      width - ((_pinnedAt ?? now) - start).inMicroseconds * speed / Duration.microsecondsPerSecond + picture.width;

  Rect rect(Duration now, double width) => Rect.fromLTWH(left(now, width), y, picture.width, picture.height);

  bool gone(Duration now, double width) {
    if (fixed != null) return (_pinnedAt ?? now) - start > stay;
    return reverse ? left(now, width) > width : right(now, width) < 0;
  }
}

/// The rectangle the painter draws into: as tall as the lanes anything stands
/// in, grown at once (the next message lands in the lane below, a late layer
/// would cut it) and shrunk only when two lanes are clear, never fewer than
/// [minLanes]. The height is told as a number of lanes — the only thing that
/// changes frame to frame — and the room's geometry is handed in when the
/// rectangle is asked for.
final class _Band extends ValueNotifier<int> {
  new() : super(0);

  /// The fewest lanes ever painted: an empty room still has a layer.
  static const int minLanes = 3;

  /// Lanes kept above the first and below the last: a picture taller than its
  /// lane stands a little over, the next message lands one lane lower.
  static const int slackLanes = 1;

  /// Pixels kept for the outline and the glyphs' descenders.
  static const double padding = 4;

  /// The screen is [used] lanes deep now.
  void observe(int used) {
    final shown = used > value || value - used >= 2 ? used : value;
    if (shown != value) super.value = shown;
  }

  /// This frame's layer in the room's own coordinates.
  ({double top, double height}) rect({
    required double top,
    required double lane,
    required double usable,
    required Size size,
  }) {
    final lanes = (usable / lane).floor();
    final painted = math.min(lanes, math.max(minLanes, value + slackLanes));
    final origin = math.max(0, top - lane * slackLanes).toDouble();
    final height = (math.min(size.height, top + painted * lane + padding) - origin).clamp(0, size.height).toDouble();
    return (top: origin, height: height);
  }
}
