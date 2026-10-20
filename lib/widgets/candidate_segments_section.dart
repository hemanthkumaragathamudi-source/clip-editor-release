import 'package:flutter/material.dart';
import '../models/segment.dart';

class CandidateSegmentsSection extends StatelessWidget {
  final List<Segment> segments;
  final Set<String> selectedSegmentIds;
  final void Function(String id, bool selected) onSegmentSelectionChanged;

  const CandidateSegmentsSection({
    super.key,
    required this.segments,
    required this.selectedSegmentIds,
    required this.onSegmentSelectionChanged,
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
      margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Candidate Segments',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8.0),
            if (segments.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Text(
                  'No segments available. Select a video to see illustrative candidates.',
                  style: TextStyle(
                    fontStyle: FontStyle.italic,
                    color: Colors.grey,
                  ),
                  textAlign: TextAlign.center,
                ),
              )
            else
              ListView.separated(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: segments.length,
                separatorBuilder: (context, index) => const Divider(),
                itemBuilder: (context, index) {
                  final segment = segments[index];
                  final isSelected = selectedSegmentIds.contains(segment.id);
                  return CheckboxListTile(
                    title: Text(
                      '${segment.topic} (${_formatDuration(segment.startTime)} - ${_formatDuration(segment.endTime)})',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 4.0),
                        Text(segment.summary),
                        const SizedBox(height: 4.0),
                        Text(
                          'Key points: ${segment.keyPoints.join(", ")}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                    value: isSelected,
                    onChanged: (bool? value) {
                      if (value != null) {
                        onSegmentSelectionChanged(segment.id, value);
                      }
                    },
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
