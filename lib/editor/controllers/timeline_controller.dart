import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../models/project_models.dart';
import 'command_history.dart';
import '../models/timeline_command.dart';

class TimelineController extends ChangeNotifier {
  EditorProject? _project;
  final CommandHistory history = CommandHistory();

  double _zoomLevel = 1.0;
  double _scrollOffset = 0.0;
  double _playheadPosition = 0.0; // In seconds
  String? _selectedClipId;

  /// Dedicated notifier for high-frequency playhead position changes.
  /// Isolates playhead movement from project/clip structure rebuilds.
  final ValueNotifier<double> playheadNotifier = ValueNotifier<double>(0.0);
  ValueListenable<double> get playheadListenable => playheadNotifier;

  // Transient state for dragging
  TimelineClip? _dragInitialClip;
  TimelineClip? _dragCurrentClip;

  // Settings
  static const double minZoom = 0.1;
  static const double maxZoom = 10.0;
  bool _isSnappingEnabled = true;
  bool get isSnappingEnabled => _isSnappingEnabled;

  void toggleSnapping() {
    _isSnappingEnabled = !_isSnappingEnabled;
    notifyListeners();
  }

  // Getters
  EditorProject? get project => _project;
  double get zoomLevel => _zoomLevel;
  double get scrollOffset => _scrollOffset;
  double get playheadPosition => _playheadPosition;
  String? get selectedClipId => _selectedClipId;

  TimelineClip? get dragCurrentClip => _dragCurrentClip;

  void setProject(EditorProject project) {
    _project = project;
    history.clear();
    _zoomLevel = 1.0;
    _scrollOffset = 0.0;
    _playheadPosition = 0.0;
    playheadNotifier.value = 0.0;
    _selectedClipId = null;
    notifyListeners();
  }

  void setZoomLevel(double zoom) {
    _zoomLevel = zoom.clamp(minZoom, maxZoom);
    notifyListeners();
  }

  void setScrollOffset(double offset) {
    _scrollOffset = offset < 0 ? 0 : offset;
    notifyListeners();
  }

  void setPlayheadPosition(double timeInSeconds) {
    _playheadPosition = timeInSeconds < 0 ? 0.0 : timeInSeconds;
    if (playheadNotifier.value != _playheadPosition) {
      playheadNotifier.value = _playheadPosition;
    }
  }

  void selectClip(String? clipId) {
    _selectedClipId = clipId;
    notifyListeners();
  }

  void executeCommand(TimelineCommand command) {
    history.execute(command);
    notifyListeners();
  }

  void startClipDrag(TimelineClip clip) {
    final track = getTrackForClip(clip);
    if (track?.isLocked == true) return;
    _dragInitialClip = clip.copyWith();
    _dragCurrentClip = clip.copyWith();
    notifyListeners();
  }

  void updateClipDrag(TimelineClip newClip) {
    _dragCurrentClip = newClip;
    notifyListeners();
  }

  void endClipDrag(TimelineTrack track) {
    if (track.isLocked) {
      _dragInitialClip = null;
      _dragCurrentClip = null;
      notifyListeners();
      return;
    }
    if (_dragInitialClip != null && _dragCurrentClip != null) {
      bool timelineChanged =
          _dragInitialClip!.timelineStartTime !=
          _dragCurrentClip!.timelineStartTime;
      bool sourceChanged =
          _dragInitialClip!.sourceStartTime !=
              _dragCurrentClip!.sourceStartTime ||
          _dragInitialClip!.sourceDuration != _dragCurrentClip!.sourceDuration;

      if (sourceChanged) {
        final validatedClip = clampClipToSourceBounds(_dragCurrentClip!);
        final command = TrimClipCommand(
          track: track,
          originalClip: _dragInitialClip!,
          newClip: validatedClip,
        );
        history.execute(command);
      } else if (timelineChanged) {
        final command = MoveClipCommand(
          track: track,
          originalClip: _dragInitialClip!,
          newTimelineStartTime: _dragCurrentClip!.timelineStartTime,
        );
        history.execute(command);
      }
    }
    _dragInitialClip = null;
    _dragCurrentClip = null;
    notifyListeners();
  }

  void undo() {
    if (history.canUndo) {
      history.undo();
      notifyListeners();
    }
  }

  void redo() {
    if (history.canRedo) {
      history.redo();
      notifyListeners();
    }
  }

  TimelineClip? getSelectedClip() {
    if (_project == null || _selectedClipId == null) return null;
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        if (clip.id == _selectedClipId) {
          return clip;
        }
      }
    }
    return null;
  }

  TimelineTrack? getTrackForSelectedClip() {
    if (_project == null || _selectedClipId == null) return null;
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        if (clip.id == _selectedClipId) {
          return track;
        }
      }
    }
    return null;
  }

  TimelineTrack? getTrackForClip(TimelineClip clip) {
    if (_project == null) return null;
    for (var track in _project!.tracks) {
      for (var c in track.clips) {
        if (c.id == clip.id) {
          return track;
        }
      }
    }
    return null;
  }

  MediaAsset? getAssetForClip(TimelineClip clip) {
    if (_project == null) return null;
    try {
      return _project!.mediaAssets.firstWhere((a) => a.id == clip.mediaAssetId);
    } catch (_) {
      return null;
    }
  }

  void splitSelectedClipAtPlayhead() {
    final selectedClip = getSelectedClip();
    final track = getTrackForSelectedClip();

    if (selectedClip != null && track != null && !track.isLocked) {
      final speed = selectedClip.playbackSpeed > 0 ? selectedClip.playbackSpeed : 1.0;
      final minDeltaTimeline = 0.05 / speed;
      final minSplit = selectedClip.timelineStartTime + minDeltaTimeline;
      final maxSplit = selectedClip.timelineStartTime + selectedClip.timelineDuration - minDeltaTimeline;

      // Ensure playhead is strictly within valid clip boundaries
      if (_playheadPosition >= minSplit && _playheadPosition <= maxSplit) {
        final command = SplitClipCommand(
          track: track,
          originalClip: selectedClip,
          splitTimeInTimeline: _playheadPosition,
        );
        executeCommand(command);
      }
    }
  }

  void deleteSelectedClip() {
    final selectedClip = getSelectedClip();
    final track = getTrackForSelectedClip();

    if (selectedClip != null && track != null && !track.isLocked) {
      final command = DeleteClipCommand(track: track, clip: selectedClip);
      executeCommand(command);
      clearSelection();
    }
  }

  void duplicateSelectedClip() {
    final selectedClip = getSelectedClip();
    final track = getTrackForSelectedClip();

    if (selectedClip != null && track != null && !track.isLocked) {
      final command = DuplicateClipCommand(
        track: track,
        originalClip: selectedClip,
      );
      executeCommand(command);
    }
  }

  /// Updates properties on the selected clip using [UpdateClipCommand] to preserve undo/redo.
  void updateClipProperties(TimelineClip updatedClip) {
    final track = getTrackForSelectedClip();
    final current = getSelectedClip();
    if (track == null || current == null || track.isLocked) return;

    final command = UpdateClipCommand(
      track: track,
      originalClip: current,
      updatedClip: updatedClip,
    );
    executeCommand(command);
  }

  /// Determines if [clip] can be placed on [track] based on clip and track types.
  bool isClipCompatibleWithTrack(TimelineClip clip, TimelineTrack track) {
    if (track.type == 'video') {
      if (clip.textConfig != null || clip.captionConfig != null) return false;
      final asset = getAssetForClip(clip);
      if (asset != null && asset.type == 'audio') return false;
      return true;
    } else if (track.type == 'audio') {
      if (clip.textConfig != null || clip.captionConfig != null) return false;
      final asset = getAssetForClip(clip);
      if (asset != null && asset.type == 'image') return false;
      return true;
    } else if (track.type == 'text') {
      return clip.textConfig != null;
    } else if (track.type == 'caption') {
      return clip.captionConfig != null;
    }
    return true;
  }

  /// Determines if [asset] can be accepted onto [track].
  bool isAssetCompatibleWithTrack(MediaAsset asset, TimelineTrack track) {
    if (track.type == 'video') {
      return asset.type == 'video' || asset.type == 'image';
    } else if (track.type == 'audio') {
      return asset.type == 'audio' || asset.type == 'video';
    }
    return false;
  }

  /// Checks if [clip] would overlap with any other clip on [track].
  bool hasOverlapOnTrack(
    TimelineTrack track,
    TimelineClip clip, {
    double? candidateStartTime,
    double? candidateDuration,
    String? excludeClipId,
  }) {
    final start = candidateStartTime ?? clip.timelineStartTime;
    final duration = candidateDuration ?? clip.timelineDuration;
    final end = start + duration;

    for (final existing in track.clips) {
      if (existing.id == (excludeClipId ?? clip.id)) continue;
      final existingStart = existing.timelineStartTime;
      final existingEnd = existing.timelineStartTime + existing.timelineDuration;

      if (start < existingEnd - 0.001 && end > existingStart + 0.001) {
        return true;
      }
    }
    return false;
  }

  /// Moves [clip] across tracks or within the same track.
  bool moveClipToTrack(
    TimelineClip clip,
    TimelineTrack targetTrack, {
    double? newStartTime,
    bool preventOverlap = false,
  }) {
    if (_project == null) return false;
    if (targetTrack.isLocked) return false;
    if (!isClipCompatibleWithTrack(clip, targetTrack)) return false;

    final effectiveStartTime = (newStartTime ?? clip.timelineStartTime).clamp(
      0.0,
      double.infinity,
    );

    if (preventOverlap &&
        hasOverlapOnTrack(
          targetTrack,
          clip,
          candidateStartTime: effectiveStartTime,
          candidateDuration: clip.timelineDuration,
          excludeClipId: clip.id,
        )) {
      return false;
    }

    final sourceTrack = getTrackForClip(clip);
    if (sourceTrack == null || sourceTrack.isLocked) return false;

    final updatedClip = clip.copyWith(timelineStartTime: effectiveStartTime);

    if (sourceTrack.id == targetTrack.id) {
      executeCommand(
        MoveClipCommand(
          track: sourceTrack,
          originalClip: clip,
          newTimelineStartTime: effectiveStartTime,
        ),
      );
    } else {
      executeCommand(
        MoveClipCrossTrackCommand(
          sourceTrack: sourceTrack,
          targetTrack: targetTrack,
          originalClip: clip,
          newClip: updatedClip,
        ),
      );
    }
    return true;
  }

  /// Toggles track mute.
  void toggleTrackMute(TimelineTrack track) {
    track.isMuted = !track.isMuted;
    notifyListeners();
  }

  /// Toggles track lock.
  void toggleTrackLock(TimelineTrack track) {
    track.isLocked = !track.isLocked;
    notifyListeners();
  }

  /// Toggles track visibility.
  void toggleTrackVisibility(TimelineTrack track) {
    track.isHidden = !track.isHidden;
    notifyListeners();
  }

  /// Sets track volume.
  void setTrackVolume(TimelineTrack track, double volume) {
    track.volume = volume.clamp(0.0, 1.0);
    notifyListeners();
  }

  /// Adds a new track of [type] to the project.
  /// For video tracks, defaults to unmuted with volume 1.0.
  TimelineTrack addTrack(String type, {int? index}) {
    if (_project == null) throw StateError('No project loaded');
    final uniqueId = 't-$type-${const Uuid().v4().substring(0, 8)}';
    final newTrack = TimelineTrack(
      id: uniqueId,
      type: type,
      clips: [],
      isMuted: false,
      isLocked: false,
      isHidden: false,
      volume: 1.0,
    );
    executeCommand(AddTrackCommand(project: _project!, track: newTrack, index: index));
    return newTrack;
  }

  /// Deletes [track] from the project.
  void deleteTrack(TimelineTrack track) {
    if (_project == null) return;
    if (_selectedClipId != null && track.clips.any((c) => c.id == _selectedClipId)) {
      _selectedClipId = null;
    }
    executeCommand(DeleteTrackCommand(project: _project!, track: track));
  }

  /// Reorders track from [oldIndex] to [newIndex].
  void reorderTrack(int oldIndex, int newIndex) {
    if (_project == null) return;
    if (oldIndex == newIndex) return;
    executeCommand(ReorderTrackCommand(project: _project!, oldIndex: oldIndex, newIndex: newIndex));
  }

  /// Returns the maximum end time across all tracks and clips in the project,
  /// or 0.0 if there are no clips or no project loaded.
  double get totalTimelineDuration {
    if (_project == null) return 0.0;
    double maxEnd = 0.0;
    for (final track in _project!.tracks) {
      for (final clip in track.clips) {
        final end = clip.timelineStartTime + clip.timelineDuration;
        if (end > maxEnd) {
          maxEnd = end;
        }
      }
    }
    return maxEnd;
  }

  /// Steps playhead forward or backward by [frames] at given [fps].
  /// Clamped between 0.0 and the project's total timeline duration (or 0.0 if empty).
  void stepFrame(int frames, {double fps = 30.0}) {
    if (fps <= 0) fps = 30.0;
    final stepSeconds = frames / fps;
    final maxDuration = totalTimelineDuration;
    final targetPosition = playheadPosition + stepSeconds;
    final clamped = maxDuration > 0
        ? targetPosition.clamp(0.0, maxDuration)
        : 0.0;
    setPlayheadPosition(clamped);
  }

  /// Updates the project name.
  void updateProjectName(String newName) {
    if (_project != null) {
      _project!.name = newName;
      notifyListeners();
    }
  }

  void clearSelection() {
    if (_selectedClipId != null) {
      _selectedClipId = null;
      notifyListeners();
    }
  }

  void fitTimeline(double screenWidth) {
    if (_project == null) return;

    double maxDuration = 0.0;
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        final end = clip.timelineStartTime + clip.timelineDuration;
        if (end > maxDuration) {
          maxDuration = end;
        }
      }
    }

    if (maxDuration > 0) {
      // Base zoom level based on pixelsPerSecond in InteractiveTimeline
      const double pixelsPerSecond = 100.0;
      double newZoom = screenWidth / (maxDuration * pixelsPerSecond);

      // Allow a small padding
      newZoom *= 0.95;

      setZoomLevel(newZoom);
      setScrollOffset(0.0);
    }
  }

  double snapToPlayheadOrClips(double time, {double thresholdPixels = 10.0}) {
    if (_project == null || !_isSnappingEnabled) return time;

    // Convert pixel threshold to seconds based on current zoom
    const double pixelsPerSecond = 100.0;
    final double thresholdSeconds =
        thresholdPixels / (zoomLevel * pixelsPerSecond);

    double? closestSnap;
    double minDistance = double.infinity;

    void checkSnap(double target) {
      final double distance = (time - target).abs();
      if (distance <= thresholdSeconds && distance < minDistance) {
        minDistance = distance;
        closestSnap = target;
      }
    }

    // Snap to playhead
    checkSnap(_playheadPosition);

    // Snap to clip boundaries
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        // Skip checking snap to the clip being dragged itself to avoid weird snapping to itself
        // (Handled by caller using new drag clip values which won't match existing clip bounds anyway)
        checkSnap(clip.timelineStartTime);
        checkSnap(clip.timelineStartTime + clip.timelineDuration);
      }
    }

    return closestSnap ?? time;
  }

  /// Returns the maximum available source media duration for [clip].
  /// If the clip's asset duration is known and positive, that duration is returned;
  /// otherwise falls back to the clip's current end point (sourceStartTime + sourceDuration).
  double getMaxSourceDuration(TimelineClip clip) {
    if (_project != null) {
      for (final asset in _project!.mediaAssets) {
        if (asset.id == clip.mediaAssetId) {
          if (asset.durationSeconds > 0) {
            return asset.durationSeconds;
          }
        }
      }
    }
    return clip.sourceStartTime + clip.sourceDuration;
  }

  /// Clamps [clip] so that its sourceStartTime >= 0, sourceDuration >= 0.1,
  /// timelineStartTime >= 0, and (sourceStartTime + sourceDuration) <= maxSourceDuration.
  TimelineClip clampClipToSourceBounds(TimelineClip clip) {
    final maxSource = getMaxSourceDuration(clip);
    double sourceStart = clip.sourceStartTime < 0 ? 0.0 : clip.sourceStartTime;
    if (sourceStart > maxSource - 0.1 && maxSource >= 0.1) {
      sourceStart = maxSource - 0.1;
    }
    double duration = clip.sourceDuration < 0.1 ? 0.1 : clip.sourceDuration;
    if (sourceStart + duration > maxSource && maxSource >= 0.1) {
      duration = maxSource - sourceStart;
      if (duration < 0.1) duration = 0.1;
    }
    double timelineStart =
        clip.timelineStartTime < 0 ? 0.0 : clip.timelineStartTime;
    return clip.copyWith(
      sourceStartTime: sourceStart,
      sourceDuration: duration,
      timelineStartTime: timelineStart,
    );
  }

  @override
  void dispose() {
    playheadNotifier.dispose();
    super.dispose();
  }
}
