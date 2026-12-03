import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/models/timeline_command.dart';
import 'package:clip_editor/editor/screens/video_editor_screen.dart';
import 'package:clip_editor/editor/services/audio_waveform_service.dart';
import 'package:clip_editor/editor/services/media_probe_service.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'package:clip_editor/editor/services/video_thumbnail_service.dart';
import 'package:clip_editor/editor/widgets/timeline_clip_widget.dart';
import 'package:clip_editor/editor/widgets/timeline_export_dialog.dart';
import 'package:clip_editor/editor/widgets/timeline_ruler.dart';
import 'package:clip_editor/services/backend_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

final List<int> _kValid1x1PngBytes = [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
  0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137,
  0, 0, 0, 11, 73, 68, 65, 84, 120, 156, 99, 96, 0, 0, 0, 2,
  0, 1, 229, 39, 222, 250, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66,
  96, 130,
];

class _FakeFailProcess implements Process {
  @override
  Future<int> get exitCode => Future.value(1);

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 9001;

  @override
  IOSink get stdin => throw UnimplementedError();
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

/// Real on-disk storage service whose save/load uses synchronous file ops inside
/// widget tests (avoiding FakeAsync IO isolate deadlocks) while writing genuine
/// `project.json` files compatible with [ProjectStorageService].
class _SyncDiskProjectStorageService extends ProjectStorageService {
  int saveCalls = 0;
  int loadCalls = 0;

  @override
  Future<void> saveProject(EditorProject project, String targetPath) async {
    saveCalls++;
    final ext = p.extension(targetPath).toLowerCase();
    final String folderPath;
    final String filePath;
    if (ext == '.json' || ext == '.clipproj') {
      folderPath = p.dirname(targetPath);
      filePath = targetPath;
    } else {
      folderPath = targetPath;
      filePath = p.join(folderPath, 'project.json');
    }
    Directory(folderPath).createSync(recursive: true);
    File(filePath).writeAsStringSync(jsonEncode(project.toJson()));
  }

  @override
  Future<EditorProject?> loadProject(String pathOrDirectory) async {
    loadCalls++;
    final File file = FileSystemEntity.isDirectorySync(pathOrDirectory)
        ? File(p.join(pathOrDirectory, 'project.json'))
        : File(pathOrDirectory);
    if (!file.existsSync()) {
      throw FileSystemException('Project file not found: $pathOrDirectory');
    }
    final decoded = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final loaded = EditorProject.fromJson(decoded);
    for (final asset in loaded.mediaAssets) {
      asset.isMissing = !File(asset.path).existsSync();
    }
    return loaded;
  }
}

class _TrackingPlayerService extends MockMediaPlayerService {
  final List<String> openedPaths = [];
  final List<Duration> seekPositions = [];
  final List<double> rateHistory = [];
  bool isPlaying = false;
  double currentRate = 1.0;
  double currentVolume = 1.0;
  Duration currentPosition = Duration.zero;
  int playCount = 0;

  @override
  void open(String path) {
    openedPaths.add(path);
    super.open(path);
  }

  @override
  void play() {
    playCount++;
    isPlaying = true;
    super.play();
  }

  @override
  void pause() {
    isPlaying = false;
    super.pause();
  }

  @override
  void seek(Duration position) {
    seekPositions.add(position);
    currentPosition = position;
    super.seek(position);
  }

  @override
  double get playbackRate => currentRate;

  @override
  void setPlaybackRate(double rate) {
    currentRate = rate;
    rateHistory.add(rate);
    super.setPlaybackRate(rate);
  }

  @override
  double get volume => currentVolume;

  @override
  void setVolume(double volume) {
    currentVolume = volume.clamp(0.0, 1.0);
    super.setVolume(volume);
  }

  @override
  Duration get position => currentPosition;
}

class _FakeBackendService extends BackendService {
  Map<String, dynamic>? lastProjectJson;
  Map<String, dynamic>? lastExportSettings;
  String? lastOutputPath;
  int renderCalls = 0;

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

  @override
  Future<Map<String, dynamic>> renderTimeline({
    required Map<String, dynamic> projectJson,
    required String outputPath,
    Map<String, dynamic>? exportSettings,
    bool overwrite = false,
  }) async {
    renderCalls++;
    lastProjectJson = projectJson;
    lastExportSettings = exportSettings;
    lastOutputPath = outputPath;
    return {
      'job_id': 'job-e2e-$renderCalls',
      'status': 'completed',
      'progress': 100.0,
      'output_path': outputPath,
    };
  }

  @override
  Future<Map<String, dynamic>> getRenderJobStatus(String jobId) async {
    return {
      'job_id': jobId,
      'status': 'completed',
      'progress': 100.0,
      'output_path': lastOutputPath,
    };
  }
}

Slider _findSliderForLabel(WidgetTester tester, String label) {
  final labelMatches = find.text(label);
  for (final labelElement in labelMatches.evaluate()) {
    final containerFinder = find.ancestor(
      of: find.byWidget(labelElement.widget),
      matching: find.byType(Column),
    );
    for (final element in containerFinder.evaluate()) {
      final sliderFinder = find.descendant(
        of: find.byWidget(element.widget),
        matching: find.byType(Slider),
      );
      if (sliderFinder.evaluate().length == 1) {
        return tester.widget<Slider>(sliderFinder.first);
      }
    }
  }
  fail('Could not find unique Slider for label "$label"');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late FilePickerPlatform originalFilePicker;
  late _FakeFilePicker fakePicker;

  late Future<ProcessResult> Function(String, List<String>)? origProbeRunner;
  late Future<Process> Function(String, List<String>)? origWaveformRunner;
  late Future<Process> Function(String, List<String>)? origThumbRunner;

  setUp(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.physicalSize = const Size(1440, 900);
    binding.platformDispatcher.views.first.devicePixelRatio = 1.0;

    tempDir = await Directory.systemTemp.createTemp('e2e_task3_workflow_');
    originalFilePicker = FilePickerPlatform.instance;
    fakePicker = _FakeFilePicker();
    FilePickerPlatform.instance = fakePicker;

    origProbeRunner = MediaProbeService().processRunner;
    origWaveformRunner = AudioWaveformService().processRunner;
    origThumbRunner = VideoThumbnailService().processRunner;

    MediaProbeService().processRunner = (_, _) async => ProcessResult(0, 0, '12.0\n', '');
    AudioWaveformService().processRunner = (_, _) async => _FakeFailProcess();
    VideoThumbnailService().processRunner = (_, _) async => _FakeFailProcess();
  });

  tearDown(() async {
    MediaProbeService().processRunner = origProbeRunner;
    AudioWaveformService().processRunner = origWaveformRunner;
    VideoThumbnailService().processRunner = origThumbRunner;
    FilePickerPlatform.instance = originalFilePicker;

    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first.resetPhysicalSize();
    binding.platformDispatcher.views.first.resetDevicePixelRatio();

    PaintingBinding.instance.imageCache.clear();
    if (await tempDir.exists()) {
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException catch (_) {
        // Windows may briefly retain decoded asset file handles after widget disposal.
      }
    }
  });

  group('End-to-End Task 3 - Full Editing Workflow Integration Tests', () {
    testWidgets(
      '1. Complete editing lifecycle: import, select, edit & clamp, play/live-sync, scrub, split, undo/redo, export settings, save, new project, reload, and verify',
      (WidgetTester tester) async {
        // Prepare real local media files on disk in tempDir
        final videoFile = File(p.join(tempDir.path, 'main_clip.mp4'))
          ..writeAsBytesSync([0, 1, 2, 3, 4]);
        final imageFile = File(p.join(tempDir.path, 'slide_card.png'))
          ..writeAsBytesSync(_kValid1x1PngBytes);
        final saveDir = Directory(p.join(tempDir.path, 'saved_e2e_project'));

        final player = _TrackingPlayerService();
        addTearDown(player.dispose);
        final storage = _SyncDiskProjectStorageService();
        final backend = _FakeBackendService();

        await tester.pumpWidget(
          MaterialApp(
            home: VideoEditorScreen(
              mediaPlayerService: player,
              projectStorageService: storage,
              backendService: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController ctrl = screenState.timelineController;
        final TimelinePlaybackController playback = screenState.playbackController;

        // Clean empty state before import
        expect(find.text('No media selected'), findsOneWidget);
        expect(ctrl.project?.tracks.length, greaterThanOrEqualTo(1));

        // 1. Import video + image media via Import Media flow
        fakePicker.nextFiles = [
          _FakePlatformFile(name: 'main_clip.mp4', path: videoFile.path),
        ];
        await tester.tap(find.text('Import Media'));
        await tester.pumpAndSettle();

        expect(ctrl.project!.mediaAssets.length, 1);
        final videoAsset = ctrl.project!.mediaAssets.first;
        expect(videoAsset.type, 'video');
        expect(videoAsset.durationSeconds, closeTo(12.0, 1e-6));
        expect(videoAsset.isMissing, isFalse);

        final videoTrack = ctrl.project!.tracks.firstWhere((t) => t.type == 'video');
        expect(videoTrack.clips.length, 1);
        final initialVideoClipId = videoTrack.clips.first.id;

        // Rename project via PropertiesPanel
        ctrl.clearSelection();
        await tester.pump();
        final nameField = find.widgetWithText(TextField, 'Project Name');
        await tester.enterText(nameField, 'End-to-End Film');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(ctrl.project!.name, 'End-to-End Film');

        // Also import image asset and insert it right after the video segment,
        // plus add Text overlay and two captions for preview & clamping checks.
        fakePicker.nextFiles = [
          _FakePlatformFile(name: 'slide_card.png', path: imageFile.path),
        ];
        await tester.tap(find.text('Import Media'));
        await tester.pumpAndSettle();
        expect(ctrl.project!.mediaAssets.length, 2);
        final imageAsset = ctrl.project!.mediaAssets[1];
        expect(imageAsset.type, 'image');

        ctrl.setPlayheadPosition(12.0);
        await tester.pump();
        final insertedImageClip = ctrl.insertAssetAtPlayhead(imageAsset);
        expect(insertedImageClip, isNotNull);
        expect(insertedImageClip!.timelineStartTime, closeTo(12.0, 1e-6));

        // Add Text overlay at t=0 via toolbar 'Add Text' button
        ctrl.setPlayheadPosition(0.0);
        await tester.pump();
        await tester.tap(find.text('Add Text'));
        await tester.pumpAndSettle();
        expect(find.text('New Text'), findsWidgets);

        // Add adjacent captions [0.0, 2.0) and [4.0, 6.0) on caption track
        final capTrack = ctrl.project!.tracks.firstWhere(
          (t) => t.type == 'caption',
          orElse: () {
            ctrl.addTrack('caption');
            return ctrl.project!.tracks.firstWhere((t) => t.type == 'caption');
          },
        );
        final cap1 = TimelineClip(
          id: 'cap-e2e-1',
          mediaAssetId: '',
          timelineStartTime: 0.0,
          sourceStartTime: 0.0,
          sourceDuration: 2.0,
          captionConfig: CaptionSegment(
            text: 'Opening Line',
            startOffset: 0.0,
            duration: 2.0,
          ),
        );
        final cap2 = TimelineClip(
          id: 'cap-e2e-2',
          mediaAssetId: '',
          timelineStartTime: 4.0,
          sourceStartTime: 0.0,
          sourceDuration: 2.0,
          captionConfig: CaptionSegment(
            text: 'Second Line',
            startOffset: 0.0,
            duration: 2.0,
          ),
        );
        ctrl.executeCommand(
          AddClipsBatchCommand(track: capTrack, clips: [cap1, cap2]),
        );
        await tester.pumpAndSettle();

        // Verify caption overlap clamping via PropertiesPanel Duration slider
        ctrl.selectClip('cap-e2e-1');
        await tester.pump();
        final capDurationSlider = _findSliderForLabel(tester, 'Duration');
        capDurationSlider.onChangeStart?.call(2.0);
        capDurationSlider.onChanged?.call(10.0); // neighbor cap2 starts at 4.0 -> clamp to 4.0
        capDurationSlider.onChangeEnd?.call(4.0);
        await tester.pump();
        expect(ctrl.getSelectedClip()!.timelineDuration, closeTo(4.0, 1e-6));
        expect(ctrl.hasOverlapOnTrack(capTrack, ctrl.getSelectedClip()!), isFalse);

        // Reset cap1 back to 2.0s via Undo so gap remains clean
        ctrl.undo();
        await tester.pump();
        expect(
          capTrack.clips.firstWhere((c) => c.id == 'cap-e2e-1').timelineDuration,
          closeTo(2.0, 1e-6),
        );

        // 2. Select the main video TimelineClipWidget on the timeline UI
        final videoClipWidgetFinder = find.byWidgetPredicate(
          (w) => w is TimelineClipWidget && w.clip.id == initialVideoClipId,
        );
        expect(videoClipWidgetFinder, findsOneWidget);
        await tester.tap(videoClipWidgetFinder);
        await tester.pumpAndSettle();
        expect(ctrl.getSelectedClip()?.id, initialVideoClipId);
        expect(find.text('Properties: VIDEO'), findsOneWidget);

        // 3. Edit clip properties (Opacity & Speed) via PropertiesPanel sliders
        final opacitySlider = _findSliderForLabel(tester, 'Opacity');
        opacitySlider.onChangeStart?.call(1.0);
        opacitySlider.onChanged?.call(0.75);
        opacitySlider.onChangeEnd?.call(0.75);
        await tester.pump();

        final speedSlider = _findSliderForLabel(tester, 'Speed');
        speedSlider.onChangeStart?.call(1.0);
        speedSlider.onChanged?.call(1.5); // 12.0 / 1.5 = 8.0s timelineDuration
        speedSlider.onChangeEnd?.call(1.5);
        await tester.pump();

        var selectedVid = ctrl.getSelectedClip()!;
        expect(selectedVid.opacity, closeTo(0.75, 1e-6));
        expect(selectedVid.playbackSpeed, closeTo(1.5, 1e-6));
        expect(selectedVid.timelineDuration, closeTo(8.0, 1e-6));

        // 4. Preview playback & Task 2A live speed / track visibility synchronization
        ctrl.setPlayheadPosition(1.0);
        await tester.pump();
        await tester.tap(find.byTooltip('Play/Pause (Space)'));
        await tester.pump();
        expect(playback.isPlaying, isTrue);
        expect(player.isPlaying, isTrue);
        expect(player.currentRate, closeTo(1.5, 0.001));

        // Live speed update while playing -> rate updates without stopping playback
        final liveSpeedSlider = _findSliderForLabel(tester, 'Speed');
        liveSpeedSlider.onChangeStart?.call(1.5);
        liveSpeedSlider.onChanged?.call(1.25); // 12.0 / 1.25 = 9.6s
        liveSpeedSlider.onChangeEnd?.call(1.25);
        await tester.pump();
        expect(playback.isPlaying, isTrue);
        expect(player.currentRate, closeTo(1.25, 0.001));

        // Hide video track during playback -> stops primary video playback while
        // overlay-only text/captions still remain visible in preview at t=1.0
        ctrl.toggleTrackVisibility(videoTrack);
        await tester.pump();
        expect(videoTrack.isHidden, isTrue);
        expect(player.isPlaying, isFalse);
        expect(
          find.descendant(
            of: find.byType(AspectRatio),
            matching: find.text('Opening Line'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(AspectRatio),
            matching: find.text('New Text'),
          ),
          findsOneWidget,
        );

        // Unhide video track -> resumes primary video playback seamlessly
        ctrl.toggleTrackVisibility(videoTrack);
        await tester.pump();
        expect(videoTrack.isHidden, isFalse);
        expect(player.isPlaying, isTrue);

        // Pause playback via transport button
        await tester.tap(find.byTooltip('Play/Pause (Space)'));
        await tester.pump();
        expect(playback.isPlaying, isFalse);

        // Verify image clip preview safely renders image widget without playing video
        ctrl.setPlayheadPosition(13.0);
        await tester.pump();
        expect(
          find.byKey(ValueKey('preview_image_${insertedImageClip.id}')),
          findsOneWidget,
        );
        expect(player.isPlaying, isFalse);

        // 5. Scrub timeline via TimelineRuler gesture back inside video segment
        final rulerFinder = find.byType(TimelineRuler);
        expect(rulerFinder, findsOneWidget);
        final rulerTopLeft = tester.getTopLeft(rulerFinder);
        await tester.dragFrom(
          rulerTopLeft + const Offset(10, 10),
          const Offset(70, 0),
        );
        await tester.pumpAndSettle();

        final double scrubbedPos = ctrl.playheadPosition;
        expect(scrubbedPos, greaterThan(0.5));
        expect(scrubbedPos, lessThan(9.0));
        expect(playback.playbackPosition, closeTo(scrubbedPos, 1e-3));

        // 6. Select video clip and split at scrubbed playhead via Split button
        ctrl.selectClip(initialVideoClipId);
        await tester.pump();
        expect(ctrl.canSplitAtPlayhead, isTrue);

        await tester.tap(find.byTooltip('Split at Playhead (Ctrl+B)'));
        await tester.pumpAndSettle();

        // Now video track has left split + right split + image clip = 3 clips
        final splitLeft = videoTrack.clips[0];
        final splitRight = videoTrack.clips[1];
        expect(videoTrack.clips.length, 3);
        expect(splitLeft.timelineStartTime, closeTo(0.0, 1e-6));
        expect(splitLeft.timelineEndTime, closeTo(scrubbedPos, 1e-6));
        expect(splitRight.timelineStartTime, closeTo(scrubbedPos, 1e-6));
        expect(splitLeft.opacity, closeTo(0.75, 1e-6));
        expect(splitLeft.playbackSpeed, closeTo(1.25, 1e-6));
        expect(splitRight.playbackSpeed, closeTo(1.25, 1e-6));

        // 7. Undo and Redo edits (Ctrl+Z merges split, Ctrl+Shift+Z restores split)
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(videoTrack.clips.length, 2);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(videoTrack.clips.length, 3);

        // Configure & confirm Export Settings (9:16 + 720p + 60 FPS) -> Task 2C persistence
        await tester.tap(find.byKey(const ValueKey('export_video_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('9:16 Vertical'));
        await tester.pump();
        await tester.tap(find.text('720p (720x1280)'));
        await tester.tap(find.text('60 FPS'));
        final exportOutPath = p.join(tempDir.path, 'final_cut.mp4');
        await tester.enterText(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.byType(TextField),
          ),
          exportOutPath,
        );
        await tester.pump();
        await tester.tap(
          find.descendant(
            of: find.byType(TimelineExportDialog),
            matching: find.text('Export Video'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        if (find.text('Close').evaluate().isNotEmpty) {
          await tester.tap(find.text('Close'));
          await tester.pumpAndSettle();
        }
        expect(ctrl.project!.exportSettings?.resolutionWidth, 720);
        expect(ctrl.project!.exportSettings?.resolutionHeight, 1280);
        expect(ctrl.project!.exportSettings?.fps, 60);

        // 8. Save the project to disk via AppBar Save button
        fakePicker.nextDirectoryPath = saveDir.path;
        await tester.tap(find.byTooltip('Save Project (Ctrl+S)'));
        await tester.pumpAndSettle();

        expect(storage.saveCalls, 1);
        expect(ctrl.hasUnsavedChanges, isFalse);
        final savedJsonFile = File(p.join(saveDir.path, 'project.json'));
        expect(savedJsonFile.existsSync(), isTrue);

        // Verify saved project.json is also cleanly readable by real ProjectStorageService
        final realLoaded = await tester.runAsync<EditorProject?>(
          () => ProjectStorageService().loadProject(saveDir.path),
        );
        expect(realLoaded, isNotNull);
        expect(realLoaded!.name, 'End-to-End Film');
        expect(realLoaded.exportSettings?.fps, 60);

        // 9. Create a New Project via toolbar button (project is clean -> immediate reset)
        final savedProjectId = ctrl.project!.id;
        await tester.tap(find.byKey(const ValueKey('new_project_button')));
        await tester.pumpAndSettle();

        expect(ctrl.project!.id, isNot(savedProjectId));
        expect(ctrl.project!.name, 'New Project');
        expect(ctrl.project!.mediaAssets, isEmpty);
        expect(ctrl.hasUnsavedChanges, isFalse);
        expect(screenState.projectFolderPath, isNull);
        expect(find.text('No media selected'), findsOneWidget);

        // Also test Ctrl+N unsaved confirmation on the fresh project (Cancel preserves dirty edit)
        ctrl.addTrack('audio');
        await tester.pump();
        expect(ctrl.hasUnsavedChanges, isTrue);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('Unsaved Changes'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('unsaved_cancel_button')));
        await tester.pumpAndSettle();
        expect(ctrl.hasUnsavedChanges, isTrue);

        // 10. Load the previously saved project via Load Project (discarding temporary dirty track)
        fakePicker.nextFiles = [
          _FakePlatformFile(name: 'project.json', path: savedJsonFile.path),
        ];
        await tester.tap(find.byTooltip('Load Project'));
        await tester.pumpAndSettle();
        expect(find.text('Unsaved Changes'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('unsaved_discard_button')));
        await tester.pumpAndSettle();

        expect(storage.loadCalls, 1);

        // 11. Verify all restored timeline, properties, media references, and export settings
        final restored = ctrl.project!;
        expect(restored.id, savedProjectId);
        expect(restored.name, 'End-to-End Film');
        expect(ctrl.hasUnsavedChanges, isFalse);
        expect(screenState.projectFolderPath, saveDir.path);

        // Restored media references
        expect(restored.mediaAssets.length, 2);
        expect(restored.mediaAssets[0].path, videoFile.path);
        expect(restored.mediaAssets[0].isMissing, isFalse);
        expect(restored.mediaAssets[1].path, imageFile.path);
        expect(restored.mediaAssets[1].isMissing, isFalse);

        // Restored tracks & split/edited clips
        final restoredVideoTrack = restored.tracks.firstWhere((t) => t.type == 'video');
        expect(restoredVideoTrack.clips.length, 3);
        expect(restoredVideoTrack.clips[0].opacity, closeTo(0.75, 1e-6));
        expect(restoredVideoTrack.clips[0].playbackSpeed, closeTo(1.25, 1e-6));
        expect(restoredVideoTrack.clips[1].playbackSpeed, closeTo(1.25, 1e-6));
        expect(restoredVideoTrack.clips[2].mediaAssetId, imageAsset.id);

        final restoredCapTrack = restored.tracks.firstWhere((t) => t.type == 'caption');
        expect(restoredCapTrack.clips.length, 2);
        expect(restoredCapTrack.clips[0].captionConfig?.text, 'Opening Line');
        expect(restoredCapTrack.clips[1].captionConfig?.text, 'Second Line');

        final restoredTextTrack = restored.tracks.firstWhere((t) => t.type == 'text');
        expect(restoredTextTrack.clips.length, 1);

        // Restored export settings & live UI reflection (Preview AspectRatio + PropertiesPanel)
        expect(restored.exportSettings?.resolutionWidth, 720);
        expect(restored.exportSettings?.resolutionHeight, 1280);
        expect(restored.exportSettings?.fps, 60);

        ctrl.clearSelection();
        await tester.pump();
        expect(find.text('720 x 1280'), findsOneWidget);
        expect(find.text('60 fps'), findsOneWidget);
        final AspectRatio restoredAspect = tester.widget<AspectRatio>(
          find.byType(AspectRatio),
        );
        expect(restoredAspect.aspectRatio, closeTo(720 / 1280, 0.001));
      },
    );

    testWidgets(
      '2. Overlay-only project persists across Save, Ctrl+N save-and-replace, and Load while rendering overlays cleanly',
      (WidgetTester tester) async {
        final saveDir = Directory(p.join(tempDir.path, 'overlay_only_proj'));
        final storage = _SyncDiskProjectStorageService();
        final backend = _FakeBackendService();
        final player = _TrackingPlayerService();
        addTearDown(player.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: VideoEditorScreen(
              mediaPlayerService: player,
              projectStorageService: storage,
              backendService: backend,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final dynamic screenState = tester.state(find.byType(VideoEditorScreen));
        final TimelineController ctrl = screenState.timelineController;

        // Build overlay-only project with zero media assets
        await tester.tap(find.text('Add Text'));
        await tester.pumpAndSettle();
        expect(ctrl.project!.mediaAssets, isEmpty);
        expect(find.text('No media selected'), findsNothing);
        expect(find.text('New Text'), findsWidgets);

        // Ctrl+N on dirty overlay-only project -> choose Save -> writes to disk & resets cleanly
        fakePicker.nextDirectoryPath = saveDir.path;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('unsaved_save_button')));
        await tester.pumpAndSettle();

        final savedFile = File(p.join(saveDir.path, 'project.json'));
        expect(savedFile.existsSync(), isTrue);
        expect(ctrl.project!.name, 'New Project');
        expect(ctrl.hasUnsavedChanges, isFalse);
        expect(find.text('No media selected'), findsOneWidget);

        // Load overlay-only project back -> renders overlay cleanly with zero media assets
        fakePicker.nextFiles = [
          _FakePlatformFile(name: 'project.json', path: savedFile.path),
        ];
        await tester.tap(find.byTooltip('Load Project'));
        await tester.pumpAndSettle();

        expect(ctrl.project!.mediaAssets, isEmpty);
        expect(find.text('No media selected'), findsNothing);
        expect(find.text('New Text'), findsWidgets);
        expect(ctrl.hasUnsavedChanges, isFalse);
      },
    );
  });
}
