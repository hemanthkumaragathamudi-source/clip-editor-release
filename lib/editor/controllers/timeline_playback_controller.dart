import 'dart:async';
import 'package:flutter/foundation.dart';
import '../models/project_models.dart';
import '../../services/media_player_service.dart';
import '../../services/mock_media_player_service.dart';
import '../../services/native_media_player_service.dart';
import 'timeline_controller.dart';

typedef AudioPlayerFactory = MediaPlayerService Function();

class _AudioTrackPlaybackState {
  String? currentClipId;
  String? currentAssetPath;
}

/// Manages playback across the timeline by coordinating the timeline playhead,
/// active clips, media player sources, multi-track audio mixing, and gap handling.
class TimelinePlaybackController extends ChangeNotifier {
  final TimelineController timelineController;
  final MediaPlayerService mediaPlayerService;
  final AudioPlayerFactory? audioPlayerFactory;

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

  Timer? _playbackTimer;
  final Stopwatch _stopwatch = Stopwatch();
  int _lastStopwatchMs = 0;

  bool _disposed = false;
  double _lastObservedPlayhead = 0.0;
  bool _isInternalPlayheadUpdate = false;

  // Drift detection and synchronization parameters
  static const double driftDeadbandSeconds = 0.040; // 40ms (~1 frame)
  static const double driftHardThresholdSeconds = 0.250; // 250ms
  static const int driftHardResyncCooldownMs = 600; // 600ms cooldown

  DateTime _lastHardResyncTime = DateTime.fromMillisecondsSinceEpoch(0);
  double _currentRateNudgeFactor = 1.0;
  bool _isSeeking = false;
  int? _targetSeekMs;
  DateTime? _seekInitiatedTime;

  TimelinePlaybackController({
    required this.timelineController,
    required this.mediaPlayerService,
    this.audioPlayerFactory,
  }) {
    timelineController.addListener(_onTimelineControllerChanged);
    _syncWithTimeline(timelineController.playheadPosition, forceSeek: true);
  }

  MediaPlayerService _createAudioPlayer() {
    if (audioPlayerFactory != null) {
      return audioPlayerFactory!();
    }
    if (mediaPlayerService is MockMediaPlayerService) {
      return MockMediaPlayerService();
    }
    final player = NativeMediaPlayerService();
    player.initialize();
    return player;
  }

  EditorProject? get project => timelineController.project;

  void _onTimelineControllerChanged() {
    if (_disposed) return;
    if (_isInternalPlayheadUpdate) return;

    final currentPos = timelineController.playheadPosition;
    if ((currentPos - _lastObservedPlayhead).abs() > 0.001) {
      _lastObservedPlayhead = currentPos;
      if (!_isPlaying) {
        _syncWithTimeline(currentPos, forceSeek: true);
      }
    } else if (!_isPlaying) {
      // Refresh active video and audio clip references when properties/project change while paused
      final updatedClip = getActiveClipAt(currentPos, trackType: 'video');
      if (updatedClip != null) {
        _activeClip = updatedClip;
        _activeAsset = getAssetForClip(updatedClip);
        _isGap = false;
      } else {
        _activeClip = null;
        _activeAsset = null;
        _isGap = true;
      }
      notifyListeners();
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

  /// Returns the maximum end time across all tracks and clips in the project.
  double getTotalTimelineDuration() {
    final currentProject = project;
    if (currentProject == null) return 0.0;

    double maxEnd = 0.0;
    for (final track in currentProject.tracks) {
      for (final clip in track.clips) {
        final end = clip.timelineStartTime + clip.timelineDuration;
        if (end > maxEnd) {
          maxEnd = end;
        }
      }
    }
    return maxEnd;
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

  /// Synchronizes media player state with the timeline at [timelineTime].
  void _syncWithTimeline(double timelineTime, {bool forceSeek = false}) {
    // 1. Synchronize primary video player
    final clip = getActiveClipAt(timelineTime, trackType: 'video');

    if (clip != null) {
      final clipChanged = _activeClip?.id != clip.id;
      _activeClip = clip;
      _isGap = false;

      final asset = getAssetForClip(clip);
      _activeAsset = asset;

      if (asset != null && asset.path.isNotEmpty) {
        final assetChanged = _currentlyLoadedAssetPath != asset.path;
        if (assetChanged) {
          mediaPlayerService.open(asset.path);
          _currentlyLoadedAssetPath = asset.path;
        }

        final speed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;
        mediaPlayerService.setPlaybackRate(speed);
        _currentRateNudgeFactor = 1.0;

        final sourceTime = mapTimelineToSourceTime(clip, timelineTime);
        if (forceSeek || assetChanged || clipChanged) {
          final seekMs = (sourceTime * 1000).clamp(0, double.infinity).toInt();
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
          mediaPlayerService.setVolume(effectiveVol);
        }

        if (_isPlaying) {
          mediaPlayerService.play();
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

    // 2. Synchronize multi-track audio players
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

    final audioTracks = currentProject.tracks.where((t) => t.type == 'audio');

    for (final track in audioTracks) {
      // If track is hidden, pause its player if any
      if (track.isHidden) {
        final player = _audioTrackPlayers[track.id];
        if (player != null) {
          player.pause();
          player.setVolume(0.0);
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
        final player = _audioTrackPlayers[track.id];
        if (player != null) {
          player.pause();
        }
        state.currentClipId = null;
        continue;
      }

      // Get or instantiate player for this track
      final player = _audioTrackPlayers[track.id] ??= _createAudioPlayer();

      // Compute and apply volume
      final effectiveVol = calculateEffectiveVolume(
        track,
        activeAudioClip,
        timelineTime,
      );
      player.setVolume(effectiveVol);

      final assetChanged = state.currentAssetPath != asset.path;
      final clipChanged = state.currentClipId != activeAudioClip.id;

      if (assetChanged) {
        player.open(asset.path);
        state.currentAssetPath = asset.path;
      }

      final speed = activeAudioClip.playbackSpeed > 0 ? activeAudioClip.playbackSpeed : 1.0;
      player.setPlaybackRate(speed);

      final sourceTime = mapTimelineToSourceTime(activeAudioClip, timelineTime);
      if (forceSeek || assetChanged || clipChanged) {
        final seekMs = (sourceTime * 1000).clamp(0, double.infinity).toInt();
        player.seek(Duration(milliseconds: seekMs));
        state.currentClipId = activeAudioClip.id;
      }

      if (_isPlaying) {
        player.play();
      } else {
        player.pause();
      }
    }
  }

  /// Seeks to a specific [timelinePosition] (in seconds).
  void seek(double timelinePosition) {
    final totalDuration = getTotalTimelineDuration();
    final clampedPos = totalDuration > 0
        ? timelinePosition.clamp(0.0, totalDuration)
        : (timelinePosition < 0 ? 0.0 : timelinePosition);

    _isInternalPlayheadUpdate = true;
    timelineController.setPlayheadPosition(clampedPos);
    _lastObservedPlayhead = clampedPos;
    _isInternalPlayheadUpdate = false;

    _syncWithTimeline(clampedPos, forceSeek: true);

    if (_isPlaying) {
      _stopwatch.reset();
      _stopwatch.start();
      _lastStopwatchMs = 0;
    }
  }

  /// Starts or resumes playback.
  void play() {
    if (_isPlaying) return;

    final totalDuration = getTotalTimelineDuration();
    if (totalDuration <= 0) {
      return; // Nothing to play
    }

    // If at or past the end, wrap to start
    if (timelineController.playheadPosition >= totalDuration) {
      _isInternalPlayheadUpdate = true;
      timelineController.setPlayheadPosition(0.0);
      _lastObservedPlayhead = 0.0;
      _isInternalPlayheadUpdate = false;
    }

    _isPlaying = true;
    _stopwatch.reset();
    _stopwatch.start();
    _lastStopwatchMs = 0;

    _syncWithTimeline(timelineController.playheadPosition, forceSeek: true);

    _playbackTimer?.cancel();
    _playbackTimer = Timer.periodic(
      const Duration(milliseconds: 25),
      _onPlaybackTick,
    );

    notifyListeners();
  }

  /// Pauses playback.
  void pause() {
    if (!_isPlaying && _playbackTimer == null) return;

    _isPlaying = false;
    _playbackTimer?.cancel();
    _playbackTimer = null;
    _stopwatch.stop();
    _currentRateNudgeFactor = 1.0;
    _isSeeking = false;
    _targetSeekMs = null;

    mediaPlayerService.pause();
    if (_activeClip != null) {
      final speed = _activeClip!.playbackSpeed > 0 ? _activeClip!.playbackSpeed : 1.0;
      mediaPlayerService.setPlaybackRate(speed);
    }
    for (final player in _audioTrackPlayers.values) {
      player.pause();
    }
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
    _isSeeking = true;
    _targetSeekMs = seekMs;
    _seekInitiatedTime = DateTime.now();
    player.seek(Duration(milliseconds: seekMs));
  }

  void _checkAndCorrectVideoDrift(TimelineClip clip, double timelinePos) {
    if (_isSeeking) return;

    final expectedSourceSeconds = mapTimelineToSourceTime(clip, timelinePos);
    final actualSourceSeconds = mediaPlayerService.position.inMicroseconds / 1000000.0;
    final nominalSpeed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;

    // drift = actual - expected
    final driftSeconds = actualSourceSeconds - expectedSourceSeconds;
    final absDrift = driftSeconds.abs();

    if (absDrift <= driftDeadbandSeconds) {
      // Within deadband: lockstep, restore nominal speed if nudged
      if (_currentRateNudgeFactor != 1.0) {
        _currentRateNudgeFactor = 1.0;
        mediaPlayerService.setPlaybackRate(nominalSpeed);
      }
      return;
    }

    if (absDrift > driftHardThresholdSeconds) {
      // Hard desync: seek with cooldown to prevent thrashing
      final now = DateTime.now();
      if (now.difference(_lastHardResyncTime).inMilliseconds > driftHardResyncCooldownMs) {
        _lastHardResyncTime = now;
        final seekMs = (expectedSourceSeconds * 1000).clamp(0, double.infinity).toInt();
        _performSeek(mediaPlayerService, seekMs);
        mediaPlayerService.setPlaybackRate(nominalSpeed);
        _currentRateNudgeFactor = 1.0;
      }
      return;
    }

    // Soft correction band: adjust rate by up to +/- 5% smoothly
    final nudgeCorrection = (-driftSeconds * 0.25).clamp(-0.05, 0.05);
    final targetNudgeFactor = 1.0 + nudgeCorrection;
    _currentRateNudgeFactor = targetNudgeFactor;

    final adjustedRate = (nominalSpeed * targetNudgeFactor).clamp(0.25, 16.0);
    mediaPlayerService.setPlaybackRate(adjustedRate);
  }

  void _checkAndCorrectAudioDrift(TimelineTrack track, TimelineClip clip, double timelinePos) {
    final player = _audioTrackPlayers[track.id];
    if (player == null) return;

    final expectedSourceSeconds = mapTimelineToSourceTime(clip, timelinePos);
    final actualSourceSeconds = player.position.inMicroseconds / 1000000.0;
    final nominalSpeed = clip.playbackSpeed > 0 ? clip.playbackSpeed : 1.0;
    final driftSeconds = actualSourceSeconds - expectedSourceSeconds;

    if (driftSeconds.abs() > driftHardThresholdSeconds) {
      final seekMs = (expectedSourceSeconds * 1000).clamp(0, double.infinity).toInt();
      player.seek(Duration(milliseconds: seekMs));
      player.setPlaybackRate(nominalSpeed);
    } else if (driftSeconds.abs() > driftDeadbandSeconds) {
      final nudge = (-driftSeconds * 0.2).clamp(-0.05, 0.05);
      player.setPlaybackRate((nominalSpeed * (1.0 + nudge)).clamp(0.25, 16.0));
    } else {
      if (player.playbackRate != nominalSpeed) {
        player.setPlaybackRate(nominalSpeed);
      }
    }
  }

  void _onPlaybackTick(Timer timer) {
    if (!_isPlaying || _disposed) return;

    // Await seek arrival or timeout fallback
    if (_isSeeking && _targetSeekMs != null) {
      final posDiffMs = (mediaPlayerService.position.inMilliseconds - _targetSeekMs!).abs();
      final elapsedSinceSeekMs = _seekInitiatedTime != null
          ? DateTime.now().difference(_seekInitiatedTime!).inMilliseconds
          : 999;
      if (posDiffMs <= 80 || elapsedSinceSeekMs >= 150) {
        _isSeeking = false;
        _targetSeekMs = null;
        _lastStopwatchMs = _stopwatch.elapsedMilliseconds;
      } else {
        // Hold master clock while awaiting seek frame
        _lastStopwatchMs = _stopwatch.elapsedMilliseconds;
        return;
      }
    }

    final elapsedMs = _stopwatch.elapsedMilliseconds;
    final deltaMs = elapsedMs - _lastStopwatchMs;
    _lastStopwatchMs = elapsedMs;

    final deltaSeconds = deltaMs / 1000.0;
    if (deltaSeconds <= 0) return;

    final currentPos = timelineController.playheadPosition;
    final newPos = currentPos + deltaSeconds;
    final totalDuration = getTotalTimelineDuration();

    // Check if reached timeline end
    if (newPos >= totalDuration) {
      _isInternalPlayheadUpdate = true;
      timelineController.setPlayheadPosition(totalDuration);
      _lastObservedPlayhead = totalDuration;
      _isInternalPlayheadUpdate = false;

      pause();
      return;
    }

    _isInternalPlayheadUpdate = true;
    timelineController.setPlayheadPosition(newPos);
    _lastObservedPlayhead = newPos;
    _isInternalPlayheadUpdate = false;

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
    } else {
      // Still playing current video clip; smoothly update fade/volume & check drift
      final videoTrack = getTrackForClip(currentClip);
      if (videoTrack != null) {
        mediaPlayerService.setVolume(
          calculateEffectiveVolume(videoTrack, currentClip, newPos),
        );
      }
      _checkAndCorrectVideoDrift(currentClip, newPos);
    }

    // Check audio track clip boundaries and smoothly update audio track volumes
    final currentProject = project;
    if (currentProject != null) {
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
        if (activeClip?.id != state?.currentClipId) {
          // Boundary crossed on audio track; resync audio
          _syncAudioTracks(newPos, forceSeek: true);
        } else if (activeClip != null) {
          // Continuous playback on audio track; smoothly update fade/volume & check drift
          final player = _audioTrackPlayers[track.id];
          if (player != null) {
            player.setVolume(calculateEffectiveVolume(track, activeClip, newPos));
            _checkAndCorrectAudioDrift(track, activeClip, newPos);
          }
        }
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _playbackTimer?.cancel();
    _playbackTimer = null;
    _stopwatch.stop();
    timelineController.removeListener(_onTimelineControllerChanged);
    for (final player in _audioTrackPlayers.values) {
      player.dispose();
    }
    _audioTrackPlayers.clear();
    _audioTrackStates.clear();
    super.dispose();
  }
}
