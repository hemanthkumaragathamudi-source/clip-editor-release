import 'package:flutter/foundation.dart';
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

  // Transient state for dragging
  TimelineClip? _dragInitialClip;
  TimelineClip? _dragCurrentClip;

  // Settings
  static const double minZoom = 0.1;
  static const double maxZoom = 10.0;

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
    _playheadPosition = timeInSeconds < 0 ? 0 : timeInSeconds;
    notifyListeners();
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
    _dragInitialClip = clip.copyWith();
    _dragCurrentClip = clip.copyWith();
    notifyListeners();
  }

  void updateClipDrag(TimelineClip newClip) {
    _dragCurrentClip = newClip;
    notifyListeners();
  }

  void endClipDrag(TimelineTrack track) {
    if (_dragInitialClip != null && _dragCurrentClip != null) {
      bool timelineChanged =
          _dragInitialClip!.timelineStartTime !=
          _dragCurrentClip!.timelineStartTime;
      bool sourceChanged =
          _dragInitialClip!.sourceStartTime !=
              _dragCurrentClip!.sourceStartTime ||
          _dragInitialClip!.sourceDuration != _dragCurrentClip!.sourceDuration;

      if (sourceChanged) {
        final command = TrimClipCommand(
          track: track,
          originalClip: _dragInitialClip!,
          newClip: _dragCurrentClip!,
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

  void splitSelectedClipAtPlayhead() {
    final selectedClip = getSelectedClip();
    final track = getTrackForSelectedClip();

    if (selectedClip != null && track != null) {
      // Ensure playhead is within clip bounds
      if (_playheadPosition > selectedClip.timelineStartTime &&
          _playheadPosition <
              (selectedClip.timelineStartTime + selectedClip.sourceDuration)) {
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

    if (selectedClip != null && track != null) {
      final command = DeleteClipCommand(track: track, clip: selectedClip);
      executeCommand(command);
      clearSelection();
    }
  }

  void duplicateSelectedClip() {
    final selectedClip = getSelectedClip();
    final track = getTrackForSelectedClip();

    if (selectedClip != null && track != null) {
      final command = DuplicateClipCommand(
        track: track,
        originalClip: selectedClip,
      );
      executeCommand(command);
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
        final end = clip.timelineStartTime + clip.sourceDuration;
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
    if (_project == null) return time;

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
        checkSnap(clip.timelineStartTime + clip.sourceDuration);
      }
    }

    return closestSnap ?? time;
  }
}
