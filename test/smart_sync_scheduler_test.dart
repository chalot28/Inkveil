import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/smart_sync_scheduler.dart';

void main() {
  group('SmartSyncPolicy', () {
    const policy = SmartSyncPolicy(
      deltaThresholdChars: 250,
      minIdleDeltaChars: 12,
      cooldown: Duration(seconds: 30),
      idleDuration: Duration(seconds: 12),
      maxDirtyAge: Duration(minutes: 2),
    );

    test('skips unchanged hash (type then delete => 0 syncs)', () {
      final h = SmartSyncPolicy.computeFingerprint('Title', 'Hello world');
      final reason = policy.evaluate(
        currentHash: h,
        lastSyncedHash: h,
        charDelta: 0,
        titleChanged: false,
        now: DateTime.now(),
        firstDirtyAt: null,
        lastSyncedAt: DateTime.now(),
        isIdle: true,
        isExit: true,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.skipUnchanged);
      expect(SmartSyncPolicy.shouldSync(reason), isFalse);
    });

    test('skips small active edits below threshold', () {
      final reason = policy.evaluate(
        currentHash: 'new',
        lastSyncedHash: 'old',
        charDelta: 20,
        titleChanged: false,
        now: DateTime.now(),
        firstDirtyAt: DateTime.now(),
        lastSyncedAt: null,
        isIdle: false,
        isExit: false,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.skipBelowThreshold);
      expect(SmartSyncPolicy.shouldSync(reason), isFalse);
    });

    test('syncs immediately when delta >= threshold and cooldown passed', () {
      final now = DateTime.now();
      final reason = policy.evaluate(
        currentHash: 'new',
        lastSyncedHash: 'old',
        charDelta: 300,
        titleChanged: false,
        now: now,
        firstDirtyAt: now.subtract(const Duration(seconds: 5)),
        lastSyncedAt: now.subtract(const Duration(seconds: 45)),
        isIdle: false,
        isExit: false,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.thresholdReached);
      expect(SmartSyncPolicy.shouldSync(reason), isTrue);
    });

    test('respects cooldown even when delta >= threshold', () {
      final now = DateTime.now();
      final reason = policy.evaluate(
        currentHash: 'new',
        lastSyncedHash: 'old',
        charDelta: 400,
        titleChanged: false,
        now: now,
        firstDirtyAt: now.subtract(const Duration(seconds: 5)),
        lastSyncedAt: now.subtract(const Duration(seconds: 10)),
        isIdle: false,
        isExit: false,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.skipCooldown);
      expect(SmartSyncPolicy.shouldSync(reason), isFalse);
    });

    test('syncs on idle pause after meaningful edits', () {
      final now = DateTime.now();
      final reason = policy.evaluate(
        currentHash: 'new',
        lastSyncedHash: 'old',
        charDelta: 25,
        titleChanged: false,
        now: now,
        firstDirtyAt: now.subtract(const Duration(seconds: 15)),
        lastSyncedAt: now.subtract(const Duration(seconds: 60)),
        isIdle: true,
        isExit: false,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.idleAfterEdit);
      expect(SmartSyncPolicy.shouldSync(reason), isTrue);
    });

    test('syncs checkpoint when max dirty age exceeded during long session', () {
      final now = DateTime.now();
      final reason = policy.evaluate(
        currentHash: 'new',
        lastSyncedHash: 'old',
        charDelta: 8,
        titleChanged: false,
        now: now,
        firstDirtyAt: now.subtract(const Duration(minutes: 3)),
        lastSyncedAt: now.subtract(const Duration(minutes: 3)),
        isIdle: false,
        isExit: false,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.maxDirtyAge);
      expect(SmartSyncPolicy.shouldSync(reason), isTrue);
    });

    test('always flushes on note exit when dirty', () {
      final now = DateTime.now();
      final reason = policy.evaluate(
        currentHash: 'new',
        lastSyncedHash: 'old',
        charDelta: 1,
        titleChanged: false,
        now: now,
        firstDirtyAt: now,
        lastSyncedAt: now,
        isIdle: false,
        isExit: true,
        isManual: false,
      );
      expect(reason, SyncTriggerReason.exitFlush);
      expect(SmartSyncPolicy.shouldSync(reason), isTrue);
    });

    test('estimateCharDelta computes accurate prefix/suffix diff', () {
      expect(SmartSyncPolicy.estimateCharDelta('hello world', 'hello world'), 0);
      expect(SmartSyncPolicy.estimateCharDelta('hello world', 'hello big world'), 4);
      expect(SmartSyncPolicy.estimateCharDelta('', 'abc'), 3);
    });
  });
}
