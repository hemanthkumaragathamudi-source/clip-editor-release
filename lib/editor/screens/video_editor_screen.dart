import 'package:flutter/material.dart';
import '../../services/media_player_service.dart';
import 'package:file_picker/file_picker.dart';
import 'package:uuid/uuid.dart';

import '../models/project_models.dart';

class VideoEditorScreen extends StatefulWidget {
  final MediaPlayerService mediaPlayerService;

  const VideoEditorScreen({super.key, required this.mediaPlayerService});

  @override
  State<VideoEditorScreen> createState() => _VideoEditorScreenState();
}

class _VideoEditorScreenState extends State<VideoEditorScreen> {
  EditorProject? _currentProject;

  @override
  void initState() {
    super.initState();
    _createNewProject();
  }

  void _createNewProject() {
    final newId = const Uuid().v4();
    setState(() {
      _currentProject = EditorProject(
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
    });
  }

  Future<void> _importMedia() async {
    final result = await FilePicker.pickFile(
      type: FileType.video,
    );
    if (result != null && result.path != null) {
      final path = result.path!;

      final mediaId = const Uuid().v4();
      final newAsset = MediaAsset(id: mediaId, path: path, type: 'video');

      setState(() {
        _currentProject?.mediaAssets.add(newAsset);
      });

      widget.mediaPlayerService.open(path);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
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
          )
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
                    child: _currentProject != null && _currentProject!.mediaAssets.isNotEmpty
                      ? widget.mediaPlayerService.buildVideoWidget()
                      : const Center(child: Text('No media selected', style: TextStyle(color: Colors.white))),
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
            child: Container(
              color: Colors.grey[800],
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _currentProject?.tracks.map((track) {
                  return Expanded(
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 2.0, horizontal: 8.0),
                      color: Colors.grey[700],
                      child: Row(
                        children: [
                          Container(
                            width: 100,
                            padding: const EdgeInsets.all(8.0),
                            color: Colors.grey[900],
                            child: Text(track.type, style: const TextStyle(color: Colors.white)),
                          ),
                          Expanded(
                            child: Center(
                              child: Text('${track.clips.length} clips', style: const TextStyle(color: Colors.white54)),
                            ),
                          )
                        ],
                      ),
                    ),
                  );
                }).toList() ?? [],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
