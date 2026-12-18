import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../models/project_models.dart';
import '../../services/media_player_service.dart';
import '../../services/mock_media_player_service.dart';
import '../../services/native_media_player_service.dart';
import '../../services/player_pool_manager.dart';
import 'timeline_controller.dart';

typedef AudioPlayerFactory = MediaPlayerService Function();

class _AudioTrackPlaybackState {
  String? currentClipId;
  String? currentAssetPath;
  double filteredDriftSeconds = 0.0;
  int sustainedHardDesyncCount = 0;
  DateTime lastHardResyncTime = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime lastRateAdjustmentTime = DateTime.fromMillisecondsSinceEpoch(0);
  double currentRateNudgeFactor = 1.0;
  double lastNominalSpeed = 1.0;
  double? lastAppliedVolume;
  bool isBufferingStartup = false;
  DateTime startupBufferStartTime = DateTime.fromMillisecondsSinceEpoch(0);
}

/// Manages playback across the timeline by coordinating the timeline playhead,
/// active clips, media player sources, multi-track audio mixing, and gap handling.
class TimelinePlaybackController extends ChangeNotifier {
  final TimelineController timelineController;
  final MediaPlayerService mediaPlayerService;
  final AudioPlayerFactory? audioPlayerFactory;
  final PlayerPoolManager poolManager;

  bool _isPlaying = false;
  bool get isPlaying => _isPlaying;

  TimelineClip? _activeClip;
  TimelineClip? get activeClip => _activeClip;

  MediaAsset? _activeAsset;
  MediaAsset? get activeAsset => _activeAsset;

  bool _isGap = false;
  bool get isGap => _isGap;

  String? _currentlyLoadedAssetPath;
  String? get currentlyLoadedAssetPath => _currentlyLoadedAssetPath;

  // Secondary audio players for multi-track audio playback
  final Map<String, MediaPlayerService> _audioTrackPlayers = {};
  final Map<String, _AudioTrackPlaybackState> _audioTrackStates = {};

  /// Exposed for testing multi-track audio mixing.
  Map<String, MediaPlayerService> get audioTrackPlayers => _audioTrackPlayers;

  // Multi-video track player pool leases
  final Map<String, TrackLease> _activeVideoLeases = {};
  Map<String, TrackLease> get activeVideoLeases => Map.unmodifiable(_activeVideoLeases);

  final Set<String> _overflowUnleasedTracks = {};
  Set<String> get overflowUnleasedTracks => Set.unmodifiable(_overflowUnleasedTracks);

  final Map<String, String?> _secondaryTrackLoadedAsset = {};

  /// The primary player pool handle (Slot 0).
  PlayerPoolHandle get slot0Handle => poolManager.handles['slot-0']!;

  Timer? _playbackTimer;
  final Stopwatch _stopwatch = Stopwatch();
  int _lastStopwatchMs = 0;

  bool _disposed = false;
  bool _isShuttingDown = false;
  bool get isShuttingDown => _isShuttingDown;

  double _lastObservedPlayhead = 0.0;
  bool _isInternalPlayheadUpdate = false;

  /// Dedicated notifier for high-frequency playback clock updates.
  /// Decouples the real-time playback clock from the user's editing playhead.
  final ValueNotifier<double> playbackPositionNotifier = ValueNotifier<double>(0.0);
  ValueListenable<double> get playbackPositionListenable => playbackPositionNotifier;
  double get playbackPosition => playbackPositionNotifier.value;

  /// Tracks whether playback is currently paused so resume continues from paused time.
  bool _hasPausedPlayback = false;
  bool get hasPausedPlayback => _hasPausedPlayback;

  // Drift detection and synchronization parameters (Phase 6A.3)
  static const double primaryDriftDeadbandSeconds = 0.080; // 80ms deadband (~2-3 frames)
  static const double primaryDriftHardThresholdSeconds = 0.250; // 250ms hard threshold
  static const int primaryDriftHardResyncCooldownMs = 1000; // 1000ms cooldown

  static const double audioDriftDeadbandSeconds = 0.080; // 80ms deadband
  static const double audioDriftHardThresholdSeconds = 0.300; // 300ms hard threshold
  static const int audioDriftHardResyncCooldownMs = 1000; // 1000ms cooldown
  static const int audioRateAdjustmentIntervalMs = 250; // 250ms min interval between audio rate changes

  // Backward-compatible aliases for Phase 6A.2 tests
  static const double driftDeadbandSeconds = primaryDriftDeadbandSeconds;
  static const double driftHardThresholdSeconds = primaryDriftHardThresholdSeconds;
  static const int driftHardResyncCooldownMs = primaryDriftHardResyncCooldownMs;

  DateTime _lastHardResyncTime = DateTime.fromMillisecondsSinceEpoch(0);
  double _filteredDriftSeconds = 0.0;
  int _sustainedHardDesyncCount = 0;

  // Observable instrumentation counters
  int primaryRateChangeCount = 0;
  int secondaryRateChangeCount = 0;
  int audioRateChangeCount = 0;
  int hardSeekCount = 0;
  double lastMeasuredPrimaryDrift = 0.0;
  double maxMeasuredPrimaryDrift = 0.0;
  double totalMeasuredPrimaryDrift = 0.0;
  int driftMeasurementCount = 0;
  double get averageMeasuredPrimaryDrift =>
      driftMeasurementCount > 0 ? totalMeasuredPrimaryDrift / driftMeasurementCount : 0.0;

  bool _isSeeking = false;
  int? _targetSeekMs;
  DateTime? _seekInitiatedTime;
  int _seekSequence = 0;
  int get seekSequence => _seekSequence;

  bool _isStartingUp = false;
  DateTime _playbackStartTime = DateTime.fromMillisecondsSinceEpoch(0);

  // Throttled & debounced scrubbing state
  Timer? _scrubDebounceTimer;
  double? _pendingScrubTimelinePos;
  DateTime _lastScrubSeekTime = DateTime.fromMillisecondsSinceEpoch(0);
  static const int _scrubThrottleIntervalMs = 60;
  bool _isPreviewScrubbing = false;
  bool get isPreviewScrubbing => _isPreviewScrubbing;

  // Deduplicated volume state
  double? _lastAppliedVolume;

  TimelinePlaybackController({
    required this.timelineController,
    required this.mediaPlayerService,
    this.audioPlayerFactory,
    PlayerPoolManager? poolManager,
  }) : poolManager = poolManager ??
            PlayerPoolManager(
              playerFactory: audioPlayerFactory ??
                  (mediaPlayerService is MockMediaPlayerService
                      ? () => MockMediaPlayerService()
                      : null),
            ) {
    this.poolManager.registerPrimaryPlayer(mediaPlayerService);
    timelineController.playheadNotifier.addListener(_onPlayheadNotifierChanged);
    timelineController.addListener(_onTimelineControllerChanged);
    _lastKnownProject = timelineController.project;
    playbackPositionNotifier.value = timelineController.playheadPosition;
    _syncWithTimeline(timelineController.playheadPosition, forceSeek: true);
  }

  EditorProject? _lastKnownProject;

  MediaPlayerService _createAudioPlayer() {
    if (audioPlayerFactory != null) {
      return audioPlayerFactory!();
    }
    if (mediaPlayerService is MockMediaPlayerService) {
      return MockMediaPlayerService();
    }
    final player = NativeMediaPlayerService(enableVideo: false);
    player.initialize();
    return player;
  }

  /// Resets cached project paths, volume caches, leases, and audio players
  /// when a project is created, closed, or loaded.
  void resetProjectState() {
    if (_isPlaying || _playbackTimer != null) {
      pause();
    }
    _hasPausedPlayback = false;
    playbackPositionNotifier.value = timelineController.playheadPosition;
    _scrubDebounceTimer?.cancel();
    _scrubDebounceTimer = null;
    _pendingScrubTimelinePos = null;

    _currentlyLoadedAssetPath = null;
    _lastAppliedVolume = null;
    _activeClip = null;
    _activeAsset = null;
    _isGap = false;
    _filteredDriftSeconds = 0.0;
    _sustainedHardDesyncCount = 0;
    _lastObservedPlayhead = timelineController.playheadPosition;
    _secondaryTrackLoadedAsset.clear();

    for (final player in _audioTrackPlayers.values) {
      player.pause();
      player.dispose();
    }
    _audioTrackPlayers.clear();
    _audioTrackStates.clear();

    _updateVideoTrackLeases();
  }

  EditorProject? get project => timelineController.project;

  double _clampToPlayableDuration(double timelinePos) {
    final totalDuration = getTotalTimelineDuration();
    if (totalDuration <= 0.0) return 0.0;
    return timelinePos.clamp(0.0, totalDuration);
  }

  void _onPlayheadNotifierChanged() {
    if (_disposed || _isShuttingDown) return;
    if (_isInternalPlayheadUpdate) return;
    if (timelineController.isVisibilityPlayheadClamp) {
      _lastObservedPlayhead = timelineController.playheadPosition;
      return;
    }

    final currentPos = timelineController.playheadPosition;
    if ((currentPos - _lastObservedPlayhead).abs() > 0.001) {
      _lastObservedPlayhead = currentPos;
      if (!_isPlaying) {
        _hasPausedPlayback = false;
      }
      final clampedPos = _clampToPlayableDuration(currentPos);
      playbackPositionNotifier.value = clampedPos;

      // Controlled seek dispatch: throttle intermediate seeks and debounce trailing target
      // consistently for both paused and active playback.
      _handleScrubSeek(clampedPos);
    }
  }

  void _onTimelineControllerChanged() {
    if (_disposed || _isShuttingDown) return;
    if (!identical(timelineController.project, _lastKnownProject)) {
      _lastKnownProject = timelineController.project;
      resetProjectState();
    }
    if (_isPreviewScrubbing) return;
    if (_isPlaying) {
      // Apply live speed, track visibility, mute, and volume edits without resetting playback clock
      _syncActivePropertiesDuringPlayback(playbackPositionNotifier.value);
    } else {
      final targetPos = _clampToPlayableDuration(
        _hasPausedPlayback
            ? playbackPositionNotifier.value
            : timelineController.playheadPosition,
      );
      playbackPositionNotifier.value = targetPos;
      // Refresh active video, secondary leases, and audio players when project/properties change while paused/stopped
      _syncWithTimeline(targetPos);
    }
  }

  /// Synchronizes live property changes (playbackSpeed, track visibility, mute, volume)
  /// during active playback without performing unnecessary seeks or restarts.
  void _syncActivePropertiesDuringPlayback(double timelinePos) {
    final currentProj = project;
    if (currentProj == null) return;

    if (timelineController.totalTimelineDuration <= 0) {
      playbackPositionNotifier.value = 0.0;
      pause();
      return;
    }

    final totalDuration = getTotalTimelineDuration();
    if (totalDuration > 0 && timelinePos >= totalDuration) {
      playbackPositionNotifier.value = totalDuration;
      pause();
      return;
    }

    _updateVideoTrackLeases();

    // 1. Synchronize primary video clip (slot-0)
    final fgClip = getActiveClipAt(timelinePos, trackType: 'video');
    final fgAsset = fgClip != null ? getAssetForClip(fgClip) : null;
    final bool fgChanged = fgClip?.id != _activeClip?.id;
    final bool wasImage = _activeAsset?.type == 'image';
    final bool isNowImage = fgAsset?.type == 'image';
    final bool fgSourceChanged = fgClip != null &&
        ((wasImage != isNowImage) ||
            (!isNowImage &&
                fgAsset != null &&
                !fgAsset.isMissing &&
                fgAsset.path != _currentlyLoadedAssetPath));

    if (fgChanged || fgSourceChanged) {
      _syncWithTimeline(timelinePos, forceSeek: true);
      return;
    }

    if (fgClip != null) {
      _activeClip = fgClip;
      _activeAsset = fgAsset;
      if (fgAsset != null &&
          fgAsset.path.isNotEmpty &&
          !fgAsset.isMissing &&
          fgAsset.type != 'image') {
        final speed = fgClip.playbackSpeed > 0 ? fgClip.playbackSpeed : 1.0;
        if ((mediaPlayerService.playbackRate - speed).abs() >= 0.005) {
          mediaPlayerService.setPlaybackRate(speed);
        }
        final videoTrack = getTrackForClip(fgClip);
        if (videoTrack != null) {
          _applyVolumeIfChanged(
            mediaPlayerService,
            calculateEffectiveVolume(videoTrack, fgClip, timelinePos),
          );
        }
      }
    }

    // 2. Synchronize secondary video tracks (visibility & rate changes)
    for (final entry in _activeVideoLeases.entries) {
      final trackId = entry.key;
      final lease = entry.value;

      PlayerPoolHandle? handle;
      for (final h in poolManager.handles.values) {
        if (h.activeLease?.matches(lease) == true) {
          handle = h;
          break;
        }
      }
      if (handle == null) continue;

      TimelineTrack? track;
      for (final t in currentProj.tracks) {
        if (t.id == trackId) {
          track = t;
          break;
        }
      }
      if (track == null || track.isHidden) {
        handle.player.pause();
        _secondaryTrackLoadedAsset[trackId] = null;
        continue;
      }

      TimelineClip? secClip;
      for (final c in track.clips) {
        if (timelinePos >= c.timelineStartTime &&
            timelinePos < c.timelineStartTime + c.timelineDuration) {
          secClip = c;
          break;
        }
      }

      if (secClip == null) {
        handle.player.pause();
        continue;
      }

      final secAsset = getAssetForClip(secClip);
      if (secAsset == null ||
          secAsset.path.isEmpty ||
          secAsset.isMissing ||
          secAsset.type == 'image') {
        handle.player.pause();
        _secondaryTrackLoadedAsset[trackId] = null;
        continue;
      }

      final lastPath = _secondaryTrackLoadedAsset[trackId];
      if (lastPath != secAsset.path) {
        if (handle.player is NativeMediaPlayerService &&
            !File(secAsset.path).existsSync()) {
          secAsset.isMissing = true;
          _secondaryTrackLoadedAsset[trackId] = null;
          handle.player.pause();
          continue;
        }
        handle.player.open(secAsset.path);
        _secondaryTrackLoadedAsset[trackId] = secAsset.path;
        final speed = secClip.playbackSpeed > 0 ? secClip.playbackSpeed : 1.0;
        handle.player.setPlaybackRate(speed);
        handle.player.setVolume(0.0);
        final sourceTime = mapTimelineToSourceTime(secClip, timelinePos);
        final seekMs = (sourceTime * 1000).clamp(0, double.infinity).toInt();
        handle.player.seek(Duration(milliseconds: seekMs));
        handle.player.play();
      } else {
        final speed = secClip.playbackSpeed > 0 ? secClip.playbackSpeed : 1.0;
        if ((handle.player.playbackRate - speed).abs() >= 0.005) {
          handle.player.setPlaybackRate(speed);
        }
      }
    }

    // 3. Synchronize audio tracks (hide/unhide, mute, volume, playbackSpeed) without seeking active clips
    _syncAudioTracks(timelinePos, forceSeek: false);
  }

  void _handleScrubSeek(double timelinePos) {
    _pendingScrubTimelinePos = timelinePos;
    final now = DateTime.now();
    final elapsed = now.difference(_lastScrubSeekTime).inMilliseconds;

    if (elapsed >= _scrubThrottleIntervalMs) {
      _executeScrubSeek(timelinePos);
    } else {
      _scrubDebounceTimer?.cancel();
      _scrubDebounceTimer = Timer(
        Duration(milliseconds: _scrubThrottleIntervalMs - elapsed + 10),
        () {
          if (_pendingScrubTimelinePos != null && !_disposed && !_isShuttingDown) {
            _executeScrubSeek(_pendingScrubTimelinePos!);
          }
        },
      );
    }
  }

  void _executeScrubSeek(double timelinePos) {
    _scrubDebounceTimer?.cancel();
    _lastScrubSeekTime = DateTime.now();
    _pendingScrubTimelinePos = null;

    final clampedPos = _clampToPlayableDuration(timelinePos);

    playbackPositionNotifier.value = clampedPos;

    if (_isPlaying) {
      // Playhead dragged/scrubbed while playing: re-anchor master clock cleanly
      _stopwatch.reset();
      _stopwatch.start();
      _lastStopwatchMs = 0;
      _isStartingUp = false;
      _playbackStartTime = DateTime.now();
      _filteredDriftSeconds = 0.0;
      _sustainedHardDesyncCount = 0;
      for (final state in _audioTrackStates.values) {
        state.isBufferingStartup = true;
        state.startupBufferStartTime = DateTime.now();
        state.filteredDriftSeconds = 0.0;
        state.sustainedHardDesyncCount = 0;
      }
    }

    _syncWithTimeline(clampedPos, forceSeek: true);
  }

  /// Immediately flushes any debounced scrub seek pending dispatch.
  void flushPendingScrubSeek() => _flushPendingScrubSeek();

  void _flushPendingScrubSeek() {
    _scrubDebounceTimer?.cancel();
    if (_pendingScrubTimelinePos != null) {
      _executeScrubSeek(_pendingScrubTimelinePos!);
    }
  }

  /// Dispatches a throttled scrub seek to [timelinePos] for previewing trim/cut points
  /// without altering the editing playhead position in [timelineController].
  void previewScrub(double timelinePos) {
    if (_disposed || _isShuttingDown) return;
    if (_isPlaying) {
      pause();
    }
    _hasPausedPlayback = false;
    _isPreviewScrubbing = true;
    final clampedPos = _clampToPlayableDuration(timelinePos);
    _handleScrubSeek(clampedPos);
  }

  /// Concludes a trim preview scrub gesture, flushing any debounced seeks
  /// and resetting the preview scrub flag.
  void endPreviewScrub() {
    _isPreviewScrubbing = false;
    _flushPendingScrubSeek();
  }

  void _applyVolumeIfChanged(MediaPlayerService player, double volume, {bool force = false}) {
    if (force || _lastAppliedVolume == null || (volume - _lastAppliedVolume!).abs() >= 0.005) {
      _lastAppliedVolume = volume;
      player.setVolume(volume);
    }
  }

  void _applyAudioVolumeIfChanged(
    MediaPlayerService player,
    _AudioTrackPlaybackState state,
    double volume, {
    bool force = false,
  }) {
    if (force || state.lastAppliedVolume == null || (volume - state.lastAppliedVolume!).abs() >= 0.005) {
      state.lastAppliedVolume = volume;
      player.setVolume(volume);
    }
  }

  /// Maps a timeline time (in seconds) to the source media time for a given clip,
  /// factoring in [clip.playbackSpeed].
  double mapTimelineToSourceTime(TimelineClip clip, double timelineTime) {
    final speed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;
    final offset = timelineTime - clip.timelineStartTime;
    return clip.sourceStartTime + (offset * speed);
  }

  /// Maps a source media time (in seconds) back to the timeline time for a given clip,
  /// factoring in [clip.playbackSpeed].
  double mapSourceToTimelineTime(TimelineClip clip, double sourceTime) {
    final speed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;
    final offset = sourceTime - clip.sourceStartTime;
    return clip.timelineStartTime + (offset / speed);
  }

  /// Computes the fade factor (0.0 to 1.0) for [clip] at [timelineTime].
  double calculateFadeFactor(TimelineClip clip, double timelineTime) {
    final clipStart = clip.timelineStartTime;
    final clipEnd = clip.timelineStartTime + clip.timelineDuration;
    if (timelineTime < clipStart || timelineTime >= clipEnd) return 0.0;

    double fade = 1.0;
    if (clip.fadeInSeconds > 0) {
      final timeInto = timelineTime - clipStart;
      if (timeInto < clip.fadeInSeconds) {
        fade *= (timeInto / clip.fadeInSeconds).clamp(0.0, 1.0);
      }
    }
    if (clip.fadeOutSeconds > 0) {
      final timeRemaining = clipEnd - timelineTime;
      if (timeRemaining < clip.fadeOutSeconds) {
        fade *= (timeRemaining / clip.fadeOutSeconds).clamp(0.0, 1.0);
      }
    }
    return fade.clamp(0.0, 1.0);
  }

  /// Computes the effective volume (0.0 to 1.0) for [clip] on [track] at [timelineTime].
  double calculateEffectiveVolume(
    TimelineTrack track,
    TimelineClip clip,
    double timelineTime,
  ) {
    if (track.isHidden || track.isMuted || clip.isMuted) {
      return 0.0;
    }
    final fade = calculateFadeFactor(clip, timelineTime);
    return (track.volume * clip.volume * fade).clamp(0.0, 1.0);
  }

  /// Finds the track containing [clip].
  TimelineTrack? getTrackForClip(TimelineClip clip) {
    final currentProject = project;
    if (currentProject == null) return null;
    for (final track in currentProject.tracks) {
      if (track.clips.any((c) => c.id == clip.id)) {
        return track;
      }
    }
    return null;
  }

  /// Finds the active clip at [timelineTime] in tracks of type [trackType].
  TimelineClip? getActiveClipAt(
    double timelineTime, {
    String trackType = 'video',
  }) {
    final currentProject = project;
    if (currentProject == null) return null;

    for (final track in currentProject.tracks) {
      if (track.type != trackType) continue;
      if (track.isHidden) continue;
      for (final clip in track.clips) {
        final clipStart = clip.timelineStartTime;
        final clipEnd = clip.timelineStartTime + clip.timelineDuration;
        if (timelineTime >= clipStart && timelineTime < clipEnd) {
          return clip;
        }
      }
    }
    return null;
  }

  /// Returns the maximum end time across visible (non-hidden) tracks in the project.
  double getTotalTimelineDuration() {
    return timelineController.playableTimelineDuration;
  }

  /// Finds the media asset associated with [clip].
  MediaAsset? getAssetForClip(TimelineClip clip) {
    final currentProject = project;
    if (currentProject == null) return null;
    try {
      return currentProject.mediaAssets.firstWhere(
        (a) => a.id == clip.mediaAssetId,
      );
    } catch (_) {
      return null;
    }
  }

  bool _hasEligibleVideoClip(TimelineTrack track) {
    for (final clip in track.clips) {
      if (clip.timelineDuration <= 0.0) continue;
      final asset = getAssetForClip(clip);
      if (asset != null &&
          asset.type == 'video' &&
          asset.path.trim().isNotEmpty &&
          !asset.isMissing) {
        return true;
      }
    }
    return false;
  }

  /// Updates video track leases based on track priority (upper tracks foreground, lower background).
  void _updateVideoTrackLeases() {
    final currentProject = project;
    if (currentProject == null) return;

    final visibleVideoTracks = currentProject.tracks
        .where((t) => t.type == 'video' && !t.isHidden)
        .toList();

    // Foreground track (top-most visible video track) uses slot-0 (primary player).
    // Secondary tracks (indices 1..) are eligible for pool leases only when they
    // contain at least one usable non-image video clip.
    final eligibleSecondaryTracks = <TimelineTrack>[];
    final eligibleSecondaryTrackIds = <String>{};
    for (int i = 1; i < visibleVideoTracks.length; i++) {
      final track = visibleVideoTracks[i];
      if (_hasEligibleVideoClip(track)) {
        eligibleSecondaryTracks.add(track);
        eligibleSecondaryTrackIds.add(track.id);
      }
    }

    // Release leases for tracks that are hidden, deleted, promoted to foreground
    // (visibleVideoTracks[0]), or no longer contain an eligible video clip.
    final releasedTracks = _activeVideoLeases.keys
        .where((id) => !eligibleSecondaryTrackIds.contains(id))
        .toList();
    for (final trackId in releasedTracks) {
      _activeVideoLeases.remove(trackId);
      _secondaryTrackLoadedAsset.remove(trackId);
      poolManager.releaseLease(trackId);
    }
    _overflowUnleasedTracks.removeWhere(
      (id) => !eligibleSecondaryTrackIds.contains(id),
    );

    // Acquire leases for eligible secondary tracks within pool limits
    for (final track in eligibleSecondaryTracks) {
      if (!_activeVideoLeases.containsKey(track.id)) {
        final lease = poolManager.acquireLease(track.id);
        if (lease != null) {
          _activeVideoLeases[track.id] = lease;
          _overflowUnleasedTracks.remove(track.id);
        } else {
          _overflowUnleasedTracks.add(track.id);
        }
      }
    }
  }

  /// Synchronizes media player state with the timeline at [timelineTime].
  void _syncWithTimeline(double timelineTime, {bool forceSeek = false}) {
    _updateVideoTrackLeases();

    // 1. Synchronize primary video player
    final clip = getActiveClipAt(timelineTime, trackType: 'video');

    if (clip != null) {
      final clipChanged = _activeClip?.id != clip.id;
      _activeClip = clip;
      _isGap = false;

      final asset = getAssetForClip(clip);
      _activeAsset = asset;

      if (asset == null ||
          asset.path.isEmpty ||
          asset.isMissing ||
          asset.type == 'image') {
        // Missing/unlinked or still-image clips do not drive the video decoder.
        if (_currentlyLoadedAssetPath != null || asset?.type == 'image') {
          mediaPlayerService.pause();
          _currentlyLoadedAssetPath = null;
          _lastAppliedVolume = null;
        }
      } else {
        final sourceTime = mapTimelineToSourceTime(clip, timelineTime);
        final seekMs = (sourceTime * 1000).clamp(0, double.infinity).toInt();
        final assetChanged = _currentlyLoadedAssetPath != asset.path;
        if (assetChanged) {
          if (mediaPlayerService is NativeMediaPlayerService &&
              !File(asset.path).existsSync()) {
            asset.isMissing = true;
            _currentlyLoadedAssetPath = null;
            mediaPlayerService.pause();
            return;
          }
          mediaPlayerService.open(asset.path);
          _currentlyLoadedAssetPath = asset.path;
          _lastAppliedVolume = null;
        }

        final speed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;
        mediaPlayerService.setPlaybackRate(speed);

        if (forceSeek || assetChanged || clipChanged) {
          _performSeek(mediaPlayerService, seekMs);
        }

        // Apply video clip volume with track volume, mutes, and fade envelope
        final videoTrack = getTrackForClip(clip);
        if (videoTrack != null) {
          final effectiveVol = calculateEffectiveVolume(
            videoTrack,
            clip,
            timelineTime,
          );
          _applyVolumeIfChanged(
            mediaPlayerService,
            effectiveVol,
            force: assetChanged || clipChanged,
          );
        }

        if (_isPlaying) {
          mediaPlayerService.play();
        } else {
          mediaPlayerService.pause();
        }
      }
    } else {
      // Gap or no clips
      _activeClip = null;
      _activeAsset = null;
      _isGap = true;

      // During a gap, media player should pause
      mediaPlayerService.pause();
    }

    // 2. Synchronize secondary video players (background video tracks)
    final currentProject = project;
    for (final entry in _activeVideoLeases.entries) {
      final trackId = entry.key;
      final lease = entry.value;

      PlayerPoolHandle? handle;
      for (final h in poolManager.handles.values) {
        if (h.activeLease?.matches(lease) == true) {
          handle = h;
          break;
        }
      }
      if (handle == null) continue;

      TimelineTrack? track;
      if (currentProject != null) {
        for (final t in currentProject.tracks) {
          if (t.id == trackId) {
            track = t;
            break;
          }
        }
      }
      if (track == null || track.isHidden) {
        handle.player.pause();
        continue;
      }

      TimelineClip? secClip;
      for (final c in track.clips) {
        if (timelineTime >= c.timelineStartTime &&
            timelineTime < c.timelineStartTime + c.timelineDuration) {
          secClip = c;
          break;
        }
      }

      if (secClip != null) {
        final asset = getAssetForClip(secClip);
        if (asset == null ||
            asset.path.isEmpty ||
            asset.isMissing ||
            asset.type == 'image') {
          handle.player.pause();
          _secondaryTrackLoadedAsset[trackId] = null;
        } else {
          final sourceTime = mapTimelineToSourceTime(secClip, timelineTime);
          final seekMs = (sourceTime * 1000).clamp(0, double.infinity).toInt();
          final lastPath = _secondaryTrackLoadedAsset[trackId];
          final assetChanged = lastPath != asset.path;
          if (assetChanged) {
            if (handle.player is NativeMediaPlayerService &&
                !File(asset.path).existsSync()) {
              asset.isMissing = true;
              _secondaryTrackLoadedAsset[trackId] = null;
              handle.player.pause();
              continue;
            }
            handle.player.open(asset.path);
            _secondaryTrackLoadedAsset[trackId] = asset.path;
          }

          final speed = secClip.playbackSpeed > 0 ? secClip.playbackSpeed : 1.0;
          handle.player.setPlaybackRate(speed);

          // Embedded audio rule: Mute secondary video tracks so only foreground track plays audio
          handle.player.setVolume(0.0);

          if (forceSeek || assetChanged) {
            handle.player.seek(Duration(milliseconds: seekMs));
          }

          if (_isPlaying) {
            handle.player.play();
          } else {
            handle.player.pause();
          }
        }
      } else {
        handle.player.pause();
      }
    }

    // 3. Synchronize multi-track audio players
    _syncAudioTracks(timelineTime, forceSeek: forceSeek);

    notifyListeners();
  }

  /// Synchronizes all secondary audio players for audio tracks at [timelineTime].
  void _syncAudioTracks(double timelineTime, {bool forceSeek = false}) {
    final currentProject = project;
    if (currentProject == null) {
      for (final p in _audioTrackPlayers.values) {
        p.pause();
      }
      return;
    }

    final audioTracks = currentProject.tracks.where((t) => t.type == 'audio').toList();
    final activeAudioTrackIds = audioTracks.map((t) => t.id).toSet();

    // Clean up stale audio players if audio tracks were deleted
    final staleAudioPlayerIds = _audioTrackPlayers.keys
        .where((id) => !activeAudioTrackIds.contains(id))
        .toList();
    for (final id in staleAudioPlayerIds) {
      final p = _audioTrackPlayers.remove(id);
      p?.pause();
      p?.dispose();
      _audioTrackStates.remove(id);
    }

    for (final track in audioTracks) {
      // If track is hidden, pause its player and clear active clip so unhiding re-syncs cleanly
      if (track.isHidden) {
        final player = _audioTrackPlayers[track.id];
        final state = _audioTrackStates[track.id];
        if (player != null) {
          player.pause();
          player.setVolume(0.0);
        }
        if (state != null) {
          state.lastAppliedVolume = 0.0;
          state.currentClipId = null;
        }
        continue;
      }

      // Find active clip on this track
      TimelineClip? activeAudioClip;
      for (final clip in track.clips) {
        final clipStart = clip.timelineStartTime;
        final clipEnd = clip.timelineStartTime + clip.timelineDuration;
        if (timelineTime >= clipStart && timelineTime < clipEnd) {
          activeAudioClip = clip;
          break;
        }
      }

      final state = _audioTrackStates[track.id] ??= _AudioTrackPlaybackState();

      if (activeAudioClip == null) {
        // No clip on this track at current time
        final player = _audioTrackPlayers[track.id];
        if (player != null) {
          player.pause();
        }
        state.currentClipId = null;
        continue;
      }

      final asset = getAssetForClip(activeAudioClip);
      if (asset == null || asset.path.isEmpty || asset.isMissing) {
        final player = _audioTrackPlayers.remove(track.id);
        if (player != null) {
          player.pause();
          player.dispose();
        }
        _audioTrackStates.remove(track.id);
        continue;
      }

      // Get or instantiate player for this track
      final player = _audioTrackPlayers[track.id] ??= _createAudioPlayer();

      final assetChanged = state.currentAssetPath != asset.path;
      final clipChanged = state.currentClipId != activeAudioClip.id;
      final sourceTime = mapTimelineToSourceTime(activeAudioClip, timelineTime);
      final seekMs = (sourceTime * 1000).clamp(0, double.infinity).toInt();

      if (assetChanged) {
        player.open(asset.path);
        state.currentAssetPath = asset.path;
        state.lastAppliedVolume = null;
        state.isBufferingStartup = true;
        state.startupBufferStartTime = DateTime.now();
      }

      // Compute and apply volume with deduplication (AFTER open!)
      final effectiveVol = calculateEffectiveVolume(
        track,
        activeAudioClip,
        timelineTime,
      );
      _applyAudioVolumeIfChanged(
        player,
        state,
        effectiveVol,
        force: forceSeek || assetChanged || clipChanged,
      );

      final speed = activeAudioClip.playbackSpeed > 0 ? activeAudioClip.playbackSpeed : 1.0;
      if (forceSeek ||
          assetChanged ||
          clipChanged ||
          (state.lastNominalSpeed - speed).abs() >= 0.005) {
        state.lastNominalSpeed = speed;
        state.currentRateNudgeFactor = 1.0;
        player.setPlaybackRate(speed);
      }

      if (forceSeek || assetChanged || clipChanged) {
        player.seek(Duration(milliseconds: seekMs));
        state.currentClipId = activeAudioClip.id;
        state.filteredDriftSeconds = 0.0;
        state.sustainedHardDesyncCount = 0;
        state.currentRateNudgeFactor = 1.0;
        state.lastNominalSpeed = speed;
        state.lastRateAdjustmentTime = DateTime.fromMillisecondsSinceEpoch(0);
        state.lastHardResyncTime = DateTime.fromMillisecondsSinceEpoch(0);
      }

      if (_isPlaying) {
        player.play();
      } else {
        player.pause();
      }
    }
  }

  /// Seeks to a specific [timelinePosition] (in seconds).
  /// Synchronizes both the playback clock and the user's editing playhead.
  void seek(double timelinePosition) {
    _flushPendingScrubSeek();
    final clampedPos = _clampToPlayableDuration(timelinePosition);

    _hasPausedPlayback = false;
    playbackPositionNotifier.value = clampedPos;

    _isInternalPlayheadUpdate = true;
    timelineController.setPlayheadPosition(clampedPos);
    _lastObservedPlayhead = clampedPos;
    _isInternalPlayheadUpdate = false;

    _filteredDriftSeconds = 0.0;
    _sustainedHardDesyncCount = 0;
    _syncWithTimeline(clampedPos, forceSeek: true);

    if (_isPlaying) {
      _stopwatch.reset();
      _stopwatch.start();
      _lastStopwatchMs = 0;
      _isStartingUp = (mediaPlayerService.position == Duration.zero);
      _playbackStartTime = DateTime.now();
    }
  }

  /// Starts or resumes playback.
  void play() {
    if (_isPlaying) return;

    final totalDuration = getTotalTimelineDuration();
    if (totalDuration <= 0) {
      return; // Nothing to play
    }

    // Determine start playback position:
    // First Play: initialize from editing playhead.
    // Resume after Pause: resume from retained playback position.
    double startPos;
    if (!_hasPausedPlayback) {
      startPos = timelineController.playheadPosition;
    } else {
      startPos = playbackPositionNotifier.value;
    }

    // If at or past the end, wrap to start
    if (startPos >= totalDuration) {
      startPos = 0.0;
    }

    playbackPositionNotifier.value = startPos;
    _hasPausedPlayback = false;

    _flushPendingScrubSeek();
    _isPlaying = true;
    _isSeeking = false;
    _targetSeekMs = null;
    _isStartingUp = (mediaPlayerService.position == Duration.zero);
    _playbackStartTime = DateTime.now();
    _filteredDriftSeconds = 0.0;
    _sustainedHardDesyncCount = 0;
    _lastAppliedVolume = null;

    _stopwatch.reset();
    _stopwatch.start();
    _lastStopwatchMs = 0;

    for (final state in _audioTrackStates.values) {
      state.isBufferingStartup = true;
      state.startupBufferStartTime = DateTime.now();
      state.filteredDriftSeconds = 0.0;
      state.sustainedHardDesyncCount = 0;
    }

    _syncWithTimeline(startPos, forceSeek: true);

    _playbackTimer?.cancel();
    _playbackTimer = Timer.periodic(
      const Duration(milliseconds: 25),
      _onPlaybackTick,
    );

    notifyListeners();
  }

  void _pausePlayersInternal() {
    mediaPlayerService.pause();
    if (_activeClip != null) {
      final speed = _activeClip!.playbackSpeed > 0 ? _activeClip!.playbackSpeed : 1.0;
      mediaPlayerService.setPlaybackRate(speed);
    }
    for (final handle in poolManager.handles.values) {
      if (handle.handleId != 'slot-0') {
        handle.player.pause();
      }
    }
    for (final player in _audioTrackPlayers.values) {
      player.pause();
    }
  }

  /// Pauses playback.
  void pause() {
    if (_disposed) return;
    if (!_isPlaying && _playbackTimer == null) return;

    _flushPendingScrubSeek();
    _isPlaying = false;
    _hasPausedPlayback = true;
    _isStartingUp = false;
    _playbackTimer?.cancel();
    _playbackTimer = null;
    _stopwatch.stop();
    _filteredDriftSeconds = 0.0;
    _sustainedHardDesyncCount = 0;
    _isSeeking = false;
    _targetSeekMs = null;

    _pausePlayersInternal();
    notifyListeners();
  }

  /// Stops playback, pauses all media players, and resets the playback position
  /// back to the editing playhead without modifying the editing playhead.
  void stop() {
    pause();
    _hasPausedPlayback = false;
    final clampedPos = _clampToPlayableDuration(timelineController.playheadPosition);
    playbackPositionNotifier.value = clampedPos;
    _syncWithTimeline(clampedPos, forceSeek: true);
    notifyListeners();
  }

  /// Toggles between play and pause states.
  void togglePlayPause() {
    if (_isPlaying) {
      pause();
    } else {
      play();
    }
  }

  void _performSeek(MediaPlayerService player, int seekMs) {
    ++_seekSequence;
    if (_isPlaying) {
      _isSeeking = true;
      _targetSeekMs = seekMs;
      _seekInitiatedTime = DateTime.now();
    } else {
      _isSeeking = false;
      _targetSeekMs = null;
      _seekInitiatedTime = null;
    }
    player.seek(Duration(milliseconds: seekMs));
  }

  void _checkAndCorrectVideoDrift(TimelineClip clip, double timelinePos) {
    if (_isSeeking || _isStartingUp) return;

    final expectedSourceSeconds = mapTimelineToSourceTime(clip, timelinePos);
    final actualSourceSeconds = mediaPlayerService.position.inMicroseconds / 1000000.0;

    // Raw drift: actual - expected
    final rawDriftSeconds = actualSourceSeconds - expectedSourceSeconds;
    lastMeasuredPrimaryDrift = rawDriftSeconds;
    driftMeasurementCount++;
    totalMeasuredPrimaryDrift += rawDriftSeconds.abs();
    if (rawDriftSeconds.abs() > maxMeasuredPrimaryDrift) {
      maxMeasuredPrimaryDrift = rawDriftSeconds.abs();
    }

    // EMA low-pass filter to smooth quantization noise from player position stream
    _filteredDriftSeconds = (_filteredDriftSeconds * 0.75) + (rawDriftSeconds * 0.25);
    final absDrift = _filteredDriftSeconds.abs();

    if (absDrift <= primaryDriftDeadbandSeconds) {
      // Within 80ms deadband: lockstep, zero rate adjustments on primary player
      _sustainedHardDesyncCount = 0;
    } else if (absDrift > primaryDriftHardThresholdSeconds) {
      // Genuine sustained desync (> 350ms): require at least 3 ticks (75ms) and 1000ms cooldown
      _sustainedHardDesyncCount++;
      final now = DateTime.now();
      if (_sustainedHardDesyncCount >= 3 &&
          now.difference(_lastHardResyncTime).inMilliseconds >= primaryDriftHardResyncCooldownMs) {
        _lastHardResyncTime = now;
        _sustainedHardDesyncCount = 0;
        _filteredDriftSeconds = 0.0;
        final seekMs = (expectedSourceSeconds * 1000).clamp(0, double.infinity).toInt();
        _performSeek(mediaPlayerService, seekMs);
        hardSeekCount++;
      }
    } else {
      // Tolerance zone (80ms to 350ms):
      // Zero rate adjustments on primary player! Primary player runs at nominal speed.
      _sustainedHardDesyncCount = 0;
    }

    // Synchronize secondary video players (background video tracks) independently
    _syncSecondaryVideoPlayers(timelinePos);
  }

  void _syncSecondaryVideoPlayers(double timelinePos) {
    final currentProj = project;
    if (currentProj == null) return;

    for (final entry in _activeVideoLeases.entries) {
      final trackId = entry.key;
      final lease = entry.value;

      PlayerPoolHandle? handle;
      for (final h in poolManager.handles.values) {
        if (h.activeLease?.matches(lease) == true) {
          handle = h;
          break;
        }
      }
      if (handle == null) continue;

      TimelineTrack? track;
      for (final t in currentProj.tracks) {
        if (t.id == trackId) {
          track = t;
          break;
        }
      }
      if (track == null || track.isHidden) continue;

      TimelineClip? secClip;
      for (final c in track.clips) {
        if (timelinePos >= c.timelineStartTime &&
            timelinePos < c.timelineStartTime + c.timelineDuration) {
          secClip = c;
          break;
        }
      }
      if (secClip != null) {
        final secAsset = getAssetForClip(secClip);
        if (secAsset == null || secAsset.isMissing || secAsset.type == 'image') {
          continue;
        }
        final expectedSec = mapTimelineToSourceTime(secClip, timelinePos);
        final actualSec = handle.player.position.inMicroseconds / 1000000.0;
        final drift = actualSec - expectedSec;
        final secNominalSpeed = secClip.playbackSpeed > 0 ? secClip.playbackSpeed : 1.0;
        if (drift.abs() > primaryDriftHardThresholdSeconds) {
          final seekMs = (expectedSec * 1000).clamp(0, double.infinity).toInt();
          handle.player.seek(Duration(milliseconds: seekMs));
          handle.player.setPlaybackRate(secNominalSpeed);
          secondaryRateChangeCount++;
          hardSeekCount++;
        } else if (drift.abs() > primaryDriftDeadbandSeconds) {
          final nudge = (-drift * 0.15).clamp(-0.05, 0.05);
          final targetRate = (secNominalSpeed * (1.0 + nudge)).clamp(0.25, 16.0);
          if ((targetRate - handle.player.playbackRate).abs() >= 0.015) {
            handle.player.setPlaybackRate(targetRate);
            secondaryRateChangeCount++;
          }
        } else {
          if ((handle.player.playbackRate - secNominalSpeed).abs() >= 0.005) {
            handle.player.setPlaybackRate(secNominalSpeed);
            secondaryRateChangeCount++;
          }
        }
      }
    }
  }

  void _checkAndCorrectAudioDrift(TimelineTrack track, TimelineClip clip, double timelinePos) {
    if (_isSeeking) return;

    final player = _audioTrackPlayers[track.id];
    final state = _audioTrackStates[track.id];
    if (player == null || state == null) return;

    // Guard against false drift during initial audio buffering
    if (state.isBufferingStartup) {
      final playerPos = player.position;
      final elapsedSinceStart = DateTime.now().difference(state.startupBufferStartTime).inMilliseconds;
      if (playerPos > Duration.zero || elapsedSinceStart >= 350) {
        state.isBufferingStartup = false;
        state.filteredDriftSeconds = 0.0;
        state.sustainedHardDesyncCount = 0;
      } else {
        // Still buffering audio; hold drift calculation and prevent premature seeking
        return;
      }
    }

    final expectedSourceSeconds = mapTimelineToSourceTime(clip, timelinePos);
    final actualSourceSeconds = player.position.inMicroseconds / 1000000.0;
    final nominalSpeed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;
    final rawDriftSeconds = actualSourceSeconds - expectedSourceSeconds;

    // EMA low-pass filter to smooth quantization noise (0.80 / 0.20)
    state.filteredDriftSeconds = (state.filteredDriftSeconds * 0.80) + (rawDriftSeconds * 0.20);
    final absDrift = state.filteredDriftSeconds.abs();

    if (absDrift <= audioDriftDeadbandSeconds) {
      // Within 80ms deadband: lockstep, restore nominal speed if previously nudged
      state.sustainedHardDesyncCount = 0;
      if (state.currentRateNudgeFactor != 1.0) {
        final now = DateTime.now();
        if (now.difference(state.lastRateAdjustmentTime).inMilliseconds >= audioRateAdjustmentIntervalMs) {
          state.currentRateNudgeFactor = 1.0;
          state.lastRateAdjustmentTime = now;
          player.setPlaybackRate(nominalSpeed);
          audioRateChangeCount++;
        }
      }
      return;
    }

    if (absDrift > audioDriftHardThresholdSeconds) {
      // Large sustained desync: require at least 3 ticks (75ms) and 1000ms cooldown
      state.sustainedHardDesyncCount++;
      final now = DateTime.now();
      if (state.sustainedHardDesyncCount >= 3 &&
          now.difference(state.lastHardResyncTime).inMilliseconds >= audioDriftHardResyncCooldownMs) {
        state.lastHardResyncTime = now;
        state.sustainedHardDesyncCount = 0;
        state.filteredDriftSeconds = 0.0;
        final seekMs = (expectedSourceSeconds * 1000).clamp(0, double.infinity).toInt();
        player.seek(Duration(milliseconds: seekMs));
        player.setPlaybackRate(nominalSpeed);
        state.currentRateNudgeFactor = 1.0;
        state.lastRateAdjustmentTime = now;
        hardSeekCount++;
        audioRateChangeCount++;
      }
      return;
    }

    // Controlled soft correction band: nudge rate by at most +/- 3% (inaudible)
    state.sustainedHardDesyncCount = 0;
    final now = DateTime.now();
    final nudgeCorrection = (-state.filteredDriftSeconds * 0.15).clamp(-0.03, 0.03);
    final targetNudgeFactor = 1.0 + nudgeCorrection;

    // Hysteresis & rate-limiting: only adjust if change >= 0.015 and >= 250ms elapsed
    if ((targetNudgeFactor - state.currentRateNudgeFactor).abs() >= 0.015 &&
        now.difference(state.lastRateAdjustmentTime).inMilliseconds >= audioRateAdjustmentIntervalMs) {
      state.currentRateNudgeFactor = targetNudgeFactor;
      state.lastRateAdjustmentTime = now;
      final adjustedRate = (nominalSpeed * targetNudgeFactor).clamp(0.25, 16.0);
      player.setPlaybackRate(adjustedRate);
      audioRateChangeCount++;
    }
  }

  void _onPlaybackTick(Timer timer) {
    if (!_isPlaying || _disposed) return;

    // Await seek arrival or timeout fallback (1000ms guard to prevent premature false drift)
    if (_isSeeking && _targetSeekMs != null) {
      final posDiffMs = (mediaPlayerService.position.inMilliseconds - _targetSeekMs!).abs();
      final elapsedSinceSeekMs = _seekInitiatedTime != null
          ? DateTime.now().difference(_seekInitiatedTime!).inMilliseconds
          : 999;
      if (posDiffMs <= 80 || elapsedSinceSeekMs >= 1000) {
        _isSeeking = false;
        _targetSeekMs = null;
        _filteredDriftSeconds = 0.0;
        _sustainedHardDesyncCount = 0;
        _lastStopwatchMs = _stopwatch.elapsedMilliseconds;
      } else {
        // Hold master clock while awaiting seek frame
        _lastStopwatchMs = _stopwatch.elapsedMilliseconds;
        return;
      }
    }

    // Startup buffering check: wait for native player position to advance before running ahead
    if (_isStartingUp) {
      if (_activeClip == null ||
          _activeAsset == null ||
          _activeAsset!.isMissing ||
          _activeAsset!.type == 'image') {
        _isStartingUp = false;
        _stopwatch.reset();
        _stopwatch.start();
        _lastStopwatchMs = 0;
      } else {
        final playerPos = mediaPlayerService.position;
        final elapsedSinceStart = DateTime.now().difference(_playbackStartTime).inMilliseconds;
        if (playerPos > Duration.zero || elapsedSinceStart >= 350) {
          _isStartingUp = false;
          if (playerPos > Duration.zero && _activeClip != null) {
            final actualSec = playerPos.inMicroseconds / 1000000.0;
            final timelineFromPlayer = mapSourceToTimelineTime(_activeClip!, actualSec);
            if ((timelineFromPlayer - playbackPositionNotifier.value).abs() > 0.020) {
              playbackPositionNotifier.value = timelineFromPlayer;
            }
          }
          _stopwatch.reset();
          _stopwatch.start();
          _lastStopwatchMs = 0;
        } else {
          // Still in startup buffering; hold master clock
          _lastStopwatchMs = _stopwatch.elapsedMilliseconds;
          return;
        }
      }
    }

    final elapsedMs = _stopwatch.elapsedMilliseconds;
    final deltaMs = elapsedMs - _lastStopwatchMs;
    _lastStopwatchMs = elapsedMs;

    final deltaSeconds = deltaMs / 1000.0;
    if (deltaSeconds <= 0) return;

    final currentPos = playbackPositionNotifier.value;
    final newPos = currentPos + deltaSeconds;
    final totalDuration = getTotalTimelineDuration();

    // Check if reached timeline end
    if (newPos >= totalDuration) {
      playbackPositionNotifier.value = totalDuration;
      pause();
      return;
    }

    playbackPositionNotifier.value = newPos;

    // Check if video clip boundary was crossed
    final currentClip = getActiveClipAt(newPos, trackType: 'video');
    if (currentClip?.id != _activeClip?.id) {
      // Switched into a new clip, or entered a gap, or exited a gap
      final oldAssetPath = _currentlyLoadedAssetPath;
      _syncWithTimeline(newPos, forceSeek: true);
      if (_currentlyLoadedAssetPath != oldAssetPath) {
        // Safe transition: reset stopwatch anchor after cold asset load
        _lastStopwatchMs = _stopwatch.elapsedMilliseconds;
      }
    } else if (currentClip == null) {
      // Still in gap
      if (!_isGap) {
        _isGap = true;
        _activeClip = null;
        _activeAsset = null;
        mediaPlayerService.pause();
        notifyListeners();
      }
    } else if (_activeAsset?.type == 'image') {
      // Image clips do not advance a primary video decoder; sync secondary video tracks only.
      _syncSecondaryVideoPlayers(newPos);
    } else {
      // Still playing current video clip; smoothly update fade/volume & check drift
      final videoTrack = getTrackForClip(currentClip);
      if (videoTrack != null) {
        _applyVolumeIfChanged(
          mediaPlayerService,
          calculateEffectiveVolume(videoTrack, currentClip, newPos),
        );
      }
      _checkAndCorrectVideoDrift(currentClip, newPos);
    }

    // Check audio track clip boundaries and smoothly update audio track volumes
    final currentProject = project;
    if (currentProject != null) {
      Set<String>? transitionedTrackIds;

      for (final track in currentProject.tracks) {
        if (track.type != 'audio' || track.isHidden) continue;

        TimelineClip? activeClip;
        for (final clip in track.clips) {
          if (newPos >= clip.timelineStartTime &&
              newPos < clip.timelineStartTime + clip.timelineDuration) {
            activeClip = clip;
            break;
          }
        }

        final state = _audioTrackStates[track.id];
        final asset = activeClip != null ? getAssetForClip(activeClip) : null;
        final bool assetChanged = activeClip != null &&
            asset != null &&
            state != null &&
            state.currentAssetPath != asset.path;

        if (activeClip?.id != state?.currentClipId || assetChanged) {
          (transitionedTrackIds ??= <String>{}).add(track.id);
        }
      }

      if (transitionedTrackIds != null) {
        // Perform a single non-forced sync so only transitioned tracks seek/open.
        _syncAudioTracks(newPos, forceSeek: false);
      }

      for (final track in currentProject.tracks) {
        if (track.type != 'audio' || track.isHidden) continue;
        if (transitionedTrackIds?.contains(track.id) == true) continue;

        TimelineClip? activeClip;
        for (final clip in track.clips) {
          if (newPos >= clip.timelineStartTime &&
              newPos < clip.timelineStartTime + clip.timelineDuration) {
            activeClip = clip;
            break;
          }
        }

        if (activeClip != null) {
          final player = _audioTrackPlayers[track.id];
          final state = _audioTrackStates[track.id];
          if (player != null && state != null) {
            if (transitionedTrackIds == null) {
              _applyAudioVolumeIfChanged(
                player,
                state,
                calculateEffectiveVolume(track, activeClip, newPos),
              );
            }
            _checkAndCorrectAudioDrift(track, activeClip, newPos);
          }
        }
      }
    }
  }

  /// Executes the orderly 7-phase shutdown protocol for the controller and secondary players.
  Future<void> shutdown() async {
    if (_isShuttingDown) return;
    _isShuttingDown = true;

    if (!_disposed) {
      pause();
    } else {
      _playbackTimer?.cancel();
      _playbackTimer = null;
      _scrubDebounceTimer?.cancel();
      _scrubDebounceTimer = null;
      _pendingScrubTimelinePos = null;
      _stopwatch.stop();
      _isPlaying = false;
    }

    // Dispose audio players synchronously before awaiting pool shutdown
    for (final player in _audioTrackPlayers.values) {
      player.dispose();
    }
    _audioTrackPlayers.clear();
    _audioTrackStates.clear();

    // Orderly shutdown of secondary pool players (Slots 1–3)
    await poolManager.shutdown();
  }

  @override
  void dispose() {
    if (_disposed) return;

    // Stop timers, debouncers, and timeline listeners before tearing down notifiers/players
    _playbackTimer?.cancel();
    _playbackTimer = null;
    _scrubDebounceTimer?.cancel();
    _scrubDebounceTimer = null;
    _pendingScrubTimelinePos = null;
    _stopwatch.stop();
    timelineController.playheadNotifier.removeListener(_onPlayheadNotifierChanged);
    timelineController.removeListener(_onTimelineControllerChanged);

    if (_isPlaying) {
      _isPlaying = false;
      _hasPausedPlayback = true;
      _isStartingUp = false;
      _isSeeking = false;
      _targetSeekMs = null;
      _pausePlayersInternal();
    }

    for (final player in _audioTrackPlayers.values) {
      player.dispose();
    }
    _audioTrackPlayers.clear();
    _audioTrackStates.clear();

    _disposed = true;
    playbackPositionNotifier.dispose();
    shutdown();
    super.dispose();
  }
}
