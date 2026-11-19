import 'dart:async';
import 'dart:collection';
import 'package:flutter/foundation.dart';

import 'media_player_service.dart';
import 'native_media_player_service.dart';
import 'native_resource_registry.dart';

/// Exception thrown when an operation is attempted on a shutting-down controller or queue.
class ControllerShuttingDownException implements Exception {
  final String message;
  const ControllerShuttingDownException([
    this.message = 'Timeline playback controller / player queue is shutting down.',
  ]);

  @override
  String toString() => 'ControllerShuttingDownException: $message';
}

/// Identifies a specific lease of a player to a timeline track.
class TrackLease {
  final String trackId;
  final int token;

  const TrackLease({
    required this.trackId,
    required this.token,
  });

  bool matches(TrackLease? other) {
    if (other == null) return false;
    return other.trackId == trackId && other.token == token;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackLease &&
          runtimeType == other.runtimeType &&
          trackId == other.trackId &&
          token == other.token;

  @override
  int get hashCode => trackId.hashCode ^ token.hashCode;

  @override
  String toString() => 'TrackLease(track: $trackId, token: $token)';
}

/// The types of serialized operations routed through a player's operation queue.
enum PlayerOperationType {
  stop,
  open,
  seek,
  play,
  pause,
  setRate,
  setVolume,
  dispose,
}

enum _NativeSettlement { unset, success, failure }
enum _WatchdogState { inactive, running, timedOut, cancelled }

class _QueueTask {
  final int taskId;
  final String handleId;
  final TrackLease originatingLease;
  final PlayerOperationType operationType;
  final Future<void> Function() operation;
  final Completer<void> callerCompleter = Completer<void>();

  _WatchdogState watchdogState = _WatchdogState.inactive;
  Timer? watchdogTimer;
  _NativeSettlement nativeSettlement = _NativeSettlement.unset;
  Object? nativeError;
  StackTrace? nativeStackTrace;

  _QueueTask({
    required this.taskId,
    required this.handleId,
    required this.originatingLease,
    required this.operationType,
    required this.operation,
  });
}

enum QueueState {
  active,
  draining,
  cleaningUp,
  quarantined,
  quarantinedSettled,
  closed,
}

enum PlayerLifecycleState {
  reserved,
  initializing,
  idle,
  leased,
  unloading,
  quarantined,
  quarantinedSettled,
  failed,
  disposingDart,
  disposingPendingNativeDestroy,
}

/// Serialized per-player operation queue ensuring no overlapping native calls.
class PlayerOperationQueue {
  final String handleId;
  PlayerPoolHandle? handle;

  QueueState _state = QueueState.active;
  QueueState get state => _state;

  final Queue<_QueueTask> _pendingTasks = Queue<_QueueTask>();
  _QueueTask? _runningTask;
  _QueueTask? _lastQuarantinedTask;
  int _taskCounter = 0;
  bool _isShuttingDown = false;

  final Completer<void> _closedCompleter = Completer<void>();
  Future<void> get closedFuture => _closedCompleter.future;

  PlayerOperationQueue({
    required this.handleId,
    this.handle,
  });

  /// Enqueues an operation to be executed in serial FIFO order.
  Future<void> enqueue({
    required TrackLease lease,
    required PlayerOperationType type,
    required Future<void> Function() operation,
    Duration timeoutDuration = const Duration(seconds: 2),
  }) {
    if (_isShuttingDown || _state == QueueState.closed) {
      return Future<void>.error(const ControllerShuttingDownException());
    }

    final task = _QueueTask(
      taskId: ++_taskCounter,
      handleId: handleId,
      originatingLease: lease,
      operationType: type,
      operation: operation,
    );

    _pendingTasks.add(task);
    _scheduleWorker();
    return task.callerCompleter.future;
  }

  void _scheduleWorker() {
    scheduleMicrotask(_runNextTask);
  }

  void _runNextTask() {
    if (_runningTask != null || _pendingTasks.isEmpty) return;
    if (_state == QueueState.quarantined || _state == QueueState.closed) return;

    final task = _pendingTasks.removeFirst();
    _runningTask = task;
    task.watchdogState = _WatchdogState.running;

    // 2.0s Watchdog
    task.watchdogTimer = Timer(const Duration(seconds: 2), () {
      if (task.watchdogState == _WatchdogState.running) {
        task.watchdogState = _WatchdogState.timedOut;
        _state = QueueState.quarantined;
        handle?.state = PlayerLifecycleState.quarantined;
        _lastQuarantinedTask = task;

        if (!task.callerCompleter.isCompleted) {
          task.callerCompleter.completeError(
            TimeoutException('Operation ${task.operationType} timed out after 2000ms'),
          );
        }
      }
    });

    // Execute native call
    final Future<void> rawFuture = Future<void>.sync(task.operation);

    rawFuture.then((_) {
      _onTaskSettled(task, null, null);
    }, onError: (Object err, StackTrace st) {
      _onTaskSettled(task, err, st);
    });
  }

  void _onTaskSettled(_QueueTask task, Object? error, StackTrace? st) {
    final bool timedOut = (task.watchdogState == _WatchdogState.timedOut);
    task.watchdogTimer?.cancel();
    task.watchdogTimer = null;

    if (error == null) {
      task.nativeSettlement = _NativeSettlement.success;
    } else {
      task.nativeSettlement = _NativeSettlement.failure;
      task.nativeError = error;
      task.nativeStackTrace = st;
    }

    if (!timedOut) {
      // Completed within watchdog window
      task.watchdogState = _WatchdogState.cancelled;
      _runningTask = null;

      if (error == null) {
        if (!task.callerCompleter.isCompleted) {
          task.callerCompleter.complete();
        }
      } else {
        _state = QueueState.quarantined;
        handle?.state = PlayerLifecycleState.failed;
        if (!task.callerCompleter.isCompleted) {
          task.callerCompleter.completeError(error, st);
        }
      }

      if (_state == QueueState.active) {
        _scheduleWorker();
      }
    } else {
      // Completed late after watchdog timeout
      _runningTask = null;
      if (task.nativeSettlement == _NativeSettlement.success) {
        if (_state == QueueState.quarantined && _lastQuarantinedTask?.taskId == task.taskId) {
          _state = QueueState.quarantinedSettled;
          handle?.state = PlayerLifecycleState.quarantinedSettled;
        }
      } else {
        // Late error permanently faults the handle
        handle?.state = PlayerLifecycleState.failed;
      }
    }
  }

  /// Private queue worker recovery method verifying all 7 conditions synchronously.
  bool tryAtomicRecovery({
    required int taskId,
    required String handleId,
    required TrackLease lease,
    required PlayerOperationType operationType,
    required bool isEngineShuttingDown,
  }) {
    final task = _lastQuarantinedTask;

    // 1. Quiescence checks
    if (_runningTask != null || _pendingTasks.isNotEmpty) return false;
    if (_state != QueueState.quarantinedSettled) return false;
    if (_isShuttingDown || isEngineShuttingDown) return false;

    // 2. Exact Task ID match
    if (task == null || task.taskId != taskId) return false;

    // 3. Exact Handle ID match
    if (task.handleId != handleId || this.handleId != handleId) return false;

    // 4. Exact Track ID match
    if (task.originatingLease.trackId != lease.trackId ||
        handle?.unloadingLease?.trackId != lease.trackId) {
      return false;
    }

    // 5. Exact Lease Token match
    if (task.originatingLease.token != lease.token ||
        handle?.unloadingLease?.token != lease.token) {
      return false;
    }

    // 6. Exact Operation Type match
    if (task.operationType != PlayerOperationType.stop ||
        operationType != PlayerOperationType.stop) {
      return false;
    }

    // 7. Explicit Settlement Success & Settled Watchdog State
    if (task.nativeSettlement != _NativeSettlement.success) return false;
    if (task.watchdogState != _WatchdogState.timedOut &&
        task.watchdogState != _WatchdogState.cancelled) {
      return false;
    }

    // Conflicting active lease check
    if (handle?.activeLease != null) return false;

    // ATOMIC SYNCHRONOUS STATE TRANSITION
    _state = QueueState.active;
    _lastQuarantinedTask = null;
    handle?.state = PlayerLifecycleState.idle;
    handle?.unloadingLease = null;

    _scheduleWorker();
    return true;
  }

  /// Cancels all unexecuted pending tasks during shutdown.
  void cancelPendingExternalTasks() {
    _isShuttingDown = true;
    while (_pendingTasks.isNotEmpty) {
      final task = _pendingTasks.removeFirst();
      task.watchdogState = _WatchdogState.cancelled;
      if (!task.callerCompleter.isCompleted) {
        task.callerCompleter.completeError(
          const ControllerShuttingDownException('Task cancelled due to engine shutdown.'),
        );
      }
    }
  }

  /// Marks queue as permanently closed after cleanup completes.
  void close() {
    _state = QueueState.closed;
    if (!_closedCompleter.isCompleted) {
      _closedCompleter.complete();
    }
  }
}

/// Represents a single managed player slot within the pool.
class PlayerPoolHandle {
  final String handleId;
  final MediaPlayerService player;
  late final PlayerOperationQueue queue;

  PlayerLifecycleState state = PlayerLifecycleState.idle;
  TrackLease? activeLease;
  TrackLease? unloadingLease;

  Completer<void>? _disposalAuthorizedCompleter;

  @visibleForTesting
  set disposalAuthorizedCompleter(Completer<void>? c) => _disposalAuthorizedCompleter = c;

  /// Signal B: settled when native stop completes cleanly and disposal is safe.
  Future<void> get disposalAuthorizedFuture {
    if (state == PlayerLifecycleState.idle) {
      return Future<void>.value();
    }
    return _disposalAuthorizedCompleter?.future ?? Future<void>.value();
  }

  PlayerPoolHandle({
    required this.handleId,
    required this.player,
  }) {
    queue = PlayerOperationQueue(
      handleId: handleId,
      handle: this,
    );
  }
}

/// Factory signature for creating media players.
typedef MediaPlayerFactory = MediaPlayerService Function();

/// Manages a pool of up to 4 video players across timeline tracks.
class PlayerPoolManager {
  final NativeResourceRegistry registry;
  final MediaPlayerFactory? playerFactory;

  final Map<String, PlayerPoolHandle> _handles = <String, PlayerPoolHandle>{};
  int _leaseTokenCounter = 0;
  bool _isShuttingDown = false;

  PlayerPoolManager({
    NativeResourceRegistry? registry,
    this.playerFactory,
  }) : registry = registry ?? NativeResourceRegistry.instance;

  /// Returns unmodifiable view of handles.
  Map<String, PlayerPoolHandle> get handles => Map.unmodifiable(_handles);

  /// Registers the primary player (Slot 0) owned by VideoEditorScreen.
  PlayerPoolHandle registerPrimaryPlayer(MediaPlayerService primaryPlayer) {
    const handleId = 'slot-0';
    if (_handles.containsKey(handleId)) {
      return _handles[handleId]!;
    }
    registry.acquireReservationOrThrow(handleId);
    registry.updateHandleState(handleId, ReservationState.idle);

    final handle = PlayerPoolHandle(
      handleId: handleId,
      player: primaryPlayer,
    );
    _handles[handleId] = handle;
    return handle;
  }

  /// Leases the primary player (Slot 0) to the primary video track.
  TrackLease? leasePrimaryPlayer(String trackId) {
    if (_isShuttingDown) return null;
    final slot0 = _handles['slot-0'];
    if (slot0 == null) return null;

    if (slot0.activeLease?.trackId == trackId) {
      return slot0.activeLease;
    }

    final lease = TrackLease(trackId: trackId, token: ++_leaseTokenCounter);
    slot0.activeLease = lease;
    slot0.state = PlayerLifecycleState.leased;
    registry.updateHandleState('slot-0', ReservationState.active);
    return lease;
  }

  /// Attempts to acquire a secondary player lease for a background track (Slots 1–3).
  ///
  /// Reuses an idle secondary player, or creates a new secondary player if under the 4-decoder cap.
  /// Returns `null` if all 4 reservations are occupied and no idle secondary player exists.
  TrackLease? acquireLease(String trackId) {
    if (_isShuttingDown) return null;

    // 1. Check if track already has an active lease on a secondary handle
    for (final handle in _handles.values) {
      if (handle.handleId != 'slot-0' && handle.activeLease?.trackId == trackId) {
        return handle.activeLease;
      }
    }

    // 2. Look for an idle secondary player in the pool (Slots 1–3)
    for (final handle in _handles.values) {
      if (handle.handleId != 'slot-0' &&
          handle.state == PlayerLifecycleState.idle &&
          handle.activeLease == null) {
        final lease = TrackLease(trackId: trackId, token: ++_leaseTokenCounter);
        handle.activeLease = lease;
        handle.state = PlayerLifecycleState.leased;
        registry.updateHandleState(handle.handleId, ReservationState.active);
        return lease;
      }
    }

    // 3. Try creating a new secondary player if under the 4-decoder cap
    if (registry.totalReservations < NativeResourceRegistry.maxPoolReservations) {
      final nextSlotIndex = _handles.length;
      final handleId = 'slot-$nextSlotIndex';

      if (!registry.tryAcquireReservation(handleId)) {
        return null;
      }

      try {
        registry.updateHandleState(handleId, ReservationState.initializing);
        final player = _createPlayerInstance();
        final handle = PlayerPoolHandle(
          handleId: handleId,
          player: player,
        );
        _handles[handleId] = handle;

        final lease = TrackLease(trackId: trackId, token: ++_leaseTokenCounter);
        handle.activeLease = lease;
        handle.state = PlayerLifecycleState.leased;
        registry.updateHandleState(handleId, ReservationState.active);
        return lease;
      } catch (e) {
        registry.rollbackReservation(handleId);
        rethrow;
      }
    }

    // Decoder limit reached; track becomes overflowUnleased
    return null;
  }

  MediaPlayerService _createPlayerInstance() {
    if (playerFactory != null) {
      return playerFactory!();
    }
    final player = NativeMediaPlayerService();
    player.initialize();
    return player;
  }

  /// Releases a player lease safely via stop and returns it to idle (NO disposal).
  Future<void> releaseLease(String trackId) async {
    PlayerPoolHandle? targetHandle;
    for (final handle in _handles.values) {
      if (handle.activeLease?.trackId == trackId) {
        targetHandle = handle;
        break;
      }
    }
    if (targetHandle == null) return;

    final lease = targetHandle.activeLease!;
    targetHandle.activeLease = null;
    targetHandle.unloadingLease = lease;
    targetHandle.state = PlayerLifecycleState.unloading;
    registry.updateHandleState(targetHandle.handleId, ReservationState.unloading);

    final stopCompleter = Completer<void>();
    stopCompleter.future.catchError((_) {}); // Prevents unhandled zone error if unawaited
    targetHandle._disposalAuthorizedCompleter = stopCompleter;

    try {
      await targetHandle.queue.enqueue(
        lease: lease,
        type: PlayerOperationType.stop,
        operation: () => Future.sync(targetHandle!.player.pause),
      );

      // Successfully stopped: transition to idle
      targetHandle.state = PlayerLifecycleState.idle;
      targetHandle.unloadingLease = null;
      registry.updateHandleState(targetHandle.handleId, ReservationState.idle);
      if (!stopCompleter.isCompleted) stopCompleter.complete();
    } catch (e) {
      // Stop failed or timed out: handle enters quarantine
      targetHandle.state = PlayerLifecycleState.quarantined;
      registry.updateHandleState(targetHandle.handleId, ReservationState.quarantined);
      if (!stopCompleter.isCompleted) stopCompleter.completeError(e);
    }
  }

  /// Shuts down the player pool, executing Phase 1 through 6 for secondary players.
  Future<void> shutdown() async {
    _isShuttingDown = true;

    // 1. Cancel pending external tasks across all queues
    for (final handle in _handles.values) {
      handle.queue.cancelPendingExternalTasks();
    }

    // 2. Orderly shutdown of secondary handles (Slots 1–3); Slot 0 owned by Screen
    for (final entry in _handles.entries) {
      if (entry.key == 'slot-0') continue; // Exclusively owned by VideoEditorScreen
      final handle = entry.value;

      try {
        // Enqueue stop with 2.0s timeout
        if (handle.state != PlayerLifecycleState.quarantined &&
            handle.state != PlayerLifecycleState.failed) {
          await handle.queue.enqueue(
            lease: handle.activeLease ?? TrackLease(trackId: 'shutdown', token: 0),
            type: PlayerOperationType.stop,
            operation: () => Future.sync(handle.player.pause),
          ).timeout(const Duration(seconds: 2));
        }

        // Enqueue dispose
        await handle.queue.enqueue(
          lease: TrackLease(trackId: 'shutdown', token: 0),
          type: PlayerOperationType.dispose,
          operation: () => Future.sync(handle.player.dispose),
        ).timeout(const Duration(seconds: 2));

        handle.state = PlayerLifecycleState.disposingPendingNativeDestroy;
        registry.markDisposingPendingNativeDestroy(handle.handleId);
      } catch (_) {
        // Abandon unsafe handle to OS-level process cleanup
        handle.state = PlayerLifecycleState.disposingPendingNativeDestroy;
        registry.markDisposingPendingNativeDestroy(handle.handleId);
      } finally {
        handle.queue.close();
      }
    }
  }
}

/// State machine for primary player disposal coordination.
enum PrimaryDisposalState {
  uninitialized,
  active,
  authorizingStop,
  stopAuthorizationFailed,
  disposingDart,
  dartDisposalFailed,
  disposed,
  abandonedUnsafe,
}

/// Coordinates race-free, exactly-once disposal of the screen-owned primary player.
class PrimaryPlayerDisposalCoordinator {
  PrimaryDisposalState _state = PrimaryDisposalState.uninitialized;
  PrimaryDisposalState get state => _state;

  /// Stored Future instance guaranteeing exact Future identity across all callers.
  Future<void>? _disposalFuture;

  void attach() {
    if (_state == PrimaryDisposalState.uninitialized) {
      _state = PrimaryDisposalState.active;
    }
  }

  /// NON-ASYNC public entry point.
  /// Guarantees identical Future reference (identical(f1, f2) == true) on every call.
  /// Delegates work to _executePrimaryDisposal strictly once.
  Future<void> coordinatePrimaryDisposal({
    required PlayerPoolHandle slot0Handle,
    required MediaPlayerService primaryPlayer,
  }) {
    return _disposalFuture ??= _executePrimaryDisposal(
      slot0Handle: slot0Handle,
      primaryPlayer: primaryPlayer,
    );
  }

  Future<void> _executePrimaryDisposal({
    required PlayerPoolHandle slot0Handle,
    required MediaPlayerService primaryPlayer,
  }) async {
    // Stage 1: Native Stop Authorization
    _state = PrimaryDisposalState.authorizingStop;
    final stopFuture = slot0Handle.disposalAuthorizedFuture;

    stopFuture.then(
      (_) => _onLateStopSuccess(),
      onError: (Object err, StackTrace st) => _onLateStopError(err, st),
    );

    try {
      await stopFuture.timeout(const Duration(seconds: 2));
    } catch (_) {
      _state = PrimaryDisposalState.stopAuthorizationFailed;
      _state = PrimaryDisposalState.abandonedUnsafe;
      return;
    }

    // Stage 2: Dart Disposal Execution
    _state = PrimaryDisposalState.disposingDart;
    final Future<void> rawDisposalFuture = Future<void>.sync(primaryPlayer.dispose);

    rawDisposalFuture.then(
      (_) => _onLateDisposalSuccess(),
      onError: (Object err, StackTrace st) => _onLateDisposalError(err, st),
    );

    try {
      await rawDisposalFuture.timeout(const Duration(seconds: 2));
      _state = PrimaryDisposalState.disposed;
    } on TimeoutException {
      _state = PrimaryDisposalState.dartDisposalFailed;
      _state = PrimaryDisposalState.abandonedUnsafe;
    } catch (_) {
      _state = PrimaryDisposalState.dartDisposalFailed;
      _state = PrimaryDisposalState.abandonedUnsafe;
    }
  }

  void _onLateStopSuccess() {}
  void _onLateStopError(Object error, StackTrace stackTrace) {}
  void _onLateDisposalSuccess() {}
  void _onLateDisposalError(Object error, StackTrace stackTrace) {}
}
