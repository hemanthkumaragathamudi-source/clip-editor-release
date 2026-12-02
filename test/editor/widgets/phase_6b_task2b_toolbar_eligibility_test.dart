import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/theme/editor_theme.dart';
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

EditorProject _createProjectWithClip({
  double startTime = 0.0,
  double duration = 10.0,
  bool videoLocked = false,
  bool textLocked = false,
}) {
  return EditorProject(
    id: 'proj-6b-2b',
    name: 'Eligibility Test Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-v1',
        path: 'C:/media/v1.mp4',
        type: 'video',
        durationSeconds: duration,
        isMissing: true,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 't-vid',
        type: 'video',
        isLocked: videoLocked,
        clips: [
          TimelineClip(
            id: 'clip-1',
            mediaAssetId: 'asset-v1',
            timelineStartTime: startTime,
            sourceDuration: duration,
          ),
        ],
      ),
      TimelineTrack(
        id: 't-txt',
        type: 'text',
        isLocked: textLocked,
        clips: [],
      ),
      TimelineTrack(
        id: 't-cap',
        type: 'caption',
        clips: [],
      ),
    ],
  );
}

IconButton _findIconButtonByTooltip(WidgetTester tester, String tooltip) {
  return tester.widget<IconButton>(
    find.ancestor(
      of: find.byTooltip(tooltip),
      matching: find.byType(IconButton),
    ).first,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Phase 6B Task 2B - Toolbar & Transport Eligibility', () {
    testWidgets('1. Empty project disables non-applicable actions while preserving Export, Add Text, Zoom, and Snapping', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_findIconButtonByTooltip(tester, 'Undo (Ctrl+Z)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Redo (Ctrl+Y)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Duplicate (Ctrl+D)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Delete (Del)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Fit Timeline').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Previous Frame (Left Arrow)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Next Frame (Right Arrow)').onPressed, isNull);

      final playButton = _findIconButtonByTooltip(tester, 'Play/Pause (Space)');
      expect(playButton.onPressed, isNull);
      expect((playButton.icon as Icon).color, isNull);

      // Preference, zoom (at default 1.0), Add Text, Captions, and Export stay enabled
      expect(_findIconButtonByTooltip(tester, 'Zoom Out').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Zoom In').onPressed, isNotNull);
      expect(
        _findIconButtonByTooltip(tester, 'Snapping Enabled (Click to Disable)').onPressed,
        isNotNull,
      );

      final toolbarFinder = find.ancestor(
        of: find.byTooltip('Undo (Ctrl+Z)'),
        matching: find.byType(Row),
      );
      final addTextBtn = tester.widget<OutlinedButton>(
        find.descendant(
          of: toolbarFinder,
          matching: find.ancestor(
            of: find.text('Add Text'),
            matching: find.byType(OutlinedButton),
          ),
        ),
      );
      expect(addTextBtn.onPressed, isNotNull);

      final captionsMenu = tester.widget<PopupMenuButton<String>>(
        find.descendant(
          of: toolbarFinder,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      expect(captionsMenu.enabled, isTrue);

      final toolbarExportBtn = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('toolbar_export_button')),
      );
      expect(toolbarExportBtn.onPressed, isNotNull);
      final appBarExportBtn = tester.widget<ElevatedButton>(
        find.byKey(const ValueKey('export_video_button')),
      );
      expect(appBarExportBtn.onPressed, isNotNull);

      // Export remains usable even on empty project
      await tester.tap(find.byKey(const ValueKey('toolbar_export_button')));
      await tester.pumpAndSettle();
      expect(find.text('Export Timeline Video'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('2. Undo and Redo buttons track CommandHistory transitions accurately', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      expect(_findIconButtonByTooltip(tester, 'Undo (Ctrl+Z)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Redo (Ctrl+Y)').onPressed, isNull);

      // Execute edit via Add Text -> Undo becomes enabled, Redo remains disabled
      await tester.tap(find.text('Add Text'));
      await tester.pumpAndSettle();

      expect(controller.canUndo, isTrue);
      expect(controller.canRedo, isFalse);
      expect(_findIconButtonByTooltip(tester, 'Undo (Ctrl+Z)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Redo (Ctrl+Y)').onPressed, isNull);

      // Tap Undo -> Undo becomes disabled, Redo becomes enabled
      await tester.tap(find.byTooltip('Undo (Ctrl+Z)'));
      await tester.pumpAndSettle();

      expect(controller.canUndo, isFalse);
      expect(controller.canRedo, isTrue);
      expect(_findIconButtonByTooltip(tester, 'Undo (Ctrl+Z)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Redo (Ctrl+Y)').onPressed, isNotNull);

      // Tap Redo -> Undo becomes enabled again, Redo disables
      await tester.tap(find.byTooltip('Redo (Ctrl+Y)'));
      await tester.pumpAndSettle();

      expect(controller.canUndo, isTrue);
      expect(controller.canRedo, isFalse);
      expect(_findIconButtonByTooltip(tester, 'Undo (Ctrl+Z)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Redo (Ctrl+Y)').onPressed, isNull);
    });

    testWidgets('3. Selection and locked-track transitions gate Duplicate, Delete, and Split while Add Text preserves locked SnackBar', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createProjectWithClip(
        startTime: 0.0,
        duration: 10.0,
        textLocked: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;
      controller.setPlayheadPosition(5.0);
      await tester.pumpAndSettle();

      // No clip selected -> Duplicate & Delete disabled; Split enabled via unlocked fallback
      expect(_findIconButtonByTooltip(tester, 'Duplicate (Ctrl+D)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Delete (Del)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNotNull);

      // Select clip -> Duplicate & Delete enable
      controller.selectClip('clip-1');
      await tester.pumpAndSettle();
      expect(_findIconButtonByTooltip(tester, 'Duplicate (Ctrl+D)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Delete (Del)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNotNull);

      // Lock the video track even while clip-1 remains selected -> Duplicate, Delete, Split all disable
      controller.toggleTrackLock(project.tracks.first);
      await tester.pumpAndSettle();
      expect(_findIconButtonByTooltip(tester, 'Duplicate (Ctrl+D)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Delete (Del)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNull);

      // Unlock the video track -> controls re-enable cleanly
      controller.toggleTrackLock(project.tracks.first);
      await tester.pumpAndSettle();
      expect(_findIconButtonByTooltip(tester, 'Duplicate (Ctrl+D)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Delete (Del)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNotNull);

      // Add Text remains enabled on locked text track and preserves user SnackBar feedback
      await tester.tap(find.text('Add Text'));
      await tester.pumpAndSettle();
      expect(find.text('Text track is locked.'), findsOneWidget);
    });

    testWidgets('4. Split eligibility reacts immediately to playheadNotifier without extra controller notifications', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createProjectWithClip(startTime: 2.0, duration: 6.0);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      // Playhead at 0.0 (gap before clip [2.0, 8.0]) -> Split disabled
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNull);

      // Playhead too close to left clip boundary (2.02 < 2.05) -> Split disabled
      controller.setPlayheadPosition(2.02);
      await tester.pump();
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNull);

      // Playhead inside interior [2.05, 7.95] -> Split immediately enables via playheadNotifier
      controller.setPlayheadPosition(5.0);
      await tester.pump();
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNotNull);

      // Playhead too close to right boundary (7.98 > 7.95) -> Split disables
      controller.setPlayheadPosition(7.98);
      await tester.pump();
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNull);

      // Move back to 5.0 and tap Split -> splits cleanly; Split disables on new boundary 5.0
      controller.setPlayheadPosition(5.0);
      await tester.pump();
      await tester.tap(find.byTooltip('Split at Playhead (Ctrl+B)'));
      await tester.pumpAndSettle();

      expect(project.tracks.first.clips.length, equals(2));
      expect(_findIconButtonByTooltip(tester, 'Split at Playhead (Ctrl+B)').onPressed, isNull);
    });

    testWidgets('5. Zoom bounds and Fit Timeline validity track zoomLevel, duration, and viewport', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createProjectWithClip(startTime: 0.0, duration: 10.0);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      expect(_findIconButtonByTooltip(tester, 'Fit Timeline').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Zoom Out').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Zoom In').onPressed, isNotNull);

      // Zoom to minZoom -> Zoom Out disables, Zoom In remains enabled
      controller.setZoomLevel(TimelineController.minZoom);
      await tester.pumpAndSettle();
      expect(_findIconButtonByTooltip(tester, 'Zoom Out').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Zoom In').onPressed, isNotNull);

      // Zoom to maxZoom -> Zoom In disables, Zoom Out remains enabled
      controller.setZoomLevel(TimelineController.maxZoom);
      await tester.pumpAndSettle();
      expect(_findIconButtonByTooltip(tester, 'Zoom In').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Zoom Out').onPressed, isNotNull);

      // Delete the only clip -> Fit Timeline disables cleanly
      controller.selectClip('clip-1');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete (Del)'));
      await tester.pumpAndSettle();

      expect(controller.totalTimelineDuration, equals(0.0));
      expect(_findIconButtonByTooltip(tester, 'Fit Timeline').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Play/Pause (Space)').onPressed, isNull);
    });

    test('5b. TimelineController.canFitTimeline requires project, positive duration, and valid viewport width', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);

      expect(controller.canFitTimeline, isFalse);

      controller.setProject(_createProjectWithClip(startTime: 0.0, duration: 10.0));
      // Unmeasured viewport -> false
      expect(controller.canFitTimeline, isFalse);

      controller.updateViewportWidth(0.0);
      expect(controller.canFitTimeline, isFalse);
      controller.updateViewportWidth(-200.0);
      expect(controller.canFitTimeline, isFalse);
      controller.updateViewportWidth(double.nan);
      expect(controller.canFitTimeline, isFalse);

      controller.updateViewportWidth(1000.0);
      expect(controller.canFitTimeline, isTrue);
    });

    testWidgets('6. Transport controls reflect playhead boundaries and playback Pause availability', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createProjectWithClip(startTime: 0.0, duration: 5.0);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;
      final dynamic playbackController = screenState.playbackController;

      // Start (0.0s): Previous Frame disabled, Next Frame & Play enabled
      expect(_findIconButtonByTooltip(tester, 'Previous Frame (Left Arrow)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Next Frame (Right Arrow)').onPressed, isNotNull);
      final initialPlay = _findIconButtonByTooltip(tester, 'Play/Pause (Space)');
      expect(initialPlay.onPressed, isNotNull);
      expect((initialPlay.icon as Icon).icon, equals(Icons.play_arrow));
      expect((initialPlay.icon as Icon).color, equals(EditorTheme.accent));

      // Middle (2.5s): both Previous & Next Frame enabled
      controller.setPlayheadPosition(2.5);
      await tester.pump();
      expect(_findIconButtonByTooltip(tester, 'Previous Frame (Left Arrow)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Next Frame (Right Arrow)').onPressed, isNotNull);

      // End (5.0s): Next Frame disabled, Previous Frame enabled
      controller.setPlayheadPosition(5.0);
      await tester.pump();
      expect(_findIconButtonByTooltip(tester, 'Previous Frame (Left Arrow)').onPressed, isNotNull);
      expect(_findIconButtonByTooltip(tester, 'Next Frame (Right Arrow)').onPressed, isNull);

      // Start playback -> Play/Pause flips to enabled Pause button; tapping stops playback
      playbackController.play();
      await tester.pump();
      expect(playbackController.isPlaying, isTrue);
      final pauseBtn = _findIconButtonByTooltip(tester, 'Play/Pause (Space)');
      expect(pauseBtn.onPressed, isNotNull);
      expect((pauseBtn.icon as Icon).icon, equals(Icons.pause));
      expect((pauseBtn.icon as Icon).color, equals(EditorTheme.accent));

      await tester.tap(find.byTooltip('Play/Pause (Space)'));
      await tester.pump();
      expect(playbackController.isPlaying, isFalse);
    });
  });
}
