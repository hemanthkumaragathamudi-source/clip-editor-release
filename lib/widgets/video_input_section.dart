import 'package:flutter/material.dart';

class VideoInputSection extends StatelessWidget {
  final String? videoFilename;
  final Duration? videoDuration;
  final VoidCallback onSelectVideo;

  const VideoInputSection({
    super.key,
    this.videoFilename,
    this.videoDuration,
    required this.onSelectVideo,
  });

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final minutes = twoDigits(duration.inMinutes.remainder(60));
    final seconds = twoDigits(duration.inSeconds.remainder(60));
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.all(16.0),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Video Input', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16.0),
            Row(
              children: [
                ElevatedButton.icon(
                  onPressed: onSelectVideo,
                  icon: const Icon(Icons.file_upload),
                  label: const Text('Select Video'),
                ),
                const SizedBox(width: 16.0),
                Expanded(
                  child: videoFilename != null
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'File: $videoFilename',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            if (videoDuration != null)
                              Text(
                                'Duration: ${_formatDuration(videoDuration!)}',
                              ),
                          ],
                        )
                      : const Text(
                          'No video selected. (Placeholder UI)',
                          style: TextStyle(
                            fontStyle: FontStyle.italic,
                            color: Colors.grey,
                          ),
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
