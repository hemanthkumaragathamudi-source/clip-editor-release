import 'package:flutter/material.dart';
import '../models/project_models.dart';
import '../controllers/timeline_controller.dart';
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
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        controller.clearSelection();
      },
      child: Container(
        height: 60,
        margin: const EdgeInsets.symmetric(vertical: 2.0),
        color: Colors.grey[800],
        child: Stack(
          clipBehavior: Clip.none,
          children: track.clips.map((clip) {
            final isSelected = controller.selectedClipId == clip.id;
            final displayClip =
                (controller.dragCurrentClip != null &&
                    controller.dragCurrentClip!.id == clip.id)
                ? controller.dragCurrentClip!
                : clip;

            return TimelineClipWidget(
              clip: displayClip,
              pixelsPerSecond: pixelsPerSecond,
              zoomLevel: controller.zoomLevel,
              scrollOffset: controller.scrollOffset,
              isSelected: isSelected,
              onTap: () {
                controller.selectClip(clip.id);
              },
              onDragStart: () {
                if (isSelected) {
                  controller.startClipDrag(clip);
                }
              },
              onDragMove: (deltaSeconds) {
                if (isSelected && controller.dragCurrentClip != null) {
                  final current = controller.dragCurrentClip!;
                  // Delta here is the delta from the *last* update,
                  // so we add it to the *current* dragging state, not the original clip.
                  double newStart = (current.timelineStartTime + deltaSeconds)
                      .clamp(0.0, double.infinity);

                  newStart = controller.snapToPlayheadOrClips(newStart);

                  controller.updateClipDrag(
                    current.copyWith(timelineStartTime: newStart),
                  );
                }
              },
              onDragEnd: () {
                if (isSelected) {
                  controller.endClipDrag(track);
                }
              },
              onTrimStartBegin: () {
                if (isSelected) {
                  controller.startClipDrag(clip);
                }
              },
              onTrimStart: (deltaSeconds) {
                if (isSelected && controller.dragCurrentClip != null) {
                  final current = controller.dragCurrentClip!;
                  double newStart = current.timelineStartTime + deltaSeconds;

                  newStart = controller.snapToPlayheadOrClips(newStart);

                  final actualDelta = newStart - current.timelineStartTime;
                  final newSourceStart = current.sourceStartTime + actualDelta;
                  final newDuration = current.sourceDuration - actualDelta;

                  // Basic validation
                  if (newStart >= 0 && newDuration > 0.1) {
                    controller.updateClipDrag(
                      current.copyWith(
                        timelineStartTime: newStart,
                        sourceStartTime: newSourceStart,
                        sourceDuration: newDuration,
                      ),
                    );
                  }
                }
              },
              onTrimStartEnd: () {
                if (isSelected) {
                  controller.endClipDrag(track);
                }
              },
              onTrimEndBegin: () {
                if (isSelected) {
                  controller.startClipDrag(clip);
                }
              },
              onTrimEnd: (deltaSeconds) {
                if (isSelected && controller.dragCurrentClip != null) {
                  final current = controller.dragCurrentClip!;

                  double endTarget =
                      current.timelineStartTime +
                      current.sourceDuration +
                      deltaSeconds;
                  endTarget = controller.snapToPlayheadOrClips(endTarget);

                  final newDuration = endTarget - current.timelineStartTime;

                  // Basic validation
                  if (newDuration > 0.1) {
                    controller.updateClipDrag(
                      current.copyWith(sourceDuration: newDuration),
                    );
                  }
                }
              },
              onTrimEndEnd: () {
                if (isSelected) {
                  controller.endClipDrag(track);
                }
              },
              onSplit: controller.splitSelectedClipAtPlayhead,
              onDuplicate: controller.duplicateSelectedClip,
              onDelete: controller.deleteSelectedClip,
            );
          }).toList(),
        ),
      ),
    );
  }
}
