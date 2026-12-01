import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/widgets/properties_panel.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class _FakeBackendService extends BackendService {
  @override
  Future<void> initBackend({
    int defaultExternalPort = 8000,
    bool checkExisting = true,
    String? baseDirectory,
    String? pythonExecutablePath,
    bool rethrowOnError = false,
    ProcessStarter? processStarter,
    http.Client? httpClient,
  }) async {}

  @override
  Future<void> stopBackend() async {}

  @override
  bool get isHealthy => true;
}

EditorProject _createPhase4fProject() {
  return EditorProject(
    id: 'proj-phase-4f',
    name: 'Phase 4F Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/v1.mp4',
        type: 'video',
        durationSeconds: 20.0,
        isMissing: true,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 'track-v1',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'v-clip-1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceStartTime: 0.0,
            sourceDuration: 6.0,
            opacity: 1.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 'track-txt',
        type: 'text',
        clips: [
          TimelineClip(
            id: 'txt-clip-1',
            mediaAssetId: '',
            timelineStartTime: 1.0,
            sourceStartTime: 0.0,
            sourceDuration: 4.0,
            textConfig: TextOverlay(
              text: 'Initial',
              fontSize: 24.0,
            ),
          ),
        ],
      ),
      TimelineTrack(
        id: 'track-cap',
        type: 'caption',
        clips: [
          TimelineClip(
            id: 'cap-clip-1',
            mediaAssetId: '',
            timelineStartTime: 0.0,
            sourceStartTime: 0.0,
            sourceDuration: 3.0,
            captionConfig: CaptionSegment(
              text: 'Hello',
              startOffset: 0.0,
              duration: 3.0,
            ),
          ),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4F: Focus-Safe Keyboard Shortcuts', () {
    testWidgets('1. Undo/Redo, Split, Duplicate, Home/End, Delete, SelectAll do not execute while a TextField has focus', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = MockMediaPlayerService();
      addTearDown(player.dispose);

      final project = _createPhase4fProject();
      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: player,
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = state.timelineController;

      // Seed one timeline command in history so Undo is possible, and park playhead in clip
      ctrl.selectClip('v-clip-1');
      ctrl.setPlayheadPosition(3.0);
      ctrl.executeCommand(
        MoveClipCommand(
          track: project.tracks[0],
          originalClip: project.tracks[0].clips[0],
          newTimelineStartTime: 1.0,
        ),
      );
      ctrl.setPlayheadPosition(3.0);
      expect(project.tracks[0].clips[0].timelineStartTime, equals(1.0));
      expect(ctrl.history.canUndo, isTrue);

      // Select text clip so Text Overlay TextField appears, and focus it
      ctrl.selectClip('txt-clip-1');
      await tester.pumpAndSettle();

      // Locate the Text Overlay TextField inside PropertiesPanel (not Project Name)
      final textFieldFinder = find.descendant(
        of: find.byType(PropertiesPanel),
        matching: find.byType(TextField),
      );
      expect(textFieldFinder, findsOneWidget);
      await tester.tap(textFieldFinder);
      await tester.pumpAndSettle();

      // Send Ctrl+Z while text field is focused -> must NOT undo timeline MoveClipCommand
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(project.tracks[0].clips[0].timelineStartTime, equals(1.0));

      // Send Ctrl+B and S -> must NOT split clip
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.pumpAndSettle();
      expect(project.tracks[1].clips.length, equals(1));

      // Send Ctrl+D -> must NOT duplicate clip
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(project.tracks[1].clips.length, equals(1));

      // Send Delete -> must NOT delete selected clip
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pumpAndSettle();
      expect(project.tracks[1].clips.length, equals(1));

      // Send Home / End -> must NOT seek timeline playhead away from 3.0s
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(ctrl.playheadPosition, equals(3.0));

      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      expect(ctrl.playheadPosition, equals(3.0));

      // Send Ctrl+A -> must select text inside TextField, NOT selectAllClips on timeline
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ctrl.selectedClipIds, equals({'txt-clip-1'}));

      final editableState = tester.state<EditableTextState>(find.descendant(
        of: textFieldFinder,
        matching: find.byType(EditableText),
      ));
      expect(editableState.textEditingValue.selection.baseOffset, equals(0));
      expect(
        editableState.textEditingValue.selection.extentOffset,
        equals(editableState.textEditingValue.text.length),
      );
      expect(editableState.textEditingValue.text.length, greaterThan(0));
    });

    testWidgets('2. Normal timeline shortcuts work cleanly when editor has focus', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = MockMediaPlayerService();
      addTearDown(player.dispose);

      final project = _createPhase4fProject();
      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: player,
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = state.timelineController;

      // Ensure focus is on editor root
      (state.editorFocusNode as FocusNode).requestFocus();
      await tester.pumpAndSettle();

      ctrl.selectClip('v-clip-1');
      ctrl.setPlayheadPosition(3.0);

      // Ctrl+B splits v-clip-1 at 3.0s
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(project.tracks[0].clips.length, equals(2));

      // Ctrl+Z undoes split
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(project.tracks[0].clips.length, equals(1));

      // Ctrl+Y redoes split
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(project.tracks[0].clips.length, equals(2));

      // Re-select split clip and duplicate with Ctrl+D
      ctrl.selectClip(project.tracks[0].clips[1].id);
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(project.tracks[0].clips.length, equals(3));

      // Home seeks playhead to 0.0
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(ctrl.playheadPosition, equals(0.0));

      // Ctrl+A selects all unlocked clips, Escape clears selection
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ctrl.selectedClipCount, equals(5)); // 3 video + 1 text + 1 caption

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(ctrl.selectedClipCount, equals(0));
    });
  });

  group('Phase 4F: Coalesced Property-Edit Undo', () {
    testWidgets('3. Continuous slider adjustment creates one logical undo step and supports Undo/Redo', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4fProject();
      controller.setProject(project);
      controller.selectClip('v-clip-1');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PropertiesPanel(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Sliders in _buildVideoClipFields: PosX (0), PosY (1), Scale (2), Rotation (3), Opacity (4)
      final opacitySlider = find.byType(Slider).at(4);
      final sliderCenter = tester.getCenter(opacitySlider);

      // Drag opacity slider in several increments (initially at 1.0 on right edge)
      final gesture = await tester.startGesture(
        tester.getTopRight(opacitySlider) + const Offset(-10.0, 12.0),
      );
      await tester.pump();
      await gesture.moveBy(const Offset(-30.0, 0.0));
      await tester.pump();
      await gesture.moveBy(const Offset(-30.0, 0.0));
      await tester.pump();
      await gesture.moveBy(const Offset(-30.0, 0.0));
      await tester.pump();

      // While dragging: live preview updated, but undo history not yet flooded
      final midValue = controller.getSelectedClip()!.opacity;
      expect(midValue, lessThan(1.0));
      expect(controller.history.canUndo, isFalse);

      // Release slider -> commits single logical edit
      await gesture.up();
      await tester.pumpAndSettle();

      final finalValue = controller.getSelectedClip()!.opacity;
      expect(finalValue, lessThan(1.0));
      expect(controller.history.canUndo, isTrue);

      // Single Undo restores exact pre-drag 1.0 value and exhausts undo stack
      controller.undo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.opacity, equals(1.0));
      expect(controller.history.canUndo, isFalse);

      // Single Redo restores final committed value
      controller.redo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.opacity, closeTo(finalValue, 0.0001));
      expect(sliderCenter, isNotNull);
    });

    testWidgets('4. Text field editing is coalesced into one undo step on blur and syncs text on Undo/Redo', (tester) async {
      await tester.binding.setSurfaceSize(const Size(500, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4fProject();
      controller.setProject(project);
      controller.selectClip('txt-clip-1');

      final FocusNode outsideFocus = FocusNode();
      addTearDown(outsideFocus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                Focus(
                  focusNode: outsideFocus,
                  child: const SizedBox(height: 20, width: 100),
                ),
                Expanded(child: PropertiesPanel(controller: controller)),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final textField = find.byType(TextField);
      expect(textField, findsOneWidget);
      await tester.tap(textField);
      await tester.pumpAndSettle();

      // Simulate incremental typing across multiple edits
      await tester.enterText(textField, 'Ini');
      await tester.pump();
      await tester.enterText(textField, 'Final');
      await tester.pump();
      await tester.enterText(textField, 'Final Headline');
      await tester.pump();

      // Live model updated, zero commands pushed before completion/blur
      expect(controller.getSelectedClip()!.textConfig!.text, equals('Final Headline'));
      expect(controller.history.canUndo, isFalse);

      // Lose focus -> commits single UpdateClipCommand
      outsideFocus.requestFocus();
      await tester.pumpAndSettle();

      expect(controller.history.canUndo, isTrue);

      // Single Undo restores 'Initial' in both model and TextField
      controller.undo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.textConfig!.text, equals('Initial'));
      expect(find.widgetWithText(TextField, 'Initial'), findsOneWidget);
      expect(controller.history.canUndo, isFalse);

      // Single Redo restores 'Final Headline' in both model and TextField
      controller.redo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.textConfig!.text, equals('Final Headline'));
      expect(find.widgetWithText(TextField, 'Final Headline'), findsOneWidget);
    });

    testWidgets('5. Switching selection or running unrelated command commits pending property edit independently', (tester) async {
      await tester.binding.setSurfaceSize(const Size(500, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4fProject();
      controller.setProject(project);
      controller.selectClip('cap-clip-1');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PropertiesPanel(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Edit caption text without explicit blur
      final captionField = find.widgetWithText(TextField, 'Hello');
      await tester.tap(captionField);
      await tester.pumpAndSettle();
      await tester.enterText(captionField, 'Hello Updated');
      await tester.pump();

      // Perform an unrelated timeline move on v-clip-1 -> must auto-commit caption edit first
      controller.selectClip('v-clip-1');
      await tester.pumpAndSettle();
      controller.executeCommand(
        MoveClipCommand(
          track: project.tracks[0],
          originalClip: project.tracks[0].clips[0],
          newTimelineStartTime: 2.5,
        ),
      );

      expect(project.tracks[0].clips[0].timelineStartTime, equals(2.5));
      expect(project.tracks[2].clips[0].captionConfig!.text, equals('Hello Updated'));

      // Undo 1: reverts move only
      controller.undo();
      expect(project.tracks[0].clips[0].timelineStartTime, equals(0.0));
      expect(project.tracks[2].clips[0].captionConfig!.text, equals('Hello Updated'));

      // Undo 2: reverts coalesced caption text edit in one step
      controller.undo();
      expect(project.tracks[2].clips[0].captionConfig!.text, equals('Hello'));
    });

    test('6. cancelPropertyEdit reverts preview cleanly without adding undo history', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4fProject();
      controller.setProject(project);

      final clip = project.tracks[0].clips[0];
      controller.beginPropertyEdit(clip, sessionKey: 'slider_Opacity');
      controller.previewClipProperties(clip.copyWith(opacity: 0.2), sessionKey: 'slider_Opacity');
      expect(project.tracks[0].clips[0].opacity, equals(0.2));
      expect(controller.isEditingProperties, isTrue);

      controller.cancelPropertyEdit();
      expect(project.tracks[0].clips[0].opacity, equals(1.0));
      expect(controller.isEditingProperties, isFalse);
      expect(controller.history.canUndo, isFalse);
    });
  });
}
