import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';

final List<int> _kValid1x1PngBytes = [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
  0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137,
  0, 0, 0, 11, 73, 68, 65, 84, 120, 156, 99, 96, 0, 0, 0, 2,
  0, 1, 229, 39, 222, 250, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66,
  96, 130,
];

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

class _TrackingMediaPlayerService extends MockMediaPlayerService {
  final List<String> openedPaths = [];
  bool isPlaying = false;

  @override
  void open(String path) {
    openedPaths.add(path);
    super.open(path);
  }

  @override
  void play() {
    isPlaying = true;
    super.play();
  }

  @override
  void pause() {
    isPlaying = false;
    super.pause();
  }
}

class _FakeFilePicker extends FilePickerPlatform {
  String? nextDirectoryPath;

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
  }) async =>
      const [];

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
  }) async =>
      null;
}

class _MemoryStorageService extends ProjectStorageService {
  final Map<String, EditorProject> savedByPath = {};

  @override
  Future<void> saveProject(EditorProject project, String targetPath) async {
    savedByPath[targetPath] = EditorProject.fromJson(project.toJson());
  }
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
  });

  group('End-to-End Task 1 - Preview Completeness & New Project Flow', () {
    testWidgets('1. Empty project keeps empty-state message while overlay-only projects render Text and Captions in preview', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = _TrackingMediaPlayerService();
      addTearDown(player.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: VideoEditorScreen(
            mediaPlayerService: player,
            backendService: _FakeBackendService(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Truly empty project preserves 'No media selected'
      expect(find.text('No media selected'), findsOneWidget);

      // Add Text Overlay with zero media assets -> preview renders overlay instead of empty-state/gap
      await tester.tap(find.text('Add Text'));
      await tester.pumpAndSettle();

      expect(find.text('No media selected'), findsNothing);
      expect(find.textContaining('Timeline Gap'), findsNothing);
      expect(find.text('New Text'), findsWidgets);

      // Also verify Caption-only project renders captions in preview without mediaAssets
      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = screenState.timelineController;
      ctrl.setProject(
        EditorProject(
          id: 'cap-only',
          name: 'Caption Only',
          mediaAssets: [],
          tracks: [
            TimelineTrack(id: 't-vid', type: 'video', clips: []),
            TimelineTrack(
              id: 't-cap',
              type: 'caption',
              clips: [
                TimelineClip(
                  id: 'c-cap-1',
                  mediaAssetId: '',
                  timelineStartTime: 0.0,
                  sourceDuration: 4.0,
                  captionConfig: CaptionSegment(
                    text: 'Visible Standalone Caption',
                    startOffset: 0.0,
                    duration: 4.0,
                  ),
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No media selected'), findsNothing);
      expect(find.textContaining('Timeline Gap'), findsNothing);
      expect(find.text('Visible Standalone Caption'), findsWidgets);
    });

    testWidgets('2. Image clips render in preview, keep video player paused safely, and transition cleanly to video clips', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final tempDir = Directory.systemTemp.createTempSync('task1_img_preview_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final imageFile = File('${tempDir.path}/slide.png')
        ..writeAsBytesSync(_kValid1x1PngBytes);
      final videoFile = File('${tempDir.path}/clip.mp4')
        ..writeAsBytesSync(const [0, 1, 2, 3]);

      final player = _TrackingMediaPlayerService();
      addTearDown(player.dispose);

      final project = EditorProject(
        id: 'img-proj',
        name: 'Image Preview Project',
        mediaAssets: [
          MediaAsset(
            id: 'img-1',
            path: imageFile.path,
            type: 'image',
            durationSeconds: 3.0,
            isMissing: false,
          ),
          MediaAsset(
            id: 'vid-1',
            path: videoFile.path,
            type: 'video',
            durationSeconds: 4.0,
            isMissing: false,
          ),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-img',
                mediaAssetId: 'img-1',
                timelineStartTime: 0.0,
                sourceDuration: 3.0,
              ),
              TimelineClip(
                id: 'c-vid',
                mediaAssetId: 'vid-1',
                timelineStartTime: 3.0,
                sourceDuration: 4.0,
              ),
            ],
          ),
        ],
      );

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
      final TimelinePlaybackController playbackCtrl = screenState.playbackController;

      // At t=0 (image clip): Image widget renders, video decoder was NOT opened with slide.png and stays paused
      expect(find.byKey(const ValueKey('preview_image_c-img')), findsOneWidget);
      expect(player.openedPaths, isEmpty);
      expect(player.isPlaying, isFalse);

      // Start playback during image segment -> clock advances without opening image in video player
      playbackCtrl.play();
      expect(playbackCtrl.isPlaying, isTrue);
      await tester.pump(const Duration(milliseconds: 200));
      expect(player.openedPaths, isEmpty);
      expect(player.isPlaying, isFalse);
      playbackCtrl.pause();
      await tester.pump();

      // Seek into subsequent video segment -> opens and syncs clip.mp4 cleanly
      playbackCtrl.seek(4.0);
      await tester.pump();
      expect(player.openedPaths, contains(videoFile.path));
      expect(find.byKey(const ValueKey('preview_image_c-img')), findsNothing);

      // Missing image asset safely shows missing placeholder
      project.mediaAssets.first.isMissing = true;
      playbackCtrl.seek(1.0);
      await tester.pumpAndSettle();
      expect(find.textContaining('Media file missing:'), findsOneWidget);

      // Drain background filmstrip thumbnail timeout timers triggered by local dummy video/image files.
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
    });

    testWidgets('3. New Project button and Ctrl+N confirm unsaved changes, preserve state on Cancel, and reset project & playback on Discard/Save', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final player = _TrackingMediaPlayerService();
      addTearDown(player.dispose);
      final storage = _MemoryStorageService();

      final initial = EditorProject(
        id: 'proj-initial',
        name: 'Working Cut',
        mediaAssets: [
          MediaAsset(
            id: 'a1',
            path: 'C:/media/v1.mp4',
            type: 'video',
            durationSeconds: 10.0,
            isMissing: true,
          ),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid',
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
            mediaPlayerService: player,
            projectStorageService: storage,
            backendService: _FakeBackendService(),
            initialProject: initial,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
      final TimelineController ctrl = screenState.timelineController;
      final TimelinePlaybackController playbackCtrl = screenState.playbackController;
      final FocusNode editorFocus = screenState.editorFocusNode;

      // Make project dirty, select clip, and move playback position
      ctrl.selectClip('c1');
      ctrl.moveSelectedClips(2.0);
      playbackCtrl.seek(4.0);
      await tester.pumpAndSettle();
      expect(ctrl.hasUnsavedChanges, isTrue);
      expect(ctrl.isClipSelected('c1'), isTrue);

      // 1) Click New Project -> Cancel -> preserves project, selection, dirty state, and playback
      await tester.tap(find.byKey(const ValueKey('new_project_button')));
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('unsaved_cancel_button')));
      await tester.pumpAndSettle();

      expect(ctrl.project?.id, equals('proj-initial'));
      expect(ctrl.project?.name, equals('Working Cut'));
      expect(ctrl.isClipSelected('c1'), isTrue);
      expect(ctrl.hasUnsavedChanges, isTrue);
      expect(playbackCtrl.playbackPosition, closeTo(4.0, 1e-6));

      // 2) Ctrl+N -> Save & succeed -> saves old project, creates clean New Project, resets playback & focus
      fakePicker.nextDirectoryPath = 'C:/projects/saved_working_cut';
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('unsaved_save_button')));
      await tester.pumpAndSettle();

      expect(storage.savedByPath.containsKey('C:/projects/saved_working_cut'), isTrue);
      expect(ctrl.project?.id, isNot(equals('proj-initial')));
      expect(ctrl.project?.name, equals('New Project'));
      expect(ctrl.hasUnsavedChanges, isFalse);
      expect(ctrl.selectedClipIds, isEmpty);
      expect(screenState.projectFolderPath, isNull);
      expect(playbackCtrl.isPlaying, isFalse);
      expect(playbackCtrl.playbackPosition, equals(0.0));
      expect(find.widgetWithText(AppBar, 'New Project'), findsOneWidget);
      expect(find.text('No media selected'), findsOneWidget);
      expect(editorFocus.hasFocus, isTrue);

      // 3) Clean project -> Ctrl+N creates another new project immediately without confirmation dialog
      final secondId = ctrl.project!.id;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.text('Unsaved Changes'), findsNothing);
      expect(ctrl.project!.id, isNot(equals(secondId)));
      expect(ctrl.hasUnsavedChanges, isFalse);

      // 4) Dirty project -> New Project button -> Discard -> resets project & stops playback cleanly
      ctrl.addTrack('video');
      playbackCtrl.play();
      await tester.pump();
      expect(ctrl.hasUnsavedChanges, isTrue);

      await tester.tap(find.byKey(const ValueKey('new_project_button')));
      await tester.pumpAndSettle();
      expect(find.text('Unsaved Changes'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('unsaved_discard_button')));
      await tester.pumpAndSettle();

      expect(ctrl.hasUnsavedChanges, isFalse);
      expect(playbackCtrl.isPlaying, isFalse);
      expect(playbackCtrl.playbackPosition, equals(0.0));
    });
  });
}
