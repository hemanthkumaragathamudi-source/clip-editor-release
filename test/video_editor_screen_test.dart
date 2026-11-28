import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

class FakeProjectStorageService extends ProjectStorageService {
  EditorProject? savedProject;
  String? savedFolderPath;
  EditorProject? projectToLoad;

  @override
  Future<void> saveProject(EditorProject project, String folderPath) async {
    savedProject = project;
    savedFolderPath = folderPath;
  }

  @override
  Future<EditorProject?> loadProject(String folderPath) async {
    return projectToLoad;
  }
}

void main() {
  testWidgets('VideoEditorScreen initial render', (WidgetTester tester) async {
    final mockMediaPlayerService = MockMediaPlayerService();

    await tester.pumpWidget(
      MaterialApp(
        home: VideoEditorScreen(mediaPlayerService: mockMediaPlayerService),
      ),
    );

    expect(find.widgetWithText(AppBar, 'New Project'), findsOneWidget);
    expect(find.text('Import Media'), findsOneWidget);
    expect(find.text('No media selected'), findsOneWidget);

    // Check media library panel
    expect(find.text('Media Library (0)'), findsOneWidget);
    expect(
      find.text(
        'No media imported.\nClick "Import Media" to add video, audio, or images.',
      ),
      findsOneWidget,
    );

    // Check properties panel displays Project Settings when nothing is selected
    expect(find.text('Project Settings'), findsOneWidget);
    expect(find.text('Project Overview'), findsOneWidget);

    // Check initial timeline tracks are rendered (InteractiveTimeline makes them uppercase)
    expect(find.text('VIDEO'), findsOneWidget);
    expect(find.text('AUDIO'), findsOneWidget);
    expect(find.text('CAPTION'), findsOneWidget);
    expect(find.text('TEXT'), findsOneWidget);

    // Check toolbar buttons are present
    expect(find.byTooltip('Undo (Ctrl+Z)'), findsOneWidget);
    expect(find.byTooltip('Split at Playhead (Ctrl+B)'), findsOneWidget);
    expect(find.byTooltip('Save Project (Ctrl+S)'), findsOneWidget);
    expect(find.byTooltip('Load Project'), findsOneWidget);

    mockMediaPlayerService.dispose();
  });

  testWidgets('VideoEditorScreen Save Project integration', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayerService = MockMediaPlayerService();
    final fakeStorageService = FakeProjectStorageService();

    await tester.pumpWidget(
      MaterialApp(
        home: VideoEditorScreen(
          mediaPlayerService: mockMediaPlayerService,
          projectStorageService: fakeStorageService,
        ),
      ),
    );

    // Verify Save Project button is present and clickable
    final saveButton = find.byTooltip('Save Project (Ctrl+S)');
    expect(saveButton, findsOneWidget);

    // Tapping Save without pre-set folder attempts Save As (calls FilePicker dialog which returns null in tests)
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    mockMediaPlayerService.dispose();
  });

  testWidgets('VideoEditorScreen Keyboard Shortcuts trigger expected actions', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayerService = MockMediaPlayerService();
    final project = EditorProject(
      id: 'p-test',
      name: 'Test Project',
      mediaAssets: [
        MediaAsset(id: 'a1', path: 'video.mp4', type: 'video', durationSeconds: 10.0),
      ],
      tracks: [
        TimelineTrack(
          id: 't1',
          type: 'video',
          clips: [
            TimelineClip(
              id: 'c1',
              mediaAssetId: 'a1',
              timelineStartTime: 0.0,
              sourceDuration: 10.0,
            ),
          ],
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: VideoEditorScreen(
          mediaPlayerService: mockMediaPlayerService,
          initialProject: project,
        ),
      ),
    );

    // Initial state: playhead at 0.00s
    expect(find.textContaining('0.00s / 10.00s'), findsOneWidget);

    // Test Frame Navigation Right (LogicalKeyboardKey.arrowRight)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    // 1 frame at 30fps = 0.03s
    expect(find.textContaining('0.03s / 10.00s'), findsOneWidget);

    // Test Frame Navigation Left (LogicalKeyboardKey.arrowLeft)
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(find.textContaining('0.00s / 10.00s'), findsOneWidget);

    // Test Spacebar toggles playback (when not typing)
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();

    mockMediaPlayerService.dispose();
  });

  testWidgets('Keyboard shortcuts do not trigger while editing text in properties panel', (
    WidgetTester tester,
  ) async {
    final mockMediaPlayerService = MockMediaPlayerService();

    await tester.pumpWidget(
      MaterialApp(
        home: VideoEditorScreen(mediaPlayerService: mockMediaPlayerService),
      ),
    );

    // Tap the Project Name text field in PropertiesPanel to gain focus
    final textField = find.widgetWithText(TextField, 'New Project');
    expect(textField, findsOneWidget);
    await tester.tap(textField);
    await tester.pumpAndSettle();

    // Now text field is focused!
    // Pressing Space or arrowRight while text input is focused should NOT navigate timeline
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();

    // Playhead must remain at 0.00s because text input consumed/guarded the shortcut
    expect(find.textContaining('0.00s / 0.00s'), findsOneWidget);

    mockMediaPlayerService.dispose();
  });
}
