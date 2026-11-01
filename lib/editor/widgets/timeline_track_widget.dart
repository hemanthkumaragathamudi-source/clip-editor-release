import 'package:flutter/material.dart';
import '../models/project_models.dart';
import '../controllers/timeline_controller.dart';
import '../models/timeline_command.dart';
import 'timeline_clip_widget.dart';

class TimelineTrackWidget extends StatelessWidget {
  final TimelineTrack track;
  final TimelineController controller;
  final double pixelsPerSecond;

  const TimelineTrackWidget({
    super.key,
    required this.track,
    required this.controller,
    required this.pixelsPerSecond,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 60,
      margin: const EdgeInsets.symmetric(vertical: 2.0),
      color: Colors.grey[800],
      child: Stack(
        clipBehavior: Clip.none,
        children: track.clips.map((clip) {
          final isSelected = controller.selectedClipId == clip.id;

          return TimelineClipWidget(
            clip: clip,
            pixelsPerSecond: pixelsPerSecond,
            zoomLevel: controller.zoomLevel,
            scrollOffset: controller.scrollOffset,
            isSelected: isSelected,
            onTap: () {
              controller.selectClip(clip.id);
            },
            onDragMove: (deltaSeconds) {
              if (isSelected) {
                final newStart = (clip.timelineStartTime + deltaSeconds).clamp(0.0, double.infinity);
                final command = MoveClipCommand(
                  track: track,
                  originalClip: clip,
                  newTimelineStartTime: newStart,
                );
                controller.executeCommand(command);
              }
            },
            onTrimStart: (deltaSeconds) {
               if (isSelected) {
                 final newStart = clip.timelineStartTime + deltaSeconds;
                 final newSourceStart = clip.sourceStartTime + deltaSeconds;
                 final newDuration = clip.sourceDuration - deltaSeconds;

                 // Basic validation
                 if (newStart >= 0 && newDuration > 0.1) {
                    final newClip = clip.copyWith(
                      timelineStartTime: newStart,
                      sourceStartTime: newSourceStart,
                      sourceDuration: newDuration,
                    );
                    final command = TrimClipCommand(
                      track: track,
                      originalClip: clip,
                      newClip: newClip,
                    );
                    controller.executeCommand(command);
                 }
               }
            },
            onTrimEnd: (deltaSeconds) {
              if (isSelected) {
                 final newDuration = clip.sourceDuration + deltaSeconds;

                 // Basic validation
                 if (newDuration > 0.1) {
                    final newClip = clip.copyWith(
                      sourceDuration: newDuration,
                    );
                    final command = TrimClipCommand(
                      track: track,
                      originalClip: clip,
                      newClip: newClip,
                    );
                    controller.executeCommand(command);
                 }
              }
            },
          );
        }).toList(),
      ),
    );
  }
}
