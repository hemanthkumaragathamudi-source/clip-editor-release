import 'package:flutter/material.dart';
import '../theme/editor_theme.dart';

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
          height: TimelineTheme.rulerHeight,
          decoration: const BoxDecoration(
            color: EditorTheme.panelSurface,
            border: Border(
              bottom: BorderSide(color: EditorTheme.border, width: 1.0),
            ),
          ),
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

  /// Resolves the major interval (in seconds) and minor subdivisions for the current scale.
  static ({double majorSeconds, int minorSubdivisions}) resolveTickIntervals(
    double effectivePixelsPerSecond,
  ) {
    if (effectivePixelsPerSecond < 10) {
      return (majorSeconds: 60.0, minorSubdivisions: 4);
    }
    if (effectivePixelsPerSecond < 20) {
      return (majorSeconds: 30.0, minorSubdivisions: 3);
    }
    if (effectivePixelsPerSecond < 50) {
      return (majorSeconds: 10.0, minorSubdivisions: 5);
    }
    if (effectivePixelsPerSecond < 100) {
      return (majorSeconds: 5.0, minorSubdivisions: 5);
    }
    if (effectivePixelsPerSecond < 180) {
      return (majorSeconds: 1.0, minorSubdivisions: 5);
    }
    return (majorSeconds: 0.5, minorSubdivisions: 5);
  }

  /// Formats a ruler timestamp cleanly, including tenths of a second when zoomed in.
  static String formatTimestamp(
    double seconds, {
    required bool showSubSeconds,
  }) {
    final double clamped = seconds < 0 ? 0.0 : seconds;
    if (showSubSeconds) {
      final int totalTenths = (clamped * 10).round();
      final int wholeSeconds = totalTenths ~/ 10;
      final int tenths = totalTenths % 10;
      final int m = wholeSeconds ~/ 60;
      final int s = wholeSeconds % 60;
      return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.$tenths';
    }
    final int totalSeconds = clamped.round();
    final int m = totalSeconds ~/ 60;
    final int s = totalSeconds % 60;
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  @override
  void paint(Canvas canvas, Size size) {
    final majorPaint = Paint()
      ..color = EditorTheme.textMuted
      ..strokeWidth = 1.0;
    final minorPaint = Paint()
      ..color = EditorTheme.borderLight
      ..strokeWidth = 1.0;

    const textStyle = TextStyle(
      color: EditorTheme.textSecondary,
      fontSize: 10,
      fontWeight: FontWeight.w500,
    );

    final double effectivePixelsPerSecond = pixelsPerSecond * zoomLevel;
    if (effectivePixelsPerSecond <= 0 || size.width <= 0) return;

    final intervals = resolveTickIntervals(effectivePixelsPerSecond);
    final double intervalSeconds = intervals.majorSeconds;
    final int minorSubdivisions = intervals.minorSubdivisions;
    final double minorSeconds = intervalSeconds / minorSubdivisions;
    final bool showSubSeconds = intervalSeconds < 1.0;

    final double pixelsPerInterval = intervalSeconds * effectivePixelsPerSecond;
    final int startInterval =
        ((scrollOffset / pixelsPerInterval).floor() - 1).clamp(0, 1000000);
    final int endInterval = ((scrollOffset + size.width) / pixelsPerInterval)
        .ceil();

    double lastLabelRightX = -double.infinity;

    for (int i = startInterval; i <= endInterval; i++) {
      final double majorTime = i * intervalSeconds;
      final double majorX =
          (majorTime * effectivePixelsPerSecond) - scrollOffset;

      if (majorX >= 0 && majorX <= size.width) {
        canvas.drawLine(
          Offset(majorX, size.height - 10),
          Offset(majorX, size.height),
          majorPaint,
        );

        final textSpan = TextSpan(
          text: formatTimestamp(majorTime, showSubSeconds: showSubSeconds),
          style: textStyle,
        );
        final textPainter = TextPainter(
          text: textSpan,
          textDirection: TextDirection.ltr,
        )..layout();

        if (majorX + 3 >= lastLabelRightX + 6 &&
            majorX + 3 + textPainter.width <= size.width) {
          textPainter.paint(canvas, Offset(majorX + 3, 2));
          lastLabelRightX = majorX + 3 + textPainter.width;
        }
      }

      // Draw minor subdivision ticks between major intervals
      for (int m = 1; m < minorSubdivisions; m++) {
        final double minorTime = majorTime + (m * minorSeconds);
        final double minorX =
            (minorTime * effectivePixelsPerSecond) - scrollOffset;
        if (minorX >= 0 && minorX <= size.width) {
          canvas.drawLine(
            Offset(minorX, size.height - 5),
            Offset(minorX, size.height),
            minorPaint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant RulerPainter oldDelegate) {
    return oldDelegate.zoomLevel != zoomLevel ||
        oldDelegate.scrollOffset != scrollOffset ||
        oldDelegate.pixelsPerSecond != pixelsPerSecond;
  }
}
