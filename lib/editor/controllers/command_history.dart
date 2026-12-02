import '../models/timeline_command.dart';

class CommandHistory {
  final List<TimelineCommand> _undoStack = [];
  final List<TimelineCommand> _redoStack = [];
  int _savedUndoDepth = 0;
  bool _savePointInvalidated = false;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  /// Whether the history is currently at the last saved revision and reachable
  /// via unbranched Undo/Redo transitions.
  bool get isAtSavePoint =>
      !_savePointInvalidated && _undoStack.length == _savedUndoDepth;

  /// Marks the current stack depth as the clean save point.
  void markSaved() {
    _savedUndoDepth = _undoStack.length;
    _savePointInvalidated = false;
  }

  void execute(TimelineCommand command) {
    command.execute();
    if (_undoStack.length < _savedUndoDepth) {
      // Branching after undoing past the save point makes the saved state unreachable.
      _savePointInvalidated = true;
    }
    _undoStack.add(command);
    _redoStack.clear(); // Clear redo stack on new action
  }

  void undo() {
    if (canUndo) {
      final command = _undoStack.removeLast();
      command.undo();
      _redoStack.add(command);
    }
  }

  void redo() {
    if (canRedo) {
      final command = _redoStack.removeLast();
      command.execute();
      _undoStack.add(command);
    }
  }

  void clear() {
    _undoStack.clear();
    _redoStack.clear();
    _savedUndoDepth = 0;
    _savePointInvalidated = false;
  }
}
