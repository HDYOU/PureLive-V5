import 'package:flutter_test/flutter_test.dart';
import 'package:live_player/live_player.dart';

void main() {
  final base = DateTime(2026, 1, 1, 12);
  const longStall = Duration(seconds: 5);
  const shortStall = Duration(milliseconds: 1600);
  const jitter = Duration(milliseconds: 600);

  BufferBudgetPolicy policy() => BufferBudgetPolicy();

  /// Runs one stall through the policy; the policy's state is the assertion.
  void stall(
    BufferBudgetPolicy p,
    DateTime at,
    Duration length, {
    bool live = true,
    double? throughput,
    double? nominal,
  }) {
    p.noteStall(at: at, stall: length, live: live, throughputBitsPerSecond: throughput, nominalBitsPerSecond: nominal);
  }

  group('stall ladder', () {
    test('a stall shorter than the floor is jitter and changes nothing', () {
      final p = policy();
      stall(p, base, jitter);
      expect(p.level, 0);
      expect(p.budget(live: true).maxMs, 2000);
    });

    test('one long stall raises the ceiling one step', () {
      final p = policy();
      stall(p, base, longStall);
      expect(p.level, 1);
      expect(p.budget(live: true).maxMs, 4000);
    });

    test('a short stall needs a second one inside the window', () {
      final p = policy();
      stall(p, base, shortStall);
      expect(p.level, 0);
      stall(p, base.add(const Duration(seconds: 20)), shortStall);
      expect(p.level, 1);
    });

    test('the second short stall outside the window does not count', () {
      final p = policy();
      stall(p, base, shortStall);
      stall(p, base.add(const Duration(seconds: 61)), shortStall);
      expect(p.level, 0);
    });

    test('two raises never come closer than the cooldown', () {
      final p = policy();
      stall(p, base, longStall);
      stall(p, base.add(const Duration(seconds: 5)), longStall);
      expect(p.level, 1);
    });
  });

  group('bandwidth veto', () {
    test('a link slower than the stream does not raise the ceiling', () {
      final p = policy();
      stall(p, base, longStall, throughput: 1000000, nominal: 4000000);
      expect(p.level, 0);
      expect(p.bandwidthLimited, isTrue);
    });

    test('a measured throughput at the stream rate does raise it', () {
      final p = policy();
      stall(p, base, longStall, throughput: 4000000, nominal: 4000000);
      expect(p.level, 1);
      expect(p.bandwidthLimited, isFalse);
    });

    test('without a measured rate the stall still counts', () {
      final p = policy();
      stall(p, base, longStall);
      expect(p.level, 1);
    });
  });

  group('caps and drop', () {
    test('a live source stops at its cap and drops stale packets', () {
      final p = policy();
      for (var i = 0; i < 4; i++) {
        stall(p, base.add(Duration(seconds: 30 * i)), longStall);
      }
      expect(p.level, 2);
      final budget = p.budget(live: true);
      expect(budget.maxMs, 5000);
      expect(budget.drop, isTrue);
      expect(budget.minMs, 1000);
    });

    test('a recording may reach the top of the ladder without dropping', () {
      final p = policy();
      for (var i = 0; i < 4; i++) {
        stall(p, base.add(Duration(seconds: 30 * i)), longStall, live: false);
      }
      expect(p.level, 3);
      final budget = p.budget(live: false, bitsPerSecond: 4000000);
      expect(budget.maxMs, 8000);
      expect(budget.drop, isFalse);
    });

    test('the base step never drops and keeps the start threshold low', () {
      final budget = policy().budget(live: true);
      expect(budget.minMs, 1000);
      expect(budget.maxMs, 2000);
      expect(budget.drop, isFalse);
    });
  });

  group('decay', () {
    test('a quiet spell lowers one step and then waits again', () {
      final p = policy();
      final stallAt = base.add(const Duration(seconds: 30));
      stall(p, stallAt, longStall);
      expect(p.level, 1);
      expect(p.noteHealthy(stallAt.add(const Duration(seconds: 89))), isFalse);
      expect(p.level, 1);
      expect(p.noteHealthy(stallAt.add(const Duration(seconds: 90))), isTrue);
      expect(p.level, 0);
      expect(p.noteHealthy(stallAt.add(const Duration(seconds: 95))), isFalse);
      expect(p.level, 0);
    });

    test('a stall restarts the quiet clock', () {
      final p = policy();
      stall(p, base, longStall);
      stall(p, base.add(const Duration(seconds: 80)), jitter);
      expect(p.noteHealthy(base.add(const Duration(seconds: 120))), isFalse);
      expect(p.level, 1);
    });

    test('reset puts the ceiling back at the base', () {
      final p = policy();
      stall(p, base, longStall);
      expect(p.level, 1);
      p.reset();
      expect(p.level, 0);
      expect(p.bandwidthLimited, isFalse);
    });
  });

  group('fragmented jitter', () {
    test('several short stalls add up and raise the ceiling', () {
      final p = policy();
      for (var i = 0; i < 5; i++) {
        stall(p, base.add(Duration(seconds: 3 * i)), jitter);
      }
      // 5 x 0.6s = 3s inside the window, though no single stall counted.
      expect(p.level, 1);
    });

    test('a single short stall does not', () {
      final p = policy();
      stall(p, base, jitter);
      expect(p.level, 0);
    });
  });

  group('carried level', () {
    test('a policy can start at the step the last source reached', () {
      final p = BufferBudgetPolicy(initialLevel: 2);
      expect(p.level, 2);
      expect(p.budget(live: true).maxMs, 5000);
      expect(p.budget(live: false).maxMs, 5000);
    });

    test('a carried recording step may grow further to the top', () {
      final p = BufferBudgetPolicy(initialLevel: 2);
      stall(p, base, longStall, live: false);
      expect(p.level, 3);
      expect(p.budget(live: false).maxMs, 8000);
    });

    test('an out-of-range step is clamped to the ladder', () {
      expect(BufferBudgetPolicy(initialLevel: 99).level, 3);
      expect(BufferBudgetPolicy(initialLevel: -3).level, 0);
    });
  });

  group('byte ceiling', () {
    test('the ceiling scales with the step and the bit rate', () {
      final p = policy();
      stall(p, base, longStall, live: false);
      final budget = p.budget(live: false, bitsPerSecond: 4000000);
      // 4000ms at 4Mbps plus a quarter of headroom.
      expect(budget.maxBytes, 2500000);
      stall(p, base.add(const Duration(seconds: 30)), longStall, live: false);
      final bigger = p.budget(live: false, bitsPerSecond: 4000000);
      // 5000ms at 4Mbps plus a quarter of headroom.
      expect(bigger.maxBytes, 3125000);
    });

    test('the base step keeps the previous one megabyte floor', () {
      final budget = policy().budget(live: false, bitsPerSecond: 2000000);
      expect(budget.maxBytes, 1024 * 1024);
    });

    test('an unknown bit rate falls back to four megabits', () {
      final budget = policy().budget(live: false);
      // 2000ms at 4Mbps plus a quarter of headroom.
      expect(budget.maxBytes, 1250000);
    });
  });
}
