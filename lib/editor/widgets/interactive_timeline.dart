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
                          physics:
                              const NeverScrollableScrollPhysics(), // Handled by gesture detector
                          child: Column(
                            children: widget.controller.project!.tracks.map((
                              track,
                            ) {
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Track Header
                                  Container(
                                    width: 100,
                                    height: 60,
                                    margin: const EdgeInsets.symmetric(
                                      vertical: 2.0,
                                    ),
                                    padding: const EdgeInsets.all(8.0),
                                    color: Colors.black87,
                                    child: Center(
                                      child: Text(
                                        track.type.toUpperCase(),
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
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
