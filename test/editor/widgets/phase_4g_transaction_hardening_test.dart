import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/widgets/properties_panel.dart';

EditorProject _createPhase4gProject() {
  return EditorProject(
    id: 'proj-phase-4g',
    name: 'Phase 4G Project',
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
            scale: 1.0,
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
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 4G: Property-Edit Transaction Lifecycle Hardening', () {
    test('1. Pending property edit before track lock commits to history and preserves command ordering', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4gProject();
      controller.setProject(project);

      final track = project.tracks[0];
      final initialClip = track.clips[0];

      // Execute a preceding MoveClipCommand first
      controller.executeCommand(
        MoveClipCommand(
          track: track,
          originalClip: initialClip,
          newTimelineStartTime: 2.0,
        ),
      );
      expect(track.clips[0].timelineStartTime, equals(2.0));

      // Start a pending property edit (simulating uncommitted slider/text preview)
      controller.beginPropertyEdit(track.clips[0], sessionKey: 'slider_Opacity');
      controller.previewClipProperties(
        track.clips[0].copyWith(opacity: 0.4),
        sessionKey: 'slider_Opacity',
      );
      expect(controller.isEditingProperties, isTrue);
      expect(track.clips[0].opacity, equals(0.4));

      // Lock the track while the property edit is still pending
      controller.toggleTrackLock(track);

      // Pending transaction must be finalized (not dropped) and track locked
      expect(track.isLocked, isTrue);
      expect(controller.isEditingProperties, isFalse);
      expect(track.clips[0].opacity, equals(0.4));
      expect(controller.history.canUndo, isTrue);

      // Locked track still prevents any new property edits
      controller.updateClipProperties(track.clips[0].copyWith(opacity: 0.1));
      controller.previewClipProperties(
        track.clips[0].copyWith(opacity: 0.1),
        sessionKey: 'slider_Opacity',
      );
      expect(track.clips[0].opacity, equals(0.4));

      // Verify exact Undo/Redo ordering: Undo 1 reverts opacity (0.4 -> 1.0), Undo 2 reverts move (2.0 -> 0.0)
      controller.toggleTrackLock(track);
      expect(track.isLocked, isFalse);

      controller.undo();
      expect(track.clips[0].opacity, equals(1.0));
      expect(track.clips[0].timelineStartTime, equals(2.0));

      controller.undo();
      expect(track.clips[0].timelineStartTime, equals(0.0));
      expect(controller.history.canUndo, isFalse);

      // Redo 1 restores move (2.0), Redo 2 restores committed opacity (0.4)
      controller.redo();
      expect(track.clips[0].timelineStartTime, equals(2.0));
      expect(track.clips[0].opacity, equals(1.0));

      controller.redo();
      expect(track.clips[0].opacity, equals(0.4));
    });

    testWidgets('2. Keyboard slider adjustment coalesces edits, commits on focus loss, and supports Undo/Redo', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4gProject();
      controller.setProject(project);
      controller.selectClip('v-clip-1');

      final FocusNode outsideFocus = FocusNode(debugLabel: 'OutsideFocus');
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

      // Sliders in _buildVideoClipFields: PosX (0), PosY (1), Scale (2), Rotation (3), Opacity (4)
      final opacitySlider = find.byType(Slider).at(4);
      final sliderTarget = find.descendant(
        of: opacitySlider,
        matching: find.byType(CompositedTransformTarget),
      );
      expect(sliderTarget, findsOneWidget);
      Focus.of(tester.element(sliderTarget)).requestFocus();
      await tester.pumpAndSettle();

      // Adjust Opacity downward using keyboard ArrowLeft 3 times
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();

      final midOpacity = controller.getSelectedClip()!.opacity;
      expect(midOpacity, lessThan(1.0));
      // Still pending inside coalesced session until focus leaves
      expect(controller.isEditingProperties, isTrue);
      expect(controller.history.canUndo, isFalse);

      // Move focus away from the slider -> must finalize the pending edit
      outsideFocus.requestFocus();
      await tester.pumpAndSettle();

      expect(controller.isEditingProperties, isFalse);
      expect(controller.history.canUndo, isTrue);

      // Single Undo restores original 1.0 opacity
      controller.undo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.opacity, equals(1.0));
      expect(controller.history.canUndo, isFalse);

      // Single Redo restores final keyboard-adjusted value
      controller.redo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.opacity, closeTo(midOpacity, 0.0001));
    });

    testWidgets('3. Switching between two property controls on the same clip commits separately', (tester) async {
      await tester.binding.setSurfaceSize(const Size(500, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4gProject();
      controller.setProject(project);
      controller.selectClip('txt-clip-1');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PropertiesPanel(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Edit text content without explicit blur
      final textField = find.byType(TextField);
      await tester.tap(textField);
      await tester.pumpAndSettle();
      await tester.enterText(textField, 'Updated Headline');
      await tester.pump();
      expect(controller.history.canUndo, isFalse);

      // 2. Immediately drag Font Size slider (index 0 in _buildTextClipFields) on the same clip
      final fontSizeSlider = find.byType(Slider).first;
      final gesture = await tester.startGesture(tester.getCenter(fontSizeSlider));
      await tester.pump();
      await gesture.moveBy(const Offset(40.0, 0.0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      final newFontSize = controller.getSelectedClip()!.textConfig!.fontSize;
      expect(newFontSize, isNot(equals(24.0)));
      expect(controller.getSelectedClip()!.textConfig!.text, equals('Updated Headline'));
      expect(controller.isEditingProperties, isFalse);

      // Undo 1: reverts ONLY Font Size back to 24.0, preserving 'Updated Headline'
      controller.undo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.textConfig!.fontSize, equals(24.0));
      expect(controller.getSelectedClip()!.textConfig!.text, equals('Updated Headline'));

      // Undo 2: reverts text content back to 'Initial'
      controller.undo();
      await tester.pumpAndSettle();
      expect(controller.getSelectedClip()!.textConfig!.text, equals('Initial'));
      expect(controller.history.canUndo, isFalse);
    });

    testWidgets('4. No-op keyboard slider edit returning to original value creates no history entry', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4gProject();
      controller.setProject(project);
      controller.selectClip('v-clip-1');

      final FocusNode outsideFocus = FocusNode(debugLabel: 'OutsideFocusNoOp');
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

      final opacitySlider = find.byType(Slider).at(4);
      final sliderTarget = find.descendant(
        of: opacitySlider,
        matching: find.byType(CompositedTransformTarget),
      );
      Focus.of(tester.element(sliderTarget)).requestFocus();
      await tester.pumpAndSettle();

      // Adjust left once, then right once back to exact 1.0
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(controller.getSelectedClip()!.opacity, lessThan(1.0));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(controller.getSelectedClip()!.opacity, closeTo(1.0, 0.0001));

      // Lose focus -> must close session without adding a no-op undo step
      outsideFocus.requestFocus();
      await tester.pumpAndSettle();

      expect(controller.isEditingProperties, isFalse);
      expect(controller.history.canUndo, isFalse);
    });

    testWidgets('5. Pointer slider drag continues to coalesce into a single undo entry', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final controller = TimelineController();
      addTearDown(controller.dispose);
      final project = _createPhase4gProject();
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

      final opacitySlider = find.byType(Slider).at(4);
      final gesture = await tester.startGesture(
        tester.getTopRight(opacitySlider) + const Offset(-10.0, 12.0),
      );
      await tester.pump();
      await gesture.moveBy(const Offset(-25.0, 0.0));
      await tester.pump();
      await gesture.moveBy(const Offset(-25.0, 0.0));
      await tester.pump();
      expect(controller.history.canUndo, isFalse);

      await gesture.up();
      await tester.pumpAndSettle();

      final finalValue = controller.getSelectedClip()!.opacity;
      expect(finalValue, lessThan(1.0));
      expect(controller.isEditingProperties, isFalse);
      expect(controller.history.canUndo, isTrue);

      controller.undo();
      expect(controller.getSelectedClip()!.opacity, equals(1.0));
      expect(controller.history.canUndo, isFalse);

      controller.redo();
      expect(controller.getSelectedClip()!.opacity, closeTo(finalValue, 0.0001));
    });
  });
}
