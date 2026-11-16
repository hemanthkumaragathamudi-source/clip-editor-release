import 'package:uuid/uuid.dart';
import 'project_models.dart';

abstract class TimelineCommand {
  void execute();
  void undo();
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
