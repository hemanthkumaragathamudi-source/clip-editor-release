import 'package:flutter/material.dart';
import '../models/project_models.dart';

class TimelineClipWidget extends StatelessWidget {
  final TimelineClip clip;
  final double pixelsPerSecond;
  final double zoomLevel;
  final double scrollOffset;
  final bool isSelected;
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
    required this.pixelsPerSecond,
    required this.zoomLevel,
    required this.scrollOffset,
    required this.isSelected,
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

  void _showContextMenu(BuildContext context, Offset globalPosition) {
    onTap(); // Select the clip first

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
      if (value == 'split') onSplit?.call();
      if (value == 'duplicate') onDuplicate?.call();
      if (value == 'delete') onDelete?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = pixelsPerSecond * zoomLevel;
    final double left =
        (clip.timelineStartTime * effectivePixels) - scrollOffset;
    final double width = (clip.sourceDuration * effectivePixels).clamp(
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
            onTap: onTap,
            onSecondaryTapDown: (details) {
              _showContextMenu(context, details.globalPosition);
            },
            onHorizontalDragStart: (_) => onDragStart?.call(),
            onHorizontalDragUpdate: (details) {
              final double deltaSeconds = details.delta.dx / effectivePixels;
              onDragMove(deltaSeconds);
            },
            onHorizontalDragEnd: (_) => onDragEnd?.call(),
            onHorizontalDragCancel: () => onDragEnd?.call(),
            child: Container(
              width: width,
              decoration: BoxDecoration(
                color: isSelected
                    ? Colors.blue.withAlpha(255)
                    : Colors.blueAccent.withAlpha(204),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: isSelected ? Colors.yellow : Colors.black54,
                  width: isSelected ? 2.5 : 1.0,
                ),
              ),
              child: Center(
                child: Text(
                  'Clip: ${clip.sourceDuration.toStringAsFixed(1)}s',
                  style: const TextStyle(color: Colors.white, fontSize: 10),
                  overflow: TextOverflow.clip,
                ),
              ),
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
                onTap: onTap,
                onHorizontalDragStart: (_) => onTrimStartBegin?.call(),
                onHorizontalDragUpdate: (details) {
                  final double deltaSeconds =
                      details.delta.dx / effectivePixels;
                  onTrimStart(deltaSeconds);
                },
                onHorizontalDragEnd: (_) => onTrimStartEnd?.call(),
                onHorizontalDragCancel: () => onTrimStartEnd?.call(),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(left: 10),
                    width: 10,
                    decoration: BoxDecoration(
                      color: isSelected ? Colors.white70 : Colors.transparent,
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
                onTap: onTap,
                onHorizontalDragStart: (_) => onTrimEndBegin?.call(),
                onHorizontalDragUpdate: (details) {
                  final double deltaSeconds =
                      details.delta.dx / effectivePixels;
                  onTrimEnd(deltaSeconds);
                },
                onHorizontalDragEnd: (_) => onTrimEndEnd?.call(),
                onHorizontalDragCancel: () => onTrimEndEnd?.call(),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Container(
                    margin: const EdgeInsets.only(right: 10),
                    width: 10,
                    decoration: BoxDecoration(
                      color: isSelected ? Colors.white70 : Colors.transparent,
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
        ],
      ),
    );
  }
}
