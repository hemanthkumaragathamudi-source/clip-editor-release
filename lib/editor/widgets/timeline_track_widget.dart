import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/project_models.dart';
import '../controllers/timeline_controller.dart';
import '../controllers/timeline_playback_controller.dart';
import '../services/audio_waveform_service.dart';
import '../services/video_thumbnail_service.dart';
import '../theme/editor_theme.dart';
import 'timeline_clip_widget.dart';

class TimelineTrackWidget extends StatelessWidget {
  final TimelineTrack track;
  final TimelineController controller;
  final TimelinePlaybackController? playbackController;
  final double pixelsPerSecond;
  final void Function(double screenX)? onEdgeScrollCheck;
  final VoidCallback? onEdgeScrollStop;
  final VideoThumbnailService? thumbnailService;

  const TimelineTrackWidget({
    super.key,
    required this.track,
    required this.controller,
    this.playbackController,
    required this.pixelsPerSecond,
    this.onEdgeScrollCheck,
    this.onEdgeScrollStop,
    this.thumbnailService,
  });

  @override
  Widget build(BuildContext context) {
    return DragTarget<MediaAsset>(
      onWillAcceptWithDetails: (details) {
        return !track.isLocked &&
            controller.isAssetCompatibleWithTrack(details.data, track);
      },
      onAcceptWithDetails: (details) {
        if (track.isLocked ||
            !controller.isAssetCompatibleWithTrack(details.data, track)) {
          return;
        }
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
        controller.insertAssetOnTrack(
          details.data,
          track,
          desiredStartTime: dropTime,
          snap: true,
          pixelsPerSecond: pixelsPerSecond,
          allowShiftBackward: true,
          selectInserted: true,
        );
      },
      builder: (context, candidateData, rejectedData) {
        final bool isDropTarget = candidateData.isNotEmpty;
        final Color trackAccent = TimelineTheme.trackColor(track.type);
        final Color laneBackground = isDropTarget
            ? trackAccent.withAlpha(42)
            : (track.isLocked
                ? EditorTheme.panelSurface.withAlpha(110)
                : Colors.transparent);

        return Container(
          key: ValueKey('track_lane_${track.id}'),
          height: TimelineTheme.trackHeight,
          decoration: BoxDecoration(
            color: laneBackground,
            border: Border(
              top: isDropTarget
                  ? BorderSide(color: trackAccent.withAlpha(170), width: 1)
                  : BorderSide.none,
              bottom: BorderSide(
                color: isDropTarget
                    ? trackAccent.withAlpha(170)
                    : EditorTheme.border,
                width: 1,
              ),
            ),
          ),
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final double visualOpacity =
                  track.isHidden ? 0.45 : (track.isMuted ? 0.72 : 1.0);
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      key: ValueKey('track_empty_space_${track.id}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: controller.clearSelection,
                    ),
                  ),
                  ...track.clips.map((clip) {
                  final isSelected = controller.isClipSelected(clip.id);
                  final displayClip =
                      controller.getDragPreviewClip(clip.id) ?? clip;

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
                    mediaAssetPath: asset?.path,
                    mediaAssetId: asset?.id ?? clip.mediaAssetId,
                    isAssetMissing: asset?.isMissing ?? (asset == null),
                    visualOpacity: visualOpacity,
                    waveformPeaks: peaks,
                    assetTotalDuration: asset?.durationSeconds ?? 0.0,
                    pixelsPerSecond: pixelsPerSecond,
                    zoomLevel: controller.zoomLevel,
                    scrollOffset: controller.scrollOffset,
                    isSelected: isSelected,
                    thumbnailService: thumbnailService,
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
                      if (!track.isLocked) {
                        if (!controller.isClipSelected(clip.id)) {
                          controller.selectClip(clip.id);
                        }
                        controller.startClipDrag(clip, isMoveGesture: true);
                      }
                    },
                    onDragMove: (deltaSeconds) {
                      if (!track.isLocked &&
                          controller.isClipBeingDragged(clip.id)) {
                        controller.moveClipDragByDelta(
                          deltaSeconds,
                          pixelsPerSecond: pixelsPerSecond,
                        );
                        final preview = controller.getDragPreviewClip(clip.id);
                        if (preview != null) {
                          final double effectivePixels =
                              pixelsPerSecond * controller.zoomLevel;
                          final double screenX =
                              (preview.timelineStartTime * effectivePixels) -
                                  controller.scrollOffset;
                          onEdgeScrollCheck?.call(screenX);
                        }
                      }
                    },
                    onDragEnd: () {
                      if (!track.isLocked) {
                        controller.endClipDrag(track);
                      }
                      controller.clearSnapGuide();
                      onEdgeScrollStop?.call();
                    },
                    onTrimStartBegin: () {
                      if (!track.isLocked) {
                        if (!isSelected) {
                          controller.selectClip(clip.id);
                        }
                        controller.startClipDrag(clip);
                        playbackController?.pause();
                      }
                    },
                    onTrimStart: (deltaSeconds) {
                      if (!track.isLocked &&
                          controller.isClipBeingDragged(clip.id)) {
                        controller.trimStartByDelta(
                          deltaSeconds,
                          pixelsPerSecond: pixelsPerSecond,
                        );
                        final preview = controller.getDragPreviewClip(clip.id);
                        if (preview != null) {
                          // Live preview of trimmed in-point
                          playbackController?.previewScrub(
                            preview.timelineStartTime,
                          );

                          // Edge scroll check
                          final double effectivePixels =
                              pixelsPerSecond * controller.zoomLevel;
                          final double screenX =
                              (preview.timelineStartTime * effectivePixels) -
                                  controller.scrollOffset;
                          onEdgeScrollCheck?.call(screenX);
                        }
                      }
                    },
                    onTrimStartEnd: () {
                      if (!track.isLocked &&
                          controller.isClipBeingDragged(clip.id)) {
                        controller.endClipDrag(track);
                      }
                      controller.clearSnapGuide();
                      playbackController?.endPreviewScrub();
                      onEdgeScrollStop?.call();
                    },
                    onTrimEndBegin: () {
                      if (!track.isLocked) {
                        if (!isSelected) {
                          controller.selectClip(clip.id);
                        }
                        controller.startClipDrag(clip);
                        playbackController?.pause();
                      }
                    },
                    onTrimEnd: (deltaSeconds) {
                      if (!track.isLocked &&
                          controller.isClipBeingDragged(clip.id)) {
                        controller.trimEndByDelta(
                          deltaSeconds,
                          pixelsPerSecond: pixelsPerSecond,
                        );
                        final preview = controller.getDragPreviewClip(clip.id);
                        if (preview != null) {
                          final double finalEnd = preview.timelineEndTime;
                          // Live preview of trimmed out-point (seek to frame right at or before cut)
                          final previewPos = (finalEnd - 0.001).clamp(
                            preview.timelineStartTime,
                            double.infinity,
                          );
                          playbackController?.previewScrub(previewPos);

                          // Edge scroll check
                          final double effectivePixels =
                              pixelsPerSecond * controller.zoomLevel;
                          final double screenX =
                              (finalEnd * effectivePixels) -
                                  controller.scrollOffset;
                          onEdgeScrollCheck?.call(screenX);
                        }
                      }
                    },
                    onTrimEndEnd: () {
                      if (!track.isLocked &&
                          controller.isClipBeingDragged(clip.id)) {
                        controller.endClipDrag(track);
                      }
                      controller.clearSnapGuide();
                      playbackController?.endPreviewScrub();
                      onEdgeScrollStop?.call();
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
                }),
                ],
              );
            },
          ),
        );
      },
    );
  }
}
