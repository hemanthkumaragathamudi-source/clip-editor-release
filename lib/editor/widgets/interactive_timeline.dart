import 'package:flutter/material.dart';
import '../controllers/timeline_controller.dart';
import 'timeline_ruler.dart';
import 'timeline_track_widget.dart';
import 'timeline_playhead.dart';

class InteractiveTimeline extends StatefulWidget {
  final TimelineController controller;

  const InteractiveTimeline({super.key, required this.controller});

  @override
  State<InteractiveTimeline> createState() => _InteractiveTimelineState();
}

class _InteractiveTimelineState extends State<InteractiveTimeline> {
  double _baseZoomLevel = 1.0;
  bool _isScaling = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        if (widget.controller.project == null) {
          return const Center(
            child: Text(
              'No project loaded',
              style: TextStyle(color: Colors.white),
            ),
          );
        }

        const double pixelsPerSecond = 100.0;

        return GestureDetector(
          // Important: track >1 pointers for scale to let child handle single pointer drag.
          // If we use scale for both, it aggressively grabs the gesture arena.
          onScaleStart: (details) {
            _baseZoomLevel = widget.controller.zoomLevel;
            _isScaling = details.pointerCount > 1;
          },
          onScaleUpdate: (details) {
            if (details.pointerCount > 1) {
              _isScaling = true;
              widget.controller.setZoomLevel(_baseZoomLevel * details.scale);
            } else if (!_isScaling && details.scale == 1.0) {
              // Only handle drag if it's 1 finger and not scaling
              if (details.focalPointDelta.dx != 0.0) {
                widget.controller.setScrollOffset(
                  widget.controller.scrollOffset - details.focalPointDelta.dx,
                );
              }
            }
          },
          onScaleEnd: (details) {
            _isScaling = false;
          },
          child: Container(
            color: Colors.grey[900],
            child: Stack(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Ruler
                    TimelineRuler(
                      zoomLevel: widget.controller.zoomLevel,
                      scrollOffset: widget.controller.scrollOffset,
                      pixelsPerSecond: pixelsPerSecond,
                    ),

                    // Tracks
                    Expanded(
                      child: ClipRect(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.vertical,
                          physics: const ClampingScrollPhysics(),
                          child: Column(
                            children: widget.controller.project!.tracks.map((
                              track,
                            ) {
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Track Header with controls
                                  Container(
                                    width: 100,
                                    height: 60,
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 2.0,
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4.0,
                                      vertical: 4.0,
                                    ),
                                    color: track.isLocked
                                        ? Colors.grey[900]
                                        : Colors.black87,
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                track.type.toUpperCase(),
                                                style: TextStyle(
                                                  color: track.isLocked
                                                      ? Colors.orangeAccent
                                                      : Colors.white70,
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 10,
                                                ),
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (track.isLocked)
                                              const Icon(
                                                Icons.lock,
                                                size: 11,
                                                color: Colors.orangeAccent,
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 6),
                                        Row(
                                          children: [
                                            // Lock / Unlock button
                                            Tooltip(
                                              message: track.isLocked
                                                  ? 'Unlock Track'
                                                  : 'Lock Track',
                                              child: InkWell(
                                                onTap: () => widget.controller
                                                    .toggleTrackLock(track),
                                                child: Icon(
                                                  track.isLocked
                                                      ? Icons.lock
                                                      : Icons.lock_open,
                                                  size: 14,
                                                  color: track.isLocked
                                                      ? Colors.orangeAccent
                                                      : Colors.white38,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 6),
                                            // Hide / Show button
                                            Tooltip(
                                              message: track.isHidden
                                                  ? 'Show Track'
                                                  : 'Hide Track',
                                              child: InkWell(
                                                onTap: () => widget.controller
                                                    .toggleTrackVisibility(
                                                      track,
                                                    ),
                                                child: Icon(
                                                  track.isHidden
                                                      ? Icons.visibility_off
                                                      : Icons.visibility,
                                                  size: 14,
                                                  color: track.isHidden
                                                      ? Colors.redAccent
                                                      : Colors.white38,
                                                ),
                                              ),
                                            ),
                                            // Mute (Audio only)
                                            if (track.type == 'audio') ...[
                                              const SizedBox(width: 6),
                                              Tooltip(
                                                message: track.isMuted
                                                    ? 'Unmute Track'
                                                    : 'Mute Track',
                                                child: InkWell(
                                                  onTap: () => widget.controller
                                                      .toggleTrackMute(track),
                                                  child: Icon(
                                                    track.isMuted
                                                        ? Icons.volume_off
                                                        : Icons.volume_up,
                                                    size: 14,
                                                    color: track.isMuted
                                                        ? Colors.redAccent
                                                        : Colors.white38,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  // Track Content
                                  Expanded(
                                    child: TimelineTrackWidget(
                                      track: track,
                                      controller: widget.controller,
                                      pixelsPerSecond: pixelsPerSecond,
                                    ),
                                  ),
                                ],
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                // Playhead
                Positioned.fill(
                  left: 100, // Offset by track header width
                  child: ClipRect(
                    child: Stack(
                      children: [
                        TimelinePlayhead(
                          positionInSeconds: widget.controller.playheadPosition,
                          pixelsPerSecond: pixelsPerSecond,
                          zoomLevel: widget.controller.zoomLevel,
                          scrollOffset: widget.controller.scrollOffset,
                          onDragUpdate: (newPosition) {
                            widget.controller.setPlayheadPosition(newPosition);
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
