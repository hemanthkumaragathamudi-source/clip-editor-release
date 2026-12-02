import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/command_history.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/services/media_probe_service.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/screens/home_screen.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/transcription_repository.dart';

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

final class _FakePlatformFile extends PlatformFile {
  @override
  final String name;
  @override
  final String? path;

  _FakePlatformFile({required this.name, this.path});

  @override
  Uri get uri => Uri.file(path ?? name);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  int? lengthSync() => 0;

  @override
  Future<int?> length() async => 0;

  @override
  Future<Uint8List> readAsBytes() async => Uint8List(0);

  @override
  Stream<Uint8List> readAsByteStream() => const Stream.empty();
}

class _FakeFilePicker extends FilePickerPlatform {
  String? nextDirectoryPath;
  List<PlatformFile> nextFiles = const [];

  @override
  Future<String?> getDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
    AndroidOptions androidOptions = const AndroidOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    return nextDirectoryPath;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    return nextFiles;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    return nextFiles.isNotEmpty ? nextFiles.first : null;
  }
}

class _ConfigurableProjectStorageService extends ProjectStorageService {
  final Map<String, EditorProject> savedProjectsByTarget = {};
  final Map<String, EditorProject> loadableProjects = {};
  bool shouldFailSave = false;
  int saveCallCount = 0;

  @override
  Future<void> saveProject(EditorProject project, String targetPath) async {
    saveCallCount++;
    if (shouldFailSave) {
      throw const FileSystemException('Disk write failed');
    }
    savedProjectsByTarget[targetPath] =
        EditorProject.fromJson(project.toJson());
  }

  @override
  Future<EditorProject?> loadProject(String pathOrDirectory) async {
    return loadableProjects[pathOrDirectory];
  }
}

EditorProject _createProject({
  String id = 'proj-2c',
  String name = 'Test Project',
  bool withClip = false,
  bool includeCaptionTrack = true,
}) {
  return EditorProject(
    id: id,
    name: name,
    mediaAssets: withClip
        ? [
            MediaAsset(
              id: 'asset-1',
              path: 'C:/media/v1.mp4',
              type: 'video',
              durationSeconds: 10.0,
              isMissing: true,
            ),
          ]
        : [],
    tracks: [
      TimelineTrack(
        id: 't-vid',
        type: 'video',
        clips: withClip
            ? [
                TimelineClip(
                  id: 'clip-1',
                  mediaAssetId: 'asset-1',
                  timelineStartTime: 0.0,
                  sourceDuration: 10.0,
                ),
              ]
            : [],
      ),
      TimelineTrack(id: 't-aud', type: 'audio', clips: []),
      if (includeCaptionTrack)
        TimelineTrack(id: 't-cap', type: 'caption', clips: []),
      TimelineTrack(id: 't-txt', type: 'text', clips: []),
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

  late FilePickerPlatform originalFilePicker;
  late _FakeFilePicker fakePicker;

  setUp(() {
    originalFilePicker = FilePickerPlatform.instance;
    fakePicker = _FakeFilePicker();
    FilePickerPlatform.instance = fakePicker;
  });

  tearDown(() {
    FilePickerPlatform.instance = originalFilePicker;
    MediaProbeService().processRunner = null;
  });

  group('Phase 6B Task 2C - Unit Dirty-State & Save-Point Logic', () {
    test('1-5. CommandHistory & TimelineController dirty tracking across Undo, Redo, branching, and non-undoable mutations', () {
      final controller = TimelineController();
      addTearDown(controller.dispose);

      // New project starts clean
      final project = _createProject(withClip: true);
      controller.setProject(project);
      expect(controller.hasUnsavedChanges, isFalse);
      expect(controller.canSave, isFalse);
      expect(controller.canSaveAs, isTrue);

      // View / navigation / selection / snapping actions keep project clean
      controller.setZoomLevel(2.0);
      controller.setScrollOffset(50.0);
      controller.setPlayheadPosition(3.0);
      controller.stepFrame(1);
      controller.selectClip('clip-1');
      controller.toggleSnapping();
      controller.clearSelection();
      expect(controller.hasUnsavedChanges, isFalse);

      // Undoable edit marks dirty; Undo restores clean state; Redo returns to dirty
      controller.selectClip('clip-1');
      controller.deleteSelectedClip();
      expect(controller.hasUnsavedChanges, isTrue);
      expect(controller.canSave, isTrue);

      controller.undo();
      expect(controller.hasUnsavedChanges, isFalse);
      controller.redo();
      expect(controller.hasUnsavedChanges, isTrue);

      // Mark saved at depth 1
      controller.markProjectSaved();
      expect(controller.hasUnsavedChanges, isFalse);

      // Execute command 2 -> dirty; Undo back to saved depth 1 -> clean
      controller.selectClip('clip-1');
      controller.undo(); // now at depth 0 (below save point 1) -> dirty
      expect(controller.hasUnsavedChanges, isTrue);
      controller.redo(); // back at depth 1 -> clean
      expect(controller.hasUnsavedChanges, isFalse);

      // Branch from below save point: undo below save point (depth 0), execute new command (depth 1)
      controller.undo();
      controller.selectClip('clip-1');
      controller.moveSelectedClips(1.5);
      expect(controller.history.isAtSavePoint, isFalse);
      expect(controller.hasUnsavedChanges, isTrue);
      controller.undo();
      expect(controller.hasUnsavedChanges, isTrue);

      // Mark saved again -> clean
      controller.markProjectSaved();
      expect(controller.hasUnsavedChanges, isFalse);

      // Redundant no-op track volume & project name calls must NOT dirty project
      final videoTrack = project.tracks.first;
      controller.setTrackVolume(videoTrack, 1.0);
      controller.updateProjectName('Test Project');
      controller.updateProjectName('   ');
      expect(controller.hasUnsavedChanges, isFalse);

      // Non-undoable mutation marks dirty and stays dirty across timeline command undo
      controller.toggleTrackMute(videoTrack);
      expect(controller.hasUnsavedChanges, isTrue);
      controller.selectClip('clip-1');
      controller.moveSelectedClips(1.0);
      controller.undo(); // undoes move, but mute change remains
      expect(controller.hasUnsavedChanges, isTrue);

      controller.markProjectSaved();
      expect(controller.hasUnsavedChanges, isFalse);
    });

    test('CommandHistory does not invalidate save point if command throws', () {
      final history = CommandHistory();
      final track = TimelineTrack(id: 't1', type: 'video', clips: []);
      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'a1',
        timelineStartTime: 0.0,
        sourceDuration: 5.0,
      );
      history.execute(AddClipCommand(track: track, clip: clip));
      history.markSaved();
      history.undo();
      expect(history.isAtSavePoint, isFalse);

      final failingCommand = CompositeCommand([
        _ThrowingCommand(),
      ]);
      expect(() => history.execute(failingCommand), throwsStateError);
      history.redo();
      expect(history.isAtSavePoint, isTrue);
    });
  });

  group('Phase 6B Task 2C - VideoEditorScreen Save, Save As & Guards', () {
    testWidgets('7-12. Indicator, Save gating, Ctrl+S, Save As cancel/fail/success, and pending edit flush', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _ConfigurableProjectStorageService();
      final project = _createProject(name: 'Demo Edit', withClip: true);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            projectStorageService: storage,
            backendService: _FakeBackendService(),
            initialProject: project,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      // Starts clean: AppBar title has no '*', Save disabled, Save As enabled
      expect(find.widgetWithText(AppBar, 'Demo Edit'), findsOneWidget);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Save Project As...').onPressed, isNotNull);

      // Ctrl+S while clean does not trigger save
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(storage.saveCallCount, equals(0));

      // Live uncommitted property preview marks dirty & updates indicator
      final clip = project.tracks.first.clips.first;
      controller.previewClipProperties(
        clip.copyWith(opacity: 0.5),
        sessionKey: 'slider_Opacity',
      );
      await tester.pumpAndSettle();

      expect(controller.hasUnsavedChanges, isTrue);
      expect(find.widgetWithText(AppBar, 'Demo Edit *'), findsOneWidget);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNotNull);

      // Save As cancellation (null directory) preserves path & dirty state
      fakePicker.nextDirectoryPath = null;
      await tester.tap(find.byTooltip('Save Project (Ctrl+S)'));
      await tester.pumpAndSettle();
      expect(screenState.projectFolderPath, isNull);
      expect(controller.hasUnsavedChanges, isTrue);
      expect(find.widgetWithText(AppBar, 'Demo Edit *'), findsOneWidget);

      // Save As failure preserves path == null & dirty state, and commits preview edit safely
      fakePicker.nextDirectoryPath = 'C:/projects/demo_dir';
      storage.shouldFailSave = true;
      await tester.tap(find.byTooltip('Save Project As...'));
      await tester.pumpAndSettle();
      expect(screenState.projectFolderPath, isNull);
      expect(controller.hasUnsavedChanges, isTrue);
      expect(controller.canUndo, isTrue); // pending opacity edit was committed cleanly

      // Save As success commits path, saves latest opacity (0.5), and clears dirty state
      storage.shouldFailSave = false;
      await tester.tap(find.byTooltip('Save Project (Ctrl+S)'));
      await tester.pumpAndSettle();

      expect(screenState.projectFolderPath, equals('C:/projects/demo_dir'));
      expect(controller.hasUnsavedChanges, isFalse);
      expect(find.widgetWithText(AppBar, 'Demo Edit'), findsOneWidget);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNull);
      expect(
        storage.savedProjectsByTarget['C:/projects/demo_dir']!
            .tracks
            .first
            .clips
            .first
            .opacity,
        closeTo(0.5, 1e-6),
      );

      // Edit again and fail direct Save -> keeps path & dirty state
      controller.toggleTrackMute(project.tracks.first);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Demo Edit *'), findsOneWidget);

      storage.shouldFailSave = true;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(controller.hasUnsavedChanges, isTrue);
      expect(screenState.projectFolderPath, equals('C:/projects/demo_dir'));

      // Direct Save succeeds -> clears dirty state
      storage.shouldFailSave = false;
      await tester.tap(find.byTooltip('Save Project (Ctrl+S)'));
      await tester.pumpAndSettle();
      expect(controller.hasUnsavedChanges, isFalse);
      expect(find.widgetWithText(AppBar, 'Demo Edit'), findsOneWidget);

      // Undo/Redo interaction: after Undo, Save As on clean project still works cleanly
      controller.addTrack('video');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, 'Demo Edit *'), findsOneWidget);
      await tester.tap(find.byTooltip('Undo (Ctrl+Z)'));
      await tester.pumpAndSettle();
      expect(controller.hasUnsavedChanges, isFalse);
      expect(find.widgetWithText(AppBar, 'Demo Edit'), findsOneWidget);

      fakePicker.nextDirectoryPath = 'C:/projects/clean_copy';
      await tester.tap(find.byTooltip('Save Project As...'));
      await tester.pumpAndSettle();
      expect(screenState.projectFolderPath, equals('C:/projects/clean_copy'));
      expect(controller.hasUnsavedChanges, isFalse);
      expect(storage.savedProjectsByTarget.containsKey('C:/projects/clean_copy'), isTrue);
    });

    testWidgets('13 & 15. Unsaved-project replacement confirmation (Cancel, Save-Cancel, Save, Discard) and Project Name sync', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _ConfigurableProjectStorageService();
      final projectA = _createProject(id: 'proj-a', name: 'Project Alpha');
      final projectB = _createProject(id: 'proj-b', name: 'Project Beta');
      storage.loadableProjects['C:/projects/beta/project.json'] = projectB;

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            projectStorageService: storage,
            backendService: _FakeBackendService(),
            initialProject: projectA,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      // Rename project in PropertiesPanel and blur focus -> commits trimmed name cleanly
      final nameField = find.widgetWithText(TextField, 'Project Alpha');
      expect(nameField, findsOneWidget);
      await tester.tap(nameField);
      await tester.enterText(nameField, '  Project Alpha Edited  ');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('track_empty_space_t-aud')));
      await tester.pumpAndSettle();

      expect(controller.project?.name, equals('Project Alpha Edited'));
      expect(find.widgetWithText(TextField, 'Project Alpha Edited'), findsOneWidget);
      expect(controller.hasUnsavedChanges, isTrue);
      expect(find.widgetWithText(AppBar, 'Project Alpha Edited *'), findsOneWidget);

      // 1) Load Project while dirty -> tap Cancel -> remains on Project Alpha Edited
      fakePicker.nextFiles = [
        _FakePlatformFile(
          name: 'project.json',
          path: 'C:/projects/beta/project.json',
        ),
      ];
      await tester.tap(find.byTooltip('Load Project'));
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('unsaved_cancel_button')));
      await tester.pumpAndSettle();
      expect(controller.project?.id, equals('proj-a'));
      expect(controller.hasUnsavedChanges, isTrue);

      // 2) Load Project while dirty -> tap Save, but cancel Save As -> stays on Project Alpha Edited
      fakePicker.nextDirectoryPath = null;
      await tester.tap(find.byTooltip('Load Project'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('unsaved_save_button')));
      await tester.pumpAndSettle();
      expect(controller.project?.id, equals('proj-a'));
      expect(controller.hasUnsavedChanges, isTrue);

      // 3) Load Project while dirty -> tap Save & succeed -> saves Alpha Edited, loads Project Beta cleanly, syncs Project Name field
      fakePicker.nextDirectoryPath = 'C:/projects/alpha_saved';
      await tester.tap(find.byTooltip('Load Project'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('unsaved_save_button')));
      await tester.pumpAndSettle();

      expect(
        storage.savedProjectsByTarget['C:/projects/alpha_saved']?.name,
        equals('Project Alpha Edited'),
      );
      expect(controller.project?.id, equals('proj-b'));
      expect(controller.hasUnsavedChanges, isFalse);
      expect(find.widgetWithText(AppBar, 'Project Beta'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Project Beta'), findsOneWidget);

      // 4) Drop a project file while dirty -> tap Discard -> switches cleanly
      final projectC = _createProject(id: 'proj-c', name: 'Project Gamma');
      storage.loadableProjects['C:/projects/gamma/project.json'] = projectC;
      await tester.enterText(
        find.widgetWithText(TextField, 'Project Beta'),
        'Beta Modified',
      );
      await tester.pumpAndSettle();
      expect(controller.hasUnsavedChanges, isTrue);

      final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget).first);
      dropTarget.onDragDone!(
        DropDoneDetails(
          files: [DropItemFile('C:/projects/gamma/project.json')],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('unsaved_discard_button')));
      await tester.pumpAndSettle();

      expect(controller.project?.id, equals('proj-c'));
      expect(controller.hasUnsavedChanges, isFalse);
      expect(find.widgetWithText(AppBar, 'Project Gamma'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Project Gamma'), findsOneWidget);
    });

    testWidgets('14. Cancelled caption import does not create caption track or mark dirty', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final project = _createProject(includeCaptionTrack: false);
      TranscriptionRepository.instance.clear();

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

      expect(project.tracks.any((t) => t.type == 'caption'), isFalse);

      // Open Captions menu -> Import SRT File... and cancel FilePicker
      fakePicker.nextFiles = const [];
      await tester.tap(find.byTooltip('Captions & Subtitles'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import SRT File...'));
      await tester.pumpAndSettle();

      expect(project.tracks.any((t) => t.type == 'caption'), isFalse);
      expect(controller.hasUnsavedChanges, isFalse);

      // Open Captions menu -> Import from AI Clip Studio with no transcripts
      await tester.tap(find.byTooltip('Captions & Subtitles'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Import from AI Clip Studio'));
      await tester.pumpAndSettle();

      expect(project.tracks.any((t) => t.type == 'caption'), isFalse);
      expect(controller.hasUnsavedChanges, isFalse);
    });

    testWidgets('16. Async media import cannot mutate or dirty a replaced project', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final tempDir = Directory.systemTemp.createTempSync('task2c_async_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final mediaFile = File('${tempDir.path}/async_clip.mp4')
        ..writeAsBytesSync(const [0, 1, 2, 3]);

      final probeCompleter = Completer<ProcessResult>();
      MediaProbeService().processRunner = (_, _) => probeCompleter.future;

      final storage = _ConfigurableProjectStorageService();
      final projectA = _createProject(id: 'proj-a', name: 'Project Alpha');
      final projectB = _createProject(id: 'proj-b', name: 'Project Beta');
      storage.loadableProjects['C:/projects/beta/project.json'] = projectB;

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            projectStorageService: storage,
            backendService: _FakeBackendService(),
            initialProject: projectA,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      // Start async media import on clean Project A (pauses inside probeDuration)
      fakePicker.nextFiles = [
        _FakePlatformFile(name: 'async_clip.mp4', path: mediaFile.path),
      ];
      await tester.tap(find.text('Import Media'));
      await tester.pump();

      // Replace Project A with Project B while probe is still pending
      fakePicker.nextFiles = [
        _FakePlatformFile(
          name: 'project.json',
          path: 'C:/projects/beta/project.json',
        ),
      ];
      await tester.tap(find.byTooltip('Load Project'));
      await tester.pumpAndSettle();

      expect(controller.project?.id, equals('proj-b'));
      expect(controller.hasUnsavedChanges, isFalse);

      // Complete pending probe from Project A's import
      probeCompleter.complete(ProcessResult(0, 0, '12.5', ''));
      await tester.pumpAndSettle();

      // Project B must remain completely clean and unmutated
      expect(controller.project?.id, equals('proj-b'));
      expect(projectB.mediaAssets, isEmpty);
      expect(projectB.tracks.first.clips, isEmpty);
      expect(controller.hasUnsavedChanges, isFalse);
    });

    testWidgets('17. QA repro: blank HomeScreen New Project, adding video/audio clips, save clean point, and disabled vs enabled visual color', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Color? iconRenderedColor(IconData iconData) {
        final iconFinder = find.byIcon(iconData).first;
        final richTextFinder = find.descendant(
          of: iconFinder,
          matching: find.byType(RichText),
        );
        final richText = tester.widget<RichText>(richTextFinder);
        return richText.text.style?.color;
      }

      // Scenario 1: Launch via HomeScreen and switch to Video Editor (blank New Project)
      await tester.pumpWidget(
        MaterialApp(
          home: HomeScreen(
            mediaPlayerService: MockMediaPlayerService(),
            backendService: _FakeBackendService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Video Editor'));
      await tester.pumpAndSettle();

      final dynamic homeVideoState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController homeController = homeVideoState.timelineController;

      expect(homeController.project?.name, equals('New Project'));
      expect(homeController.hasUnsavedChanges, isFalse);
      expect(homeController.canSave, isFalse);
      expect(find.widgetWithText(AppBar, 'New Project'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'New Project *'), findsNothing);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNull);
      expect(_findIconButtonByTooltip(tester, 'Save Project As...').onPressed, isNotNull);

      final projectNameField = tester.widget<TextField>(
        find.widgetWithText(TextField, 'New Project'),
      );
      expect(projectNameField.controller?.text, equals('New Project'));
      expect(projectNameField.decoration?.labelText, equals('Project Name'));

      final disabledSaveColor = iconRenderedColor(Icons.save);
      final enabledSaveAsColor = iconRenderedColor(Icons.save_as);
      final disabledUndoColor = iconRenderedColor(Icons.undo);
      expect(disabledSaveColor, isNotNull);
      expect(enabledSaveAsColor, isNotNull);
      expect(disabledUndoColor, isNotNull);
      expect(disabledSaveColor!.a, closeTo(disabledUndoColor!.a, 1e-6));
      expect(disabledSaveColor.a, lessThan(enabledSaveAsColor!.a));

      // Scenario 2 & 3 on standalone VideoEditorScreen (initialProject == null)
      final tempDir = Directory.systemTemp.createTempSync('task2c_qa_repro_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final videoFile = File('${tempDir.path}/clip_v.mp4')
        ..writeAsBytesSync(const [0, 1, 2, 3]);
      final audioFile = File('${tempDir.path}/clip_a.mp3')
        ..writeAsBytesSync(const [0, 1, 2, 3]);
      MediaProbeService().processRunner = (_, _) async => ProcessResult(0, 0, '8.0', '');

      final storage = _ConfigurableProjectStorageService();
      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: MockMediaPlayerService(),
            projectStorageService: storage,
            backendService: _FakeBackendService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController controller = screenState.timelineController;

      expect(controller.hasUnsavedChanges, isFalse);
      expect(controller.canSave, isFalse);
      expect(find.widgetWithText(AppBar, 'New Project'), findsOneWidget);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNull);
      expect(iconRenderedColor(Icons.save)!.a, lessThan(enabledSaveAsColor.a));

      // Import media (auto-adds first video clip) and add audio clip onto timeline
      fakePicker.nextFiles = [
        _FakePlatformFile(name: 'clip_v.mp4', path: videoFile.path),
        _FakePlatformFile(name: 'clip_a.mp3', path: audioFile.path),
      ];
      await tester.tap(find.text('Import Media'));
      await tester.pumpAndSettle();

      final audioAsset = controller.project!.mediaAssets.firstWhere((a) => a.type == 'audio');
      controller.insertAssetAtPlayhead(audioAsset);
      await tester.pumpAndSettle();

      expect(controller.project!.tracks.any((t) => t.type == 'video' && t.clips.isNotEmpty), isTrue);
      expect(controller.project!.tracks.any((t) => t.type == 'audio' && t.clips.isNotEmpty), isTrue);
      expect(controller.hasUnsavedChanges, isTrue);
      expect(controller.canSave, isTrue);
      expect(find.widgetWithText(AppBar, 'New Project *'), findsOneWidget);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNotNull);

      final enabledSaveColor = iconRenderedColor(Icons.save);
      expect(enabledSaveColor!.a, closeTo(enabledSaveAsColor.a, 1e-6));

      // Scenario 2: Project after successful save with no further edits -> no '*', Save disabled
      fakePicker.nextDirectoryPath = 'C:/projects/qa_saved';
      await tester.tap(find.byTooltip('Save Project (Ctrl+S)'));
      await tester.pumpAndSettle();

      expect(controller.hasUnsavedChanges, isFalse);
      expect(controller.canSave, isFalse);
      expect(find.widgetWithText(AppBar, 'New Project'), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'New Project *'), findsNothing);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNull);
      expect(iconRenderedColor(Icons.save)!.a, lessThan(enabledSaveAsColor.a));

      // Scenario 3: Editing a property after save marks dirty -> '*' shown, Save enabled
      final videoClip = controller.project!.tracks
          .firstWhere((t) => t.type == 'video')
          .clips
          .first;
      controller.previewClipProperties(
        videoClip.copyWith(opacity: 0.7),
        sessionKey: 'slider_Opacity',
      );
      await tester.pumpAndSettle();
      expect(controller.hasUnsavedChanges, isTrue);
      expect(controller.canSave, isTrue);
      expect(find.widgetWithText(AppBar, 'New Project *'), findsOneWidget);
      expect(_findIconButtonByTooltip(tester, 'Save Project (Ctrl+S)').onPressed, isNotNull);
      expect(iconRenderedColor(Icons.save)!.a, closeTo(enabledSaveAsColor.a, 1e-6));

      // Drain background ffmpeg extraction timeout timers scheduled by waveform/thumbnail services.
      await tester.pump(const Duration(seconds: 20));
      await tester.pumpAndSettle();
    });
  });
}

class _ThrowingCommand extends TimelineCommand {
  @override
  void execute() {
    throw StateError('Simulated command failure');
  }

  @override
  void undo() {}
}
