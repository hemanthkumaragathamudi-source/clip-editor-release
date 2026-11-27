import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';
import '../models/project_models.dart';
import '../models/timeline_command.dart';
import '../controllers/timeline_controller.dart';
import '../services/audio_waveform_service.dart';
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
    return DragTarget<MediaAsset>(
      onWillAcceptWithDetails: (details) {
        return !track.isLocked &&
            controller.isAssetCompatibleWithTrack(details.data, track);
      },
      onAcceptWithDetails: (details) {
        final renderBox = context.findRenderObject() as RenderBox?;
        double dropTime = controller.playheadPosition;
        if (renderBox != null) {
          final localPos = renderBox.globalToLocal(details.offset);
          final eff = pixelsPerSecond * controller.zoomLevel;
          if (eff > 0) {
            dropTime = ((localPos.dx + controller.scrollOffset) / eff)
                .clamp(0.0, double.infinity);
          }
        }
        dropTime = controller.snapToPlayheadOrClips(dropTime);
        final clip = TimelineClip(
          id: const Uuid().v4(),
          mediaAssetId: details.data.id,
          sourceDuration: details.data.durationSeconds > 0
              ? details.data.durationSeconds
              : 5.0,
          timelineStartTime: dropTime,
        );
        controller.executeCommand(AddClipCommand(track: track, clip: clip));
      },
      builder: (context, candidateData, rejectedData) {
        final isHovering = candidateData.isNotEmpty;

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            controller.clearSelection();
          },
          child: Container(
            height: 60,
            margin: const EdgeInsets.symmetric(vertical: 2.0),
            color: isHovering
                ? Colors.blueGrey[700]
                : (track.isLocked ? Colors.grey[850] : Colors.grey[800]),
            child: Opacity(
              opacity: track.isHidden ? 0.35 : 1.0,
              child: Stack(
                clipBehavior: Clip.none,
                children: track.clips.map((clip) {
                  final isSelected = controller.isClipSelected(clip.id);
                  final displayClip =
                      (controller.dragCurrentClip != null &&
                          controller.dragCurrentClip!.id == clip.id)
                      ? controller.dragCurrentClip!
                      : clip;

                  MediaAsset? asset;
                  try {
                    asset = controller.project?.mediaAssets.firstWhere(
                      (a) => a.id == clip.mediaAssetId,
                    );
                  } catch (_) {}

                  final peaks = asset?.waveformPeaks ??
                      AudioWaveformService().getCachedPeaks(asset?.id ?? clip.mediaAssetId) ??
                      (asset != null ? AudioWaveformService().getCachedPeaks(asset.path) : null);

                  return TimelineClipWidget(
                    clip: displayClip,
                    trackType: track.type,
                    waveformPeaks: peaks,
                    assetTotalDuration: asset?.durationSeconds ?? 0.0,
                    pixelsPerSecond: pixelsPerSecond,
                    zoomLevel: controller.zoomLevel,
                    scrollOffset: controller.scrollOffset,
                    isSelected: isSelected,
                    onTap: () {
                      final bool isCtrl =
                          HardwareKeyboard.instance.isControlPressed;
                      final bool isShift =
                          HardwareKeyboard.instance.isShiftPressed;
                      controller.selectClip(
                        clip.id,
                        toggle: isCtrl,
                        range: isShift,
                      );
                    },
                    onDragStart: () {
                      if (isSelected && !track.isLocked) {
                        controller.startClipDrag(clip);
                      }
                    },
                    onDragMove: (deltaSeconds) {
                      if (isSelected &&
                          controller.dragCurrentClip != null &&
                          !track.isLocked) {
                        final current = controller.dragCurrentClip!;
                        double newStart =
                            (current.timelineStartTime + deltaSeconds).clamp(
                              0.0,
                              double.infinity,
                            );

                        newStart = controller.snapToPlayheadOrClips(newStart);

                        controller.updateClipDrag(
                          current.copyWith(timelineStartTime: newStart),
                        );
                      }
                    },
                    onDragEnd: () {
                      if (isSelected && !track.isLocked) {
                        controller.endClipDrag(track);
                      }
                    },
                    onTrimStartBegin: () {
                      if (!track.isLocked) {
                        if (!isSelected) {
                          controller.selectClip(clip.id);
                        }
                        controller.startClipDrag(clip);
                      }
                    },
                    onTrimStart: (deltaSeconds) {
                      if (!track.isLocked &&
                          controller.dragCurrentClip != null) {
                        final current = controller.dragCurrentClip!;
                        final speed = current.playbackSpeed > 0
                            ? current.playbackSpeed
                            : 1.0;
                        double newStart =
                            current.timelineStartTime + deltaSeconds;

                        newStart = controller.snapToPlayheadOrClips(newStart);

                        double actualDelta =
                            newStart - current.timelineStartTime;

                        final minTimelineDelta =
                            (-current.timelineStartTime >
                                    -current.sourceStartTime / speed)
                                ? -current.timelineStartTime
                                : -current.sourceStartTime / speed;
                        final maxTimelineDelta =
                            (current.sourceDuration - 0.1) / speed;

                        if (minTimelineDelta <= maxTimelineDelta) {
                          actualDelta = actualDelta.clamp(
                            minTimelineDelta,
                            maxTimelineDelta,
                          );
                          final finalStart =
                              current.timelineStartTime + actualDelta;
                          final sourceDelta = actualDelta * speed;
                          final newSourceStart =
                              current.sourceStartTime + sourceDelta;
                          final newDuration =
                              current.sourceDuration - sourceDelta;

                          if (finalStart >= 0 &&
                              newSourceStart >= 0 &&
                              newDuration >= 0.1) {
                            controller.updateClipDrag(
                              current.copyWith(
                                timelineStartTime: finalStart,
                                sourceStartTime: newSourceStart,
                                sourceDuration: newDuration,
                              ),
                            );
                          }
                        }
                      }
                    },
                    onTrimStartEnd: () {
                      if (!track.isLocked &&
                          controller.dragCurrentClip != null) {
                        controller.endClipDrag(track);
                      }
                    },
                    onTrimEndBegin: () {
                      if (!track.isLocked) {
                        if (!isSelected) {
                          controller.selectClip(clip.id);
                        }
                        controller.startClipDrag(clip);
                      }
                    },
                    onTrimEnd: (deltaSeconds) {
                      if (!track.isLocked &&
                          controller.dragCurrentClip != null) {
                        final current = controller.dragCurrentClip!;
                        final speed = current.playbackSpeed > 0
                            ? current.playbackSpeed
                            : 1.0;
                        final maxSourceDuration =
                            controller.getMaxSourceDuration(current);

                        double endTarget =
                            current.timelineStartTime +
                            current.timelineDuration +
                            deltaSeconds;
                        endTarget = controller.snapToPlayheadOrClips(endTarget);

                        double newTimelineDuration =
                            endTarget - current.timelineStartTime;
                        final maxAllowedSourceDuration =
                            maxSourceDuration - current.sourceStartTime;
                        final maxAllowedTimelineDuration =
                            maxAllowedSourceDuration / speed;

                        if (maxAllowedTimelineDuration >= 0.1 / speed) {
                          newTimelineDuration = newTimelineDuration.clamp(
                            0.1 / speed,
                            maxAllowedTimelineDuration,
                          );
                          final newSourceDuration = newTimelineDuration * speed;
                          controller.updateClipDrag(
                            current.copyWith(sourceDuration: newSourceDuration),
                          );
                        }
                      }
                    },
                    onTrimEndEnd: () {
                      if (!track.isLocked &&
                          controller.dragCurrentClip != null) {
                        controller.endClipDrag(track);
                      }
                    },
                    onSplit: track.isLocked
                        ? null
                        : controller.splitSelectedClipAtPlayhead,
                    onDuplicate: track.isLocked
                        ? null
                        : controller.duplicateSelectedClip,
                    onDelete: track.isLocked
                        ? null
                        : controller.deleteSelectedClip,
                  );
                }).toList(),
              ),
            ),
          ),
        );
      },
    );
  }
}
