import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import '../models/project_models.dart';
import 'command_history.dart';
import '../models/timeline_command.dart';

class _DragGroupItem {
  final TimelineTrack track;
  final TimelineClip initialClip;
  TimelineClip currentClip;

  _DragGroupItem({
    required this.track,
    required this.initialClip,
    required this.currentClip,
  });
}

class TimelineController extends ChangeNotifier {
  EditorProject? _project;
  final CommandHistory history = CommandHistory();

  double _zoomLevel = 1.0;
  double _scrollOffset = 0.0;
  double _playheadPosition = 0.0; // In seconds
  double _timelineViewportWidth = 0.0;
  bool _hasMeasuredViewport = false;
  final Set<String> _selectedClipIds = <String>{};
  String? _primarySelectedClipId;
  String? _anchorClipId;

  /// Dedicated notifier for high-frequency playhead position changes.
  /// Isolates playhead movement from project/clip structure rebuilds.
  final ValueNotifier<double> playheadNotifier = ValueNotifier<double>(0.0);
  ValueListenable<double> get playheadListenable => playheadNotifier;

  /// Notifier updated post-frame when tracks viewport validity (`width > 0`) changes.
  final ValueNotifier<bool> hasValidViewportNotifier = ValueNotifier<bool>(false);
  ValueListenable<bool> get hasValidViewportListenable =>
      hasValidViewportNotifier;

  /// Dedicated notifier tracking whether the active project has unsaved edits.
  final ValueNotifier<bool> dirtyNotifier = ValueNotifier<bool>(false);
  ValueListenable<bool> get dirtyListenable => dirtyNotifier;

  // Transient state for dragging
  TimelineClip? _dragInitialClip;
  TimelineClip? _dragCurrentClip;
  final Map<String, _DragGroupItem> _dragGroupItems = {};
  double _dragCumulativeDeltaSeconds = 0.0;
  bool _isGroupMoveActive = false;

  // Transient state for coalesced property editing (sliders / text inputs)
  TimelineTrack? _propertyEditTrack;
  TimelineClip? _propertyEditInitialClip;
  String? _propertyEditSessionKey;
  bool _hasNonUndoableChanges = false;
  bool _hasUncommittedPropertyPreview = false;
  bool _isVisibilityPlayheadClamp = false;

  /// True while [toggleTrackVisibility] is clamping the playhead to the
  /// reduced playable boundary so playback listeners do not treat it as a scrub.
  bool get isVisibilityPlayheadClamp => _isVisibilityPlayheadClamp;

  // Settings
  static const double minZoom = 0.1;
  static const double maxZoom = 10.0;
  bool _isSnappingEnabled = true;
  bool get isSnappingEnabled => _isSnappingEnabled;

  double? _activeSnapTime;
  double? get activeSnapTime => _activeSnapTime;

  /// High-efficiency notifier for magnetic snap guideline overlay rendering.
  final ValueNotifier<double?> snapGuideNotifier = ValueNotifier<double?>(null);
  ValueListenable<double?> get snapGuideListenable => snapGuideNotifier;

  void toggleSnapping() {
    _isSnappingEnabled = !_isSnappingEnabled;
    if (!_isSnappingEnabled) {
      clearSnapGuide();
    }
    notifyListeners();
  }

  void clearSnapGuide() {
    _activeSnapTime = null;
    if (snapGuideNotifier.value != null) {
      snapGuideNotifier.value = null;
    }
  }

  void _updateSnapGuide(double? snapTime) {
    _activeSnapTime = snapTime;
    if (snapGuideNotifier.value != snapTime) {
      snapGuideNotifier.value = snapTime;
    }
  }

  // Getters
  EditorProject? get project => _project;
  double get zoomLevel => _zoomLevel;
  double get scrollOffset => _scrollOffset;
  double get playheadPosition => _playheadPosition;
  double get timelineViewportWidth => _timelineViewportWidth;
  bool get hasMeasuredViewport => _hasMeasuredViewport;

  bool get canUndo => history.canUndo;
  bool get canRedo => history.canRedo;
  bool get hasUnsavedChanges =>
      _project != null &&
      (_hasNonUndoableChanges ||
          !history.isAtSavePoint ||
          _hasUncommittedPropertyPreview);
  bool get canSave => _project != null && hasUnsavedChanges;
  bool get canSaveAs => _project != null;
  bool get canZoomOut => _project != null && _zoomLevel > minZoom + 1e-6;
  bool get canZoomIn => _project != null && _zoomLevel < maxZoom - 1e-6;
  bool get canFitTimeline => canFitTimelineForViewport(_timelineViewportWidth);
  bool get canStepBackward =>
      _project != null &&
      playableTimelineDuration > 0.0 &&
      _playheadPosition > 1e-6;
  bool get canStepForward =>
      _project != null &&
      playableTimelineDuration > 0.0 &&
      _playheadPosition < playableTimelineDuration - 1e-6;

  /// Returns whether Fit Timeline can execute for the given [viewportWidth].
  bool canFitTimelineForViewport(double viewportWidth) {
    return _project != null &&
        totalTimelineDuration > 0.0 &&
        viewportWidth.isFinite &&
        viewportWidth > 0.0;
  }

  /// Records the current tracks viewport width measured by [InteractiveTimeline]
  /// without notifying listeners.
  void updateViewportWidth(double width) {
    _hasMeasuredViewport = true;
    _timelineViewportWidth =
        (width.isFinite && width > 0.0) ? width : 0.0;
  }

  /// Synchronizes [hasValidViewportNotifier] outside layout/build when viewport validity flips.
  void syncViewportValidityNotification() {
    final bool isValid = _timelineViewportWidth > 0.0;
    if (hasValidViewportNotifier.value != isValid) {
      hasValidViewportNotifier.value = isValid;
    }
  }

  /// Active primary clip ID for properties inspection (backward-compatible).
  String? get selectedClipId =>
      _primarySelectedClipId ?? (_selectedClipIds.isNotEmpty ? _selectedClipIds.last : null);

  /// Immutable set of all currently selected clip IDs.
  Set<String> get selectedClipIds => Set<String>.unmodifiable(_selectedClipIds);

  /// Returns whether [clipId] is currently selected.
  bool isClipSelected(String clipId) => _selectedClipIds.contains(clipId);

  /// Number of selected clips.
  int get selectedClipCount => _selectedClipIds.length;

  TimelineClip? get dragCurrentClip => _dragCurrentClip;

  /// Returns the active drag or trim preview clip for [clipId], or `null` if not actively dragged.
  TimelineClip? getDragPreviewClip(String clipId) {
    final groupItem = _dragGroupItems[clipId];
    if (groupItem != null) {
      return groupItem.currentClip;
    }
    if (_dragCurrentClip != null && _dragCurrentClip!.id == clipId) {
      return _dragCurrentClip;
    }
    return null;
  }

  /// Returns whether [clipId] is currently part of an active drag or trim gesture.
  bool isClipBeingDragged(String clipId) {
    if (_dragGroupItems.containsKey(clipId)) return true;
    return _dragCurrentClip != null && _dragCurrentClip!.id == clipId;
  }

  /// Returns whether a coalesced property-edit session is currently open.
  bool get isEditingProperties => _propertyEditInitialClip != null;

  void _syncDirtyNotifier() {
    final bool isDirty = hasUnsavedChanges;
    if (dirtyNotifier.value != isDirty) {
      dirtyNotifier.value = isDirty;
    }
  }

  @override
  void notifyListeners() {
    _syncDirtyNotifier();
    super.notifyListeners();
  }

  /// Marks the active project as dirty due to a non-undoable mutation
  /// (e.g., track toggle, project rename, media import).
  void markProjectDirty() {
    if (_project == null) return;
    _hasNonUndoableChanges = true;
    notifyListeners();
  }

  /// Records the current project state as cleanly saved.
  void markProjectSaved() {
    if (_project == null) return;
    history.markSaved();
    _hasNonUndoableChanges = false;
    _hasUncommittedPropertyPreview = false;
    notifyListeners();
  }

  void _clearPropertyEditState() {
    _propertyEditTrack = null;
    _propertyEditInitialClip = null;
    _propertyEditSessionKey = null;
    _hasUncommittedPropertyPreview = false;
  }

  void setProject(EditorProject project) {
    _project = project;
    history.clear();
    _hasNonUndoableChanges = false;
    _hasUncommittedPropertyPreview = false;
    _zoomLevel = 1.0;
    _scrollOffset = 0.0;
    _playheadPosition = 0.0;
    playheadNotifier.value = 0.0;
    _selectedClipIds.clear();
    _primarySelectedClipId = null;
    _anchorClipId = null;
    _dragInitialClip = null;
    _dragCurrentClip = null;
    _dragGroupItems.clear();
    _dragCumulativeDeltaSeconds = 0.0;
    _isGroupMoveActive = false;
    _clearPropertyEditState();
    clearSnapGuide();
    notifyListeners();
  }

  void setZoomLevel(double zoom) {
    if (zoom.isNaN || zoom.isInfinite) return;
    _zoomLevel = zoom.clamp(minZoom, maxZoom);
    notifyListeners();
  }

  void setScrollOffset(double offset) {
    if (offset.isNaN || offset.isInfinite) return;
    _scrollOffset = offset < 0 ? 0.0 : offset;
    notifyListeners();
  }

  /// Atomically updates zoom level and scroll offset in a single notification.
  /// Used for cursor-centred zoom to avoid layout jitter and intermediate frames.
  void setZoomAndScrollOffset(double zoom, double offset) {
    if (zoom.isNaN || zoom.isInfinite || offset.isNaN || offset.isInfinite) return;
    _zoomLevel = zoom.clamp(minZoom, maxZoom);
    _scrollOffset = offset < 0 ? 0.0 : offset;
    notifyListeners();
  }

  void setPlayheadPosition(double timeInSeconds) {
    _playheadPosition = timeInSeconds < 0 ? 0.0 : timeInSeconds;
    if (playheadNotifier.value != _playheadPosition) {
      playheadNotifier.value = _playheadPosition;
    }
  }

  /// Selects [clipId] with modifier support:
  /// - default: single selection (replaces existing selection and sets primary/anchor).
  /// - [toggle]: toggles inclusion of [clipId] in selection (Ctrl+Click).
  /// - [range]: selects contiguous range of clips between anchor and [clipId] (Shift+Click).
  /// - [additive]: adds [clipId] to selection without deselecting others.
  void selectClip(
    String? clipId, {
    bool additive = false,
    bool toggle = false,
    bool range = false,
  }) {
    commitPropertyEdit(notify: false);
    if (clipId == null) {
      clearSelection();
      return;
    }

    if (range && _anchorClipId != null && _project != null) {
      // Find anchor clip and target clip
      TimelineClip? anchorClip;
      TimelineClip? targetClip;
      for (final track in _project!.tracks) {
        for (final clip in track.clips) {
          if (clip.id == _anchorClipId) anchorClip = clip;
          if (clip.id == clipId) targetClip = clip;
        }
      }

      if (anchorClip != null && targetClip != null) {
        final double rangeStart = anchorClip.timelineStartTime < targetClip.timelineStartTime
            ? anchorClip.timelineStartTime
            : targetClip.timelineStartTime;
        final double rangeEnd = (anchorClip.timelineStartTime + anchorClip.timelineDuration) >
                (targetClip.timelineStartTime + targetClip.timelineDuration)
            ? (anchorClip.timelineStartTime + anchorClip.timelineDuration)
            : (targetClip.timelineStartTime + targetClip.timelineDuration);

        _selectedClipIds.clear();
        for (final track in _project!.tracks) {
          if (track.isLocked) continue;
          for (final clip in track.clips) {
            final clipEnd = clip.timelineStartTime + clip.timelineDuration;
            if (clip.timelineStartTime < rangeEnd && clipEnd > rangeStart) {
              _selectedClipIds.add(clip.id);
            }
          }
        }
        _primarySelectedClipId = clipId;
        notifyListeners();
        return;
      }
    }

    if (toggle) {
      if (_selectedClipIds.contains(clipId)) {
        _selectedClipIds.remove(clipId);
        if (_primarySelectedClipId == clipId) {
          _primarySelectedClipId = _selectedClipIds.isNotEmpty ? _selectedClipIds.last : null;
        }
        if (_anchorClipId == clipId) {
          _anchorClipId = _primarySelectedClipId;
        }
      } else {
        _selectedClipIds.add(clipId);
        _primarySelectedClipId = clipId;
        _anchorClipId = clipId;
      }
      notifyListeners();
      return;
    }

    if (additive) {
      _selectedClipIds.add(clipId);
      _primarySelectedClipId = clipId;
      _anchorClipId = clipId;
      notifyListeners();
      return;
    }

    // Default single selection
    _selectedClipIds.clear();
    _selectedClipIds.add(clipId);
    _primarySelectedClipId = clipId;
    _anchorClipId = clipId;
    notifyListeners();
  }

  /// Selects all clips on all unlocked tracks in the project (Ctrl+A).
  void selectAllClips() {
    commitPropertyEdit(notify: false);
    if (_project == null) return;
    _selectedClipIds.clear();
    for (final track in _project!.tracks) {
      if (track.isLocked) continue; // Exclude locked tracks
      for (final clip in track.clips) {
        _selectedClipIds.add(clip.id);
      }
    }
    if (_selectedClipIds.isNotEmpty) {
      _primarySelectedClipId = _selectedClipIds.last;
      _anchorClipId = _selectedClipIds.first;
    } else {
      _primarySelectedClipId = null;
      _anchorClipId = null;
    }
    notifyListeners();
  }

  void executeCommand(TimelineCommand command) {
    commitPropertyEdit(notify: false);
    history.execute(command);
    notifyListeners();
  }

  void startClipDrag(TimelineClip clip, {bool isMoveGesture = false}) {
    commitPropertyEdit(notify: false);
    final track = getTrackForClip(clip);
    if (track?.isLocked == true) return;
    _dragInitialClip = clip.copyWith();
    _dragCurrentClip = clip.copyWith();
    _dragCumulativeDeltaSeconds = 0.0;
    _dragGroupItems.clear();
    _isGroupMoveActive = isMoveGesture;

    if (isMoveGesture && track != null) {
      final bool useMulti =
          isClipSelected(clip.id) && _selectedClipIds.length > 1;
      if (useMulti && _project != null) {
        for (final t in _project!.tracks) {
          if (t.isLocked) continue;
          for (final c in t.clips) {
            if (_selectedClipIds.contains(c.id)) {
              _dragGroupItems[c.id] = _DragGroupItem(
                track: t,
                initialClip: c.copyWith(),
                currentClip: c.copyWith(),
              );
            }
          }
        }
      }
      if (!_dragGroupItems.containsKey(clip.id)) {
        _dragGroupItems[clip.id] = _DragGroupItem(
          track: track,
          initialClip: clip.copyWith(),
          currentClip: clip.copyWith(),
        );
      }
    }

    clearSnapGuide();
    notifyListeners();
  }

  void updateClipDrag(TimelineClip newClip) {
    _dragCurrentClip = newClip;
    notifyListeners();
  }

  /// Updates an active clip move (single or multi-clip group) using incremental [deltaSeconds]
  /// accumulated onto the raw gesture offset from drag start, applying dual-edge snapping and
  /// overlap-safe bounds across all affected unlocked tracks.
  void moveClipDragByDelta(
    double deltaSeconds, {
    double pixelsPerSecond = 100.0,
  }) {
    if (_dragInitialClip == null || _dragGroupItems.isEmpty) return;

    _dragCumulativeDeltaSeconds += deltaSeconds;
    final items = _dragGroupItems.values.toList();

    double minGroupStart = double.infinity;
    double maxGroupEnd = -double.infinity;
    final movedIds = <String>{};
    for (final item in items) {
      movedIds.add(item.initialClip.id);
      if (item.initialClip.timelineStartTime < minGroupStart) {
        minGroupStart = item.initialClip.timelineStartTime;
      }
      if (item.initialClip.timelineEndTime > maxGroupEnd) {
        maxGroupEnd = item.initialClip.timelineEndTime;
      }
    }

    final double minDelta = -minGroupStart;
    final double rawDelta = _dragCumulativeDeltaSeconds < minDelta
        ? minDelta
        : _dragCumulativeDeltaSeconds;

    double candidateDelta = rawDelta;
    double? activeSnap;
    if (_isSnappingEnabled) {
      final snapped = _snapGroupDelta(
        rawDelta: rawDelta,
        minGroupStart: minGroupStart,
        maxGroupEnd: maxGroupEnd,
        excludeClipIds: movedIds,
        pixelsPerSecond: pixelsPerSecond,
      );
      candidateDelta = snapped.delta;
      activeSnap = snapped.snapTime;
    }

    final double resolvedDelta = _resolveNonOverlappingDelta(
      desiredDelta: candidateDelta,
      minDelta: minDelta,
      items: items,
    );

    if (activeSnap != null && (resolvedDelta - candidateDelta).abs() > 0.001) {
      activeSnap = null;
    }
    _updateSnapGuide(activeSnap);

    for (final item in items) {
      double newStart = item.initialClip.timelineStartTime + resolvedDelta;
      if (newStart < 0.0) newStart = 0.0;
      item.currentClip = item.initialClip.copyWith(timelineStartTime: newStart);
      if (item.initialClip.id == _dragInitialClip!.id) {
        _dragCurrentClip = item.currentClip;
      }
    }

    notifyListeners();
  }

  /// Updates an active left-edge trim using incremental [deltaSeconds] accumulated
  /// from the original clip start, preventing sticky snap lockup while enforcing
  /// adjacent-clip and source media bounds.
  void trimStartByDelta(
    double deltaSeconds, {
    double pixelsPerSecond = 100.0,
  }) {
    final initial = _dragInitialClip;
    if (initial == null) return;
    final track = getTrackForClip(initial);
    if (track == null || track.isLocked) return;

    _dragCumulativeDeltaSeconds += deltaSeconds;
    final double speed = initial.playbackSpeed > 0 ? initial.playbackSpeed : 1.0;
    final bounds = getAdjacentClipBounds(track, initial);
    final double minTimelineStart = bounds.minStartTime;

    final double minTimelineDelta = math.max(
      minTimelineStart - initial.timelineStartTime,
      -initial.sourceStartTime / speed,
    );
    final double maxTimelineDelta = (initial.sourceDuration - 0.1) / speed;
    if (minTimelineDelta > maxTimelineDelta) return;

    final double rawNewStart =
        initial.timelineStartTime + _dragCumulativeDeltaSeconds;
    double candidateStart = rawNewStart;
    if (_isSnappingEnabled) {
      candidateStart = snapToPlayheadOrClips(
        rawNewStart,
        pixelsPerSecond: pixelsPerSecond,
        excludeClipIds: {initial.id},
      );
    } else {
      clearSnapGuide();
    }

    final double minStart = initial.timelineStartTime + minTimelineDelta;
    final double maxStart = initial.timelineStartTime + maxTimelineDelta;
    final double finalStart = candidateStart.clamp(minStart, maxStart);

    if (_activeSnapTime != null && (finalStart - _activeSnapTime!).abs() > 0.001) {
      _updateSnapGuide(null);
    }

    final double actualDelta = finalStart - initial.timelineStartTime;
    final double sourceDelta = actualDelta * speed;
    final double newSourceStart =
        (initial.sourceStartTime + sourceDelta).clamp(0.0, double.infinity);
    final double newDuration =
        (initial.sourceDuration - sourceDelta).clamp(0.1, double.infinity);

    _dragCurrentClip = initial.copyWith(
      timelineStartTime: finalStart,
      sourceStartTime: newSourceStart,
      sourceDuration: newDuration,
    );
    notifyListeners();
  }

  /// Updates an active right-edge trim using incremental [deltaSeconds] accumulated
  /// from the original clip end, preventing sticky snap lockup while enforcing
  /// adjacent-clip and source media bounds.
  void trimEndByDelta(
    double deltaSeconds, {
    double pixelsPerSecond = 100.0,
  }) {
    final initial = _dragInitialClip;
    if (initial == null) return;
    final track = getTrackForClip(initial);
    if (track == null || track.isLocked) return;

    _dragCumulativeDeltaSeconds += deltaSeconds;
    final double speed = initial.playbackSpeed > 0 ? initial.playbackSpeed : 1.0;
    final double maxSourceDuration = getMaxSourceDuration(initial);
    final bounds = getAdjacentClipBounds(track, initial);
    final double maxTimelineEnd = bounds.maxEndTime;

    final double initialEnd = initial.timelineStartTime + initial.timelineDuration;
    final double rawNewEnd = initialEnd + _dragCumulativeDeltaSeconds;

    double candidateEnd = rawNewEnd;
    if (_isSnappingEnabled) {
      candidateEnd = snapToPlayheadOrClips(
        rawNewEnd,
        pixelsPerSecond: pixelsPerSecond,
        excludeClipIds: {initial.id},
      );
    } else {
      clearSnapGuide();
    }

    final double maxAllowedSourceDuration =
        maxSourceDuration - initial.sourceStartTime;
    final double maxAllowedTimelineBySource =
        maxAllowedSourceDuration / speed;
    final double maxAllowedTimelineByNextClip =
        maxTimelineEnd - initial.timelineStartTime;
    final double maxAllowedTimelineDuration = math.min(
      maxAllowedTimelineBySource,
      maxAllowedTimelineByNextClip,
    );
    final double minTimelineDuration = 0.1 / speed;
    if (maxAllowedTimelineDuration < minTimelineDuration) return;

    final double minEnd = initial.timelineStartTime + minTimelineDuration;
    final double maxEnd =
        initial.timelineStartTime + maxAllowedTimelineDuration;
    final double finalEnd = candidateEnd.clamp(minEnd, maxEnd);

    if (_activeSnapTime != null && (finalEnd - _activeSnapTime!).abs() > 0.001) {
      _updateSnapGuide(null);
    }

    final double newTimelineDuration = finalEnd - initial.timelineStartTime;
    final double newSourceDuration = newTimelineDuration * speed;

    _dragCurrentClip = initial.copyWith(
      sourceDuration: newSourceDuration,
    );
    notifyListeners();
  }

  void endClipDrag(TimelineTrack track) {
    if (track.isLocked) {
      _dragInitialClip = null;
      _dragCurrentClip = null;
      _dragGroupItems.clear();
      _dragCumulativeDeltaSeconds = 0.0;
      _isGroupMoveActive = false;
      clearSnapGuide();
      notifyListeners();
      return;
    }

    if (_isGroupMoveActive && _dragGroupItems.isNotEmpty) {
      final commands = <MoveClipCommand>[];
      for (final item in _dragGroupItems.values) {
        if (item.track.isLocked) continue;
        final double diff = (item.currentClip.timelineStartTime -
                item.initialClip.timelineStartTime)
            .abs();
        if (diff > 1e-6) {
          commands.add(
            MoveClipCommand(
              track: item.track,
              originalClip: item.initialClip,
              newTimelineStartTime: item.currentClip.timelineStartTime,
            ),
          );
        }
      }

      if (commands.length == 1) {
        history.execute(commands.first);
      } else if (commands.length > 1) {
        history.execute(
          CompositeCommand(
            commands,
            description: 'Move ${commands.length} clips',
          ),
        );
      }
    } else if (_dragInitialClip != null && _dragCurrentClip != null) {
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
    _dragGroupItems.clear();
    _dragCumulativeDeltaSeconds = 0.0;
    _isGroupMoveActive = false;
    clearSnapGuide();
    notifyListeners();
  }

  /// Reconciles the selection state against currently existing clips in the project.
  /// Removes any IDs that no longer exist, and repairs primary and anchor references.
  void _reconcileSelection() {
    if (_project == null || _selectedClipIds.isEmpty) {
      if (_primarySelectedClipId != null || _anchorClipId != null) {
        _selectedClipIds.clear();
        _primarySelectedClipId = null;
        _anchorClipId = null;
      }
      return;
    }

    final validClipIds = <String>{};
    for (final track in _project!.tracks) {
      for (final clip in track.clips) {
        validClipIds.add(clip.id);
      }
    }

    _selectedClipIds.retainAll(validClipIds);

    if (_selectedClipIds.isEmpty) {
      _primarySelectedClipId = null;
      _anchorClipId = null;
    } else {
      if (_primarySelectedClipId == null ||
          !_selectedClipIds.contains(_primarySelectedClipId)) {
        _primarySelectedClipId = _selectedClipIds.last;
      }
      if (_anchorClipId == null ||
          !_selectedClipIds.contains(_anchorClipId)) {
        _anchorClipId = _selectedClipIds.first;
      }
    }
  }

  void undo() {
    commitPropertyEdit(notify: false);
    if (history.canUndo) {
      history.undo();
      _reconcileSelection();
      notifyListeners();
    }
  }

  void redo() {
    commitPropertyEdit(notify: false);
    if (history.canRedo) {
      history.redo();
      _reconcileSelection();
      notifyListeners();
    }
  }

  TimelineClip? getSelectedClip() {
    final id = selectedClipId;
    if (_project == null || id == null) return null;
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        if (clip.id == id) {
          return clip;
        }
      }
    }
    return null;
  }

  TimelineTrack? getTrackForSelectedClip() {
    final id = selectedClipId;
    if (_project == null || id == null) return null;
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        if (clip.id == id) {
          return track;
        }
      }
    }
    return null;
  }

  /// Returns all currently selected clips across all tracks.
  List<TimelineClip> getSelectedClips() {
    if (_project == null || _selectedClipIds.isEmpty) return const [];
    final clips = <TimelineClip>[];
    for (final track in _project!.tracks) {
      for (final clip in track.clips) {
        if (_selectedClipIds.contains(clip.id)) {
          clips.add(clip);
        }
      }
    }
    return clips;
  }

  /// Returns the set of tracks that contain currently selected clips.
  List<TimelineTrack> getTracksForSelectedClips() {
    if (_project == null || _selectedClipIds.isEmpty) return const [];
    final tracks = <TimelineTrack>[];
    for (final track in _project!.tracks) {
      if (track.clips.any((c) => _selectedClipIds.contains(c.id))) {
        tracks.add(track);
      }
    }
    return tracks;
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

  ({TimelineTrack track, TimelineClip clip})? _resolveSplitTarget() {
    if (_project == null) return null;

    TimelineClip? targetClip = getSelectedClip();
    TimelineTrack? targetTrack = getTrackForSelectedClip();

    if (targetClip == null || targetTrack == null) {
      // Fallback: If no clip is currently selected, find the topmost eligible clip under the playhead.
      for (final track in _project!.tracks) {
        if (track.isLocked) continue;
        for (final clip in track.clips) {
          final start = clip.timelineStartTime;
          final end = start + clip.timelineDuration;
          if (_playheadPosition >= start && _playheadPosition <= end) {
            targetClip = clip;
            targetTrack = track;
            break;
          }
        }
        if (targetClip != null) break;
      }
    }

    if (targetClip == null || targetTrack == null || targetTrack.isLocked) {
      return null;
    }

    final speed = targetClip.playbackSpeed > 0 ? targetClip.playbackSpeed : 1.0;
    final minDeltaTimeline = 0.05 / speed;
    final minSplit = targetClip.timelineStartTime + minDeltaTimeline;
    final maxSplit =
        targetClip.timelineStartTime + targetClip.timelineDuration - minDeltaTimeline;

    // Ensure playhead is strictly within valid clip boundaries
    if (_playheadPosition < minSplit || _playheadPosition > maxSplit) {
      return null;
    }
    return (track: targetTrack, clip: targetClip);
  }

  /// Returns whether a clip can currently be split at [playheadPosition].
  bool get canSplitAtPlayhead => _resolveSplitTarget() != null;

  void splitSelectedClipAtPlayhead() {
    final target = _resolveSplitTarget();
    if (target == null) return;

    final command = SplitClipCommand(
      track: target.track,
      originalClip: target.clip,
      splitTimeInTimeline: _playheadPosition,
    );
    executeCommand(command);

    // Preserve selection continuity: select the right split clip
    selectClip(command.rightClip.id);
  }

  List<({TimelineTrack track, TimelineClip clip})> _resolveDeletableClips() {
    if (_project == null || _selectedClipIds.isEmpty) return const [];
    final targets = <({TimelineTrack track, TimelineClip clip})>[];
    for (final track in _project!.tracks) {
      if (track.isLocked) continue;
      for (final clip in track.clips) {
        if (_selectedClipIds.contains(clip.id)) {
          targets.add((track: track, clip: clip));
        }
      }
    }
    return targets;
  }

  /// Returns whether at least one selected clip on an unlocked track can be deleted.
  bool get canDeleteSelectedClips => _resolveDeletableClips().isNotEmpty;

  /// Deletes all currently selected clips.
  /// If multiple clips are selected, combines into a [CompositeCommand] for atomic undo/redo.
  void deleteSelectedClips() {
    final targets = _resolveDeletableClips();
    if (targets.isEmpty) return;

    final commands = [
      for (final t in targets) DeleteClipCommand(track: t.track, clip: t.clip),
    ];

    if (commands.length == 1) {
      executeCommand(commands.first);
    } else {
      executeCommand(
        CompositeCommand(
          commands,
          description: 'Delete ${commands.length} clips',
        ),
      );
    }
    clearSelection();
  }

  /// Backward-compatible alias for deleting the selected clip(s).
  void deleteSelectedClip() {
    deleteSelectedClips();
  }

  List<({TimelineTrack track, TimelineClip clip, double targetStartTime})>?
      _resolveDuplicatePlacements({double maxEndTime = double.infinity}) {
    if (_project == null || _selectedClipIds.isEmpty) return null;

    final placements =
        <({TimelineTrack track, TimelineClip clip, double targetStartTime})>[];
    for (final track in _project!.tracks) {
      if (track.isLocked) continue;
      final reservedIntervals = <({double start, double end})>[];
      for (final clip in track.clips) {
        if (!_selectedClipIds.contains(clip.id)) continue;
        final double duration = clip.timelineDuration;
        final double desiredStart = clip.timelineStartTime + duration;
        final double? targetStart = findNonOverlappingStartTime(
          track: track,
          desiredStartTime: desiredStart,
          duration: duration,
          reservedIntervals: reservedIntervals,
          allowShiftBackward: false,
          maxEndTime: maxEndTime,
        );
        if (targetStart == null) {
          return null;
        }
        reservedIntervals.add((start: targetStart, end: targetStart + duration));
        placements.add((
          track: track,
          clip: clip,
          targetStartTime: targetStart,
        ));
      }
    }

    if (placements.isEmpty) return null;
    return placements;
  }

  /// Returns whether the currently selected clip(s) can be duplicated cleanly.
  bool get canDuplicateSelectedClips => _resolveDuplicatePlacements() != null;

  /// Duplicates all currently selected clips into non-overlapping slots.
  /// If multiple clips are selected, combines into a [CompositeCommand] for atomic undo/redo,
  /// and updates selection to the new duplicated clips.
  /// Returns the newly created clips (empty if locked or no valid placement is available).
  List<TimelineClip> duplicateSelectedClips({
    double maxEndTime = double.infinity,
  }) {
    final placements = _resolveDuplicatePlacements(maxEndTime: maxEndTime);
    if (placements == null) return const [];

    final commands = placements
        .map(
          (p) => DuplicateClipCommand(
            track: p.track,
            originalClip: p.clip,
            targetStartTime: p.targetStartTime,
          ),
        )
        .toList();

    if (commands.length == 1) {
      executeCommand(commands.first);
      selectClip(commands.first.duplicatedClip.id);
      return [commands.first.duplicatedClip];
    }

    executeCommand(
      CompositeCommand(
        commands,
        description: 'Duplicate ${commands.length} clips',
      ),
    );
    final newClips = commands.map((c) => c.duplicatedClip).toList();
    final newIds = newClips.map((c) => c.id).toList();
    _selectedClipIds.clear();
    _selectedClipIds.addAll(newIds);
    _primarySelectedClipId = newIds.last;
    _anchorClipId = newIds.first;
    notifyListeners();
    return newClips;
  }

  /// Backward-compatible alias for duplicating the selected clip(s).
  void duplicateSelectedClip() {
    duplicateSelectedClips();
  }

  /// Moves all selected clips forward or backward along the timeline by [deltaSeconds].
  /// Clamps the delta so that no selected clip's timelineStartTime becomes negative.
  /// Groups multiple moves into a [CompositeCommand] for atomic undo/redo.
  void moveSelectedClips(double deltaSeconds) {
    if (_project == null || _selectedClipIds.isEmpty || deltaSeconds == 0.0) return;

    final selectedPairs = <MapEntry<TimelineTrack, TimelineClip>>[];
    for (final track in _project!.tracks) {
      if (track.isLocked) continue;
      for (final clip in track.clips) {
        if (_selectedClipIds.contains(clip.id)) {
          selectedPairs.add(MapEntry(track, clip));
        }
      }
    }

    if (selectedPairs.isEmpty) return;

    // Constrain delta so no clip starts before 0.0
    double effectiveDelta = deltaSeconds;
    for (final pair in selectedPairs) {
      final clip = pair.value;
      if (clip.timelineStartTime + effectiveDelta < 0.0) {
        effectiveDelta = -clip.timelineStartTime;
      }
    }

    if (effectiveDelta == 0.0) return;

    final commands = selectedPairs.map((pair) {
      return MoveClipCommand(
        track: pair.key,
        originalClip: pair.value,
        newTimelineStartTime: pair.value.timelineStartTime + effectiveDelta,
      );
    }).toList();

    if (commands.length == 1) {
      executeCommand(commands.first);
    } else {
      executeCommand(
        CompositeCommand(
          commands,
          description: 'Move ${commands.length} clips',
        ),
      );
    }
  }

  /// Begins a coalesced property-edit session for [clip] identified by optional [sessionKey].
  /// Any open session for a different clip or control is committed first.
  void beginPropertyEdit(TimelineClip clip, {String? sessionKey}) {
    if (_propertyEditInitialClip != null) {
      final bool sameTarget =
          _propertyEditInitialClip!.id == clip.id &&
          _propertyEditSessionKey == sessionKey;
      if (sameTarget) return;
      commitPropertyEdit(notify: false);
    }

    final track = getTrackForClip(clip);
    if (track == null || track.isLocked) return;

    final index = track.clips.indexWhere((c) => c.id == clip.id);
    if (index == -1) return;

    _propertyEditTrack = track;
    _propertyEditInitialClip = track.clips[index].copyWith();
    _propertyEditSessionKey = sessionKey;
  }

  /// Applies a live property change to [updatedClip] without pushing an undo entry yet.
  /// Call [commitPropertyEdit] when the continuous interaction finishes.
  void previewClipProperties(TimelineClip updatedClip, {String? sessionKey}) {
    if (_propertyEditInitialClip == null ||
        _propertyEditInitialClip!.id != updatedClip.id ||
        _propertyEditSessionKey != sessionKey) {
      beginPropertyEdit(updatedClip, sessionKey: sessionKey);
    }

    final track = _propertyEditTrack;
    if (track == null || track.isLocked) return;

    final index = track.clips.indexWhere((c) => c.id == updatedClip.id);
    if (index == -1) return;

    track.clips[index] = updatedClip;
    _hasUncommittedPropertyPreview = _propertyEditInitialClip != null &&
        jsonEncode(_propertyEditInitialClip!.toJson()) !=
            jsonEncode(updatedClip.toJson());
    notifyListeners();
  }

  /// Commits an active property-edit session as a single [UpdateClipCommand] if the clip changed.
  /// Returns `true` when an undo entry was created.
  bool commitPropertyEdit({String? sessionKey, bool notify = true}) {
    final track = _propertyEditTrack;
    final initial = _propertyEditInitialClip;
    final activeKey = _propertyEditSessionKey;
    if (track == null || initial == null) return false;
    if (sessionKey != null && activeKey != sessionKey) return false;

    _clearPropertyEditState();

    if (track.isLocked) {
      if (notify) {
        notifyListeners();
      } else {
        _syncDirtyNotifier();
      }
      return false;
    }

    final index = track.clips.indexWhere((c) => c.id == initial.id);
    if (index == -1) {
      if (notify) {
        notifyListeners();
      } else {
        _syncDirtyNotifier();
      }
      return false;
    }

    final current = track.clips[index];
    final bool changed =
        jsonEncode(initial.toJson()) != jsonEncode(current.toJson());
    if (changed) {
      history.execute(
        UpdateClipCommand(
          track: track,
          originalClip: initial,
          updatedClip: current,
        ),
      );
    }

    if (notify) {
      notifyListeners();
    } else {
      _syncDirtyNotifier();
    }
    return changed;
  }

  /// Reverts an active uncommitted property-edit session without pushing an undo entry.
  void cancelPropertyEdit({bool notify = true}) {
    final track = _propertyEditTrack;
    final initial = _propertyEditInitialClip;
    _clearPropertyEditState();

    if (track != null && initial != null) {
      final index = track.clips.indexWhere((c) => c.id == initial.id);
      if (index != -1) {
        track.clips[index] = initial;
      }
    }
    if (notify) notifyListeners();
  }

  /// Updates properties on the selected clip using [UpdateClipCommand] to preserve undo/redo.
  void updateClipProperties(TimelineClip updatedClip) {
    commitPropertyEdit(notify: false);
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
    return TimelinePlacement.hasOverlap(
      track,
      start,
      duration,
      excludeClipId: excludeClipId ?? clip.id,
    );
  }

  /// Resolves a deterministic non-overlapping start time on [track] for a clip
  /// of [duration] near [desiredStartTime], or `null` if none fits within bounds.
  double? findNonOverlappingStartTime({
    required TimelineTrack track,
    required double desiredStartTime,
    required double duration,
    String? excludeClipId,
    List<({double start, double end})> reservedIntervals = const [],
    bool allowShiftBackward = false,
    double maxEndTime = double.infinity,
  }) {
    return TimelinePlacement.findNonOverlappingStartTime(
      track: track,
      desiredStartTime: desiredStartTime,
      duration: duration,
      excludeClipId: excludeClipId,
      reservedIntervals: reservedIntervals,
      allowShiftBackward: allowShiftBackward,
      maxEndTime: maxEndTime,
    );
  }

  /// Inserts [asset] onto [targetTrack] at or near [desiredStartTime] without
  /// overlapping existing clips, enforcing lock and compatibility guards.
  /// Returns the inserted [TimelineClip], or `null` if rejected.
  TimelineClip? insertAssetOnTrack(
    MediaAsset asset,
    TimelineTrack targetTrack, {
    double? desiredStartTime,
    bool snap = false,
    double pixelsPerSecond = 100.0,
    bool allowShiftBackward = true,
    bool selectInserted = true,
    double maxEndTime = double.infinity,
  }) {
    if (_project == null) return null;
    if (targetTrack.isLocked) {
      clearSnapGuide();
      return null;
    }
    if (!isAssetCompatibleWithTrack(asset, targetTrack)) {
      clearSnapGuide();
      return null;
    }

    final double duration =
        asset.durationSeconds > 0 ? asset.durationSeconds : 5.0;
    double candidateStart =
        (desiredStartTime ?? _playheadPosition).clamp(0.0, double.infinity);

    if (snap && _isSnappingEnabled) {
      candidateStart = snapToPlayheadOrClips(
        candidateStart,
        pixelsPerSecond: pixelsPerSecond,
      );
    }

    final double? resolvedStart = findNonOverlappingStartTime(
      track: targetTrack,
      desiredStartTime: candidateStart,
      duration: duration,
      allowShiftBackward: allowShiftBackward,
      maxEndTime: maxEndTime,
    );
    clearSnapGuide();
    if (resolvedStart == null) return null;

    final clip = TimelineClip(
      id: const Uuid().v4(),
      mediaAssetId: asset.id,
      timelineStartTime: resolvedStart,
      sourceStartTime: 0.0,
      sourceDuration: duration,
    );

    executeCommand(AddClipCommand(track: targetTrack, clip: clip));
    if (selectInserted) {
      selectClip(clip.id);
    }
    return clip;
  }

  /// Inserts [asset] at or after the current playhead onto the first compatible
  /// unlocked track matching the asset's primary track type (`audio` or `video`).
  /// Returns the inserted [TimelineClip], or `null` if no valid track/placement exists.
  TimelineClip? insertAssetAtPlayhead(
    MediaAsset asset, {
    bool selectInserted = true,
    double maxEndTime = double.infinity,
  }) {
    if (_project == null) return null;
    final String targetTrackType = asset.type == 'audio' ? 'audio' : 'video';

    TimelineTrack? targetTrack;
    for (final track in _project!.tracks) {
      if (track.type == targetTrackType &&
          !track.isLocked &&
          isAssetCompatibleWithTrack(asset, track)) {
        targetTrack = track;
        break;
      }
    }
    if (targetTrack == null) return null;

    return insertAssetOnTrack(
      asset,
      targetTrack,
      desiredStartTime: _playheadPosition,
      snap: false,
      allowShiftBackward: false,
      selectInserted: selectInserted,
      maxEndTime: maxEndTime,
    );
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
    markProjectDirty();
  }

  /// Toggles track lock.
  void toggleTrackLock(TimelineTrack track) {
    commitPropertyEdit(notify: false);
    track.isLocked = !track.isLocked;
    markProjectDirty();
  }

  /// Toggles track visibility.
  void toggleTrackVisibility(TimelineTrack track) {
    final prevPlayable = playableTimelineDuration;
    track.isHidden = !track.isHidden;
    if (track.isHidden) {
      final maxPlayable = playableTimelineDuration;
      if (maxPlayable < prevPlayable && _playheadPosition > maxPlayable) {
        _playheadPosition = maxPlayable > 0.0 ? maxPlayable : 0.0;
        if (playheadNotifier.value != _playheadPosition) {
          _isVisibilityPlayheadClamp = true;
          try {
            playheadNotifier.value = _playheadPosition;
          } finally {
            _isVisibilityPlayheadClamp = false;
          }
        }
      }
    }
    markProjectDirty();
  }

  /// Sets track volume.
  void setTrackVolume(TimelineTrack track, double volume) {
    final clamped = volume.clamp(0.0, 1.0);
    if ((track.volume - clamped).abs() <= 1e-9) return;
    track.volume = clamped;
    markProjectDirty();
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
    final deletedIds = track.clips.map((c) => c.id).toSet();
    _selectedClipIds.removeAll(deletedIds);
    if (_primarySelectedClipId != null && deletedIds.contains(_primarySelectedClipId)) {
      _primarySelectedClipId = _selectedClipIds.isNotEmpty ? _selectedClipIds.last : null;
    }
    if (_anchorClipId != null && deletedIds.contains(_anchorClipId)) {
      _anchorClipId = _selectedClipIds.isNotEmpty ? _selectedClipIds.first : null;
    }
    executeCommand(DeleteTrackCommand(project: _project!, track: track));
  }

  /// Reorders track from [oldIndex] to [newIndex].
  void reorderTrack(int oldIndex, int newIndex) {
    if (_project == null) return;
    if (oldIndex == newIndex) return;
    executeCommand(ReorderTrackCommand(project: _project!, oldIndex: oldIndex, newIndex: newIndex));
  }

  /// Returns the maximum end time across visible (non-hidden) tracks in the project,
  /// matching preview playback and export duration semantics, or 0.0 if none.
  double get playableTimelineDuration {
    if (_project == null) return 0.0;
    double maxEnd = 0.0;
    for (final track in _project!.tracks) {
      if (track.isHidden) continue;
      for (final clip in track.clips) {
        final end = clip.timelineStartTime + clip.timelineDuration;
        if (end > maxEnd) {
          maxEnd = end;
        }
      }
    }
    return maxEnd;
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
  /// Clamped between 0.0 and the project's playable timeline duration (or 0.0 if none).
  /// Scrolls the timeline viewport minimally if the new playhead falls off-screen.
  void stepFrame(int frames, {double fps = 30.0}) {
    if (fps <= 0) fps = 30.0;
    final stepSeconds = frames / fps;
    final maxDuration = playableTimelineDuration;
    final targetPosition = playheadPosition + stepSeconds;
    final clamped = maxDuration > 0
        ? targetPosition.clamp(0.0, maxDuration)
        : 0.0;
    setPlayheadPosition(clamped);
    ensurePlayheadVisible();
  }

  /// Ensures [playheadPosition] is visible inside the measured tracks viewport
  /// (`_timelineViewportWidth`) by minimally adjusting [scrollOffset] with
  /// [marginPixels] when the playhead is outside `[scrollOffset, scrollOffset + viewportWidth]`.
  /// No-op when viewport width is unmeasured or playhead is already visible.
  void ensurePlayheadVisible({
    double marginPixels = 24.0,
    double pixelsPerSecond = 100.0,
  }) {
    if (_timelineViewportWidth <= 0.0 ||
        !_timelineViewportWidth.isFinite ||
        pixelsPerSecond <= 0.0 ||
        !pixelsPerSecond.isFinite) {
      return;
    }

    final double effectivePps = pixelsPerSecond * _zoomLevel;
    if (effectivePps <= 0.0 || !effectivePps.isFinite) return;

    final double playheadX = _playheadPosition * effectivePps;
    final double visibleStart = _scrollOffset;
    final double visibleEnd = _scrollOffset + _timelineViewportWidth;

    if (playheadX >= visibleStart && playheadX <= visibleEnd) {
      return;
    }

    final double maxScroll = math.max(
      0.0,
      (totalTimelineDuration * effectivePps) - _timelineViewportWidth,
    );
    final double clampedMargin = math.min(
      marginPixels < 0.0 ? 0.0 : marginPixels,
      _timelineViewportWidth * 0.25,
    );

    final double targetOffset;
    if (playheadX < visibleStart) {
      targetOffset = (playheadX - clampedMargin).clamp(0.0, maxScroll);
    } else {
      targetOffset = (playheadX - _timelineViewportWidth + clampedMargin)
          .clamp(0.0, maxScroll);
    }

    if ((targetOffset - _scrollOffset).abs() > 1e-6) {
      setScrollOffset(targetOffset);
    }
  }

  /// Updates the project name when non-empty and changed.
  void updateProjectName(String newName) {
    final trimmed = newName.trim();
    if (_project == null || trimmed.isEmpty || _project!.name == trimmed) {
      return;
    }
    _project!.name = trimmed;
    markProjectDirty();
  }

  /// Updates the project's export settings when they differ from current values.
  void updateExportSettings(ExportSettings newSettings) {
    final project = _project;
    if (project == null) return;
    final current = project.exportSettings ?? ExportSettings();
    if (current.format == newSettings.format &&
        current.resolutionWidth == newSettings.resolutionWidth &&
        current.resolutionHeight == newSettings.resolutionHeight &&
        current.fps == newSettings.fps) {
      return;
    }
    project.exportSettings = newSettings;
    markProjectDirty();
  }

  void clearSelection() {
    commitPropertyEdit(notify: false);
    if (_selectedClipIds.isNotEmpty || _primarySelectedClipId != null || _anchorClipId != null) {
      _selectedClipIds.clear();
      _primarySelectedClipId = null;
      _anchorClipId = null;
      notifyListeners();
    }
  }

  void fitTimeline(double viewportWidth) {
    if (!canFitTimelineForViewport(viewportWidth)) {
      return;
    }

    final double maxDuration = totalTimelineDuration;
    // Base zoom level based on pixelsPerSecond in InteractiveTimeline
    const double pixelsPerSecond = 100.0;
    double newZoom = viewportWidth / (maxDuration * pixelsPerSecond);

    // Allow a small padding
    newZoom *= 0.95;

    setZoomAndScrollOffset(newZoom.clamp(minZoom, maxZoom), 0.0);
  }

  /// Snaps a playhead time to clip boundaries, timeline start (0.0), and total timeline duration.
  /// When snapping is disabled, returns [time] unchanged.
  double snapPlayhead(
    double time, {
    double thresholdPixels = 10.0,
    double pixelsPerSecond = 100.0,
  }) {
    if (_project == null || !_isSnappingEnabled) {
      _updateSnapGuide(null);
      return time;
    }

    final double effectivePps =
        (pixelsPerSecond > 0 ? pixelsPerSecond : 100.0) * zoomLevel;
    final double thresholdSeconds =
        effectivePps > 0 ? (thresholdPixels / effectivePps) : 0.1;

    double? closestSnap;
    double minDistance = double.infinity;

    void checkSnap(double target) {
      final double distance = (time - target).abs();
      if (distance <= thresholdSeconds && distance < minDistance) {
        minDistance = distance;
        closestSnap = target;
      }
    }

    // 1. Snap to start of timeline
    checkSnap(0.0);

    // 2. Snap to end of timeline
    final maxDuration = totalTimelineDuration;
    if (maxDuration > 0.0) {
      checkSnap(maxDuration);
    }

    // 3. Snap to clip boundaries across all tracks
    for (final track in _project!.tracks) {
      for (final clip in track.clips) {
        checkSnap(clip.timelineStartTime);
        checkSnap(clip.timelineStartTime + clip.timelineDuration);
      }
    }

    _updateSnapGuide(closestSnap);
    return closestSnap ?? time;
  }

  double snapToPlayheadOrClips(
    double time, {
    double thresholdPixels = 10.0,
    double pixelsPerSecond = 100.0,
    Set<String>? excludeClipIds,
  }) {
    if (_project == null || !_isSnappingEnabled) {
      _updateSnapGuide(null);
      return time;
    }

    // Convert pixel threshold to seconds based on current zoom
    final double effectivePps =
        (pixelsPerSecond > 0 ? pixelsPerSecond : 100.0) * zoomLevel;
    final double thresholdSeconds =
        effectivePps > 0 ? (thresholdPixels / effectivePps) : 0.1;

    double? closestSnap;
    double minDistance = double.infinity;

    void checkSnap(double target) {
      final double distance = (time - target).abs();
      if (distance <= thresholdSeconds && distance < minDistance) {
        minDistance = distance;
        closestSnap = target;
      }
    }

    // Snap to timeline start and playhead
    checkSnap(0.0);
    checkSnap(_playheadPosition);

    // Snap to clip boundaries
    for (var track in _project!.tracks) {
      for (var clip in track.clips) {
        // Skip checking snap to dragged clips to avoid snapping to themselves
        if ((_dragInitialClip != null && clip.id == _dragInitialClip!.id) ||
            _dragGroupItems.containsKey(clip.id) ||
            (excludeClipIds != null && excludeClipIds.contains(clip.id))) {
          continue;
        }
        checkSnap(clip.timelineStartTime);
        checkSnap(clip.timelineStartTime + clip.timelineDuration);
      }
    }

    _updateSnapGuide(closestSnap);
    return closestSnap ?? time;
  }

  /// Evaluates dual-edge magnetic snapping for a dragged clip or multi-clip group.
  /// Checks both [minGroupStart] (leading edge) and [maxGroupEnd] (trailing edge) against
  /// `0.0`, the playhead, and non-moving clip boundaries, returning the closest snap delta.
  ({double delta, double? snapTime}) _snapGroupDelta({
    required double rawDelta,
    required double minGroupStart,
    required double maxGroupEnd,
    required Set<String> excludeClipIds,
    double thresholdPixels = 10.0,
    double pixelsPerSecond = 100.0,
  }) {
    if (_project == null || !_isSnappingEnabled) {
      return (delta: rawDelta, snapTime: null);
    }

    final double effectivePps =
        (pixelsPerSecond > 0 ? pixelsPerSecond : 100.0) * zoomLevel;
    final double thresholdSeconds =
        effectivePps > 0 ? (thresholdPixels / effectivePps) : 0.1;

    final double rawLeading = minGroupStart + rawDelta;
    final double rawTrailing = maxGroupEnd + rawDelta;
    final double minDelta = -minGroupStart;

    double? bestDelta;
    double? bestSnapTime;
    double minDistance = double.infinity;

    void checkTarget(double target) {
      // 1. Check leading edge snap
      final double leadDist = (rawLeading - target).abs();
      if (leadDist <= thresholdSeconds && leadDist < minDistance) {
        final double candidateDelta = target - minGroupStart;
        if (candidateDelta >= minDelta - 1e-6) {
          minDistance = leadDist;
          bestDelta = candidateDelta < minDelta ? minDelta : candidateDelta;
          bestSnapTime = target;
        }
      }

      // 2. Check trailing edge snap
      final double trailDist = (rawTrailing - target).abs();
      if (trailDist <= thresholdSeconds && trailDist < minDistance) {
        final double candidateDelta = target - maxGroupEnd;
        if (candidateDelta >= minDelta - 1e-6) {
          minDistance = trailDist;
          bestDelta = candidateDelta < minDelta ? minDelta : candidateDelta;
          bestSnapTime = target;
        }
      }
    }

    checkTarget(0.0);
    checkTarget(_playheadPosition);

    for (final track in _project!.tracks) {
      for (final clip in track.clips) {
        if (excludeClipIds.contains(clip.id)) continue;
        checkTarget(clip.timelineStartTime);
        checkTarget(clip.timelineStartTime + clip.timelineDuration);
      }
    }

    return (delta: bestDelta ?? rawDelta, snapTime: bestSnapTime);
  }

  /// Resolves a common bounded movement delta across all [items] so no moved clip
  /// becomes negative or overlaps any non-moving clip on the same track, while preserving
  /// relative group spacing and allowing exact clip adjacency (`end == next.start`).
  double _resolveNonOverlappingDelta({
    required double desiredDelta,
    required double minDelta,
    required List<_DragGroupItem> items,
  }) {
    if (_project == null || items.isEmpty) {
      return desiredDelta < minDelta ? minDelta : desiredDelta;
    }

    final movingIds = items.map((item) => item.initialClip.id).toSet();
    final intervals = <({double start, double end})>[
      (start: -double.infinity, end: minDelta),
    ];

    for (final item in items) {
      final double mStart = item.initialClip.timelineStartTime;
      final double mEnd = item.initialClip.timelineEndTime;
      for (final existing in item.track.clips) {
        if (movingIds.contains(existing.id)) continue;
        final double sStart = existing.timelineStartTime;
        final double sEnd = existing.timelineEndTime;
        final double a = sStart - mEnd;
        final double b = sEnd - mStart;
        if (b - a > 1e-6) {
          intervals.add((start: a, end: b));
        }
      }
    }

    intervals.sort((a, b) {
      final cmp = a.start.compareTo(b.start);
      return cmp != 0 ? cmp : a.end.compareTo(b.end);
    });

    // Merge strictly overlapping forbidden intervals; adjacent intervals touching
    // at a boundary point keep that exact-fit / exact-adjacency point valid.
    final merged = <({double start, double end})>[];
    for (final interval in intervals) {
      if (merged.isEmpty) {
        merged.add(interval);
      } else {
        final last = merged.last;
        if (interval.start < last.end - 1e-6) {
          merged[merged.length - 1] = (
            start: last.start,
            end: math.max(last.end, interval.end),
          );
        } else {
          merged.add(interval);
        }
      }
    }

    final double clampedDesired =
        desiredDelta < minDelta ? minDelta : desiredDelta;
    for (final interval in merged) {
      if (clampedDesired > interval.start + 1e-6 &&
          clampedDesired < interval.end - 1e-6) {
        final bool hasLeft =
            interval.start.isFinite && interval.start >= minDelta - 1e-6;
        final double leftCandidate =
            interval.start < minDelta ? minDelta : interval.start;
        final double rightCandidate =
            interval.end < minDelta ? minDelta : interval.end;

        if (!hasLeft) {
          return rightCandidate;
        }
        final double leftDist = (clampedDesired - leftCandidate).abs();
        final double rightDist = (rightCandidate - clampedDesired).abs();
        return leftDist <= rightDist ? leftCandidate : rightCandidate;
      }
    }

    return clampedDesired;
  }

  /// Returns the minimum allowed start time and maximum allowed end time for [clip]
  /// based on adjacent clips on [track] to prevent accidental overlapping during trimming.
  ({double minStartTime, double maxEndTime}) getAdjacentClipBounds(
    TimelineTrack track,
    TimelineClip clip,
  ) {
    double minStart = 0.0;
    double maxEnd = double.infinity;

    for (final other in track.clips) {
      if (other.id == clip.id) continue;
      final otherStart = other.timelineStartTime;
      final otherEnd = otherStart + other.timelineDuration;

      // Other clip is before this clip on the timeline
      if (otherEnd <= clip.timelineStartTime + 0.001) {
        if (otherEnd > minStart) {
          minStart = otherEnd;
        }
      }
      // Other clip is after this clip on the timeline
      if (otherStart >= clip.timelineStartTime + clip.timelineDuration - 0.001) {
        if (otherStart < maxEnd) {
          maxEnd = otherStart;
        }
      }
    }

    // Defensive clamping in case of pre-existing imperfect data
    if (minStart > clip.timelineStartTime) {
      minStart = clip.timelineStartTime;
    }
    if (maxEnd < clip.timelineStartTime + clip.timelineDuration) {
      maxEnd = clip.timelineStartTime + clip.timelineDuration;
    }

    return (minStartTime: minStart, maxEndTime: maxEnd);
  }

  /// Clamps [desiredStartTime] so [clip] stays non-negative and does not
  /// overlap adjacent clips on [track].
  double clampClipStartTimeForTrack(
    TimelineTrack track,
    TimelineClip clip,
    double desiredStartTime,
  ) {
    final bounds = getAdjacentClipBounds(track, clip);
    final duration = clip.timelineDuration;
    final double minStart = bounds.minStartTime;
    final double maxAllowedStart = bounds.maxEndTime.isFinite
        ? math.max(minStart, bounds.maxEndTime - duration)
        : double.infinity;

    double clamped = desiredStartTime < minStart ? minStart : desiredStartTime;
    if (maxAllowedStart.isFinite && clamped > maxAllowedStart) {
      clamped = maxAllowedStart;
    }
    return clamped;
  }

  /// Clamps [desiredDuration] to [[minDuration], [maxDuration]] while
  /// preventing [clip] from extending past the next clip on [track].
  double clampClipDurationForTrack(
    TimelineTrack track,
    TimelineClip clip,
    double desiredDuration, {
    double minDuration = 0.2,
    double maxDuration = 30.0,
  }) {
    final bounds = getAdjacentClipBounds(track, clip);
    final double effectiveMin = math.min(minDuration, clip.timelineDuration);
    double effectiveMax = math.max(maxDuration, clip.timelineDuration);
    if (bounds.maxEndTime.isFinite) {
      final adjacentMax = math.max(
        effectiveMin,
        bounds.maxEndTime - clip.timelineStartTime,
      );
      if (adjacentMax < effectiveMax) {
        effectiveMax = adjacentMax;
      }
    }
    if (effectiveMax < effectiveMin) {
      effectiveMax = effectiveMin;
    }
    return desiredDuration.clamp(effectiveMin, effectiveMax).toDouble();
  }

  /// Clamps [desiredSpeed] to [[minSpeed], [maxSpeed]] while preventing slower
  /// playback speeds from extending [clip] past the next clip on [track].
  double clampClipSpeedForTrack(
    TimelineTrack track,
    TimelineClip clip,
    double desiredSpeed, {
    double minSpeed = 0.25,
    double maxSpeed = 2.0,
  }) {
    final bounds = getAdjacentClipBounds(track, clip);
    final double effectiveMax = math.max(maxSpeed, clip.playbackSpeed);
    double effectiveMin = math.min(minSpeed, clip.playbackSpeed);
    if (bounds.maxEndTime.isFinite && clip.sourceDuration > 0) {
      final maxTimelineDuration = bounds.maxEndTime - clip.timelineStartTime;
      if (maxTimelineDuration > 0) {
        final speedFloor = clip.sourceDuration / maxTimelineDuration;
        if (speedFloor > effectiveMin) {
          effectiveMin = speedFloor;
        }
      } else {
        effectiveMin = clip.playbackSpeed;
      }
    }
    if (effectiveMin > effectiveMax) {
      effectiveMin = effectiveMax;
    }
    double clamped = desiredSpeed.clamp(effectiveMin, effectiveMax).toDouble();
    if (bounds.maxEndTime.isFinite &&
        clamped > 0 &&
        clip.timelineStartTime + (clip.sourceDuration / clamped) >
            bounds.maxEndTime) {
      final bumped = clamped * (1.0 + 1e-12);
      if (bumped <= effectiveMax) {
        clamped = bumped;
      }
    }
    return clamped;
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
    dirtyNotifier.dispose();
    hasValidViewportNotifier.dispose();
    snapGuideNotifier.dispose();
    playheadNotifier.dispose();
    super.dispose();
  }
}
