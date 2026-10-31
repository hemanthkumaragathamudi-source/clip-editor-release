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
  });

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = pixelsPerSecond * zoomLevel;
    final double left = (clip.timelineStartTime * effectivePixels) - scrollOffset;
    final double width = clip.sourceDuration * effectivePixels;

    if (left + width < 0) return const SizedBox.shrink(); // Optimization

    return Positioned(
      left: left,
      width: width,
      top: 4,
      bottom: 4,
      child: GestureDetector(
        onTap: onTap,
        onPanUpdate: (details) {
          final double deltaSeconds = details.delta.dx / effectivePixels;
          onDragMove(deltaSeconds);
        },
        child: Container(
          decoration: BoxDecoration(
            color: Colors.blueAccent.withAlpha(204), // roughly 0.8 opacity
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: isSelected ? Colors.white : Colors.black54,
              width: isSelected ? 2.0 : 1.0,
            ),
          ),
          child: Stack(
            children: [
              Center(
                child: Text(
                  'Clip: ${clip.sourceDuration.toStringAsFixed(1)}s',
                  style: const TextStyle(color: Colors.white, fontSize: 10),
                  overflow: TextOverflow.clip,
                ),
              ),
              // Left trim handle
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: 10,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeLeftRight,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (details) {
                       final double deltaSeconds = details.delta.dx / effectivePixels;
                       onTrimStart(deltaSeconds);
                    },
                    child: Container(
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
              // Right trim handle
              Positioned(
                right: 0,
                top: 0,
                bottom: 0,
                width: 10,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeLeftRight,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (details) {
                       final double deltaSeconds = details.delta.dx / effectivePixels;
                       onTrimEnd(deltaSeconds);
                    },
                    child: Container(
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
            ],
          ),
        ),
      ),
    );
  }
}
