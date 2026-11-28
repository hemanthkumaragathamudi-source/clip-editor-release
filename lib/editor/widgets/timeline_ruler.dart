import 'package:flutter/material.dart';

class TimelineRuler extends StatelessWidget {
  final double zoomLevel;
  final double scrollOffset;
  final double pixelsPerSecond;
  final ValueChanged<double>? onSeek;
  final ValueChanged<double>? onScrub;
  final VoidCallback? onScrubStart;
  final VoidCallback? onScrubEnd;

  const TimelineRuler({
    super.key,
    required this.zoomLevel,
    required this.scrollOffset,
    required this.pixelsPerSecond,
    this.onSeek,
    this.onScrub,
    this.onScrubStart,
    this.onScrubEnd,
  });

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = pixelsPerSecond * zoomLevel;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanDown: (details) {
          onScrubStart?.call();
          if (effectivePixels > 0) {
            final double time =
                ((details.localPosition.dx + scrollOffset) / effectivePixels)
                    .clamp(0.0, double.infinity);
            onScrub?.call(time);
          }
        },
        onTapDown: (details) {
          if (effectivePixels > 0) {
            final double time =
                ((details.localPosition.dx + scrollOffset) / effectivePixels)
                    .clamp(0.0, double.infinity);
            onSeek?.call(time);
          }
        },
        onPanStart: (details) {
          if (effectivePixels > 0) {
            onScrubStart?.call();
            final double time =
                ((details.localPosition.dx + scrollOffset) / effectivePixels)
                    .clamp(0.0, double.infinity);
            onScrub?.call(time);
          }
        },
        onPanUpdate: (details) {
          if (effectivePixels > 0) {
            final double time =
                ((details.localPosition.dx + scrollOffset) / effectivePixels)
                    .clamp(0.0, double.infinity);
            onScrub?.call(time);
          }
        },
        onPanEnd: (_) {
          onScrubEnd?.call();
        },
        onPanCancel: () {
          onScrubEnd?.call();
        },
        child: Container(
          height: 30,
          color: Colors.grey[850],
          child: CustomPaint(
            painter: RulerPainter(
              zoomLevel: zoomLevel,
              scrollOffset: scrollOffset,
              pixelsPerSecond: pixelsPerSecond,
            ),
          ),
        ),
      ),
    );
  }
}

class RulerPainter extends CustomPainter {
  final double zoomLevel;
  final double scrollOffset;
  final double pixelsPerSecond;

  RulerPainter({
    required this.zoomLevel,
    required this.scrollOffset,
    required this.pixelsPerSecond,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white54
      ..strokeWidth = 1.0;

    final textStyle = const TextStyle(color: Colors.white70, fontSize: 10);

    final double effectivePixelsPerSecond = pixelsPerSecond * zoomLevel;

    // Determine interval based on zoom to prevent crowding
    double intervalSeconds = 1.0;
    if (effectivePixelsPerSecond < 10) {
      intervalSeconds = 60.0;
    } else if (effectivePixelsPerSecond < 20) {
      intervalSeconds = 30.0;
    } else if (effectivePixelsPerSecond < 50) {
      intervalSeconds = 10.0;
    } else if (effectivePixelsPerSecond < 100) {
      intervalSeconds = 5.0;
    }

    final double pixelsPerInterval = intervalSeconds * effectivePixelsPerSecond;
    final int startInterval = (scrollOffset / pixelsPerInterval).floor();
    final int endInterval = ((scrollOffset + size.width) / pixelsPerInterval)
        .ceil();

    for (int i = startInterval; i <= endInterval; i++) {
      final double time = i * intervalSeconds;
      final double x = (time * effectivePixelsPerSecond) - scrollOffset;

      if (x < 0 || x > size.width) continue;

      // Draw tick mark
      canvas.drawLine(
        Offset(x, size.height - 10),
        Offset(x, size.height),
        paint,
      );

      // Draw timestamp
      final textSpan = TextSpan(text: _formatTime(time), style: textStyle);
      final textPainter = TextPainter(
        text: textSpan,
        textDirection: TextDirection.ltr,
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(x + 2, 2));
    }
  }

  String _formatTime(double seconds) {
    final int totalSeconds = seconds.round();
    final int m = totalSeconds ~/ 60;
    final int s = totalSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  bool shouldRepaint(covariant RulerPainter oldDelegate) {
    return oldDelegate.zoomLevel != zoomLevel ||
        oldDelegate.scrollOffset != scrollOffset ||
        oldDelegate.pixelsPerSecond != pixelsPerSecond;
  }
}
