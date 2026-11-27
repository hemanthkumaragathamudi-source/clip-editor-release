import 'package:flutter/foundation.dart';

/// Exception thrown when the player pool reaches the hard limit of 4 reservations.
class DecoderLimitExceededException implements Exception {
  final String message;
  const DecoderLimitExceededException([
    this.message = 'Maximum four pool-managed video player reservations reached.',
  ]);

  @override
  String toString() => 'DecoderLimitExceededException: $message';
}

/// Represents the discrete lifecycle state of a pool-managed player reservation.
enum ReservationState {
  /// Pre-construction slot reservation acquired before player instantiation.
  reserved,

  /// Player instance is actively undergoing constructor / native initialization.
  initializing,

  /// Player is leased to a timeline video track and actively decoding/playing.
  active,

  /// Player is stopped, alive, healthy, and unleased in the pool ready for reuse.
  idle,

  /// Player is currently executing an asynchronous stop/unload sequence.
  unloading,

  /// Player encountered a native operation timeout or error; capacity remains held.
  quarantined,

  /// Dart disposal completed, but native destruction is unobservable; capacity is
  /// permanently retained for the remainder of the process lifetime.
  disposingPendingNativeDestroy,
}

/// Enforces the global constraint that at most four pool-managed video player
/// reservations exist simultaneously across the application.
class NativeResourceRegistry {
  static final NativeResourceRegistry _instance = NativeResourceRegistry._internal();

  /// Global singleton instance.
  static NativeResourceRegistry get instance => _instance;

  NativeResourceRegistry._internal();

  /// Maximum allowed pool-managed player reservations (Hardware + Software).
  static const int maxPoolReservations = 4;

  final Map<String, ReservationState> _reservations = <String, ReservationState>{};

  /// Current total number of active reservations.
  int get totalReservations => _reservations.length;

  /// Whether additional capacity is available for a new player reservation.
  bool get isCapacityAvailable => _reservations.length < maxPoolReservations;

  /// Returns an unmodifiable snapshot of current reservations.
  Map<String, ReservationState> get reservations =>
      Map<String, ReservationState>.unmodifiable(_reservations);

  /// Synchronously attempts to reserve a slot before player instantiation.
  ///
  /// Returns `true` if reserved successfully or if already registered.
  /// Returns `false` if all 4 reservations are already occupied.
  bool tryAcquireReservation(String handleId) {
    if (_reservations.containsKey(handleId)) {
      return true;
    }
    if (_reservations.length >= maxPoolReservations) {
      return false;
    }
    _reservations[handleId] = ReservationState.reserved;
    return true;
  }

  /// Synchronously acquires a reservation or throws [DecoderLimitExceededException].
  void acquireReservationOrThrow(String handleId) {
    if (!tryAcquireReservation(handleId)) {
      throw const DecoderLimitExceededException();
    }
  }

  /// Updates the reservation state of a registered handle.
  void updateHandleState(String handleId, ReservationState newState) {
    if (_reservations.containsKey(handleId)) {
      _reservations[handleId] = newState;
    }
  }

  /// Gets the current reservation state of a handle, or null if not registered.
  ReservationState? getHandleState(String handleId) {
    return _reservations[handleId];
  }

  /// Rolls back a reservation ONLY if player creation failed before any native
  /// context was created (i.e. during pre-creation or Dart constructor throw).
  ///
  /// Returns `true` if rolled back; `false` if handle is not in an initial state
  /// or already past native context creation.
  bool rollbackReservation(String handleId) {
    final state = _reservations[handleId];
    if (state == ReservationState.reserved || state == ReservationState.initializing) {
      _reservations.remove(handleId);
      return true;
    }
    return false;
  }

  /// Transitions a handle to [ReservationState.disposingPendingNativeDestroy].
  /// Capacity is permanently retained in the registry for the process lifetime.
  void markDisposingPendingNativeDestroy(String handleId) {
    if (_reservations.containsKey(handleId)) {
      _reservations[handleId] = ReservationState.disposingPendingNativeDestroy;
    }
  }

  /// Resets the registry state for test isolation.
  @visibleForTesting
  void resetForTesting() {
    _reservations.clear();
  }
}
