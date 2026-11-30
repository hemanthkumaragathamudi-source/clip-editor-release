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
  final Set<String> _selectedClipIds = <String>{};
  String? _primarySelectedClipId;
  String? _anchorClipId;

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

  void setProject(EditorProject project) {
    _project = project;
    history.clear();
    _zoomLevel = 1.0;
    _scrollOffset = 0.0;
    _playheadPosition = 0.0;
    playheadNotifier.value = 0.0;
    _selectedClipIds.clear();
    _primarySelectedClipId = null;
    _anchorClipId = null;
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
    if (history.canUndo) {
      history.undo();
      _reconcileSelection();
      notifyListeners();
    }
  }

  void redo() {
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

  void splitSelectedClipAtPlayhead() {
    TimelineClip? targetClip = getSelectedClip();
    TimelineTrack? targetTrack = getTrackForSelectedClip();

    if (targetClip == null || targetTrack == null) {
      // Fallback: If no clip is currently selected, find the topmost eligible clip under the playhead.
      if (_project != null) {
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
    }

    if (targetClip != null && targetTrack != null && !targetTrack.isLocked) {
      final speed = targetClip.playbackSpeed > 0 ? targetClip.playbackSpeed : 1.0;
      final minDeltaTimeline = 0.05 / speed;
      final minSplit = targetClip.timelineStartTime + minDeltaTimeline;
      final maxSplit = targetClip.timelineStartTime + targetClip.timelineDuration - minDeltaTimeline;

      // Ensure playhead is strictly within valid clip boundaries
      if (_playheadPosition >= minSplit && _playheadPosition <= maxSplit) {
        final command = SplitClipCommand(
          track: targetTrack,
          originalClip: targetClip,
          splitTimeInTimeline: _playheadPosition,
        );
        executeCommand(command);

        // Preserve selection continuity: select the right split clip
        selectClip(command.rightClip.id);
      }
    }
  }

  /// Deletes all currently selected clips.
  /// If multiple clips are selected, combines into a [CompositeCommand] for atomic undo/redo.
  void deleteSelectedClips() {
    if (_project == null || _selectedClipIds.isEmpty) return;

    final commands = <TimelineCommand>[];
    for (final track in _project!.tracks) {
      if (track.isLocked) continue;
      for (final clip in track.clips) {
        if (_selectedClipIds.contains(clip.id)) {
          commands.add(DeleteClipCommand(track: track, clip: clip));
        }
      }
    }

    if (commands.isEmpty) return;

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

  /// Duplicates all currently selected clips.
  /// If multiple clips are selected, combines into a [CompositeCommand] for atomic undo/redo,
  /// and updates selection to the new duplicated clips.
  void duplicateSelectedClips() {
    if (_project == null || _selectedClipIds.isEmpty) return;

    final commands = <DuplicateClipCommand>[];
    for (final track in _project!.tracks) {
      if (track.isLocked) continue;
      for (final clip in track.clips) {
        if (_selectedClipIds.contains(clip.id)) {
          commands.add(DuplicateClipCommand(track: track, originalClip: clip));
        }
      }
    }

    if (commands.isEmpty) return;

    if (commands.length == 1) {
      executeCommand(commands.first);
      selectClip(commands.first.duplicatedClip.id);
    } else {
      executeCommand(
        CompositeCommand(
          commands,
          description: 'Duplicate ${commands.length} clips',
        ),
      );
      final newIds = commands.map((c) => c.duplicatedClip.id).toList();
      _selectedClipIds.clear();
      _selectedClipIds.addAll(newIds);
      _primarySelectedClipId = newIds.last;
      _anchorClipId = newIds.first;
      notifyListeners();
    }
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
    if (_selectedClipIds.isNotEmpty || _primarySelectedClipId != null || _anchorClipId != null) {
      _selectedClipIds.clear();
      _primarySelectedClipId = null;
      _anchorClipId = null;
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

  double snapToPlayheadOrClips(double time, {double thresholdPixels = 10.0}) {
    if (_project == null || !_isSnappingEnabled) {
      _updateSnapGuide(null);
      return time;
    }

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
        if (_dragInitialClip != null && clip.id == _dragInitialClip!.id) {
          continue;
        }
        checkSnap(clip.timelineStartTime);
        checkSnap(clip.timelineStartTime + clip.timelineDuration);
      }
    }

    _updateSnapGuide(closestSnap);
    return closestSnap ?? time;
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
    snapGuideNotifier.dispose();
    playheadNotifier.dispose();
    super.dispose();
  }
}
