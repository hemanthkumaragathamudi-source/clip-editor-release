import 'package:flutter/material.dart';
import '../models/segment.dart';
import '../widgets/video_input_section.dart';
import '../widgets/candidate_segments_section.dart';
import '../widgets/export_controls_section.dart';
import '../widgets/completed_clips_section.dart';

class ClipEditorScreen extends StatefulWidget {
  const ClipEditorScreen({super.key});

  @override
  State<ClipEditorScreen> createState() => _ClipEditorScreenState();
}

class _ClipEditorScreenState extends State<ClipEditorScreen> {
  String? _selectedVideoFilename;
  Duration? _selectedVideoDuration;
  List<Segment> _candidateSegments = [];
  final Set<String> _selectedSegmentIds = {};
  final List<String> _completedClips = [];

  void _handleSelectVideo() {
    // Illustrative logic to mock selecting a video and generating AI segments
    setState(() {
      _selectedVideoFilename = 'example_interview.mp4';
      _selectedVideoDuration = const Duration(minutes: 45, seconds: 30);

      _candidateSegments = [
        Segment(
          id: 'seg_1',
          startTime: const Duration(minutes: 2, seconds: 15),
          endTime: const Duration(minutes: 5, seconds: 40),
          topic: 'Introduction to Flutter',
          summary:
              'Speaker explains the basic concepts of Flutter and its advantages.',
          keyPoints: ['Cross-platform', 'Hot Reload', 'Widget tree'],
        ),
        Segment(
          id: 'seg_2',
          startTime: const Duration(minutes: 15, seconds: 20),
          endTime: const Duration(minutes: 18, seconds: 10),
          topic: 'State Management',
          summary:
              'A deep dive into managing state using Provider and Riverpod.',
          keyPoints: [
            'Provider',
            'Riverpod',
            'StatefulWidget vs StatelessWidget',
          ],
        ),
      ];
      _selectedSegmentIds.clear();
    });
  }

  void _handleSegmentSelectionChanged(String id, bool selected) {
    setState(() {
      if (selected) {
        _selectedSegmentIds.add(id);
      } else {
        _selectedSegmentIds.remove(id);
      }
    });
  }

  void _handleCreateClips() {
    // Illustrative logic to mock exporting clips
    setState(() {
      for (final id in _selectedSegmentIds) {
        final segment = _candidateSegments.firstWhere((s) => s.id == id);
        _completedClips.add(
          'clip_${segment.topic.replaceAll(' ', '_').toLowerCase()}.mp4',
        );
      }
      // Deselect after "exporting"
      _selectedSegmentIds.clear();
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Clips created successfully (Illustrative)'),
      ),
    );
  }

  void _handleOpenFolder() {
    // Illustrative logic to open the output folder
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Opened output folder (Illustrative)')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Clip Editor'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left Column: Input and Segments
          Expanded(
            flex: 2,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  VideoInputSection(
                    videoFilename: _selectedVideoFilename,
                    videoDuration: _selectedVideoDuration,
                    onSelectVideo: _handleSelectVideo,
                  ),
                  CandidateSegmentsSection(
                    segments: _candidateSegments,
                    selectedSegmentIds: _selectedSegmentIds,
                    onSegmentSelectionChanged: _handleSegmentSelectionChanged,
                  ),
                  ExportControlsSection(
                    selectedCount: _selectedSegmentIds.length,
                    onCreateClips: _handleCreateClips,
                  ),
                ],
              ),
            ),
          ),

          // Right Column: Output
          Expanded(
            flex: 1,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  CompletedClipsSection(
                    completedClips: _completedClips,
                    onOpenFolder: _handleOpenFolder,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
