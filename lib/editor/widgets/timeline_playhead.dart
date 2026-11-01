import 'package:flutter/material.dart';

class TimelinePlayhead extends StatelessWidget {
  final double positionInSeconds;
  final double pixelsPerSecond;
  final double zoomLevel;
  final double scrollOffset;
  final ValueChanged<double> onDragUpdate;

  const TimelinePlayhead({
    super.key,
    required this.positionInSeconds,
    required this.pixelsPerSecond,
    required this.zoomLevel,
    required this.scrollOffset,
    required this.onDragUpdate,
  });

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = pixelsPerSecond * zoomLevel;
    final double leftPosition = (positionInSeconds * effectivePixels) - scrollOffset;

    return Positioned(
      left: leftPosition - 7, // Center the 14px handle
      top: 0,
      bottom: 0,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanUpdate: (details) {
          final double deltaSeconds = details.delta.dx / effectivePixels;
          onDragUpdate(positionInSeconds + deltaSeconds);
        },
        child: Stack(
          alignment: Alignment.topCenter,
          children: [
            // The vertical line
            Container(
              width: 2,
              color: Colors.red,
            ),
            // The top handle
            Container(
              width: 14,
              height: 14,
              decoration: const BoxDecoration(
                color: Colors.red,
                shape: BoxShape.circle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
