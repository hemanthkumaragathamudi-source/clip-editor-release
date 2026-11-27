import 'package:flutter/material.dart';
import '../theme/editor_theme.dart';

/// Dedicated lightweight, non-interactive visual indicator for the active playback clock.
///
/// Visually distinct from [TimelinePlayhead] (the user's editing cursor).
/// Uses [IgnorePointer] so it never intercepts mouse clicks, clip drags, trimming handles,
/// or editing playhead grabs.
class TimelinePlaybackIndicator extends StatelessWidget {
  final double positionInSeconds;
  final double pixelsPerSecond;
  final double zoomLevel;
  final double scrollOffset;
  final Color color;

  const TimelinePlaybackIndicator({
    super.key,
    required this.positionInSeconds,
    required this.pixelsPerSecond,
    required this.zoomLevel,
    required this.scrollOffset,
    this.color = EditorTheme.accent, // CapCut cyan (0xFF35BFCB)
  });

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = pixelsPerSecond * zoomLevel;
    final double leftPosition =
        (positionInSeconds * effectivePixels) - scrollOffset;

    return Positioned(
      left: leftPosition - 4, // Center the 8px beacon over the exact coordinate
      top: 0,
      bottom: 0,
      child: IgnorePointer(
        child: Stack(
          alignment: Alignment.topCenter,
          children: [
            // Luminous vertical line across tracks
            Container(
              width: 2,
              decoration: BoxDecoration(
                color: color,
                boxShadow: [
                  BoxShadow(
                    color: color.withAlpha(140),
                    blurRadius: 4,
                    spreadRadius: 0.5,
                  ),
                ],
              ),
            ),
            // Minimalist top downward beacon on ruler
            CustomPaint(
              size: const Size(8, 8),
              painter: _PlaybackBeaconPainter(color: color),
            ),
          ],
        ),
      ),
    );
  }
}

class _PlaybackBeaconPainter extends CustomPainter {
  final Color color;

  const _PlaybackBeaconPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width / 2, size.height)
      ..close();

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _PlaybackBeaconPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
