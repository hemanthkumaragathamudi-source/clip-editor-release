import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import '../services/project_storage_service.dart';
import '../services/srt_parser.dart';
import '../widgets/interactive_timeline.dart';
import '../widgets/properties_panel.dart';
import '../widgets/timeline_export_dialog.dart';

class VideoEditorScreen extends StatefulWidget {
  final MediaPlayerService mediaPlayerService;
  final ProjectStorageService? projectStorageService;
  final BackendService? backendService;

  const VideoEditorScreen({
    super.key,
    required this.mediaPlayerService,
    this.projectStorageService,
    this.backendService,
  });

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  String? _projectFolderPath;

  late final TimelineController _timelineController;
  late final TimelinePlaybackController _playbackController;
  late final ProjectStorageService _projectStorageService;
  late final BackendService _backendService;
  final PrimaryPlayerDisposalCoordinator _primaryDisposalCoordinator =
      PrimaryPlayerDisposalCoordinator();

  EditorProject? get _currentProject => _timelineController.project;

  @visibleForTesting
  TimelinePlaybackController get playbackController => _playbackController;
  @visibleForTesting
  TimelineController get timelineController => _timelineController;
  @visibleForTesting
  BackendService get backendService => _backendService;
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

    _createNewProject();

    _playbackController = TimelinePlaybackController(
      timelineController: _timelineController,
      mediaPlayerService: widget.mediaPlayerService,
    );

    _playbackController.addListener(_onPlaybackStateChanged);
    _timelineController.addListener(_onTimelineStateChanged);

    _initBackend();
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
    _playbackController.removeListener(_onPlaybackStateChanged);
    _timelineController.removeListener(_onTimelineStateChanged);
    _primaryDisposalCoordinator.coordinatePrimaryDisposal(
      slot0Handle: _playbackController.slot0Handle,
      primaryPlayer: widget.mediaPlayerService,
    );
    _playbackController.dispose();
    _timelineController.dispose();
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

    setState(() {
      _projectFolderPath = null;
      _timelineController.setProject(project);
    });
  }

  void _togglePlayback() {
    _playbackController.togglePlayPause();
  }

  Future<void> _importMedia() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: [
        'mp4',
        'mkv',
        'avi',
        'mov',
        'webm',
        'mp3',
        'wav',
        'aac',
        'm4a',
        'flac',
        'ogg',
        'png',
        'jpg',
        'jpeg',
        'webp',
        'bmp',
      ],
    );

    if (file != null && file.path != null) {
      final path = file.path!;

      final ext = p.extension(path).toLowerCase().replaceAll('.', '');
      String type = 'video';
      if (['mp3', 'wav', 'aac', 'm4a', 'flac', 'ogg'].contains(ext)) {
        type = 'audio';
      } else if (['png', 'jpg', 'jpeg', 'webp', 'bmp'].contains(ext)) {
        type = 'image';
      }

      double actualDuration = 5.0; // Default for images
      if (type != 'image') {
        actualDuration = 10.0; // Fallback
        widget.mediaPlayerService.open(path);
        try {
          final duration = await widget.mediaPlayerService.durationStream
              .firstWhere((d) => d > Duration.zero)
              .timeout(const Duration(seconds: 3));
          actualDuration = duration.inMilliseconds / 1000.0;
        } catch (e) {
          debugPrint('Failed to get actual duration, using fallback. Error: $e');
        }
      }

      final mediaId = const Uuid().v4();
      final newAsset = MediaAsset(
        id: mediaId,
        path: path,
        type: type,
        durationSeconds: actualDuration,
      );

      // Asynchronously generate waveform peaks for audio/video assets
      if (type == 'audio' || type == 'video') {
        AudioWaveformService().extractPeaks(path, assetId: mediaId).then((peaks) {
          if (mounted && peaks.isNotEmpty) {
            setState(() {
              newAsset.waveformPeaks = peaks;
            });
          }
        });
      }

      setState(() {
        _currentProject?.mediaAssets.add(newAsset);

        // Auto-add to appropriate track if it has no clips yet
        final targetTrackType = type == 'audio' ? 'audio' : 'video';
        final track = _currentProject?.tracks.firstWhere(
          (t) => t.type == targetTrackType,
          orElse: () => _currentProject!.tracks.first,
        );
        if (track != null && track.clips.isEmpty) {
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
      });
    }
  }

  void _addAssetToTimeline(MediaAsset asset) {
    if (_currentProject == null) return;
    final targetTrackType = asset.type == 'audio' ? 'audio' : 'video';
    final track = _currentProject!.tracks.firstWhere(
      (t) => t.type == targetTrackType,
      orElse: () => _currentProject!.tracks.first,
    );

    final playhead = _timelineController.playheadPosition;
    final clip = TimelineClip(
      id: const Uuid().v4(),
      mediaAssetId: asset.id,
      sourceDuration: asset.durationSeconds > 0 ? asset.durationSeconds : 5.0,
      timelineStartTime: playhead,
    );

    _timelineController.executeCommand(
      AddClipCommand(track: track, clip: clip),
    );
  }

  void _handleAddTextOverlay() {
    if (_currentProject == null) return;
    TimelineTrack? textTrack = _currentProject!.tracks.firstWhere(
      (t) => t.type == 'text',
      orElse: () {
        final newTrack = TimelineTrack(
          id: 't-txt-${const Uuid().v4().substring(0, 4)}',
          type: 'text',
          clips: [],
        );
        _currentProject!.tracks.add(newTrack);
        return newTrack;
      },
    );

    if (textTrack.isLocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Text track is locked.')),
      );
      return;
    }

    final playhead = _timelineController.playheadPosition;
    final clip = TimelineClip(
      id: const Uuid().v4(),
      mediaAssetId: '',
      timelineStartTime: playhead,
      sourceStartTime: 0.0,
      sourceDuration: 5.0,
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

    _timelineController.executeCommand(
      AddClipCommand(track: textTrack, clip: clip),
    );
    _timelineController.selectClip(clip.id);
  }

  Future<void> _handleCaptionAction(String action) async {
    if (_currentProject == null) return;

    TimelineTrack? captionTrack = _currentProject!.tracks.firstWhere(
      (t) => t.type == 'caption',
      orElse: () {
        final newTrack = TimelineTrack(
          id: 't-cap-${const Uuid().v4().substring(0, 4)}',
          type: 'caption',
          clips: [],
        );
        _currentProject!.tracks.add(newTrack);
        return newTrack;
      },
    );

    if (captionTrack.isLocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Caption track is locked.')),
      );
      return;
    }

    if (action == 'import_srt') {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['srt'],
      );
      if (file != null && file.path != null) {
        try {
          final content = await File(file.path!).readAsString();
          final entries = SrtParser.parseSrt(content);
          if (entries.isEmpty) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('No subtitles found in SRT file.')),
              );
            }
            return;
          }
          final clips = SrtParser.entriesToTimelineClips(entries);
          _timelineController.executeCommand(
            AddClipsBatchCommand(track: captionTrack, clips: clips),
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Imported ${clips.length} subtitles from SRT.'),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Failed to parse SRT file: $e'),
                backgroundColor: Colors.red,
              ),
            );
          }
        }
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
      final clips = SrtParser.transcriptsToTimelineClips(repo.latestTranscripts);
      _timelineController.executeCommand(
        AddClipsBatchCommand(track: captionTrack, clips: clips),
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Imported ${clips.length} caption segments from AI Clip Studio.',
          ),
        ),
      );
    } else if (action == 'import_whisper') {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      if (file != null && file.path != null) {
        try {
          final content = await File(file.path!).readAsString();
          final entries = SrtParser.parseWhisperJson(content);
          if (entries.isEmpty) {
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('No transcript segments found in JSON file.'),
                ),
              );
            }
            return;
          }
          final clips = SrtParser.entriesToTimelineClips(entries);
          _timelineController.executeCommand(
            AddClipsBatchCommand(track: captionTrack, clips: clips),
          );
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Imported ${clips.length} segments from Whisper JSON.',
                ),
              ),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('Failed to parse Whisper JSON: $e'),
                backgroundColor: Colors.red,
              ),
            );
          }
        }
      }
    }
  }

  Future<void> _handleSaveProject() async {
    if (_currentProject == null) return;
    if (_projectFolderPath == null) {
      await _handleSaveProjectAs();
      return;
    }

    try {
      await _projectStorageService.saveProject(
        _currentProject!,
        _projectFolderPath!,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Project saved to $_projectFolderPath')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error saving project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _handleSaveProjectAs() async {
    if (_currentProject == null) return;
    try {
      final selectedDir = await FilePicker.getDirectoryPath();
      if (selectedDir != null) {
        _projectFolderPath = selectedDir;
        await _projectStorageService.saveProject(_currentProject!, selectedDir);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Project saved to $selectedDir')),
          );
          setState(() {});
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error saving project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _handleLoadProject() async {
    try {
      final selectedDir = await FilePicker.getDirectoryPath();
      if (selectedDir != null) {
        final project = await _projectStorageService.loadProject(selectedDir);
        if (project != null) {
          setState(() {
            _projectFolderPath = selectedDir;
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
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error loading project: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _handleExportTimeline() {
    final project = _currentProject;
    if (project == null) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => TimelineExportDialog(
        project: project,
        backendService: _backendService,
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
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
            _timelineController.undo(),
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): () =>
            _timelineController.redo(),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): () =>
            _timelineController.splitSelectedClipAtPlayhead(),
        const SingleActivator(LogicalKeyboardKey.keyD, control: true): () =>
            _timelineController.duplicateSelectedClip(),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            _playbackController.seek(0.0),
        const SingleActivator(LogicalKeyboardKey.end): () =>
            _playbackController.seek(
              _playbackController.getTotalTimelineDuration(),
            ),

        // Shortcuts guarded against text field focus:
        const SingleActivator(LogicalKeyboardKey.space): () {
          if (!_isTextInputFocused()) _togglePlayback();
        },
        const SingleActivator(LogicalKeyboardKey.keyS): () {
          if (!_isTextInputFocused()) {
            _timelineController.splitSelectedClipAtPlayhead();
          }
        },
        const SingleActivator(LogicalKeyboardKey.delete): () {
          if (!_isTextInputFocused()) {
            _timelineController.deleteSelectedClip();
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (!_isTextInputFocused()) {
            _timelineController.stepFrame(-1);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (!_isTextInputFocused()) {
            _timelineController.stepFrame(1);
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyJ): () {
          if (!_isTextInputFocused()) {
            _playbackController.seek(
              (_timelineController.playheadPosition - 1.0).clamp(
                0.0,
                double.infinity,
              ),
            );
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyK): () {
          if (!_isTextInputFocused()) {
            _playbackController.pause();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyL): () {
          if (!_isTextInputFocused()) {
            _playbackController.play();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(_currentProject?.name ?? 'Video Editor'),
            actions: [
              IconButton(
                icon: const Icon(Icons.folder_open),
                tooltip: 'Load Project',
                onPressed: _handleLoadProject,
              ),
              IconButton(
                icon: const Icon(Icons.save),
                tooltip: 'Save Project (Ctrl+S)',
                onPressed: _handleSaveProject,
              ),
              IconButton(
                icon: const Icon(Icons.save_as),
                tooltip: 'Save Project As...',
                onPressed: _handleSaveProjectAs,
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(right: 12.0),
                child: ElevatedButton.icon(
                  key: const ValueKey('export_video_button'),
                  onPressed: _handleExportTimeline,
                  icon: const Icon(Icons.file_download, size: 18),
                  label: const Text('Export Video'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.primary,
                    foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                  ),
                ),
              ),
            ],
          ),
          body: Column(
            children: [
              // Project toolbar area
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      ElevatedButton.icon(
                        onPressed: _importMedia,
                        icon: const Icon(Icons.video_call),
                        label: const Text('Import Media'),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _handleAddTextOverlay,
                        icon: const Icon(Icons.title, size: 18),
                        label: const Text('Add Text'),
                      ),
                      const SizedBox(width: 8),
                      PopupMenuButton<String>(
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
                                Expanded(child: Text('Import from AI Clip Studio')),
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
                            border: Border.all(color: Colors.grey.shade400),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.subtitles, size: 18),
                              SizedBox(width: 6),
                              Text('Captions', style: TextStyle(fontSize: 13)),
                              Icon(Icons.arrow_drop_down, size: 18),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        key: const ValueKey('toolbar_export_button'),
                        onPressed: _handleExportTimeline,
                        icon: const Icon(Icons.file_download, size: 18),
                        label: const Text('Export'),
                      ),
                      const SizedBox(width: 16),
                      IconButton(
                        icon: const Icon(Icons.undo),
                        tooltip: 'Undo (Ctrl+Z)',
                        onPressed: () => _timelineController.undo(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.redo),
                        tooltip: 'Redo (Ctrl+Y)',
                        onPressed: () => _timelineController.redo(),
                      ),
                      const VerticalDivider(),
                      IconButton(
                        icon: const Icon(Icons.call_split),
                        tooltip: 'Split at Playhead (Ctrl+B)',
                        onPressed: () =>
                            _timelineController.splitSelectedClipAtPlayhead(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.copy),
                        tooltip: 'Duplicate (Ctrl+D)',
                        onPressed: () =>
                            _timelineController.duplicateSelectedClip(),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete),
                        tooltip: 'Delete (Del)',
                        onPressed: () =>
                            _timelineController.deleteSelectedClip(),
                      ),
                      const VerticalDivider(),
                      IconButton(
                        icon: const Icon(Icons.zoom_out),
                        tooltip: 'Zoom Out',
                        onPressed: () => _timelineController.setZoomLevel(
                          _timelineController.zoomLevel * 0.8,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.zoom_in),
                        tooltip: 'Zoom In',
                        onPressed: () => _timelineController.setZoomLevel(
                          _timelineController.zoomLevel * 1.2,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.fit_screen),
                        tooltip: 'Fit Timeline',
                        onPressed: () {
                          final width = MediaQuery.of(context).size.width;
                          _timelineController.fitTimeline(width);
                        },
                      ),
                      const SizedBox(width: 16),
                      IconButton(
                        icon: Icon(
                          _playbackController.isPlaying
                              ? Icons.pause
                              : Icons.play_arrow,
                        ),
                        tooltip: 'Play/Pause (Space)',
                        onPressed: _togglePlayback,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${_timelineController.playheadPosition.toStringAsFixed(2)}s / ${_playbackController.getTotalTimelineDuration().toStringAsFixed(2)}s',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ],
                  ),
                ),
              ),

              // Central area: Media Library, Video Preview, Properties
              Expanded(
                flex: 2,
                child: Row(
                  children: [
                    // Media Library panel
                    SizedBox(
                      width: 220,
                      child: _buildMediaLibraryPanel(),
                    ),
                    const VerticalDivider(width: 1),

                    // Central video preview
                    Expanded(
                      flex: 3,
                      child: _buildVideoPreview(),
                    ),
                    const VerticalDivider(width: 1),

                    // Properties panel
                    SizedBox(
                      width: 240,
                      child: PropertiesPanel(controller: _timelineController),
                    ),
                  ],
                ),
              ),

              // Timeline area
              Expanded(
                flex: 1,
                child: InteractiveTimeline(controller: _timelineController),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMediaLibraryPanel() {
    final assets = _currentProject?.mediaAssets ?? [];

    return Container(
      color: Colors.grey[100],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            color: Colors.grey[200],
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Media Library (${assets.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add, size: 20),
                  tooltip: 'Import Asset',
                  onPressed: _importMedia,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),
          Expanded(
            child: assets.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(16.0),
                      child: Text(
                        'No media imported.\nClick "Import Media" to add video, audio, or images.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.black54, fontSize: 12),
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: assets.length,
                    separatorBuilder: (context, index) =>
                        const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final asset = assets[index];
                      IconData typeIcon = Icons.movie;
                      if (asset.type == 'audio') {
                        typeIcon = Icons.audiotrack;
                      } else if (asset.type == 'image') {
                        typeIcon = Icons.image;
                      }

                      final tile = ListTile(
                        dense: true,
                        leading: Icon(
                          typeIcon,
                          color: asset.isMissing ? Colors.red : Colors.blueGrey,
                        ),
                        title: Text(
                          p.basename(asset.path),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: asset.isMissing ? Colors.red : null,
                          ),
                        ),
                        subtitle: Text(
                          '${asset.type.toUpperCase()} • ${asset.durationSeconds.toStringAsFixed(1)}s${asset.isMissing ? " [Missing]" : ""}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: asset.isMissing ? Colors.red : null,
                          ),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.add_to_photos, size: 18),
                          tooltip: 'Add to timeline at playhead',
                          onPressed: () => _addAssetToTimeline(asset),
                        ),
                      );

                      return Draggable<MediaAsset>(
                        data: asset,
                        feedback: Material(
                          elevation: 6,
                          borderRadius: BorderRadius.circular(4),
                          color: Colors.blueAccent,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(typeIcon, color: Colors.white, size: 16),
                                const SizedBox(width: 6),
                                Text(
                                  p.basename(asset.path),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        childWhenDragging: Opacity(opacity: 0.3, child: tile),
                        child: tile,
                      );
                    },
                  ),
          ),
        ],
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
    // If no project or no media assets at all
    if (project == null || project.mediaAssets.isEmpty) {
      return Container(
        color: Colors.black87,
        child: const Center(
          child: Text(
            'No media selected',
            style: TextStyle(color: Colors.white),
          ),
        ),
      );
    }

    final playhead = _timelineController.playheadPosition;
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

            textOverlays.add(
              Align(
                alignment: Alignment(alignX, alignY),
                child: Opacity(
                  opacity: opacity,
                  child: Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Text(
                      textConfig.text,
                      textAlign: align,
                      style: TextStyle(
                        fontFamily: textConfig.fontFamily,
                        fontSize: textConfig.fontSize,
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

    final exportSettings = project.exportSettings;
    final double aspectRatio =
        (exportSettings != null && exportSettings.resolutionHeight > 0)
        ? (exportSettings.resolutionWidth / exportSettings.resolutionHeight)
        : (16 / 9);

    return Container(
      color: Colors.black,
      child: Center(
        child: AspectRatio(
          aspectRatio: aspectRatio,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final canvasWidth = constraints.maxWidth;
              final canvasHeight = constraints.maxHeight;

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

                Widget rawVideoWidget;
                if (visibleVideoTracks.isNotEmpty && track.id == visibleVideoTracks[0].id) {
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

              // If no video layers are active at current playhead, render timeline gap
              if (videoLayers.isEmpty) {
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
          ),
        ),
      ),
    );
  }
}
