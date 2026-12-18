import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/widgets/timeline_export_dialog.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class MockTimelineBackendService extends BackendService {
  Map<String, dynamic>? renderTimelineResult;
  Map<String, dynamic>? renderJobStatusResult;
  bool shouldThrowOnRender = false;
  String? cancelCalledJobId;
  Map<String, dynamic>? lastProjectJson;
  String? lastOutputPath;
  Map<String, dynamic>? lastExportSettings;
  bool? lastOverwrite;

  @override
  Future<Map<String, dynamic>> renderTimeline({
    required Map<String, dynamic> projectJson,
    required String outputPath,
    Map<String, dynamic>? exportSettings,
    bool overwrite = false,
  }) async {
    if (shouldThrowOnRender) {
      throw Exception('Project validation failed: missing media asset');
    }
    lastProjectJson = projectJson;
    lastOutputPath = outputPath;
    lastExportSettings = exportSettings;
    lastOverwrite = overwrite;
    return renderTimelineResult ?? {
      'job_id': 'job-test-456',
      'status': 'queued',
      'progress': 0.0,
      'output_path': outputPath,
    };
  }

  @override
  Future<Map<String, dynamic>> getRenderJobStatus(String jobId) async {
    return renderJobStatusResult ?? {
      'job_id': jobId,
      'status': 'rendering',
      'progress': 50.0,
      'eta_seconds': 9.0,
      'output_path': lastOutputPath,
    };
  }

  @override
  Future<Map<String, dynamic>> cancelRenderJob(String jobId) async {
    cancelCalledJobId = jobId;
    return {'job_id': jobId, 'status': 'cancelled'};
  }
}

EditorProject _createSampleProject() {
  return EditorProject(
    id: 'test-proj-id',
    name: 'Awesome Project',
    mediaAssets: [
      MediaAsset(
        id: 'asset-1',
        path: 'C:/media/video1.mp4',
        type: 'video',
        durationSeconds: 10.0,
      ),
    ],
    tracks: [
      TimelineTrack(
        id: 'track-v1',
        type: 'video',
        clips: [
          TimelineClip(
            id: 'clip-1',
            mediaAssetId: 'asset-1',
            timelineStartTime: 0.0,
            sourceStartTime: 0.0,
            sourceDuration: 5.0,
          ),
        ],
      ),
    ],
  );
}

void main() {
  setUp(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.physicalSize = const Size(1280, 800);
    binding.platformDispatcher.views.first.devicePixelRatio = 1.0;
  });

  tearDown(() {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.resetPhysicalSize();
    binding.platformDispatcher.views.first.resetDevicePixelRatio();
  });

  group('TimelineExportDialog Tests', () {
    testWidgets('renders export dialog with default settings', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineExportDialog(
              project: project,
              backendService: backendService,
            ),
          ),
        ),
      );

      // Verify title & basic sections
      expect(find.text('Export Timeline Video'), findsOneWidget);
      expect(find.text('Resolution'), findsOneWidget);
      expect(find.text('Aspect Ratio'), findsOneWidget);
      expect(find.text('Framerate'), findsOneWidget);
      expect(find.text('Output Destination (.mp4)'), findsOneWidget);

      // Verify resolution options
      expect(find.text('1080p (1920x1080)'), findsOneWidget);
      expect(find.text('720p (1280x720)'), findsOneWidget);

      // Verify aspect ratio options
      expect(find.text('16:9 Landscape'), findsOneWidget);
      expect(find.text('9:16 Vertical'), findsOneWidget);

      // Verify framerate options
      expect(find.text('24 FPS'), findsOneWidget);
      expect(find.text('30 FPS'), findsOneWidget);
      expect(find.text('60 FPS'), findsOneWidget);

      // Verify action buttons
      expect(find.widgetWithText(ElevatedButton, 'Export Video'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    });

    testWidgets('toggling aspect ratio and resolution updates computed resolution', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineExportDialog(
              project: project,
              backendService: backendService,
            ),
          ),
        ),
      );

      // Initial: 1080p (1920x1080)
      expect(find.text('1080p (1920x1080)'), findsOneWidget);

      // Select 9:16 Vertical
      final verticalChip = find.text('9:16 Vertical');
      await tester.ensureVisible(verticalChip);
      await tester.tap(verticalChip);
      await tester.pumpAndSettle();
      expect(find.text('1080p (1080x1920)'), findsOneWidget);
      expect(find.text('720p (720x1280)'), findsOneWidget);

      // Select 720p
      final res720pChip = find.text('720p (720x1280)');
      await tester.ensureVisible(res720pChip);
      await tester.tap(res720pChip);
      await tester.pumpAndSettle();

      // Select 60 FPS
      final fps60Chip = find.text('60 FPS');
      await tester.ensureVisible(fps60Chip);
      await tester.tap(fps60Chip);
      await tester.pumpAndSettle();
    });

    testWidgets('export progress tracking and successful completion', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineExportDialog(
              project: project,
              backendService: backendService,
            ),
          ),
        ),
      );

      // Start export
      final exportBtn = find.widgetWithText(ElevatedButton, 'Export Video');
      await tester.ensureVisible(exportBtn);
      await tester.tap(exportBtn);
      await tester.pump();

      expect(backendService.lastExportSettings, isNotNull);
      expect(backendService.lastExportSettings!['resolutionWidth'], 1920);
      expect(backendService.lastExportSettings!['resolutionHeight'], 1080);
      expect(backendService.lastExportSettings!['fps'], 30);

      // Dialog is in rendering state
      expect(find.text('Rendering Video...'), findsOneWidget);

      // Simulate status poll step (500ms timer)
      await tester.pump(const Duration(milliseconds: 550));
      expect(find.text('Rendering: 50.0%'), findsOneWidget);
      expect(find.text('ETA: ~9s remaining'), findsOneWidget);

      // Now set mock status to completed
      backendService.renderJobStatusResult = {
        'job_id': 'job-test-456',
        'status': 'completed',
        'progress': 100.0,
        'output_path': 'C:/media/exported.mp4',
      };

      await tester.pump(const Duration(milliseconds: 550));
      await tester.pumpAndSettle();

      // Verify completion view
      expect(find.text('Export Complete!'), findsOneWidget);
      expect(find.text('Open File Location'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
    });

    testWidgets('cancelling an in-progress export calls backend cancel', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineExportDialog(
              project: project,
              backendService: backendService,
            ),
          ),
        ),
      );

      final exportBtn = find.widgetWithText(ElevatedButton, 'Export Video');
      await tester.ensureVisible(exportBtn);
      await tester.tap(exportBtn);
      await tester.pump();

      // Find and tap Cancel Export
      final cancelExportBtn = find.widgetWithText(OutlinedButton, 'Cancel Export');
      expect(cancelExportBtn, findsOneWidget);
      await tester.ensureVisible(cancelExportBtn);
      await tester.tap(cancelExportBtn);
      await tester.pumpAndSettle();

      expect(backendService.cancelCalledJobId, 'job-test-456');
      expect(find.text('Export was cancelled.'), findsOneWidget);
    });

    testWidgets('export failure displays error message', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService()..shouldThrowOnRender = true;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineExportDialog(
              project: project,
              backendService: backendService,
            ),
          ),
        ),
      );

      final exportBtn = find.widgetWithText(ElevatedButton, 'Export Video');
      await tester.ensureVisible(exportBtn);
      await tester.tap(exportBtn);
      await tester.pumpAndSettle();

      expect(find.text('Export Failed'), findsOneWidget);
      expect(find.textContaining('Project validation failed: missing media asset'), findsOneWidget);
    });

    testWidgets('empty destination shows validation warning', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineExportDialog(
              project: project,
              backendService: backendService,
            ),
          ),
        ),
      );

      // Clear the output path field
      final textField = find.byType(TextField);
      await tester.ensureVisible(textField);
      await tester.enterText(textField, '');
      await tester.pumpAndSettle();

      // Tap export
      final exportBtn = find.widgetWithText(ElevatedButton, 'Export Video');
      await tester.ensureVisible(exportBtn);
      await tester.tap(exportBtn);
      await tester.pumpAndSettle();

      expect(find.text('Please specify an output file destination.'), findsOneWidget);
      expect(backendService.lastOutputPath, isNull);
    });

    testWidgets('existing output file with overwrite declined does not call backend', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      // Create a dummy file on disk
      final tempDir = Directory.systemTemp.createTempSync('export_test_ow_');
      final existingFile = File('${tempDir.path}/already_exists.mp4');
      existingFile.writeAsStringSync('existing file data');

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TimelineExportDialog(
                project: project,
                backendService: backendService,
              ),
            ),
          ),
        );

        // Enter existing file path
        final textField = find.byType(TextField);
        await tester.ensureVisible(textField);
        await tester.enterText(textField, existingFile.path);
        await tester.pumpAndSettle();

        // Tap export
        final exportBtn = find.widgetWithText(ElevatedButton, 'Export Video');
        await tester.ensureVisible(exportBtn);
        await tester.tap(exportBtn);
        await tester.pumpAndSettle();

        // Overwrite confirmation dialog should be displayed!
        expect(find.text('File Already Exists'), findsOneWidget);
        expect(find.textContaining('already exists at this destination'), findsOneWidget);

        // Tap Cancel in overwrite dialog
        final cancelBtn = find.byKey(const ValueKey('cancel_overwrite_button'));
        await tester.tap(cancelBtn);
        await tester.pumpAndSettle();

        // Backend must NOT have been called!
        expect(backendService.lastOutputPath, isNull);
        expect(backendService.lastOverwrite, isNull);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets('existing output file with overwrite confirmed calls backend with overwrite true', (WidgetTester tester) async {
      final project = _createSampleProject();
      final backendService = MockTimelineBackendService();

      final tempDir = Directory.systemTemp.createTempSync('export_test_ow_conf_');
      final existingFile = File('${tempDir.path}/already_exists.mp4');
      existingFile.writeAsStringSync('existing file data');

      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: TimelineExportDialog(
                project: project,
                backendService: backendService,
              ),
            ),
          ),
        );

        final textField = find.byType(TextField);
        await tester.ensureVisible(textField);
        await tester.enterText(textField, existingFile.path);
        await tester.pumpAndSettle();

        final exportBtn = find.widgetWithText(ElevatedButton, 'Export Video');
        await tester.ensureVisible(exportBtn);
        await tester.tap(exportBtn);
        await tester.pumpAndSettle();

        expect(find.text('File Already Exists'), findsOneWidget);

        // Tap Overwrite button
        final overwriteBtn = find.byKey(const ValueKey('confirm_overwrite_button'));
        expect(overwriteBtn, findsOneWidget);
        await tester.tap(overwriteBtn);
        await tester.pump();

        // Backend was called with overwrite: true!
        expect(backendService.lastOutputPath, existingFile.path);
        expect(backendService.lastOverwrite, isTrue);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });
  });

  group('VideoEditorScreen Export Button Integration Tests', () {
    testWidgets('tapping Export Video button in AppBar opens TimelineExportDialog', (WidgetTester tester) async {
      final mockMediaPlayerService = MockMediaPlayerService();
      final mockBackendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayerService,
            backendService: mockBackendService,
          ),
        ),
      );

      // Find Export Video button in AppBar
      final exportButton = find.byKey(const ValueKey('export_video_button'));
      expect(exportButton, findsOneWidget);

      await tester.tap(exportButton);
      await tester.pumpAndSettle();

      // Export Dialog should now be open!
      expect(find.text('Export Timeline Video'), findsOneWidget);
      expect(find.text('1080p (1920x1080)'), findsOneWidget);

      mockMediaPlayerService.dispose();
    });

    testWidgets('tapping Export button in toolbar opens TimelineExportDialog', (WidgetTester tester) async {
      final mockMediaPlayerService = MockMediaPlayerService();
      final mockBackendService = MockTimelineBackendService();

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayerService,
            backendService: mockBackendService,
          ),
        ),
      );

      // Find Export button in toolbar
      final toolbarExportBtn = find.byKey(const ValueKey('toolbar_export_button'));
      expect(toolbarExportBtn, findsOneWidget);

      await tester.tap(toolbarExportBtn);
      await tester.pumpAndSettle();

      // Export Dialog should now be open!
      expect(find.text('Export Timeline Video'), findsOneWidget);

      mockMediaPlayerService.dispose();
    });

    testWidgets('Video Editor export succeeds with shared backend service', (WidgetTester tester) async {
      final mockMediaPlayerService = MockMediaPlayerService();
      final mockBackendService = MockTimelineBackendService();
      mockBackendService.renderTimelineResult = {
        'job_id': 'job-shared-test-123',
        'status': 'queued',
        'progress': 0.0,
        'output_path': 'C:/export/test.mp4',
      };
      mockBackendService.renderJobStatusResult = {
        'job_id': 'job-shared-test-123',
        'status': 'completed',
        'progress': 100.0,
        'output_path': 'C:/export/test.mp4',
      };

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: mockMediaPlayerService,
            backendService: mockBackendService,
          ),
        ),
      );

      // Open export dialog
      final exportBtn = find.byKey(const ValueKey('export_video_button'));
      await tester.tap(exportBtn);
      await tester.pumpAndSettle();

      // Enter destination path
      final destField = find.descendant(
        of: find.byType(TimelineExportDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(destField, 'C:/export/test.mp4');
      await tester.pumpAndSettle();

      // Trigger Export
      final submitBtn = find.descendant(
        of: find.byType(TimelineExportDialog),
        matching: find.widgetWithText(ElevatedButton, 'Export Video'),
      );
      await tester.ensureVisible(submitBtn);
      await tester.tap(submitBtn);
      await tester.pumpAndSettle();

      // Verify that backend was called and NO "Backend is not available" error is displayed
      expect(mockBackendService.lastOutputPath, 'C:/export/test.mp4');
      expect(find.text('Backend is not available'), findsNothing);

      mockMediaPlayerService.dispose();
    });

    test('SEC-11: resolveDefaultExportDirectory prefers Videos/Documents over Directory.current', () {
      final winVideos = TimelineExportDialog.resolveDefaultExportDirectory(
        environment: const {'USERPROFILE': r'C:\Users\Alice'},
        isWindows: true,
        directoryExists: (path) => path == r'C:\Users\Alice\Videos',
      );
      expect(winVideos, r'C:\Users\Alice\Videos');

      final winDocsFallback = TimelineExportDialog.resolveDefaultExportDirectory(
        environment: const {'USERPROFILE': r'C:\Users\Alice'},
        isWindows: true,
        directoryExists: (path) => path == r'C:\Users\Alice\Documents',
      );
      expect(winDocsFallback, r'C:\Users\Alice\Documents');

      final tempFallback = TimelineExportDialog.resolveDefaultExportDirectory(
        environment: const {},
        isWindows: true,
        directoryExists: (_) => false,
      );
      expect(tempFallback, Directory.systemTemp.path);
    });
  });
}
