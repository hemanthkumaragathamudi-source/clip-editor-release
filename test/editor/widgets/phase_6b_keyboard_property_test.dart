import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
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

EditorProject _createWorkflowProject() {
  return EditorProject(
    id: 'proj-6b-kbd',
    name: 'Keyboard Workflow',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/v1.mp4',
        type: 'video',
        durationSeconds: 15.0,
        isMissing: true,
      ),
      MediaAsset(
        id: 'asset-a1',
        path: 'C:/media/a1.mp3',
        type: 'audio',
        durationSeconds: 15.0,
        isMissing: true,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 't-vid',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'c-vid',
            mediaAssetId: 'asset-v1',
            timelineStartTime: 0.0,
            sourceDuration: 6.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 't-aud',
        type: 'audio',
        clips: [
          TimelineClip(
            id: 'c-aud',
            mediaAssetId: 'asset-a1',
            timelineStartTime: 0.0,
            sourceDuration: 6.0,
          ),
        ],
      ),
      TimelineTrack(
        id: 't-cap',
        type: 'caption',
        clips: [
          TimelineClip(
            id: 'c-cap',
            mediaAssetId: '',
            timelineStartTime: 0.0,
            sourceDuration: 4.0,
            captionConfig: CaptionSegment(
              text: 'Initial Caption',
              startOffset: 0.0,
              duration: 4.0,
            ),
          ),
        ],
      ),
      TimelineTrack(
        id: 't-txt',
        type: 'text',
        clips: [
          TimelineClip(
            id: 'c-txt',
            mediaAssetId: '',
            timelineStartTime: 0.0,
            sourceDuration: 4.0,
            textConfig: TextOverlay(
              text: 'Initial Title',
              fontSize: 32.0,
            ),
          ),
        ],
      ),
    ],
  );
}

Future<void> _sendCtrlCombo(WidgetTester tester, LogicalKeyboardKey key, {bool shift = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  }
  await tester.sendKeyEvent(key);
  if (shift) {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  }
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B - Keyboard & Property-Edit Workflow', () {
    testWidgets('1. Backspace deletes selected clip, Ctrl+Shift+Z and Ctrl+Y redo, and text fields stay protected', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = MockMediaPlayerService();
      addTearDown(player.dispose);

      final project = _createWorkflowProject();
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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = screenState.timelineController;

      // Focus Project Name -> Backspace must NOT delete clip
      ctrl.selectClip('c-vid');
      ctrl.clearSelection();
      await tester.pumpAndSettle();

      final projectNameField = find.widgetWithText(TextField, 'Keyboard Workflow');
      await tester.tap(projectNameField);
      await tester.pumpAndSettle();

      ctrl.selectClip('c-txt');
      await tester.pumpAndSettle();
      final overlayField = find.descendant(
        of: find.byType(PropertiesPanel),
        matching: find.byType(TextField),
      );
      await tester.tap(overlayField);
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(project.tracks[3].clips.length, equals(1));

      // Exit text field via Escape (commits text edit & restores editor focus while preserving selection)
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect((screenState.editorFocusNode as FocusNode).hasFocus, isTrue);
      expect(ctrl.isClipSelected('c-txt'), isTrue);

      // Now Backspace deletes selected clip
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(project.tracks[3].clips, isEmpty);

      // Ctrl+Z undoes deletion; Ctrl+Shift+Z redoes deletion; Ctrl+Z + Ctrl+Y also redo
      await _sendCtrlCombo(tester, LogicalKeyboardKey.keyZ);
      expect(project.tracks[3].clips.length, equals(1));

      await _sendCtrlCombo(tester, LogicalKeyboardKey.keyZ, shift: true);
      expect(project.tracks[3].clips, isEmpty);

      await _sendCtrlCombo(tester, LogicalKeyboardKey.keyZ);
      expect(project.tracks[3].clips.length, equals(1));

      await _sendCtrlCombo(tester, LogicalKeyboardKey.keyY);
      expect(project.tracks[3].clips, isEmpty);
    });

    testWidgets('2. Escape and Enter in PropertiesPanel controls commit edits and restore editor focus for Space playback', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = MockMediaPlayerService();
      addTearDown(player.dispose);

      final project = _createWorkflowProject();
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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = screenState.timelineController;
      final FocusNode editorFocusNode = screenState.editorFocusNode;
      final dynamic playbackCtrl = screenState.playbackController;

      // A) Project Name Enter commits trimmed name and restores editor focus
      final nameField = find.widgetWithText(TextField, 'Keyboard Workflow');
      await tester.tap(nameField);
      await tester.enterText(nameField, 'Renamed Studio');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(project.name, equals('Renamed Studio'));
      expect(editorFocusNode.hasFocus, isTrue);
      expect(playbackCtrl.isPlaying, isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playbackCtrl.isPlaying, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playbackCtrl.isPlaying, isFalse);

      // B) Text Overlay Escape commits edit, keeps clip selected, and restores editor focus
      ctrl.selectClip('c-txt');
      await tester.pumpAndSettle();
      final textOverlayField = find.descendant(
        of: find.byType(PropertiesPanel),
        matching: find.byType(TextField),
      );
      await tester.tap(textOverlayField);
      await tester.enterText(textOverlayField, 'Updated Headline');
      await tester.pump();
      expect(ctrl.isEditingProperties, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(ctrl.isEditingProperties, isFalse);
      expect(ctrl.getSelectedClip()?.textConfig?.text, equals('Updated Headline'));
      expect(ctrl.isClipSelected('c-txt'), isTrue);
      expect(editorFocusNode.hasFocus, isTrue);

      // C) Dropdown interaction restores editor focus so Space toggles playback instead of reopening dropdown
      await tester.tap(find.text('Arial'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Roboto').last);
      await tester.pumpAndSettle();

      expect(ctrl.getSelectedClip()?.textConfig?.fontFamily, equals('Roboto'));
      expect(editorFocusNode.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playbackCtrl.isPlaying, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playbackCtrl.isPlaying, isFalse);

      // D) Audio Mute SwitchListTile restores editor focus so Space toggles playback instead of flipping Mute
      ctrl.selectClip('c-aud');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();

      expect(ctrl.getSelectedClip()?.isMuted, isTrue);
      expect(editorFocusNode.hasFocus, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playbackCtrl.isPlaying, isTrue);
      expect(ctrl.getSelectedClip()?.isMuted, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
    });

    testWidgets('3. Slider keyboard coalescing commits on Enter/Escape/blur and Reset-to-default is undoable and marks dirty', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = MockMediaPlayerService();
      addTearDown(player.dispose);

      final project = _createWorkflowProject();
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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = screenState.timelineController;
      final FocusNode editorFocusNode = screenState.editorFocusNode;

      ctrl.selectClip('c-vid');
      await tester.pumpAndSettle();

      expect(ctrl.hasUnsavedChanges, isFalse);
      // At default opacity 1.0, reset icon is hidden
      expect(find.byKey(const ValueKey('reset_property_Opacity')), findsNothing);

      // Focus Opacity slider (index 4: PosX, PosY, Scale, Rotation, Opacity) and nudge with ArrowLeft
      final opacitySlider = find.byType(Slider).at(4);
      final sliderTarget = find.descendant(
        of: opacitySlider,
        matching: find.byType(CompositedTransformTarget),
      );
      Focus.of(tester.element(sliderTarget)).requestFocus();
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();

      expect(ctrl.getSelectedClip()!.opacity, lessThan(1.0));
      expect(ctrl.isEditingProperties, isTrue);
      expect(ctrl.hasUnsavedChanges, isTrue);
      expect(find.byKey(const ValueKey('reset_property_Opacity')), findsOneWidget);

      // Pressing Enter commits coalesced keyboard slider edit and restores editor focus
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(ctrl.isEditingProperties, isFalse);
      expect(ctrl.canUndo, isTrue);
      expect(editorFocusNode.hasFocus, isTrue);

      final adjustedOpacity = ctrl.getSelectedClip()!.opacity;

      // Mark clean save point, then tap Reset Opacity -> restores 1.0, marks dirty, and can Undo
      ctrl.markProjectSaved();
      await tester.pumpAndSettle();
      expect(ctrl.hasUnsavedChanges, isFalse);

      await tester.tap(find.byKey(const ValueKey('reset_property_Opacity')));
      await tester.pumpAndSettle();

      expect(ctrl.getSelectedClip()!.opacity, equals(1.0));
      expect(ctrl.hasUnsavedChanges, isTrue);
      expect(find.byKey(const ValueKey('reset_property_Opacity')), findsNothing);
      expect(editorFocusNode.hasFocus, isTrue);

      await _sendCtrlCombo(tester, LogicalKeyboardKey.keyZ);
      expect(ctrl.getSelectedClip()!.opacity, closeTo(adjustedOpacity, 1e-6));
      expect(ctrl.hasUnsavedChanges, isFalse);
    });

    testWidgets('4. Caption Duration slider preserves latest edited caption text instead of stale config', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = MockMediaPlayerService();
      addTearDown(player.dispose);

      final project = _createWorkflowProject();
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

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = screenState.timelineController;

      ctrl.selectClip('c-cap');
      await tester.pumpAndSettle();

      final captionField = find.descendant(
        of: find.byType(PropertiesPanel),
        matching: find.byType(TextField),
      );
      await tester.tap(captionField);
      await tester.enterText(captionField, 'Fresh Subtitle');
      await tester.pump();

      // Immediately drag Duration slider (index 1 in _buildCaptionClipFields: Start Time, Duration)
      final durationSlider = find.byType(Slider).at(1);
      final gesture = await tester.startGesture(tester.getCenter(durationSlider));
      await tester.pump();
      await gesture.moveBy(const Offset(40.0, 0.0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      final updatedClip = ctrl.getSelectedClip()!;
      expect(updatedClip.captionConfig?.text, equals('Fresh Subtitle'));
      expect(updatedClip.sourceDuration, isNot(closeTo(4.0, 1e-3)));
    });
  });
}
