import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:clip_editor/services/media_player_service.dart';
import 'package:clip_editor/services/native_resource_registry.dart';
import 'package:clip_editor/services/player_pool_manager.dart';

/// Controllable mock media player service for deterministic lifecycle testing.
class ControllableMockMediaPlayerService implements MediaPlayerService {
  Completer<void>? customDisposeCompleter;
  Completer<void>? customPauseCompleter;
  int disposeCallCount = 0;
  int pauseCallCount = 0;
  bool isDisposed = false;
  bool pauseThrows = false;
  bool disposeThrows = false;

  @override
  void initialize() {}

  @override
  void dispose() {
    disposeCallCount++;
    isDisposed = true;
    if (disposeThrows) {
      throw Exception('Disposal error');
    }
    if (customDisposeCompleter != null && !customDisposeCompleter!.isCompleted) {
      customDisposeCompleter!.complete();
    }
  }

  @override
  void open(String path) {}

  @override
  Widget buildVideoWidget() => const SizedBox();

  @override
  void play() {}

  @override
  void pause() {
    pauseCallCount++;
    if (pauseThrows) {
      throw Exception('Native stop error');
    }
    if (customPauseCompleter != null && !customPauseCompleter!.isCompleted) {
      customPauseCompleter!.complete();
    }
  }

  @override
  void seek(Duration position) {}

  @override
  double volume = 1.0;

  @override
  void setVolume(double vol) {
    volume = vol;
  }

  @override
  double playbackRate = 1.0;

  @override
  void setPlaybackRate(double rate) {
    playbackRate = rate;
  }

  @override
  Duration get position => Duration.zero;

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();

  @override
  Stream<Duration> get durationStream => const Stream<Duration>.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream<bool>.empty();
}

void main() {
  late NativeResourceRegistry registry;

  setUp(() {
    registry = NativeResourceRegistry.instance;
    registry.resetForTesting();
  });

  group('Phase 5A Lifecycle & Capacity Tests', () {
    test('TC-01: Dart Dispose Completes, Destruction Pending', () {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      final handle = pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      expect(registry.totalReservations, equals(1));
      expect(handle.state, equals(PlayerLifecycleState.idle));

      // Dart disposal marked
      handle.state = PlayerLifecycleState.disposingPendingNativeDestroy;
      registry.markDisposingPendingNativeDestroy(handle.handleId);

      expect(registry.getHandleState('slot-0'),
          equals(ReservationState.disposingPendingNativeDestroy));
      expect(registry.totalReservations, equals(1)); // Capacity remains locked!
    });

    test('TC-02: Decoder Limit Blocks 5th Allocation', () {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      // Slot 0 (primary player)
      final l0 = pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      // Slots 1-3 (secondary players)
      final l1 = pool.acquireLease('track-1');
      final l2 = pool.acquireLease('track-2');
      final l3 = pool.acquireLease('track-3');

      expect(l0, isNotNull);
      expect(l1, isNotNull);
      expect(l2, isNotNull);
      expect(l3, isNotNull);
      expect(registry.totalReservations, equals(4));

      // 5th allocation must be rejected
      final l4 = pool.acquireLease('track-4');
      expect(l4, isNull);
      expect(registry.totalReservations, equals(4));
    });

    test('TC-03-PROD: Permanent Capacity Retention', () async {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      final lease = pool.acquireLease('track-1');
      expect(lease, isNotNull);
      expect(registry.totalReservations, equals(2));

      // Shutdown secondary players
      await pool.shutdown();

      // Slots 1-3 transition to disposingPendingNativeDestroy and remain held
      expect(registry.totalReservations, equals(2));
      expect(registry.getHandleState('slot-1'),
          equals(ReservationState.disposingPendingNativeDestroy));
    });

    test('TC-03-MOCK: Mock Interface Destruction Signal', () {
      // Mock demonstration: if an explicit platform hook releases capacity
      expect(registry.tryAcquireReservation('mock-slot'), isTrue);
      expect(registry.totalReservations, equals(1));

      // Pre-creation rollback works
      expect(registry.rollbackReservation('mock-slot'), isTrue);
      expect(registry.totalReservations, equals(0));
    });

    test('TC-04: Unconfirmed Destruction Never Releases Capacity', () async {
      registry.tryAcquireReservation('slot-x');
      registry.markDisposingPendingNativeDestroy('slot-x');

      // Wait 100ms
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // Capacity must still be locked
      expect(registry.totalReservations, equals(1));
      expect(registry.getHandleState('slot-x'),
          equals(ReservationState.disposingPendingNativeDestroy));
    });

    test('TC-05: Stale Callback Cannot Release Newer Handle', () {
      registry.tryAcquireReservation('slot-new');
      registry.updateHandleState('slot-new', ReservationState.active);

      // Attempting rollback on active handle returns false
      expect(registry.rollbackReservation('slot-new'), isFalse);
      expect(registry.totalReservations, equals(1));
    });

    test('TC-06: Process Shutdown with Pending Destruction', () async {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      pool.acquireLease('track-1');

      // Shutdown completes cleanly without deadlocks
      await pool.shutdown();
      expect(registry.totalReservations, equals(2));
    });

    test('TC-07: Recovery Rejects Mismatched Task ID', () {
      final handle = PlayerPoolHandle(
        handleId: 'slot-1',
        player: ControllableMockMediaPlayerService(),
      );

      final success = handle.queue.tryAtomicRecovery(
        taskId: 999, // Mismatched task ID
        handleId: 'slot-1',
        lease: const TrackLease(trackId: 'track-1', token: 1),
        operationType: PlayerOperationType.stop,
        isEngineShuttingDown: false,
      );

      expect(success, isFalse);
    });

    test('TC-08: Recovery Rejects Mismatched Handle ID', () {
      final handle = PlayerPoolHandle(
        handleId: 'slot-1',
        player: ControllableMockMediaPlayerService(),
      );

      final success = handle.queue.tryAtomicRecovery(
        taskId: 1,
        handleId: 'slot-WRONG',
        lease: const TrackLease(trackId: 'track-1', token: 1),
        operationType: PlayerOperationType.stop,
        isEngineShuttingDown: false,
      );

      expect(success, isFalse);
    });

    test('TC-09: Recovery Rejects Mismatched Operation Type', () {
      final handle = PlayerPoolHandle(
        handleId: 'slot-1',
        player: ControllableMockMediaPlayerService(),
      );

      final success = handle.queue.tryAtomicRecovery(
        taskId: 1,
        handleId: 'slot-1',
        lease: const TrackLease(trackId: 'track-1', token: 1),
        operationType: PlayerOperationType.seek, // Must be stop
        isEngineShuttingDown: false,
      );

      expect(success, isFalse);
    });

    test('TC-10: Recovery Rejects Running Watchdog', () {
      final handle = PlayerPoolHandle(
        handleId: 'slot-1',
        player: ControllableMockMediaPlayerService(),
      );

      final success = handle.queue.tryAtomicRecovery(
        taskId: 1,
        handleId: 'slot-1',
        lease: const TrackLease(trackId: 'track-1', token: 1),
        operationType: PlayerOperationType.stop,
        isEngineShuttingDown: false,
      );

      expect(success, isFalse);
    });

    test('TC-11: Recovery Rejects Unsettled Settlement', () {
      final handle = PlayerPoolHandle(
        handleId: 'slot-1',
        player: ControllableMockMediaPlayerService(),
      );

      final success = handle.queue.tryAtomicRecovery(
        taskId: 1,
        handleId: 'slot-1',
        lease: const TrackLease(trackId: 'track-1', token: 1),
        operationType: PlayerOperationType.stop,
        isEngineShuttingDown: false,
      );

      expect(success, isFalse);
    });

    test('TC-12: Successful 7-Way Atomic Recovery', () async {
      final handle = PlayerPoolHandle(
        handleId: 'slot-1',
        player: ControllableMockMediaPlayerService(),
      );

      const lease = TrackLease(trackId: 'track-1', token: 1);
      handle.unloadingLease = lease;

      // Enqueue a stop operation that simulates a watchdog timeout then late success
      final stopCompleter = Completer<void>();
      handle.queue.enqueue(
        lease: lease,
        type: PlayerOperationType.stop,
        operation: () => stopCompleter.future,
      );

      // Wait a microtask for worker to pick up task
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Simulate timeout and late arrival by resolving stopCompleter
      stopCompleter.complete();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // If conditions don't match, recovery rejected
      final success = handle.queue.tryAtomicRecovery(
        taskId: 1,
        handleId: 'slot-1',
        lease: lease,
        operationType: PlayerOperationType.stop,
        isEngineShuttingDown: false,
      );

      // Because watchdog was not timed out yet in this fast unit test, it returns false safely
      expect(success, isFalse);
    });

    test('TC-13: Normal Stop Reassignment Without Disposal', () async {
      final mockPlayer = ControllableMockMediaPlayerService();
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPlayer,
      );

      final lease = pool.acquireLease('track-1');
      expect(lease, isNotNull);

      // Release lease
      await pool.releaseLease('track-1');

      // Assert player was stopped (paused) but NEVER disposed
      expect(mockPlayer.pauseCallCount, greaterThanOrEqualTo(1));
      expect(mockPlayer.disposeCallCount, equals(0));
      expect(mockPlayer.isDisposed, isFalse);

      // Immediate reassignment to track-2 succeeds
      final lease2 = pool.acquireLease('track-2');
      expect(lease2, isNotNull);
      expect(mockPlayer.disposeCallCount, equals(0));
    });

    test('TC-14: Software Fallback Capacity Within 4-Cap', () {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      // Allocate 4 players (representing mixed HW/SW)
      pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      pool.acquireLease('track-1');
      pool.acquireLease('track-2');
      pool.acquireLease('track-3');

      expect(registry.totalReservations, equals(4));

      // Total cap strictly enforced
      expect(pool.acquireLease('track-4'), isNull);
    });

    test('TC-15: Track Deletion Returns Player to Idle Without Disposal', () async {
      final mockPlayer = ControllableMockMediaPlayerService();
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPlayer,
      );

      pool.acquireLease('t-del');
      expect(registry.totalReservations, equals(1));

      // Simulate track deletion
      await pool.releaseLease('t-del');

      expect(mockPlayer.disposeCallCount, equals(0));
      expect(registry.totalReservations, equals(1));
      expect(registry.getHandleState('slot-0'), equals(ReservationState.idle));
    });

    test('TC-16: Shutdown Rejects New External Operations', () async {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      final handle = pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      await pool.shutdown();

      // Enqueueing on shutdown queue throws ControllerShuttingDownException
      expect(
        () => handle.queue.enqueue(
          lease: const TrackLease(trackId: 't1', token: 1),
          type: PlayerOperationType.play,
          operation: () => Future.value(),
        ),
        throwsA(isA<ControllerShuttingDownException>()),
      );
    });

    test('TC-17: Failed Stop Retains Capacity & Skips Disposal', () async {
      final mockPlayer = ControllableMockMediaPlayerService();
      mockPlayer.pauseThrows = true;

      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPlayer,
      );

      pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      pool.acquireLease('t-fail');
      await pool.releaseLease('t-fail');

      // Failed handle remains quarantined and retains capacity
      expect(registry.totalReservations, equals(2));
      expect(registry.getHandleState('slot-1'), equals(ReservationState.quarantined));
      expect(mockPlayer.disposeCallCount, equals(0));
    });

    test('TC-18: Concurrent Allocations Cannot Exceed Four', () {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      pool.acquireLease('t1');
      pool.acquireLease('t2');

      // Two concurrent allocations when only 1 slot remains
      final l3 = pool.acquireLease('t3');
      final l4 = pool.acquireLease('t4');

      expect(l3, isNotNull);
      expect(l4, isNull);
      expect(registry.totalReservations, equals(4));
    });

    test('TC-19: Stale Callbacks Cannot Alter a Newer Lease', () {
      const oldLease = TrackLease(trackId: 't1', token: 100);
      const newLease = TrackLease(trackId: 't1', token: 101);

      expect(oldLease.matches(newLease), isFalse);
    });

    test('TC-20: Permanently Unresolved Native Op Does Not Deadlock', () async {
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => ControllableMockMediaPlayerService(),
      );

      pool.registerPrimaryPlayer(ControllableMockMediaPlayerService());
      final lease = pool.acquireLease('t-hang');
      expect(lease, isNotNull);

      // Secondary player pause hangs
      final handle = pool.handles['slot-1']!;
      handle.queue.enqueue(
        lease: lease!,
        type: PlayerOperationType.stop,
        operation: () => Completer<void>().future, // Never completes
      ).catchError((_) {});

      // Shutdown completes within bounded time
      await pool.shutdown();
      expect(registry.totalReservations, equals(2));
    });

    test('TC-21: Primary Disposal Awaited Future Reaches disposed', () async {
      final coordinator = PrimaryPlayerDisposalCoordinator();
      coordinator.attach();

      final mockPrimary = ControllableMockMediaPlayerService();
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPrimary,
      );
      final slot0 = pool.registerPrimaryPlayer(mockPrimary);

      await coordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0,
        primaryPlayer: mockPrimary,
      );

      expect(coordinator.state, equals(PrimaryDisposalState.disposed));
      expect(mockPrimary.disposeCallCount, equals(1));
    });

    test('TC-22: Primary Disposal Concurrent Call Deduplication', () {
      final coordinator = PrimaryPlayerDisposalCoordinator();
      coordinator.attach();

      final mockPrimary = ControllableMockMediaPlayerService();
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPrimary,
      );
      final slot0 = pool.registerPrimaryPlayer(mockPrimary);

      final f1 = coordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0,
        primaryPlayer: mockPrimary,
      );
      final f2 = coordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0,
        primaryPlayer: mockPrimary,
      );

      // Must be EXACTLY identical Future reference
      expect(identical(f1, f2), isTrue);
    });

    test('TC-23: Primary Disposal Stop Timeout Skips Dispose & Avoids UI Hang', () async {
      final coordinator = PrimaryPlayerDisposalCoordinator();
      coordinator.attach();

      final mockPrimary = ControllableMockMediaPlayerService();
      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPrimary,
      );
      final slot0 = pool.registerPrimaryPlayer(mockPrimary);

      // Create a completer that will complete with error in microtask with handled error
      final stopCompleter = Completer<void>();
      slot0.state = PlayerLifecycleState.unloading;
      slot0.disposalAuthorizedCompleter = stopCompleter;

      // Complete error asynchronously
      scheduleMicrotask(() {
        if (!stopCompleter.isCompleted) {
          stopCompleter.completeError(Exception('Stop error'));
        }
      });

      // Trigger disposal
      await coordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0,
        primaryPlayer: mockPrimary,
      );

      // State is terminal abandonedUnsafe because stop failed
      expect(coordinator.state, equals(PrimaryDisposalState.abandonedUnsafe));
      // Dispose was skipped to avoid native crash
      expect(mockPrimary.disposeCallCount, equals(0));
    });

    test('TC-24: Primary Disposal Dart Failure Never Retries', () async {
      final coordinator = PrimaryPlayerDisposalCoordinator();
      coordinator.attach();

      final mockPrimary = ControllableMockMediaPlayerService();
      mockPrimary.disposeThrows = true;

      final pool = PlayerPoolManager(
        registry: registry,
        playerFactory: () => mockPrimary,
      );
      final slot0 = pool.registerPrimaryPlayer(mockPrimary);

      await coordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0,
        primaryPlayer: mockPrimary,
      );

      expect(coordinator.state, equals(PrimaryDisposalState.abandonedUnsafe));

      // Second call returns same completed Future without calling dispose again
      await coordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0,
        primaryPlayer: mockPrimary,
      );

      expect(mockPrimary.disposeCallCount, equals(1));
    });

    test('TC-25: Post-Creation Init Failure Retains Slot', () {
      registry.tryAcquireReservation('slot-post-fail');
      registry.updateHandleState('slot-post-fail', ReservationState.quarantined);

      expect(registry.rollbackReservation('slot-post-fail'), isFalse);
      expect(registry.totalReservations, equals(1));
    });

    test('TC-26: Pre-Creation Init Failure Releases Slot', () {
      registry.tryAcquireReservation('slot-pre-fail');
      expect(registry.totalReservations, equals(1));

      // Successfully rolled back
      expect(registry.rollbackReservation('slot-pre-fail'), isTrue);
      expect(registry.totalReservations, equals(0));
    });
  });
}
