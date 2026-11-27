import 'package:uuid/uuid.dart';
import 'project_models.dart';

abstract class TimelineCommand {
  void execute();
  void undo();
}

/// Exception thrown when a [CompositeCommand] fails to execute and roll back cleanly.
class CompositeCommandRollbackException implements Exception {
  final Object originalError;
  final StackTrace originalStackTrace;
  final Object rollbackError;
  final StackTrace rollbackStackTrace;

  CompositeCommandRollbackException({
    required this.originalError,
    required this.originalStackTrace,
    required this.rollbackError,
    required this.rollbackStackTrace,
  });

  @override
  String toString() =>
      'CompositeCommandRollbackException: Rollback failed ($rollbackError) following original error: $originalError';
}

/// Composite command that bundles multiple atomic commands into a single undoable transaction.
/// If any child command throws during [execute], all successfully executed preceding children
/// are rolled back in reverse order, and the original error is rethrown.
class CompositeCommand extends TimelineCommand {
  final List<TimelineCommand> commands;
  final String description;

  CompositeCommand(this.commands, {this.description = ''});

  @override
  void execute() {
    final executed = <TimelineCommand>[];
    for (int i = 0; i < commands.length; i++) {
      final cmd = commands[i];
      try {
        cmd.execute();
        executed.add(cmd);
      } catch (e, stack) {
        // Attempt reverse-order rollback on already successfully executed commands
        try {
          for (final rollbackCmd in executed.reversed) {
            rollbackCmd.undo();
          }
        } catch (rollbackError, rollbackStack) {
          throw CompositeCommandRollbackException(
            originalError: e,
            originalStackTrace: stack,
            rollbackError: rollbackError,
            rollbackStackTrace: rollbackStack,
          );
        }
        rethrow;
      }
    }
  }

  @override
  void undo() {
    // Undo in reverse order of execution to preserve relational integrity
    for (final cmd in commands.reversed) {
      cmd.undo();
    }
  }
}

class TrimClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip originalClip;
  final TimelineClip newClip;

  TrimClipCommand({
    required this.track,
    required this.originalClip,
    required this.newClip,
  });

  @override
  void execute() {
    final index = track.clips.indexWhere((c) => c.id == originalClip.id);
    if (index != -1) {
      track.clips[index] = newClip;
    }
  }

  @override
  void undo() {
    final index = track.clips.indexWhere((c) => c.id == newClip.id);
    if (index != -1) {
      track.clips[index] = originalClip;
    }
  }
}

class SplitClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip originalClip;
  final double splitTimeInTimeline;

  late final TimelineClip _leftClip;
  late final TimelineClip _rightClip;

  TimelineClip get leftClip => _leftClip;
  TimelineClip get rightClip => _rightClip;

  SplitClipCommand({
    required this.track,
    required this.originalClip,
    required this.splitTimeInTimeline,
  }) {
    final speed = originalClip.playbackSpeed > 0 ? originalClip.playbackSpeed : 1.0;
    // Calculate the point of split in the source media factoring in playbackSpeed:
    // sourceOffset = timelineOffset * playbackSpeed
    final double timelineOffset = splitTimeInTimeline - originalClip.timelineStartTime;
    final double sourceOffset = (timelineOffset * speed).clamp(0.0, originalClip.sourceDuration);
    final double newLeftDuration = sourceOffset;
    final double newRightDuration = originalClip.sourceDuration - sourceOffset;

    final newId = const Uuid().v4();

    _leftClip = originalClip.copyWith(sourceDuration: newLeftDuration);

    _rightClip = originalClip.copyWith(
      id: newId,
      sourceStartTime: originalClip.sourceStartTime + sourceOffset,
      sourceDuration: newRightDuration,
      timelineStartTime: splitTimeInTimeline,
    );
  }

  @override
  void execute() {
    final index = track.clips.indexWhere((c) => c.id == originalClip.id);
    if (index != -1) {
      track.clips.removeAt(index);
      track.clips.insert(index, _leftClip);
      track.clips.insert(index + 1, _rightClip);
    }
  }

  @override
  void undo() {
    // Locate the insertion index based on _leftClip if present, otherwise default to track.clips.length
    final leftIndex = track.clips.indexWhere((c) => c.id == _leftClip.id);
    final rightIndex = track.clips.indexWhere((c) => c.id == _rightClip.id);

    // Safely remove specifically _leftClip and _rightClip by unique ID,
    // guaranteeing unrelated clips on the track are never deleted even if clips were reordered.
    track.clips.removeWhere((c) => c.id == _leftClip.id);
    track.clips.removeWhere((c) => c.id == _rightClip.id);

    final targetIndex = leftIndex != -1
        ? leftIndex.clamp(0, track.clips.length)
        : (rightIndex != -1 ? rightIndex.clamp(0, track.clips.length) : track.clips.length);

    track.clips.insert(targetIndex, originalClip);
  }
}

class MoveClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip originalClip;
  final double newTimelineStartTime;

  late final TimelineClip _newClip;

  MoveClipCommand({
    required this.track,
    required this.originalClip,
    required this.newTimelineStartTime,
  }) {
    _newClip = originalClip.copyWith(timelineStartTime: newTimelineStartTime);
  }

  @override
  void execute() {
    final index = track.clips.indexWhere((c) => c.id == originalClip.id);
    if (index != -1) {
      track.clips[index] = _newClip;
    }
  }

  @override
  void undo() {
    final index = track.clips.indexWhere((c) => c.id == _newClip.id);
    if (index != -1) {
      track.clips[index] = originalClip;
    }
  }
}

class AddClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip clip;

  AddClipCommand({required this.track, required this.clip});

  @override
  void execute() {
    track.clips.add(clip);
  }

  @override
  void undo() {
    track.clips.removeWhere((c) => c.id == clip.id);
  }
}

class DeleteClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip clip;
  int _deletedIndex = -1;

  DeleteClipCommand({required this.track, required this.clip});

  @override
  void execute() {
    _deletedIndex = track.clips.indexWhere((c) => c.id == clip.id);
    if (_deletedIndex != -1) {
      track.clips.removeAt(_deletedIndex);
    }
  }

  @override
  void undo() {
    if (_deletedIndex != -1 && _deletedIndex <= track.clips.length) {
      track.clips.insert(_deletedIndex, clip);
    } else {
      track.clips.add(clip);
    }
  }
}

class DuplicateClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip originalClip;
  late final TimelineClip _duplicatedClip;
  int _insertedIndex = -1;

  TimelineClip get duplicatedClip => _duplicatedClip;

  DuplicateClipCommand({required this.track, required this.originalClip}) {
    // Duplicate next to original
    _duplicatedClip = originalClip.copyWith(
      id: const Uuid().v4(),
      timelineStartTime:
          originalClip.timelineStartTime + originalClip.timelineDuration,
    );
  }

  @override
  void execute() {
    final originalIndex = track.clips.indexWhere(
      (c) => c.id == originalClip.id,
    );
    if (originalIndex != -1) {
      _insertedIndex = originalIndex + 1;
      track.clips.insert(_insertedIndex, _duplicatedClip);
    } else {
      _insertedIndex = track.clips.length;
      track.clips.add(_duplicatedClip);
    }
  }

  @override
  void undo() {
    if (_insertedIndex != -1) {
      track.clips.removeAt(_insertedIndex);
    }
  }
}

class UpdateClipCommand extends TimelineCommand {
  final TimelineTrack track;
  final TimelineClip originalClip;
  final TimelineClip updatedClip;

  UpdateClipCommand({
    required this.track,
    required this.originalClip,
    required this.updatedClip,
  });

  @override
  void execute() {
    final index = track.clips.indexWhere((c) => c.id == originalClip.id);
    if (index != -1) {
      track.clips[index] = updatedClip;
    }
  }

  @override
  void undo() {
    final index = track.clips.indexWhere((c) => c.id == updatedClip.id);
    if (index != -1) {
      track.clips[index] = originalClip;
    }
  }
}

class MoveClipCrossTrackCommand extends TimelineCommand {
  final TimelineTrack sourceTrack;
  final TimelineTrack targetTrack;
  final TimelineClip originalClip;
  final TimelineClip newClip;
  int _originalIndex = -1;

  MoveClipCrossTrackCommand({
    required this.sourceTrack,
    required this.targetTrack,
    required this.originalClip,
    required this.newClip,
  });

  @override
  void execute() {
    _originalIndex =
        sourceTrack.clips.indexWhere((c) => c.id == originalClip.id);
    if (_originalIndex != -1) {
      sourceTrack.clips.removeAt(_originalIndex);
    }
    targetTrack.clips.add(newClip);
  }

  @override
  void undo() {
    targetTrack.clips.removeWhere((c) => c.id == newClip.id);
    if (_originalIndex != -1 && _originalIndex <= sourceTrack.clips.length) {
      sourceTrack.clips.insert(_originalIndex, originalClip);
    } else {
      sourceTrack.clips.add(originalClip);
    }
  }
}

class AddClipsBatchCommand extends TimelineCommand {
  final TimelineTrack track;
  final List<TimelineClip> clips;

  AddClipsBatchCommand({required this.track, required this.clips});

  @override
  void execute() {
    track.clips.addAll(clips);
  }

  @override
  void undo() {
    final clipIds = clips.map((c) => c.id).toSet();
    track.clips.removeWhere((c) => clipIds.contains(c.id));
  }
}

/// Command to add a track to the project.
class AddTrackCommand extends TimelineCommand {
  final EditorProject project;
  final TimelineTrack track;
  final int? index;

  AddTrackCommand({
    required this.project,
    required this.track,
    this.index,
  });

  @override
  void execute() {
    if (index != null && index! >= 0 && index! <= project.tracks.length) {
      project.tracks.insert(index!, track);
    } else {
      project.tracks.add(track);
    }
  }

  @override
  void undo() {
    project.tracks.removeWhere((t) => t.id == track.id);
  }
}

/// Command to delete a track from the project.
class DeleteTrackCommand extends TimelineCommand {
  final EditorProject project;
  final TimelineTrack track;
  late final int originalIndex;

  DeleteTrackCommand({
    required this.project,
    required this.track,
  }) {
    originalIndex = project.tracks.indexOf(track);
  }

  @override
  void execute() {
    project.tracks.remove(track);
  }

  @override
  void undo() {
    if (originalIndex >= 0 && originalIndex <= project.tracks.length) {
      project.tracks.insert(originalIndex, track);
    } else {
      project.tracks.add(track);
    }
  }
}

/// Command to reorder tracks in the project.
class ReorderTrackCommand extends TimelineCommand {
  final EditorProject project;
  final int oldIndex;
  final int newIndex;

  ReorderTrackCommand({
    required this.project,
    required this.oldIndex,
    required this.newIndex,
  });

  @override
  void execute() {
    if (oldIndex < 0 || oldIndex >= project.tracks.length) return;
    final clampedNewIndex = newIndex.clamp(0, project.tracks.length - 1);
    final track = project.tracks.removeAt(oldIndex);
    project.tracks.insert(clampedNewIndex, track);
  }

  @override
  void undo() {
    final clampedNewIndex = newIndex.clamp(0, project.tracks.length - 1);
    if (clampedNewIndex < 0 || clampedNewIndex >= project.tracks.length) return;
    final track = project.tracks.removeAt(clampedNewIndex);
    final clampedOldIndex = oldIndex.clamp(0, project.tracks.length);
    project.tracks.insert(clampedOldIndex, track);
  }
}
