import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../services/backend_service.dart';
import '../../services/media_player_service.dart';
import '../../services/player_pool_manager.dart';
import '../../services/transcription_repository.dart';
import '../controllers/timeline_controller.dart';
import '../controllers/timeline_playback_controller.dart';
import '../models/project_models.dart';
import '../models/timeline_command.dart';
import '../services/audio_waveform_service.dart';
import '../services/media_probe_service.dart';
import '../services/project_storage_service.dart';
import '../services/srt_parser.dart';
import '../services/video_thumbnail_service.dart';
import '../theme/editor_theme.dart';
import '../widgets/interactive_timeline.dart';
import '../widgets/media_library_panel.dart';
import '../widgets/properties_panel.dart';
import '../widgets/timeline_export_dialog.dart';

class VideoEditorScreen extends StatefulWidget {
  final MediaPlayerService mediaPlayerService;
  final ProjectStorageService? projectStorageService;
  final BackendService? backendService;
  final EditorProject? initialProject;
  final bool isActive;
  final bool disposeMediaPlayer;

  const VideoEditorScreen({
    super.key,
    required this.mediaPlayerService,
    this.projectStorageService,
    this.backendService,
    this.initialProject,
    this.isActive = true,
    this.disposeMediaPlayer = true,
  });

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  String? _projectFolderPath;
  String? _selectedAssetId;

  late final TimelineController _timelineController;
  late final TimelinePlaybackController _playbackController;
  late final ProjectStorageService _projectStorageService;
  late final BackendService _backendService;
  final FocusNode _editorFocusNode = FocusNode(debugLabel: 'EditorRootFocus');
  final PrimaryPlayerDisposalCoordinator _primaryDisposalCoordinator =
      PrimaryPlayerDisposalCoordinator();

  EditorProject? get _currentProject => _timelineController.project;

  @visibleForTesting
  FocusNode get editorFocusNode => _editorFocusNode;
  @visibleForTesting
  TimelinePlaybackController get playbackController => _playbackController;
  @visibleForTesting
  TimelineController get timelineController => _timelineController;
  @visibleForTesting
  BackendService get backendService => _backendService;
  @visibleForTesting
  String? get projectFolderPath => _projectFolderPath;
  @visibleForTesting
  PrimaryPlayerDisposalCoordinator get primaryDisposalCoordinator =>
      _primaryDisposalCoordinator;

  @override
  void initState() {
    super.initState();
    _primaryDisposalCoordinator.attach();
    _timelineController = TimelineController();
    _projectStorageService =
        widget.projectStorageService ?? ProjectStorageService();
    _backendService = widget.backendService ?? BackendService();

    if (widget.initialProject != null) {
      _timelineController.setProject(widget.initialProject!);
    } else {
      _createNewProject();
    }

    _playbackController = TimelinePlaybackController(
      timelineController: _timelineController,
      mediaPlayerService: widget.mediaPlayerService,
    );

    _playbackController.addListener(_onPlaybackStateChanged);
    _timelineController.addListener(_onTimelineStateChanged);

    _initBackend();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.isActive) {
        _editorFocusNode.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(covariant VideoEditorScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.isActive) {
          _editorFocusNode.requestFocus();
        }
      });
    }
  }

  void _restoreEditorFocus() {
    if (mounted && widget.isActive) {
      _editorFocusNode.requestFocus();
    }
  }

  Future<void> _initBackend() async {
    await _backendService.initBackend();
    if (mounted) {
      setState(() {});
    }
  }

  void _onPlaybackStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onTimelineStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _editorFocusNode.dispose();
    _playbackController.removeListener(_onPlaybackStateChanged);
    _timelineController.removeListener(_onTimelineStateChanged);
    final slot0Handle = _playbackController.slot0Handle;
    _playbackController.dispose();
    _timelineController.dispose();
    if (widget.disposeMediaPlayer) {
      _primaryDisposalCoordinator.coordinatePrimaryDisposal(
        slot0Handle: slot0Handle,
        primaryPlayer: widget.mediaPlayerService,
      );
    }
    AudioWaveformService().clearCache();
    VideoThumbnailService().pruneCache();
    if (widget.backendService == null) {
      _backendService.stopBackend();
    }
    super.dispose();
  }

  void _createNewProject() {
    final newId = const Uuid().v4();
    final project = EditorProject(
      id: newId,
      name: 'New Project',
      mediaAssets: [],
      tracks: [
        TimelineTrack(id: 't-vid', type: 'video', clips: []),
        TimelineTrack(id: 't-aud', type: 'audio', clips: []),
        TimelineTrack(id: 't-cap', type: 'caption', clips: []),
        TimelineTrack(id: 't-txt', type: 'text', clips: []),
      ],
    );

    AudioWaveformService().clearCache();
    VideoThumbnailService().pruneCache();

    setState(() {
      _projectFolderPath = null;
      _selectedAssetId = null;
      _timelineController.setProject(project);
    });
  }

  void _togglePlayback() {
    _restoreEditorFocus();
    _playbackController.togglePlayPause();
  }

  Future<void> _importMedia() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: [
        ...MediaProbeService.videoExtensions,
        ...MediaProbeService.audioExtensions,
        ...MediaProbeService.imageExtensions,
      ],
    );

    if (files.isNotEmpty) {
      final paths = files.map((f) => f.path).whereType<String>().toList();
      if (paths.isNotEmpty) {
        await _importFiles(paths);
      }
    }
  }

  Future<void> _importFiles(List<String> paths) async {
    final EditorProject? targetProject = _currentProject;
    if (targetProject == null || paths.isEmpty) return;

    int importedCount = 0;
    int duplicateCount = 0;
    int unsupportedCount = 0;

    for (final rawPath in paths) {
      if (rawPath.trim().isEmpty) continue;
      if (!mounted || !identical(_currentProject, targetProject)) return;

      final file = File(rawPath);
      final normalizedPath = p.normalize(file.path);

      final type = MediaProbeService.detectMediaType(normalizedPath);
      if (type == null) {
        unsupportedCount++;
        continue;
      }

      final isDuplicate = targetProject.mediaAssets.any(
        (existing) =>
            p.canonicalize(existing.path) == p.canonicalize(normalizedPath),
      );

      if (isDuplicate) {
        duplicateCount++;
        continue;
      }

      // ISOLATED PROBING: Never touches widget.mediaPlayerService!
      final actualDuration =
          await MediaProbeService().probeDuration(normalizedPath);
      if (!mounted || !identical(_currentProject, targetProject)) return;

      final mediaId = const Uuid().v4();
      final newAsset = MediaAsset(
        id: mediaId,
        path: normalizedPath,
        type: type,
        durationSeconds: actualDuration,
        isMissing: !file.existsSync(),
        dateAdded: DateTime.now(),
      );

      // Asynchronously extract waveform peaks without blocking or dirtying replaced projects
      if (type == 'audio' || type == 'video') {
        AudioWaveformService()
            .extractPeaks(normalizedPath, assetId: mediaId)
            .then((peaks) {
          if (mounted &&
              identical(_currentProject, targetProject) &&
              peaks.isNotEmpty) {
            setState(() {
              newAsset.waveformPeaks = peaks;
            });
          }
        });
      }

      setState(() {
        targetProject.mediaAssets.add(newAsset);
        importedCount++;

        // Auto-add to appropriate track ONLY if it's the very first clip on that track and timeline is empty
        final targetTrackType = type == 'audio' ? 'audio' : 'video';
        TimelineTrack? track;
        for (final t in targetProject.tracks) {
          if (t.type == targetTrackType &&
              !t.isLocked &&
              _timelineController.isAssetCompatibleWithTrack(newAsset, t)) {
            track = t;
            break;
          }
        }
        if (track != null &&
            track.clips.isEmpty &&
            targetProject.mediaAssets.length == 1) {
          final clip = TimelineClip(
            id: const Uuid().v4(),
            mediaAssetId: mediaId,
            sourceDuration: actualDuration,
            timelineStartTime: 0.0,
          );
          _timelineController.executeCommand(
            AddClipCommand(track: track, clip: clip),
          );
        }
        _timelineController.markProjectDirty();
      });
    }

    if (mounted) {
      if (duplicateCount > 0 && importedCount == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              duplicateCount == 1
                  ? 'Asset already exists in Media Library.'
                  : '$duplicateCount assets already exist in Media Library.',
            ),
            backgroundColor: EditorTheme.warning,
            duration: const Duration(seconds: 2),
          ),
        );
      } else if (unsupportedCount > 0 && importedCount == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Unsupported file format(s) rejected.'),
            backgroundColor: EditorTheme.danger,
            duration: Duration(seconds: 2),
          ),
        );
      } else if (importedCount > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Imported $importedCount media asset(s).'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  void _addAssetToTimeline(MediaAsset asset) {
    if (_currentProject == null) return;
    final inserted = _timelineController.insertAssetAtPlayhead(asset);
    if (inserted == null && mounted) {
      final targetTrackType = asset.type == 'audio' ? 'audio' : 'video';
      final matchingTracks = _currentProject!.tracks.where(
        (t) =>
            t.type == targetTrackType &&
            _timelineController.isAssetCompatibleWithTrack(asset, t),
      );
      final bool allLocked =
          matchingTracks.isNotEmpty && matchingTracks.every((t) => t.isLocked);
      final String message = allLocked
          ? '${targetTrackType[0].toUpperCase()}${targetTrackType.substring(1)} track is locked.'
          : 'Unable to add asset onto a compatible unlocked track.';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }

  void _handleAddTextOverlay() {
    final targetProject = _currentProject;
    if (targetProject == null) return;

    TimelineTrack? existingTextTrack;
    for (final track in targetProject.tracks) {
      if (track.type == 'text') {
        existingTextTrack = track;
        break;
      }
    }

    if (existingTextTrack != null && existingTextTrack.isLocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Text track is locked.')),
      );
      return;
    }

    final TimelineTrack textTrack = existingTextTrack ??
        TimelineTrack(
          id: 't-txt-${const Uuid().v4().substring(0, 4)}',
          type: 'text',
          clips: [],
        );

    final playhead = _timelineController.playheadPosition;
    const double defaultTextDuration = 5.0;
    final resolvedStart = _timelineController.findNonOverlappingStartTime(
      track: textTrack,
      desiredStartTime: playhead,
      duration: defaultTextDuration,
      allowShiftBackward: false,
    );
    if (resolvedStart == null) return;

    final clip = TimelineClip(
      id: const Uuid().v4(),
      mediaAssetId: '',
      timelineStartTime: resolvedStart,
      sourceStartTime: 0.0,
      sourceDuration: defaultTextDuration,
      textConfig: TextOverlay(
        text: 'New Text',
        fontFamily: 'Arial',
        fontSize: 32.0,
        colorHex: '#FFFFFF',
        xPos: 0.5,
        yPos: 0.5,
        alignment: 'center',
      ),
    );

    if (existingTextTrack == null) {
      _timelineController.executeCommand(
        CompositeCommand(
          [
            AddTrackCommand(project: targetProject, track: textTrack),
            AddClipCommand(track: textTrack, clip: clip),
          ],
          description: 'Add text overlay',
        ),
      );
    } else {
      _timelineController.executeCommand(
        AddClipCommand(track: textTrack, clip: clip),
      );
    }
    _timelineController.selectClip(clip.id);
  }

  Future<void> _handleCaptionAction(String action) async {
    final targetProject = _currentProject;
    if (targetProject == null) return;

    TimelineTrack? existingCaptionTrack;
    for (final track in targetProject.tracks) {
      if (track.type == 'caption') {
        existingCaptionTrack = track;
        break;
      }
    }

    if (existingCaptionTrack != null && existingCaptionTrack.isLocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Caption track is locked.')),
      );
      return;
    }

    List<TimelineClip>? clips;
    String? successMessage;

    if (action == 'import_srt') {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['srt'],
      );
      if (file == null || file.path == null) return;
      if (!mounted || !identical(_currentProject, targetProject)) return;
      try {
        final content = await File(file.path!).readAsString();
        if (!mounted || !identical(_currentProject, targetProject)) return;
        final entries = SrtParser.parseSrt(content);
        if (entries.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No subtitles found in SRT file.')),
          );
          return;
        }
        clips = SrtParser.entriesToTimelineClips(entries);
        successMessage = 'Imported ${clips.length} subtitles from SRT.';
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to parse SRT file: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }
    } else if (action == 'import_ai') {
      final repo = TranscriptionRepository.instance;
      if (!repo.hasTranscripts) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No transcripts found from AI Clip Studio. Transcribe a video in AI Clip Studio first, or import an SRT file.',
            ),
          ),
        );
        return;
      }
      clips = SrtParser.transcriptsToTimelineClips(repo.latestTranscripts);
      if (clips.isEmpty) return;
      successMessage =
          'Imported ${clips.length} caption segments from AI Clip Studio.';
    } else if (action == 'import_whisper') {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file == null || file.path == null) return;
      if (!mounted || !identical(_currentProject, targetProject)) return;
      try {
        final content = await File(file.path!).readAsString();
        if (!mounted || !identical(_currentProject, targetProject)) return;
        final entries = SrtParser.parseWhisperJson(content);
        if (entries.isEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('No transcript segments found in JSON file.'),
            ),
          );
          return;
        }
        clips = SrtParser.entriesToTimelineClips(entries);
        successMessage = 'Imported ${clips.length} segments from Whisper JSON.';
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Failed to parse Whisper JSON: $e'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }
    }

    if (clips == null || clips.isEmpty) return;
    if (!mounted || !identical(_currentProject, targetProject)) return;

    final TimelineTrack captionTrack = existingCaptionTrack ??
        TimelineTrack(
          id: 't-cap-${const Uuid().v4().substring(0, 4)}',
          type: 'caption',
          clips: [],
        );

    if (existingCaptionTrack == null) {
      _timelineController.executeCommand(
        CompositeCommand(
          [
            AddTrackCommand(project: targetProject, track: captionTrack),
            AddClipsBatchCommand(track: captionTrack, clips: clips),
          ],
          description: 'Import captions',
        ),
      );
    } else {
      _timelineController.executeCommand(
        AddClipsBatchCommand(track: captionTrack, clips: clips),
      );
    }

    if (mounted && successMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(successMessage)),
      );
    }
  }

  Future<bool> _loadProjectFromPath(String path) async {
    try {
      final project = await _projectStorageService.loadProject(path);
      if (project == null) {
        throw const FormatException('Project could not be loaded.');
      }

      final isDir = FileSystemEntity.isDirectorySync(path);
      final projectDir = isDir ? path : p.dirname(path);

      if (!mounted) return false;

      final retainedIds = project.mediaAssets.map((a) => a.id).toSet();
      AudioWaveformService().retainAssets(retainedIds);
      VideoThumbnailService().pruneCache(retainedAssetIds: retainedIds);

      setState(() {
        _projectFolderPath = projectDir;
        _selectedAssetId = null;
        _playbackController.resetProjectState();
        _timelineController.setProject(project);
      });

      // Check for missing media files
      final missingAssets =
          project.mediaAssets.where((a) => a.isMissing).toList();
      if (mounted) {
        if (missingAssets.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Warning: ${missingAssets.length} media asset(s) not found in original locations.',
              ),
              backgroundColor: Colors.orange,
              duration: const Duration(seconds: 5),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Loaded project: ${project.name}')),
          );
        }
      }
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error loading project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
  }

  void _flushPendingEditsBeforeSave() {
    _timelineController.commitPropertyEdit(notify: false);
  }

  Future<bool> _confirmProceedWithUnsavedChanges() async {
    _flushPendingEditsBeforeSave();
    if (!_timelineController.hasUnsavedChanges) {
      return true;
    }
    if (!mounted) return false;

    final choice = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => AlertDialog(
        title: const Text('Unsaved Changes'),
        content: Text(
          'The project "${_currentProject?.name ?? 'Untitled'}" has unsaved changes. Do you want to save before replacing it?',
        ),
        actions: [
          TextButton(
            key: const ValueKey('unsaved_cancel_button'),
            onPressed: () => Navigator.of(ctx).pop('cancel'),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const ValueKey('unsaved_discard_button'),
            onPressed: () => Navigator.of(ctx).pop('discard'),
            child: const Text('Discard'),
          ),
          ElevatedButton(
            key: const ValueKey('unsaved_save_button'),
            onPressed: () => Navigator.of(ctx).pop('save'),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (choice == 'discard') {
      return true;
    }
    if (choice == 'save') {
      return await _handleSaveProject();
    }
    return false;
  }

  Future<void> _handleNewProject() async {
    if (!await _confirmProceedWithUnsavedChanges()) return;
    if (!mounted) return;
    _playbackController.resetProjectState();
    _createNewProject();
    _restoreEditorFocus();
  }

  Future<void> _handleLoadProject() async {
    if (!await _confirmProceedWithUnsavedChanges()) return;
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json', 'clipproj'],
        dialogTitle: 'Open Project File',
      );
      if (file != null && file.path != null) {
        await _loadProjectFromPath(file.path!);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error selecting project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<bool> _handleSaveProject() async {
    if (_currentProject == null) return false;
    _flushPendingEditsBeforeSave();
    if (!_timelineController.hasUnsavedChanges) return true;
    if (_projectFolderPath == null) {
      return await _handleSaveProjectAs();
    }

    try {
      await _projectStorageService.saveProject(
        _currentProject!,
        _projectFolderPath!,
      );
      if (!mounted) return false;
      _timelineController.markProjectSaved();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Project saved to $_projectFolderPath')),
      );
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error saving project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
  }

  Future<bool> _handleSaveProjectAs() async {
    if (_currentProject == null) return false;
    _flushPendingEditsBeforeSave();
    try {
      final selectedDir = await FilePicker.getDirectoryPath(
        dialogTitle: 'Select Project Directory',
      );

      if (selectedDir == null) return false;

      await _projectStorageService.saveProject(_currentProject!, selectedDir);
      if (!mounted) return false;
      setState(() {
        _projectFolderPath = selectedDir;
        _timelineController.markProjectSaved();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Project saved to $selectedDir')),
      );
      return true;
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error saving project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
  }

  Future<void> _handleDroppedOrImportedFiles(List<String> paths) async {
    if (paths.isEmpty) return;

    final projectFiles = <String>[];
    final mediaFiles = <String>[];

    for (final rawPath in paths) {
      if (rawPath.trim().isEmpty) continue;
      final ext = p.extension(rawPath).toLowerCase();
      if (ext == '.json' || ext == '.clipproj') {
        projectFiles.add(rawPath);
      } else {
        mediaFiles.add(rawPath);
      }
    }

    // 1. Process project files if any
    if (projectFiles.isNotEmpty) {
      if (projectFiles.length > 1) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Multiple project files dropped. Please open projects one at a time.',
              ),
              backgroundColor: Colors.orange,
            ),
          );
        }
      } else {
        if (!await _confirmProceedWithUnsavedChanges()) return;
        final projectPath = projectFiles.first;
        final loaded = await _loadProjectFromPath(projectPath);
        if (!loaded) {
          // If project loading failed, do not proceed with media files into invalid state
          return;
        }
      }
    }

    // 2. Process media files if any
    if (mediaFiles.isNotEmpty) {
      await _importFiles(mediaFiles);
    }
  }

  void _handleExportTimeline() {
    final project = _currentProject;
    if (project == null) return;
    _timelineController.commitPropertyEdit();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => TimelineExportDialog(
        project: project,
        backendService: _backendService,
        onExportSettingsChanged: _timelineController.updateExportSettings,
      ),
    );
  }

  bool _isTextInputFocused() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus == null) return false;
    final context = focus.context;
    if (context == null) return false;
    if (context.widget is EditableText) return true;
    if (context.findAncestorWidgetOfExactType<EditableText>() != null) {
      return true;
    }
    if (context.findAncestorWidgetOfExactType<TextField>() != null) {
      return true;
    }
    if (context.findAncestorWidgetOfExactType<TextFormField>() != null) {
      return true;
    }
    return false;
  }

  Map<ShortcutActivator, VoidCallback> _buildShortcutBindings() {
    final fps = (_currentProject?.exportSettings?.fps ?? 30).toDouble();
    return {
      const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
          _handleNewProject(),
      const SingleActivator(LogicalKeyboardKey.keyO, control: true): () =>
          _handleLoadProject(),
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
        if (_timelineController.canSave) {
          _handleSaveProject();
        }
      },
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
          _timelineController.undo(),
      const SingleActivator(LogicalKeyboardKey.keyY, control: true): () =>
          _timelineController.redo(),
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true):
          () => _timelineController.redo(),
      const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
          _timelineController.splitSelectedClipAtPlayhead(),
      const SingleActivator(LogicalKeyboardKey.keyD, control: true): () =>
          _timelineController.duplicateSelectedClip(),
      const SingleActivator(LogicalKeyboardKey.keyA, control: true): () =>
          _timelineController.selectAllClips(),
      const SingleActivator(LogicalKeyboardKey.escape): () =>
          _timelineController.clearSelection(),
      const SingleActivator(LogicalKeyboardKey.home): () {
        _playbackController.seek(0.0);
        _timelineController.ensurePlayheadVisible();
      },
      const SingleActivator(LogicalKeyboardKey.end): () {
        _playbackController.seek(
          _playbackController.getTotalTimelineDuration(),
        );
        _timelineController.ensurePlayheadVisible();
      },
      const SingleActivator(LogicalKeyboardKey.space): _togglePlayback,
      const SingleActivator(LogicalKeyboardKey.keyS): () =>
          _timelineController.splitSelectedClipAtPlayhead(),
      const SingleActivator(LogicalKeyboardKey.delete): () =>
          _timelineController.deleteSelectedClip(),
      const SingleActivator(LogicalKeyboardKey.backspace): () =>
          _timelineController.deleteSelectedClip(),
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _timelineController.stepFrame(-1, fps: fps),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _timelineController.stepFrame(1, fps: fps),
      const SingleActivator(LogicalKeyboardKey.keyJ): () {
        _playbackController.seek(
          (_timelineController.playheadPosition - 1.0).clamp(
            0.0,
            double.infinity,
          ),
        );
        _timelineController.ensurePlayheadVisible();
      },
      const SingleActivator(LogicalKeyboardKey.keyK): () =>
          _playbackController.pause(),
      const SingleActivator(LogicalKeyboardKey.keyL): () =>
          _playbackController.play(),
    };
  }

  KeyEventResult _handleEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (_isTextInputFocused()) {
      return KeyEventResult.ignored;
    }

    final bindings = _buildShortcutBindings();
    for (final entry in bindings.entries) {
      if (entry.key.accepts(event, HardwareKeyboard.instance)) {
        entry.value();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleEditorKeyEvent,
      child: Focus(
        focusNode: _editorFocusNode,
        autofocus: true,
        child: Theme(
          data: EditorTheme.darkTheme,
          child: Scaffold(
            backgroundColor: EditorTheme.background,
            appBar: AppBar(
              backgroundColor: EditorTheme.panelSurface,
              foregroundColor: EditorTheme.textPrimary,
              elevation: 0,
              title: ListenableBuilder(
                listenable: Listenable.merge([
                  _timelineController,
                  _timelineController.dirtyNotifier,
                ]),
                builder: (context, _) {
                  final projectName = _currentProject?.name ?? 'Video Editor';
                  final isDirty = _timelineController.hasUnsavedChanges;
                  return Text(
                    isDirty ? '$projectName *' : projectName,
                    key: const ValueKey('project_title_text'),
                    overflow: TextOverflow.ellipsis,
                  );
                },
              ),
              actions: [
                Flexible(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8.0),
                          child: ElevatedButton.icon(
                            onPressed: _importMedia,
                            icon: const Icon(Icons.video_call, size: 18),
                            label: const Text('Import Media'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: EditorTheme.secondarySurface,
                              foregroundColor: EditorTheme.textPrimary,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          key: const ValueKey('new_project_button'),
                          icon: const Icon(Icons.note_add_outlined, size: 20),
                          tooltip: 'New Project (Ctrl+N)',
                          style: IconButton.styleFrom(
                            minimumSize: const Size(34, 34),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.all(6),
                          ),
                          onPressed: _handleNewProject,
                        ),
                        IconButton(
                          icon: const Icon(Icons.folder_open, size: 20),
                          tooltip: 'Load Project',
                          style: IconButton.styleFrom(
                            minimumSize: const Size(34, 34),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            padding: const EdgeInsets.all(6),
                          ),
                          onPressed: _handleLoadProject,
                        ),
                        ListenableBuilder(
                          listenable: Listenable.merge([
                            _timelineController,
                            _timelineController.dirtyNotifier,
                          ]),
                          builder: (context, _) {
                            return Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.save, size: 20),
                                  tooltip: 'Save Project (Ctrl+S)',
                                  style: IconButton.styleFrom(
                                    minimumSize: const Size(34, 34),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    padding: const EdgeInsets.all(6),
                                  ),
                                  onPressed: _timelineController.canSave
                                      ? _handleSaveProject
                                      : null,
                                ),
                                IconButton(
                                  icon: const Icon(Icons.save_as, size: 20),
                                  tooltip: 'Save Project As...',
                                  style: IconButton.styleFrom(
                                    minimumSize: const Size(34, 34),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                    padding: const EdgeInsets.all(6),
                                  ),
                                  onPressed: _timelineController.canSaveAs
                                      ? _handleSaveProjectAs
                                      : null,
                                ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(width: 4),
                        Padding(
                          padding: const EdgeInsets.only(right: 8.0),
                          child: ElevatedButton.icon(
                            key: const ValueKey('export_video_button'),
                            onPressed: _currentProject != null
                                ? _handleExportTimeline
                                : null,
                            icon: const Icon(Icons.file_download, size: 18),
                            label: const Text('Export Video'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: EditorTheme.accent,
                              foregroundColor: const Color(0xFF121417),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          body: Column(
            children: [
              // Central area: Media Library, Video Preview, Properties
              Expanded(
                flex: 2,
                child: Row(
                  children: [
                    // Media Library panel (has its own DropTarget)
                    SizedBox(
                      width: 320,
                      child: MediaLibraryPanel(
                        project: _currentProject,
                        selectedAssetId: _selectedAssetId,
                        onSelectAsset: (id) =>
                            setState(() => _selectedAssetId = id),
                        onImportMedia: _importMedia,
                        onImportFiles: _handleDroppedOrImportedFiles,
                        onAddAssetToTimeline: _addAssetToTimeline,
                        onAddText: _handleAddTextOverlay,
                        onCaptionAction: _handleCaptionAction,
                      ),
                    ),
                    const VerticalDivider(width: 1, color: EditorTheme.border),

                    // Central video preview with transport bar wrapped in DropTarget
                    Expanded(
                      flex: 3,
                      child: DropTarget(
                        onDragDone: (details) async {
                          final paths = details.files.map((f) => f.path).toList();
                          if (paths.isNotEmpty) {
                            await _handleDroppedOrImportedFiles(paths);
                          }
                        },
                        child: Column(
                          children: [
                            Expanded(child: _buildVideoPreview()),
                            _buildPreviewTransportBar(),
                          ],
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 1, color: EditorTheme.border),

                    // Properties panel
                    SizedBox(
                      width: 260,
                      child: PropertiesPanel(
                        controller: _timelineController,
                        onRequestEditorFocus: _restoreEditorFocus,
                      ),
                    ),
                  ],
                ),
              ),

              // Timeline editing toolbar directly above timeline tracks
              _buildTimelineToolbar(),

              // Timeline area wrapped in DropTarget
              Expanded(
                flex: 1,
                child: DropTarget(
                  onDragDone: (details) async {
                    final paths = details.files.map((f) => f.path).toList();
                    if (paths.isNotEmpty) {
                      await _handleDroppedOrImportedFiles(paths);
                    }
                  },
                  child: InteractiveTimeline(
                    controller: _timelineController,
                    playbackController: _playbackController,
                    onInteraction: _restoreEditorFocus,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

  String _formatTimecode(double seconds, int fps) {
    if (seconds.isNaN || seconds.isInfinite || seconds < 0) {
      seconds = 0.0;
    }
    final int totalSeconds = seconds.floor();
    final int h = totalSeconds ~/ 3600;
    final int m = (totalSeconds % 3600) ~/ 60;
    final int s = totalSeconds % 60;
    final int f = ((seconds - totalSeconds) * (fps > 0 ? fps : 30)).round().clamp(0, fps > 0 ? fps - 1 : 29);
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}:${f.toString().padLeft(2, '0')}';
  }

  Widget _buildPreviewTransportBar() {
    final fps = _currentProject?.exportSettings?.fps ?? 30;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _restoreEditorFocus(),
      child: Container(
        height: 38,
        decoration: const BoxDecoration(
          color: EditorTheme.panelSurface,
          border: Border(
            top: BorderSide(color: EditorTheme.border, width: 1),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final content = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Formatted timecode & seconds display (reflects real-time playback clock)
              ValueListenableBuilder<double>(
                valueListenable: _playbackController.playbackPositionListenable,
                builder: (context, playhead, _) {
                  final totalDuration =
                      _playbackController.getTotalTimelineDuration();
                  final tcPlayhead = _formatTimecode(playhead, fps);
                  final tcTotal = _formatTimecode(totalDuration, fps);
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$tcPlayhead / $tcTotal',
                        style: const TextStyle(
                          fontFamily: 'Consolas, monospace',
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: EditorTheme.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '(${playhead.toStringAsFixed(2)}s / ${totalDuration.toStringAsFixed(2)}s)',
                        style: const TextStyle(
                          fontSize: 11,
                          color: EditorTheme.textMuted,
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(width: 12),
              ListenableBuilder(
                listenable: Listenable.merge([
                  _timelineController,
                  _timelineController.playheadNotifier,
                  _playbackController,
                ]),
                builder: (context, _) {
                  final double projectFps =
                      (_currentProject?.exportSettings?.fps ?? 30).toDouble();
                  final bool canStepBack = _timelineController.canStepBackward;
                  final bool canStepFwd = _timelineController.canStepForward;
                  final bool canTogglePlay = _playbackController.isPlaying ||
                      (_currentProject != null &&
                          _playbackController.getTotalTimelineDuration() > 0.0);

                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Step Frame -1
                      IconButton(
                        icon: const Icon(Icons.skip_previous, size: 18),
                        tooltip: 'Previous Frame (Left Arrow)',
                        onPressed: canStepBack
                            ? () {
                                _restoreEditorFocus();
                                _timelineController.stepFrame(
                                  -1,
                                  fps: projectFps,
                                );
                              }
                            : null,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 30,
                          minHeight: 30,
                        ),
                      ),
                      // Play/Pause
                      IconButton(
                        icon: Icon(
                          _playbackController.isPlaying
                              ? Icons.pause
                              : Icons.play_arrow,
                          size: 20,
                          color: canTogglePlay ? EditorTheme.accent : null,
                        ),
                        tooltip: 'Play/Pause (Space)',
                        onPressed: canTogglePlay ? _togglePlayback : null,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 30,
                        ),
                      ),
                      // Step Frame +1
                      IconButton(
                        icon: const Icon(Icons.skip_next, size: 18),
                        tooltip: 'Next Frame (Right Arrow)',
                        onPressed: canStepFwd
                            ? () {
                                _restoreEditorFocus();
                                _timelineController.stepFrame(
                                  1,
                                  fps: projectFps,
                                );
                              }
                            : null,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 30,
                          minHeight: 30,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ],
          );

          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: ConstrainedBox(
              constraints: BoxConstraints(minWidth: constraints.maxWidth),
              child: content,
            ),
          );
        },
      ),
      ),
    );
  }

  Widget _buildTimelineToolbar() {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _restoreEditorFocus(),
      child: Container(
        height: 42,
        decoration: const BoxDecoration(
          color: EditorTheme.panelSurface,
          border: Border(
            top: BorderSide(color: EditorTheme.border, width: 1),
            bottom: BorderSide(color: EditorTheme.border, width: 1),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8.0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ListenableBuilder(
          listenable: Listenable.merge([
            _timelineController,
            _timelineController.playheadNotifier,
            _timelineController.hasValidViewportNotifier,
          ]),
          builder: (context, _) {
            final bool hasProject = _currentProject != null;
            final double measuredViewport =
                _timelineController.timelineViewportWidth;
            final double fallbackViewport =
                (MediaQuery.of(context).size.width -
                        TimelineTheme.trackHeaderWidth)
                    .clamp(0.0, double.infinity);
            final double effectiveFitViewport =
                _timelineController.hasMeasuredViewport
                    ? measuredViewport
                    : (measuredViewport > 0.0
                          ? measuredViewport
                          : fallbackViewport);
            final bool canFit = _timelineController.canFitTimelineForViewport(
              effectiveFitViewport,
            );

            return Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.undo, size: 18),
                  tooltip: 'Undo (Ctrl+Z)',
                  onPressed: _timelineController.canUndo
                      ? () => _timelineController.undo()
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.redo, size: 18),
                  tooltip: 'Redo (Ctrl+Y)',
                  onPressed: _timelineController.canRedo
                      ? () => _timelineController.redo()
                      : null,
                ),
                const VerticalDivider(width: 16, indent: 8, endIndent: 8),
                IconButton(
                  icon: const Icon(Icons.call_split, size: 18),
                  tooltip: 'Split at Playhead (Ctrl+B)',
                  onPressed: _timelineController.canSplitAtPlayhead
                      ? () => _timelineController.splitSelectedClipAtPlayhead()
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.copy, size: 18),
                  tooltip: 'Duplicate (Ctrl+D)',
                  onPressed: _timelineController.canDuplicateSelectedClips
                      ? () => _timelineController.duplicateSelectedClip()
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.delete, size: 18),
                  tooltip: 'Delete (Del)',
                  onPressed: _timelineController.canDeleteSelectedClips
                      ? () => _timelineController.deleteSelectedClip()
                      : null,
                ),
                const VerticalDivider(width: 16, indent: 8, endIndent: 8),
                OutlinedButton.icon(
                  onPressed: hasProject ? _handleAddTextOverlay : null,
                  icon: const Icon(Icons.title, size: 16),
                  label: const Text('Add Text', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    side: const BorderSide(color: EditorTheme.border),
                  ),
                ),
                const SizedBox(width: 6),
                PopupMenuButton<String>(
                  enabled: hasProject,
                  tooltip: 'Captions & Subtitles',
                  onSelected: _handleCaptionAction,
                  itemBuilder: (context) => [
                    const PopupMenuItem(
                      value: 'import_srt',
                      child: Row(
                        children: [
                          Icon(Icons.subtitles, size: 18),
                          SizedBox(width: 8),
                          Expanded(child: Text('Import SRT File...')),
                        ],
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'import_ai',
                      child: Row(
                        children: [
                          Icon(Icons.auto_awesome, size: 18),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text('Import from AI Clip Studio'),
                          ),
                        ],
                      ),
                    ),
                    const PopupMenuItem(
                      value: 'import_whisper',
                      child: Row(
                        children: [
                          Icon(Icons.description, size: 18),
                          SizedBox(width: 8),
                          Expanded(child: Text('Import Whisper JSON...')),
                        ],
                      ),
                    ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      border: Border.all(color: EditorTheme.border),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.subtitles, size: 16),
                        SizedBox(width: 6),
                        Text('Captions', style: TextStyle(fontSize: 12)),
                        Icon(Icons.arrow_drop_down, size: 16),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton.icon(
                  key: const ValueKey('toolbar_export_button'),
                  onPressed: hasProject ? _handleExportTimeline : null,
                  icon: const Icon(Icons.file_download, size: 16),
                  label: const Text('Export', style: TextStyle(fontSize: 12)),
                  style: OutlinedButton.styleFrom(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    side: const BorderSide(color: EditorTheme.border),
                  ),
                ),
                const VerticalDivider(width: 16, indent: 8, endIndent: 8),
                IconButton(
                  icon: Icon(
                    _timelineController.isSnappingEnabled
                        ? Icons.straighten
                        : Icons.straighten_outlined,
                    size: 18,
                    color: _timelineController.isSnappingEnabled
                        ? EditorTheme.accent
                        : EditorTheme.textMuted,
                  ),
                  tooltip: _timelineController.isSnappingEnabled
                      ? 'Snapping Enabled (Click to Disable)'
                      : 'Snapping Disabled (Click to Enable)',
                  onPressed: hasProject
                      ? () {
                          setState(() {
                            _timelineController.toggleSnapping();
                          });
                        }
                      : null,
                ),
                const VerticalDivider(width: 16, indent: 8, endIndent: 8),
                IconButton(
                  icon: const Icon(Icons.zoom_out, size: 18),
                  tooltip: 'Zoom Out',
                  onPressed: _timelineController.canZoomOut
                      ? () {
                          _restoreEditorFocus();
                          _timelineController.setZoomLevel(
                            _timelineController.zoomLevel * 0.8,
                          );
                        }
                      : null,
                ),
                SizedBox(
                  width: 44,
                  child: Center(
                    child: Text(
                      '${(_timelineController.zoomLevel * 100).round()}%',
                      key: const ValueKey('timeline_zoom_readout'),
                      style: const TextStyle(
                        color: EditorTheme.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.zoom_in, size: 18),
                  tooltip: 'Zoom In',
                  onPressed: _timelineController.canZoomIn
                      ? () {
                          _restoreEditorFocus();
                          _timelineController.setZoomLevel(
                            _timelineController.zoomLevel * 1.2,
                          );
                        }
                      : null,
                ),
                IconButton(
                  icon: const Icon(Icons.fit_screen, size: 18),
                  tooltip: 'Fit Timeline',
                  onPressed: canFit
                      ? () {
                          _restoreEditorFocus();
                          _timelineController.fitTimeline(effectiveFitViewport);
                        }
                      : null,
                ),
              ],
            );
          },
        ),
      ),
      ),
    );
  }

  Color _parseColorHex(String hex, {Color fallback = Colors.white}) {
    try {
      final clean = hex.replaceAll('#', '');
      if (clean.length == 6) {
        final val = int.parse('FF$clean', radix: 16);
        return Color(val);
      } else if (clean.length == 8) {
        final val = int.parse(clean, radix: 16);
        return Color(val);
      }
    } catch (_) {}
    return fallback;
  }

  Widget _buildMissingAssetPlaceholder(String path) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.amber,
              size: 48,
            ),
            const SizedBox(height: 8),
            Text(
              'Media file missing:\n$path',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.amber),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverflowPlaceholder(TimelineTrack track, TimelineClip clip) {
    return Center(
      child: Container(
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: Colors.amberAccent,
            width: 1.5,
            style: BorderStyle.solid,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.layers_clear, color: Colors.amberAccent, size: 28),
            const SizedBox(height: 6),
            Text(
              'Video Track "${track.id}"',
              style: const TextStyle(
                color: Colors.amberAccent,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 2),
            const Text(
              'Decoder limit reached (4 max) — layer available in export',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVideoPreview() {
    final project = _currentProject;
    final bool hasAnyClip =
        project?.tracks.any((t) => t.clips.isNotEmpty) ?? false;
    // Show empty state only when project genuinely has no media assets or clips
    if (project == null || (project.mediaAssets.isEmpty && !hasAnyClip)) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _editorFocusNode.requestFocus();
        },
        child: Container(
          color: Colors.black87,
          child: const Center(
            child: Text(
              'No media selected',
              style: TextStyle(color: Colors.white),
            ),
          ),
        ),
      );
    }

    final exportSettings = project.exportSettings;
    final double aspectRatio =
        (exportSettings != null && exportSettings.resolutionHeight > 0)
        ? (exportSettings.resolutionWidth / exportSettings.resolutionHeight)
        : (16 / 9);

    return RepaintBoundary(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          _editorFocusNode.requestFocus();
          _togglePlayback();
        },
        child: Container(
          color: Colors.black,
          child: Center(
            child: AspectRatio(
            aspectRatio: aspectRatio,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final canvasWidth = constraints.maxWidth;
                final canvasHeight = constraints.maxHeight;

                return ValueListenableBuilder<double>(
                  valueListenable:
                      _playbackController.playbackPositionListenable,
                  builder: (context, playhead, _) {
                    final visibleVideoTracks = project.tracks
                        .where((t) => t.type == 'video' && !t.isHidden)
                        .toList();

                    // Active text overlays at current playhead
                    final textOverlays = <Widget>[];
                    for (final track in project.tracks) {
                      if (track.type != 'text' || track.isHidden) continue;
                      for (final clip in track.clips) {
                        final start = clip.timelineStartTime;
                        final end = clip.timelineEndTime;
                        if (playhead >= start && playhead < end) {
                          final textConfig = clip.textConfig;
                          if (textConfig != null && textConfig.text.trim().isNotEmpty) {
                            final fade = _playbackController.calculateFadeFactor(
                              clip,
                              playhead,
                            );
                            final opacity = (clip.opacity * fade).clamp(0.0, 1.0);
                            final color = _parseColorHex(textConfig.colorHex);
                            TextAlign align = TextAlign.center;
                            if (textConfig.alignment == 'left') align = TextAlign.left;
                            if (textConfig.alignment == 'right') align = TextAlign.right;

                            final alignX = (textConfig.xPos.clamp(0.0, 1.0) * 2.0) - 1.0;
                            final alignY = (textConfig.yPos.clamp(0.0, 1.0) * 2.0) - 1.0;
                            const double textReferenceShortSide = 360.0;
                            final double shortSide = math.min(
                              canvasWidth,
                              canvasHeight,
                            );
                            final double previewScale =
                                (shortSide.isFinite && shortSide > 0)
                                    ? (shortSide / textReferenceShortSide)
                                    : 1.0;
                            final double scaledFontSize =
                                (textConfig.fontSize * previewScale)
                                    .clamp(6.0, double.infinity);

                            textOverlays.add(
                              Align(
                                alignment: Alignment(alignX, alignY),
                                child: Opacity(
                                  opacity: opacity,
                                  child: Padding(
                                    padding: EdgeInsets.all(8.0 * previewScale),
                                    child: Text(
                                      textConfig.text,
                                      textAlign: align,
                                      style: TextStyle(
                                        fontFamily: textConfig.fontFamily,
                                        fontSize: scaledFontSize,
                                        color: color,
                                        shadows: const [
                                          Shadow(
                                            color: Colors.black,
                                            blurRadius: 4,
                                            offset: Offset(1, 1),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }
                        }
                      }
                    }

                    // Active caption segments at current playhead
                    final captionWidgets = <Widget>[];
                    for (final track in project.tracks) {
                      if (track.type != 'caption' || track.isHidden) continue;
                      for (final clip in track.clips) {
                        final start = clip.timelineStartTime;
                        final end = clip.timelineEndTime;
                        if (playhead >= start && playhead < end) {
                          final captionConfig = clip.captionConfig;
                          if (captionConfig != null && captionConfig.text.trim().isNotEmpty) {
                            captionWidgets.add(
                              Align(
                                alignment: const Alignment(0.0, 0.85),
                                child: Container(
                                  margin: const EdgeInsets.symmetric(horizontal: 24),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withAlpha(190),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    captionConfig.text,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black,
                                          blurRadius: 4,
                                          offset: Offset(0, 1),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }
                        }
                      }
                    }

                    // Composite video layers in Z-order: lower video tracks in background, upper in foreground
                    final videoLayers = <Widget>[];
                    final stackedVideoTracks = visibleVideoTracks.reversed.toList();

                    for (final track in stackedVideoTracks) {
                      TimelineClip? clip;
                      for (final c in track.clips) {
                        if (playhead >= c.timelineStartTime && playhead < c.timelineEndTime) {
                          clip = c;
                          break;
                        }
                      }
                      if (clip == null) continue;

                      final clipAsset = _playbackController.getAssetForClip(clip);
                      Widget rawVideoWidget;
                      if (clipAsset != null && clipAsset.type == 'image') {
                        final bool isImageMissing =
                            clipAsset.isMissing ||
                            clipAsset.path.isEmpty ||
                            !File(clipAsset.path).existsSync();
                        if (isImageMissing) {
                          rawVideoWidget = _buildMissingAssetPlaceholder(
                            clipAsset.path,
                          );
                        } else {
                          rawVideoWidget = Image.file(
                            File(clipAsset.path),
                            key: ValueKey('preview_image_${clip.id}'),
                            fit: BoxFit.contain,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) =>
                                _buildMissingAssetPlaceholder(clipAsset.path),
                          );
                        }
                      } else if (visibleVideoTracks.isNotEmpty &&
                          track.id == visibleVideoTracks[0].id) {
                        // Foreground video track (Slot 0)
                        if (_playbackController.activeAsset?.isMissing == true) {
                          rawVideoWidget = _buildMissingAssetPlaceholder(_playbackController.activeAsset!.path);
                        } else {
                          rawVideoWidget = widget.mediaPlayerService.buildVideoWidget();
                        }
                      } else if (_playbackController.activeVideoLeases.containsKey(track.id)) {
                        // Secondary video track with active lease
                        final lease = _playbackController.activeVideoLeases[track.id];
                        PlayerPoolHandle? handle;
                        for (final h in _playbackController.poolManager.handles.values) {
                          if (h.activeLease?.matches(lease) == true) {
                            handle = h;
                            break;
                          }
                        }
                        if (handle != null) {
                          rawVideoWidget = handle.player.buildVideoWidget();
                        } else {
                          rawVideoWidget = const SizedBox.shrink();
                        }
                      } else if (_playbackController.overflowUnleasedTracks.contains(track.id)) {
                        // Video track exceeding 4-decoder reservation limit
                        rawVideoWidget = _buildOverflowPlaceholder(track, clip);
                      } else {
                        rawVideoWidget = const SizedBox.shrink();
                      }

                      // Apply clip transformations: scale, rotate, translate, opacity, and fade
                      final fade = _playbackController.calculateFadeFactor(clip, playhead);
                      final effectiveOpacity = (clip.opacity * fade).clamp(0.0, 1.0);

                      Widget transformed = rawVideoWidget;

                      // 1. Scale around center
                      if (clip.scale != 1.0) {
                        transformed = Transform.scale(
                          scale: clip.scale,
                          alignment: Alignment.center,
                          child: transformed,
                        );
                      }

                      // 2. Rotate around center (clockwise degrees to radians)
                      if (clip.rotation != 0.0) {
                        transformed = Transform.rotate(
                          angle: clip.rotation * math.pi / 180.0,
                          alignment: Alignment.center,
                          child: transformed,
                        );
                      }

                      // 3. Translate in canvas space
                      if (clip.posX != 0.0 || clip.posY != 0.0) {
                        transformed = Transform.translate(
                          offset: Offset(
                            clip.posX * (canvasWidth / 2.0),
                            clip.posY * (canvasHeight / 2.0),
                          ),
                          child: transformed,
                        );
                      }

                      // 4. Opacity & Fade
                      if (effectiveOpacity < 1.0) {
                        transformed = Opacity(
                          opacity: effectiveOpacity,
                          child: transformed,
                        );
                      }

                      videoLayers.add(transformed);
                    }

                    // If no video layers or text/caption overlays are active at current playhead, render timeline gap
                    if (videoLayers.isEmpty &&
                        textOverlays.isEmpty &&
                        captionWidgets.isEmpty) {
                      videoLayers.add(
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.space_bar, color: Colors.white24, size: 36),
                              const SizedBox(height: 6),
                              Text(
                                'Timeline Gap (${playhead.toStringAsFixed(2)}s)',
                                style: const TextStyle(color: Colors.white38, fontSize: 12),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    // Warning badge for overflow layers available in export
                    Widget? overflowBadge;
                    if (_playbackController.overflowUnleasedTracks.isNotEmpty) {
                      overflowBadge = Positioned(
                        top: 10,
                        right: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.black87,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.amber, width: 1),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.warning_amber_rounded, size: 14, color: Colors.amber),
                              SizedBox(width: 5),
                              Text(
                                'Overflow layers available in export',
                                style: TextStyle(
                                  color: Colors.amber,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    return ClipRect(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ...videoLayers,
                          ?overflowBadge,
                          ...textOverlays,
                          ...captionWidgets,
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
}
}
