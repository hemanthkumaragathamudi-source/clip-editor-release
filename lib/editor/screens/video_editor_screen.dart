import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/media_player_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';

import '../models/project_models.dart';
import '../models/timeline_command.dart';
import '../controllers/timeline_controller.dart';
import '../widgets/interactive_timeline.dart';
import 'dart:async';

class VideoEditorScreen extends StatefulWidget {
  final MediaPlayerService mediaPlayerService;

  const VideoEditorScreen({super.key, required this.mediaPlayerService});

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  EditorProject? _currentProject;
  late final TimelineController _timelineController;

  StreamSubscription? _positionSubscription;
  StreamSubscription? _durationSubscription;
  StreamSubscription? _isPlayingSubscription;

  bool _isPlaying = false;

  @override
  void initState() {
    super.initState();
    _timelineController = TimelineController();
    _createNewProject();

    // Listen to media player changes
    _positionSubscription = widget.mediaPlayerService.positionStream.listen((
      pos,
    ) {
      if (_isPlaying) {
        // Only update playhead if playing to prevent feedback loop during seeking
        _timelineController.setPlayheadPosition(pos.inMilliseconds / 1000.0);
      }
    });

    _durationSubscription = widget.mediaPlayerService.durationStream.listen((
      dur,
    ) {
      if (mounted) {
        setState(() {
          // Future use for duration display if needed
        });
      }
    });

    _isPlayingSubscription = widget.mediaPlayerService.isPlayingStream.listen((
      playing,
    ) {
      if (mounted) {
        setState(() {
          _isPlaying = playing;
        });
      }
    });

    _timelineController.addListener(_onTimelineChanged);
  }

  void _onTimelineChanged() {
    // If not playing, seek the video player to match the playhead
    if (!_isPlaying) {
      widget.mediaPlayerService.seek(
        Duration(
          milliseconds: (_timelineController.playheadPosition * 1000).toInt(),
        ),
      );
    }
  }

  @override
  void dispose() {
    _timelineController.removeListener(_onTimelineChanged);
    _positionSubscription?.cancel();
    _durationSubscription?.cancel();
    _isPlayingSubscription?.cancel();
    _timelineController.dispose();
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
      _currentProject = project;
      _timelineController.setProject(project);
    });
  }

  void _togglePlayback() {
    if (_isPlaying) {
      widget.mediaPlayerService.pause();
    } else {
      widget.mediaPlayerService.play();
    }
  }

  Future<void> _importMedia() async {
    final result = await FilePicker.pickFile(type: FileType.video);
    if (result != null && result.path != null) {
      final path = result.path!;

      widget.mediaPlayerService.open(path);

      // Wait for duration to become available from the media player.
      // We'll timeout after a reasonable period to avoid hanging if the file is bad.
      double actualDuration = 10.0; // Fallback
      try {
        final duration = await widget.mediaPlayerService.durationStream
            .firstWhere((d) => d > Duration.zero)
            .timeout(const Duration(seconds: 3));

        actualDuration = duration.inMilliseconds / 1000.0;
      } catch (e) {
        debugPrint('Failed to get actual duration, using fallback. Error: $e');
      }

      final mediaId = const Uuid().v4();
      final newAsset = MediaAsset(
        id: mediaId,
        path: path,
        type: 'video',
        durationSeconds: actualDuration,
      );

      setState(() {
        _currentProject?.mediaAssets.add(newAsset);

        // Auto-add to video track for testing if it's empty
        final videoTrack = _currentProject?.tracks.firstWhere(
          (t) => t.type == 'video',
        );
        if (videoTrack != null) {
          final clip = TimelineClip(
            id: const Uuid().v4(),
            mediaAssetId: mediaId,
            sourceDuration: actualDuration,
            timelineStartTime: 0.0,
          );
          _timelineController.executeCommand(
            AddClipCommand(track: videoTrack, clip: clip),
          );
        }
      });
    }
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
        const SingleActivator(LogicalKeyboardKey.delete): () =>
            _timelineController.deleteSelectedClip(),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            _timelineController.setPlayheadPosition(0.0),
        const SingleActivator(LogicalKeyboardKey.end): () {
          // Simplistic end
          double maxDur = 0;
          if (_currentProject != null) {
            for (var t in _currentProject!.tracks) {
              for (var c in t.clips) {
                if (c.timelineStartTime + c.sourceDuration > maxDur) {
                  maxDur = c.timelineStartTime + c.sourceDuration;
                }
              }
            }
          }
          _timelineController.setPlayheadPosition(maxDur);
        },
        const SingleActivator(LogicalKeyboardKey.space): () =>
            _togglePlayback(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(_currentProject?.name ?? 'Video Editor'),
            actions: [
              IconButton(
                icon: const Icon(Icons.folder_open),
                onPressed: () {
                  // Future: Load project flow
                },
              ),
              IconButton(
                icon: const Icon(Icons.save),
                onPressed: () {
                  // Future: Save project flow
                },
              ),
            ],
          ),
          body: Column(
            children: [
              // Project name and toolbar area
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
                        icon: Icon(_isPlaying ? Icons.pause : Icons.play_arrow),
                        tooltip: 'Play/Pause (Space)',
                        onPressed: _togglePlayback,
                      ),
                    ],
                  ),
                ),
              ),

              // Central video preview and Basic properties panel
              Expanded(
                flex: 2,
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Container(
                        color: Colors.black87,
                        child:
                            _currentProject != null &&
                                _currentProject!.mediaAssets.isNotEmpty
                            ? widget.mediaPlayerService.buildVideoWidget()
                            : const Center(
                                child: Text(
                                  'No media selected',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                      ),
                    ),
                    Expanded(
                      flex: 1,
                      child: Container(
                        color: Colors.grey[200],
                        child: const Center(child: Text('Properties Panel')),
                      ),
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
}
