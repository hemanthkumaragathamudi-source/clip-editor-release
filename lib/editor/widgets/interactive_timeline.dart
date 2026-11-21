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

        return Container(
          color: Colors.grey[900],
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Ruler with 100px Header Corner for exact 1:1 coordinate alignment with tracks and playhead
                  Row(
                    children: [
                      Container(
                        width: 100,
                        height: 30,
                        color: Colors.grey[900],
                        alignment: Alignment.center,
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.access_time_rounded, size: 12, color: Colors.white54),
                            SizedBox(width: 4),
                            Text(
                              'TRACKS',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: RepaintBoundary(
                          child: TimelineRuler(
                            zoomLevel: widget.controller.zoomLevel,
                            scrollOffset: widget.controller.scrollOffset,
                            pixelsPerSecond: pixelsPerSecond,
                            onSeek: (time) {
                              widget.controller.setPlayheadPosition(time);
                            },
                            onScrub: (time) {
                              widget.controller.setPlayheadPosition(time);
                            },
                          ),
                        ),
                      ),
                    ],
                  ),

                  // Tracks area wrapped in gestures for zoom and pan-scrolling
                  Expanded(
                    child: GestureDetector(
                      onScaleStart: (details) {
                        _baseZoomLevel = widget.controller.zoomLevel;
                        _isScaling = details.pointerCount > 1;
                      },
                      onScaleUpdate: (details) {
                        if (details.pointerCount > 1) {
                          _isScaling = true;
                          widget.controller.setZoomLevel(_baseZoomLevel * details.scale);
                        } else if (!_isScaling && details.scale == 1.0) {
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
                      child: RepaintBoundary(
                        child: ClipRect(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.vertical,
                            physics: const ClampingScrollPhysics(),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ...widget.controller.project!.tracks.asMap().entries.map((entry) {
                                final index = entry.key;
                                final track = entry.value;
                                final tracksCount = widget.controller.project!.tracks.length;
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
                                                  size: 10,
                                                  color: Colors.orangeAccent,
                                                ),
                                              // Reorder up
                                              if (index > 0)
                                                InkWell(
                                                  onTap: () => widget.controller.reorderTrack(index, index - 1),
                                                  child: const Icon(
                                                    Icons.arrow_drop_up,
                                                    size: 14,
                                                    color: Colors.white54,
                                                  ),
                                                ),
                                              // Reorder down
                                              if (index < tracksCount - 1)
                                                InkWell(
                                                  onTap: () => widget.controller.reorderTrack(index, index + 1),
                                                  child: const Icon(
                                                    Icons.arrow_drop_down,
                                                    size: 14,
                                                    color: Colors.white54,
                                                  ),
                                                ),
                                              // Delete track
                                              InkWell(
                                                onTap: () => widget.controller.deleteTrack(track),
                                                child: const Icon(
                                                  Icons.close,
                                                  size: 11,
                                                  color: Colors.white38,
                                                ),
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
                                              // Mute (Audio and Video tracks)
                                              if (track.type == 'audio' || track.type == 'video') ...[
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
                              }),
                              // Add Track Action Bar
                              Container(
                                width: 100,
                                height: 26,
                                margin: const EdgeInsets.symmetric(vertical: 2.0),
                                child: PopupMenuButton<String>(
                                  tooltip: 'Add Track',
                                  onSelected: (type) => widget.controller.addTrack(type),
                                  color: Colors.grey[900],
                                  itemBuilder: (context) => [
                                    const PopupMenuItem(
                                      value: 'video',
                                      child: Text('+ Video Track', style: TextStyle(color: Colors.white, fontSize: 12)),
                                    ),
                                    const PopupMenuItem(
                                      value: 'audio',
                                      child: Text('+ Audio Track', style: TextStyle(color: Colors.white, fontSize: 12)),
                                    ),
                                    const PopupMenuItem(
                                      value: 'caption',
                                      child: Text('+ Caption Track', style: TextStyle(color: Colors.white, fontSize: 12)),
                                    ),
                                    const PopupMenuItem(
                                      value: 'text',
                                      child: Text('+ Text Track', style: TextStyle(color: Colors.white, fontSize: 12)),
                                    ),
                                  ],
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: Colors.black54,
                                      borderRadius: BorderRadius.circular(4),
                                      border: Border.all(color: Colors.white24),
                                    ),
                                    alignment: Alignment.center,
                                    child: const Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(Icons.add, size: 12, color: Colors.white70),
                                        SizedBox(width: 3),
                                        Text(
                                          'Track',
                                          style: TextStyle(
                                            color: Colors.white70,
                                            fontSize: 10,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                ],
              ),
              // Playhead
              Positioned.fill(
                left: 100, // Offset by track header width (100)
                child: ClipRect(
                  child: ValueListenableBuilder<double>(
                    valueListenable: widget.controller.playheadNotifier,
                    builder: (context, playheadPos, _) {
                      return RepaintBoundary(
                        child: Stack(
                          children: [
                            TimelinePlayhead(
                              positionInSeconds: playheadPos,
                              pixelsPerSecond: pixelsPerSecond,
                              zoomLevel: widget.controller.zoomLevel,
                              scrollOffset: widget.controller.scrollOffset,
                              onDragUpdate: (newPosition) {
                                widget.controller.setPlayheadPosition(newPosition);
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
              ],
            ),
          );
        },
      );
    }
  }
