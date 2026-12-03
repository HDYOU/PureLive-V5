import 'dart:math' as math;

import 'package:flutter/foundation.dart' show immutable;

/// The buffering budget handed to an engine: how long playback may wait for
/// data ([minMs]), how much media it may hold ([maxMs]), the byte ceiling for
/// that buffer, and whether stale packets are dropped once the ceiling is hit.
@immutable
final class BufferBudget {
  /// Creates the budget.
  const new({required this.minMs, required this.maxMs, required this.maxBytes, required this.drop});

  /// Milliseconds of media buffered before playback starts.
  final int minMs;

  /// Milliseconds of media the player may hold at most.
  final int maxMs;

  /// Bytes the player may hold at most; a duration alone is not a memory cap.
  final int maxBytes;

  /// Whether old non-key-frame packets are dropped to keep [maxMs].
  final bool drop;

  @override
  bool operator ==(Object other) =>
      other is BufferBudget &&
      other.minMs == minMs &&
      other.maxMs == maxMs &&
      other.maxBytes == maxBytes &&
      other.drop == drop;

  @override
  int get hashCode => Object.hash(minMs, maxMs, maxBytes, drop);

  @override
  String toString() => 'BufferBudget(min: ${minMs}ms, max: ${maxMs}ms, ${maxBytes}B, drop: $drop)';
}

/// Decides how much buffer a live source gets from the stalls it already had.
///
/// The policy only ever raises the *ceiling*: the start threshold ([BufferBudget.minMs])
/// stays at the base value, so growth never delays an open. A stall shorter
/// than [stallFloor] is jitter, not evidence, and is ignored; a longer one
/// counts, but raising the ceiling needs either one [longStall] or two stalls
/// in [stallWindow], so a single hiccup does not buy latency forever.
///
/// When the measured throughput is clearly below the stream's own bit rate,
/// more buffer cannot help: the policy reports [bandwidthLimited] and leaves
/// the ceiling alone (the session's line switch and quality downgrade own that
/// case).
///
/// Fragmented jitter counts too: the stalls inside [stallWindow] add up, and
/// [cumulativeStall] of them raises the ceiling even when no single stall
/// reached [stallFloor] (a link that plays 0.5s and stalls 0.5s never shows
/// one long stall, but it is just as unwatchable).
///
/// The ceiling decays one step after [quietPeriod] without a stall, one step
/// per quiet period, and [reset] puts it back at the base for a new source.
final class BufferBudgetPolicy {
  /// Creates a policy with the app's live ladder.
  new({
    this.ladderMs = defaultLadderMs,
    this.liveCapMs = 5000,
    this.initialLevel = 0,
    this.baseMinMs = 1000,
    this.stallFloor = const Duration(seconds: 1),
    this.longStall = const Duration(seconds: 4),
    this.stallWindow = const Duration(seconds: 60),
    this.cumulativeStall = const Duration(seconds: 3),
    this.escalationCooldown = const Duration(seconds: 10),
    this.quietPeriod = const Duration(seconds: 90),
    this.bandwidthFloorRatio = 0.8,
    this.defaultBitsPerSecond = 4000000,
    this.minBytes = 1024 * 1024,
    this.safetyFactor = 1.25,
  }) {
    _level = initialLevel.clamp(0, ladderMs.length - 1);
  }

  /// The step the policy starts at. A switch to another line or quality of
  /// the same playback carries the step of the last source, so it does not
  /// start over at the base on a link that just proved it needed more.
  final int initialLevel;

  /// The ladder the app starts from. The base is 2s rather than the old
  /// 800ms: at 800ms a live source on a weak link stalls every couple of
  /// seconds, which reads as "plays a bit, stalls a bit".
  static const List<int> defaultLadderMs = [2000, 4000, 5000, 8000];

  /// The ladder, one buffered duration per step; [BufferBudget.maxMs] takes
  /// the current step.
  final List<int> ladderMs;

  /// The start threshold, kept off the ladder: raising it would delay every
  /// open, and growing the ceiling is what buys stability.
  final int baseMinMs;

  /// The highest step a live source may reach: latency is paid for in seconds
  /// behind the live edge, so it is capped lower than a recording's.
  final int liveCapMs;

  /// A stall shorter than this is jitter and never counts.
  final Duration stallFloor;

  /// One stall at least this long raises the ceiling on its own.
  final Duration longStall;

  /// The stalls inside this window add up for [cumulativeStall].
  final Duration stallWindow;

  /// Total stall time in [stallWindow] that raises the ceiling on its own,
  /// for fragmented jitter no single stall is long enough to show.
  final Duration cumulativeStall;

  /// The least time between two raises.
  final Duration escalationCooldown;

  /// How long without a stall lowers the ceiling one step.
  final Duration quietPeriod;

  /// Throughput below this fraction of the stream's bit rate is bandwidth,
  /// not jitter.
  final double bandwidthFloorRatio;

  /// The bit rate assumed when the source reports none.
  final double defaultBitsPerSecond;

  /// The smallest byte ceiling, for the base step.
  final int minBytes;

  /// Headroom over the bit rate times the duration, so a burst still fits.
  final double safetyFactor;

  int _level = 0;
  DateTime? _lastStallAt;
  DateTime? _lastLevelChangeAt;
  final List<({DateTime at, Duration length})> _stalls = [];
  var _bandwidthLimited = false;

  /// The current ladder step; 0 is the base.
  int get level => _level;

  /// Whether the last counted stall was bandwidth-bound, so the ceiling was
  /// left alone on purpose.
  bool get bandwidthLimited => _bandwidthLimited;

  /// Counts a stall of [stall] that ended at [at], and returns whether the
  /// ceiling went up.
  ///
  /// [throughputBitsPerSecond] is the measured read speed and
  /// [nominalBitsPerSecond] the stream's own bit rate; either may be null when
  /// the source does not report it. [live] caps the ladder at [liveCapMs].
  bool noteStall({
    required DateTime at,
    required Duration stall,
    required bool live,
    double? throughputBitsPerSecond,
    double? nominalBitsPerSecond,
  }) {
    // Even a sub-floor stall resets the quiet clock: the ceiling decay is
    // about how long the link has been calm, not about which stalls counted.
    _lastStallAt = at;
    _stalls.add((at: at, length: stall));
    final windowStart = at.subtract(stallWindow);
    _stalls.removeWhere((stalledAt) => stalledAt.at.isBefore(windowStart));
    if (throughputBitsPerSecond != null &&
        nominalBitsPerSecond != null &&
        nominalBitsPerSecond > 0 &&
        throughputBitsPerSecond < nominalBitsPerSecond * bandwidthFloorRatio) {
      _bandwidthLimited = true;
      return false;
    }
    _bandwidthLimited = false;
    final lastChange = _lastLevelChangeAt;
    if (lastChange != null && at.difference(lastChange) < escalationCooldown) return false;
    final counted = _stalls.where((entry) => entry.length >= stallFloor).length;
    var total = Duration.zero;
    for (final entry in _stalls) {
      total += entry.length;
    }
    if (stall < longStall && counted < 2 && total < cumulativeStall) return false;
    final cap = live ? math.min(liveCapMs, ladderMs.last) : ladderMs.last;
    final next = _nextStep();
    if (next == null || ladderMs[next] > cap) return false;
    _level = next;
    _lastLevelChangeAt = at;
    return true;
  }

  /// Called on a healthy tick; lowers the ceiling one step after a full
  /// [quietPeriod] without stalls, and returns whether it did.
  bool noteHealthy(DateTime at) {
    if (_level == 0) return false;
    final lastStall = _lastStallAt;
    final lastChange = _lastLevelChangeAt;
    final since = switch ((lastStall, lastChange)) {
      (final DateTime stalled, final DateTime changed) => stalled.isAfter(changed) ? stalled : changed,
      (final DateTime stalled, null) => stalled,
      (null, final DateTime changed) => changed,
      _ => null,
    };
    if (since == null || at.difference(since) < quietPeriod) return false;
    _level--;
    _lastLevelChangeAt = at;
    return true;
  }

  /// The step above the current one, skipping entries that leave no room.
  int? _nextStep() {
    for (var step = _level + 1; step < ladderMs.length; step++) {
      if (ladderMs[step] > ladderMs[_level]) return step;
    }
    return null;
  }

  /// Puts the ceiling back at the base, for a new source or a new line.
  void reset() {
    _level = 0;
    _lastStallAt = null;
    _lastLevelChangeAt = null;
    _stalls.clear();
    _bandwidthLimited = false;
  }

  /// The budget for the current step.
  ///
  /// [bitsPerSecond] is the stream's bit rate (or the measured throughput when
  /// the source reports no bit rate); it sizes the byte ceiling along with the
  /// duration so raising the ceiling actually holds the media. [live] decides
  /// the drop behaviour: a live source drops stale packets so the extra
  /// buffer is not paid for as growing latency.
  BufferBudget budget({required bool live, double? bitsPerSecond}) {
    final maxMs = live ? math.min(ladderMs[_level], liveCapMs) : ladderMs[_level];
    final rate = bitsPerSecond != null && bitsPerSecond > 0 ? bitsPerSecond : defaultBitsPerSecond;
    final int bytes = math.max(minBytes, (maxMs / 1000.0 * rate / 8.0 * safetyFactor).round());
    return BufferBudget(minMs: baseMinMs, maxMs: maxMs, maxBytes: bytes, drop: live && _level > 0);
  }
}
