import '../models/timeline_command.dart';

class CommandHistory {
  final List<TimelineCommand> _undoStack = [];
  final List<TimelineCommand> _redoStack = [];

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  void execute(TimelineCommand command) {
    command.execute();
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
  }
}
