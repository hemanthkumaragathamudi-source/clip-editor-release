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
       // Check if there was an actual change
       if (_dragInitialClip!.timelineStartTime != _dragCurrentClip!.timelineStartTime) {
           final command = MoveClipCommand(
             track: track,
             originalClip: _dragInitialClip!,
             newTimelineStartTime: _dragCurrentClip!.timelineStartTime,
           );
           history.execute(command); // Use history directly to avoid double notify
       } else if (_dragInitialClip!.sourceStartTime != _dragCurrentClip!.sourceStartTime ||
                  _dragInitialClip!.sourceDuration != _dragCurrentClip!.sourceDuration) {
           final command = TrimClipCommand(
             track: track,
             originalClip: _dragInitialClip!,
             newClip: _dragCurrentClip!,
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
}
