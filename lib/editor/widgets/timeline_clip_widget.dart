import 'package:flutter/material.dart';
import '../models/project_models.dart';
import '../services/video_thumbnail_service.dart';
import 'audio_waveform_painter.dart';
import 'video_filmstrip_widget.dart';

class TimelineClipWidget extends StatefulWidget {
  final TimelineClip clip;
  final String trackType;
  final String? mediaAssetPath;
  final String? mediaAssetId;
  final bool isAssetMissing;
  final List<double>? waveformPeaks;
  final double assetTotalDuration;
  final double pixelsPerSecond;
  final double zoomLevel;
  final double scrollOffset;
  final bool isSelected;
  final VideoThumbnailService? thumbnailService;
  final VoidCallback onTap;
  final ValueChanged<double> onDragMove;
  final ValueChanged<double> onTrimStart;
  final ValueChanged<double> onTrimEnd;
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;
  final VoidCallback? onTrimStartBegin;
  final VoidCallback? onTrimStartEnd;
  final VoidCallback? onTrimEndBegin;
  final VoidCallback? onTrimEndEnd;
  final VoidCallback? onSplit;
  final VoidCallback? onDuplicate;
  final VoidCallback? onDelete;

  const TimelineClipWidget({
    super.key,
    required this.clip,
    this.trackType = 'video',
    this.mediaAssetPath,
    this.mediaAssetId,
    this.isAssetMissing = false,
    this.waveformPeaks,
    this.assetTotalDuration = 0.0,
    required this.pixelsPerSecond,
    required this.zoomLevel,
    required this.scrollOffset,
    required this.isSelected,
    this.thumbnailService,
    required this.onTap,
    required this.onDragMove,
    required this.onTrimStart,
    required this.onTrimEnd,
    this.onDragStart,
    this.onDragEnd,
    this.onTrimStartBegin,
    this.onTrimStartEnd,
    this.onTrimEndBegin,
    this.onTrimEndEnd,
    this.onSplit,
    this.onDuplicate,
    this.onDelete,
  });

  @override
  State<TimelineClipWidget> createState() => _TimelineClipWidgetState();
}

class _TimelineClipWidgetState extends State<TimelineClipWidget> {
  bool _isTrimmingLeft = false;
  bool _isTrimmingRight = false;
  double _trimDeltaSeconds = 0.0;

  void _showContextMenu(BuildContext context, Offset globalPosition) {
    widget.onTap(); // Select the clip first

    final RenderBox overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox;

    showMenu(
      context: context,
      position: RelativeRect.fromRect(
        globalPosition & const Size(40, 40),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(value: 'split', child: const Text('Split at Playhead')),
        PopupMenuItem(value: 'duplicate', child: const Text('Duplicate')),
        PopupMenuItem(value: 'delete', child: const Text('Delete')),
      ],
    ).then((value) {
      if (value == 'split') widget.onSplit?.call();
      if (value == 'duplicate') widget.onDuplicate?.call();
      if (value == 'delete') widget.onDelete?.call();
    });
  }

  Widget _buildTrimBadge(String label, double timeSeconds, double deltaSeconds) {
    final sign = deltaSeconds >= 0 ? '+' : '-';
    final absDelta = deltaSeconds.abs();
    final safeTime = timeSeconds.clamp(0.0, double.infinity);
    final m = (safeTime.floor() ~/ 60).toString().padLeft(2, '0');
    final s = (safeTime.floor() % 60).toString().padLeft(2, '0');
    final cs = ((safeTime - safeTime.floor()) * 100).floor().clamp(0, 99).toString().padLeft(2, '0');
    final deltaStr = absDelta.toStringAsFixed(2);
    final text = '$label: $m:$s.$cs ($sign${deltaStr}s)';

    return IgnorePointer(
      child: Container(
        key: const ValueKey('trim_delta_badge'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: const Color(0xEE1A1B26),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: const Color(0xFF00E5FF), width: 1.0),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 4,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10,
            fontWeight: FontWeight.bold,
            fontFamily: 'monospace',
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = widget.pixelsPerSecond * widget.zoomLevel;
    final double left =
        (widget.clip.timelineStartTime * effectivePixels) - widget.scrollOffset;
    final double width = (widget.clip.timelineDuration * effectivePixels).clamp(
      0.0,
      double.infinity,
    );

    if (left + width < 0) return const SizedBox.shrink();

    return Positioned(
      left: left,
      width: width,
      top: 4,
      bottom: 4,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Base clip rendering and dragging
          GestureDetector(
            onTap: widget.onTap,
            onSecondaryTapDown: (details) {
              _showContextMenu(context, details.globalPosition);
            },
            onHorizontalDragStart: (_) => widget.onDragStart?.call(),
            onHorizontalDragUpdate: (details) {
              final double deltaSeconds = details.delta.dx / effectivePixels;
              widget.onDragMove(deltaSeconds);
            },
            onHorizontalDragEnd: (_) => widget.onDragEnd?.call(),
            onHorizontalDragCancel: () => widget.onDragEnd?.call(),
            child: Builder(
              builder: (context) {
                Color baseColor;
                if (widget.trackType == 'audio') {
                  baseColor = widget.isSelected ? Colors.teal.shade600 : Colors.teal.shade800;
                } else if (widget.trackType == 'caption' || widget.clip.captionConfig != null) {
                  baseColor = widget.isSelected ? Colors.deepPurple.shade500 : Colors.deepPurple.shade700;
                } else if (widget.trackType == 'text' || widget.clip.textConfig != null) {
                  baseColor = widget.isSelected ? Colors.orange.shade700 : Colors.deepOrange.shade800;
                } else {
                  baseColor = widget.isSelected
                      ? Colors.blue.withAlpha(255)
                      : Colors.blueAccent.withAlpha(204);
                }

                return Container(
                  width: width,
                  decoration: BoxDecoration(
                    color: baseColor,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: widget.isSelected ? Colors.amberAccent : Colors.black54,
                      width: widget.isSelected ? 2.5 : 1.0,
                    ),
                    boxShadow: widget.isSelected
                        ? [
                            BoxShadow(
                              color: Colors.amberAccent.withAlpha(160),
                              blurRadius: 6,
                              spreadRadius: 1.5,
                            ),
                          ]
                        : null,
                  ),
                  child: Stack(
                    children: [
                      // Video Filmstrip: Video clips with available source file
                      if (widget.trackType == 'video' &&
                          widget.mediaAssetPath != null &&
                          !widget.isAssetMissing)
                        Positioned.fill(
                          child: VideoFilmstripWidget(
                            filePath: widget.mediaAssetPath!,
                            mediaAssetId: widget.mediaAssetId ?? widget.clip.mediaAssetId,
                            sourceStartTime: widget.clip.sourceStartTime,
                            sourceDuration: widget.clip.sourceDuration,
                            timelineDuration: widget.clip.timelineDuration,
                            pixelsPerSecond: widget.pixelsPerSecond,
                            zoomLevel: widget.zoomLevel,
                            playbackSpeed: widget.clip.playbackSpeed,
                            thumbnailService: widget.thumbnailService,
                          ),
                        )
                      // Audio Waveform: Audio clips with peaks
                      else if (widget.trackType == 'audio' &&
                          widget.waveformPeaks != null &&
                          widget.waveformPeaks!.isNotEmpty)
                        Positioned.fill(
                          child: CustomPaint(
                            painter: AudioWaveformPainter(
                              peaks: widget.waveformPeaks!,
                              sourceStartTime: widget.clip.sourceStartTime,
                              sourceDuration: widget.clip.sourceDuration,
                              totalAssetDuration: widget.assetTotalDuration > 0
                                  ? widget.assetTotalDuration
                                  : widget.clip.sourceDuration,
                              waveColor: Colors.white.withAlpha(120),
                            ),
                          ),
                        )
                      // Waveform fallback if peaks exist on other tracks
                      else if (widget.waveformPeaks != null &&
                          widget.waveformPeaks!.isNotEmpty)
                        Positioned.fill(
                          child: CustomPaint(
                            painter: AudioWaveformPainter(
                              peaks: widget.waveformPeaks!,
                              sourceStartTime: widget.clip.sourceStartTime,
                              sourceDuration: widget.clip.sourceDuration,
                              totalAssetDuration: widget.assetTotalDuration > 0
                                  ? widget.assetTotalDuration
                                  : widget.clip.sourceDuration,
                              waveColor: Colors.white.withAlpha(120),
                            ),
                          ),
                        ),
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4.0),
                          child: Text(
                            widget.clip.textConfig != null
                                ? 'Text: "${widget.clip.textConfig!.text}" (${widget.clip.timelineDuration.toStringAsFixed(2)}s)'
                                : (widget.clip.captionConfig != null
                                    ? 'CC: "${widget.clip.captionConfig!.text}" (${widget.clip.timelineDuration.toStringAsFixed(2)}s)'
                                    : (widget.clip.playbackSpeed != 1.0
                                        ? 'Clip: ${widget.clip.timelineDuration.toStringAsFixed(2)}s (${widget.clip.playbackSpeed.toStringAsFixed(2)}x)'
                                        : 'Clip: ${widget.clip.timelineDuration.toStringAsFixed(2)}s')),
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: widget.isSelected ? FontWeight.bold : FontWeight.normal,
                              shadows: const [
                                Shadow(
                                  color: Colors.black87,
                                  blurRadius: 2,
                                  offset: Offset(0, 1),
                                ),
                              ],
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          // Left trim handle
          Positioned(
            left: -10,
            top: 0,
            bottom: 0,
            width: 30,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeLeftRight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTap,
                onHorizontalDragStart: (_) {
                  setState(() {
                    _isTrimmingLeft = true;
                    _isTrimmingRight = false;
                    _trimDeltaSeconds = 0.0;
                  });
                  widget.onTrimStartBegin?.call();
                },
                onHorizontalDragUpdate: (details) {
                  final double deltaSeconds =
                      details.delta.dx / effectivePixels;
                  setState(() {
                    _trimDeltaSeconds += deltaSeconds;
                  });
                  widget.onTrimStart(deltaSeconds);
                },
                onHorizontalDragEnd: (_) {
                  setState(() {
                    _isTrimmingLeft = false;
                    _trimDeltaSeconds = 0.0;
                  });
                  widget.onTrimStartEnd?.call();
                },
                onHorizontalDragCancel: () {
                  setState(() {
                    _isTrimmingLeft = false;
                    _trimDeltaSeconds = 0.0;
                  });
                  widget.onTrimStartEnd?.call();
                },
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(left: 10),
                    width: 10,
                    decoration: BoxDecoration(
                      color: widget.isSelected ? Colors.white70 : Colors.transparent,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(4),
                        bottomLeft: Radius.circular(4),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Right trim handle
          Positioned(
            right: -10,
            top: 0,
            bottom: 0,
            width: 30,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeLeftRight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTap,
                onHorizontalDragStart: (_) {
                  setState(() {
                    _isTrimmingRight = true;
                    _isTrimmingLeft = false;
                    _trimDeltaSeconds = 0.0;
                  });
                  widget.onTrimEndBegin?.call();
                },
                onHorizontalDragUpdate: (details) {
                  final double deltaSeconds =
                      details.delta.dx / effectivePixels;
                  setState(() {
                    _trimDeltaSeconds += deltaSeconds;
                  });
                  widget.onTrimEnd(deltaSeconds);
                },
                onHorizontalDragEnd: (_) {
                  setState(() {
                    _isTrimmingRight = false;
                    _trimDeltaSeconds = 0.0;
                  });
                  widget.onTrimEndEnd?.call();
                },
                onHorizontalDragCancel: () {
                  setState(() {
                    _isTrimmingRight = false;
                    _trimDeltaSeconds = 0.0;
                  });
                  widget.onTrimEndEnd?.call();
                },
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    margin: const EdgeInsets.only(right: 10),
                    width: 10,
                    decoration: BoxDecoration(
                      color: widget.isSelected ? Colors.white70 : Colors.transparent,
                      borderRadius: const BorderRadius.only(
                        topRight: Radius.circular(4),
                        bottomRight: Radius.circular(4),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Trim delta badge during active trim
          if (_isTrimmingLeft)
            Positioned(
              top: -26,
              left: 0,
              child: _buildTrimBadge(
                'In',
                widget.clip.timelineStartTime,
                _trimDeltaSeconds,
              ),
            ),
          if (_isTrimmingRight)
            Positioned(
              top: -26,
              right: 0,
              child: _buildTrimBadge(
                'Out',
                widget.clip.timelineStartTime + widget.clip.timelineDuration,
                _trimDeltaSeconds,
              ),
            ),
        ],
      ),
    );
  }
}
