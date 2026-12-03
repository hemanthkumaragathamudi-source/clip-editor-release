import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../models/project_models.dart';
import '../services/media_probe_service.dart';
import '../services/video_thumbnail_service.dart';
import '../theme/editor_theme.dart';
import 'audio_waveform_painter.dart';
import 'video_filmstrip_widget.dart';

class TimelineClipWidget extends StatefulWidget {
  final TimelineClip clip;
  final String trackType;
  final String? mediaAssetPath;
  final String? mediaAssetId;
  final bool isAssetMissing;
  final double visualOpacity;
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
    this.visualOpacity = 1.0,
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
                final String effectiveType;
                if (widget.trackType == 'audio') {
                  effectiveType = 'audio';
                } else if (widget.trackType == 'caption' ||
                    widget.clip.captionConfig != null) {
                  effectiveType = 'caption';
                } else if (widget.trackType == 'text' ||
                    widget.clip.textConfig != null) {
                  effectiveType = 'text';
                } else {
                  effectiveType = 'video';
                }

                final Color accent = TimelineTheme.trackColor(effectiveType);
                final Color baseColor = widget.isSelected
                    ? Color.lerp(accent, Colors.black, 0.22)!
                    : Color.lerp(accent, Colors.black, 0.42)!;

                final bool showMissingWarning =
                    widget.isAssetMissing &&
                    widget.mediaAssetPath != null &&
                    (effectiveType == 'video' || effectiveType == 'audio');

                final IconData typeIcon = switch (effectiveType) {
                  'audio' => Icons.audiotrack,
                  'caption' => Icons.subtitles,
                  'text' => Icons.title,
                  _ => Icons.videocam,
                };

                final String clipTitle;
                if (widget.clip.textConfig != null) {
                  clipTitle = widget.clip.textConfig!.text;
                } else if (widget.clip.captionConfig != null) {
                  clipTitle = widget.clip.captionConfig!.text;
                } else if (widget.mediaAssetPath != null &&
                    widget.mediaAssetPath!.trim().isNotEmpty) {
                  clipTitle = p.basename(widget.mediaAssetPath!);
                } else {
                  clipTitle =
                      'Clip: ${widget.clip.timelineDuration.toStringAsFixed(2)}s';
                }

                final String durationLabel =
                    widget.clip.playbackSpeed != 1.0
                        ? '${widget.clip.timelineDuration.toStringAsFixed(2)}s · ${widget.clip.playbackSpeed.toStringAsFixed(2)}x'
                        : '${widget.clip.timelineDuration.toStringAsFixed(2)}s';

                final String? assetPath = widget.mediaAssetPath;
                final String? mediaType = (assetPath != null &&
                        assetPath.trim().isNotEmpty)
                    ? MediaProbeService.detectMediaType(assetPath)
                    : null;
                final bool showVideoFilmstrip =
                    widget.trackType == 'video' &&
                    assetPath != null &&
                    assetPath.trim().isNotEmpty &&
                    mediaType != 'image' &&
                    mediaType != 'audio' &&
                    !widget.isAssetMissing;

                return Opacity(
                  opacity: widget.visualOpacity.clamp(0.1, 1.0),
                  child: Container(
                    width: width,
                    decoration: BoxDecoration(
                      color: baseColor,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: widget.isSelected
                            ? Colors.amberAccent
                            : (showMissingWarning
                                ? EditorTheme.warning.withAlpha(200)
                                : Colors.black.withAlpha(165)),
                        width: widget.isSelected ? 2.0 : 1.0,
                      ),
                      boxShadow: widget.isSelected
                          ? [
                              BoxShadow(
                                color: Colors.amberAccent.withAlpha(110),
                                blurRadius: 3,
                                spreadRadius: 0.5,
                              ),
                            ]
                          : null,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: Stack(
                        children: [
                          // Video Filmstrip: Video clips with available source file
                          if (showVideoFilmstrip)
                            Positioned.fill(
                              child: VideoFilmstripWidget(
                                filePath: assetPath,
                                mediaAssetId:
                                    widget.mediaAssetId ?? widget.clip.mediaAssetId,
                                sourceStartTime: widget.clip.sourceStartTime,
                                sourceDuration: widget.clip.sourceDuration,
                                timelineDuration: widget.clip.timelineDuration,
                                pixelsPerSecond: widget.pixelsPerSecond,
                                zoomLevel: widget.zoomLevel,
                                playbackSpeed: widget.clip.playbackSpeed,
                                thumbnailService: widget.thumbnailService,
                              ),
                            )
                          // Audio Waveform or fallback waveform
                          else if (widget.waveformPeaks != null &&
                              widget.waveformPeaks!.isNotEmpty)
                            Positioned.fill(
                              child: CustomPaint(
                                painter: AudioWaveformPainter(
                                  peaks: widget.waveformPeaks!,
                                  sourceStartTime: widget.clip.sourceStartTime,
                                  sourceDuration: widget.clip.sourceDuration,
                                  totalAssetDuration:
                                      widget.assetTotalDuration > 0
                                          ? widget.assetTotalDuration
                                          : widget.clip.sourceDuration,
                                  waveColor: Colors.white.withAlpha(135),
                                ),
                              ),
                            ),
                          // Unified top header bar with type icon, missing badge, filename/text, and duration
                          if (width >= 26)
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: Container(
                                height: 18,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5.0,
                                ),
                                color: const Color(0xB814161A),
                                child: Row(
                                  children: [
                                    Icon(
                                      typeIcon,
                                      size: 11,
                                      color: accent,
                                    ),
                                    if (showMissingWarning && width >= 40) ...[
                                      const SizedBox(width: 3),
                                      Icon(
                                        Icons.warning_amber_rounded,
                                        key: ValueKey(
                                          'clip_missing_badge_${widget.clip.id}',
                                        ),
                                        size: 11,
                                        color: EditorTheme.warning,
                                      ),
                                    ],
                                    if (width >= 52) ...[
                                      const SizedBox(width: 4),
                                      Expanded(
                                        child: Text(
                                          clipTitle,
                                          style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 10,
                                            fontWeight: widget.isSelected
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                    if (width >= 150 &&
                                        clipTitle != durationLabel &&
                                        !clipTitle.startsWith('Clip: ')) ...[
                                      const SizedBox(width: 4),
                                      Flexible(
                                        flex: 0,
                                        child: Text(
                                          durationLabel,
                                          style: const TextStyle(
                                            color: EditorTheme.textSecondary,
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w500,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          // Centered preview line for text/caption clips with sufficient width
                          if ((effectiveType == 'text' ||
                                  effectiveType == 'caption') &&
                              width >= 60)
                            Positioned(
                              top: 20,
                              left: 6,
                              right: 6,
                              bottom: 2,
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  clipTitle,
                                  style: TextStyle(
                                    color: Colors.white.withAlpha(230),
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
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
                    width: 4,
                    decoration: BoxDecoration(
                      color: widget.isSelected
                          ? Colors.amberAccent.withAlpha(220)
                          : Colors.transparent,
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(3),
                        bottomLeft: Radius.circular(3),
                      ),
                    ),
                    child: widget.isSelected
                        ? Center(
                            child: Container(
                              width: 1.5,
                              height: 16,
                              decoration: BoxDecoration(
                                color: const Color(0xFF121417),
                                borderRadius: BorderRadius.circular(1),
                              ),
                            ),
                          )
                        : null,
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
                    width: 4,
                    decoration: BoxDecoration(
                      color: widget.isSelected
                          ? Colors.amberAccent.withAlpha(220)
                          : Colors.transparent,
                      borderRadius: const BorderRadius.only(
                        topRight: Radius.circular(3),
                        bottomRight: Radius.circular(3),
                      ),
                    ),
                    child: widget.isSelected
                        ? Center(
                            child: Container(
                              width: 1.5,
                              height: 16,
                              decoration: BoxDecoration(
                                color: const Color(0xFF121417),
                                borderRadius: BorderRadius.circular(1),
                              ),
                            ),
                          )
                        : null,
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
