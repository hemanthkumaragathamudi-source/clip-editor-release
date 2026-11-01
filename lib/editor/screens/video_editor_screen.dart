import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/media_player_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';

import '../models/project_models.dart';
import '../models/timeline_command.dart';
import '../controllers/timeline_controller.dart';
import '../widgets/interactive_timeline.dart';

class VideoEditorScreen extends StatefulWidget {
  final MediaPlayerService mediaPlayerService;

  const VideoEditorScreen({super.key, required this.mediaPlayerService});

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  EditorProject? _currentProject;
  late final TimelineController _timelineController;

  @override
  void initState() {
    super.initState();
    _timelineController = TimelineController();
    _createNewProject();
  }

  @override
  void dispose() {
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

  void _splitSelectedClip() {
    final selectedClip = _timelineController.getSelectedClip();
    final track = _timelineController.getTrackForSelectedClip();

    if (selectedClip != null && track != null) {
      final playhead = _timelineController.playheadPosition;

      // Ensure playhead is within clip bounds
      if (playhead > selectedClip.timelineStartTime &&
          playhead <
              (selectedClip.timelineStartTime + selectedClip.sourceDuration)) {
        final command = SplitClipCommand(
          track: track,
          originalClip: selectedClip,
          splitTimeInTimeline: playhead,
        );
        _timelineController.executeCommand(command);
      }
    }
  }

  Future<void> _importMedia() async {
    final result = await FilePicker.pickFile(type: FileType.video);
    if (result != null && result.path != null) {
      final path = result.path!;

      final mediaId = const Uuid().v4();
      final newAsset = MediaAsset(
        id: mediaId,
        path: path,
        type: 'video',
        durationSeconds: 10.0,
      ); // Mock duration for now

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
            sourceDuration: 10.0,
            timelineStartTime: 0.0,
          );
          _timelineController.executeCommand(
            AddClipCommand(track: videoTrack, clip: clip),
          );
        }
      });

      widget.mediaPlayerService.open(path);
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
        const SingleActivator(LogicalKeyboardKey.keyS): () =>
            _splitSelectedClip(),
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
                child: Row(
                  children: [
                    ElevatedButton.icon(
                      onPressed: _importMedia,
                      icon: const Icon(Icons.video_call),
                      label: const Text('Import Media'),
                    ),
                    const Spacer(),
                    const Text('Tools space'),
                  ],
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
