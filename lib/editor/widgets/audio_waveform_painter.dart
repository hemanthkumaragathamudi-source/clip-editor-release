import 'dart:math' as math;
import 'package:flutter/material.dart';

/// CustomPainter that renders a zoom-dependent, clipped audio waveform.
class AudioWaveformPainter extends CustomPainter {
  final List<double> peaks;
  final double sourceStartTime;
  final double sourceDuration;
  final double totalAssetDuration;
  final Color waveColor;
  final double barWidth;
  final double barSpacing;

  const AudioWaveformPainter({
    required this.peaks,
    required this.sourceStartTime,
    required this.sourceDuration,
    this.totalAssetDuration = 0.0,
    this.waveColor = const Color(0x99FFFFFF),
    this.barWidth = 2.0,
    this.barSpacing = 1.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty || size.width <= 0 || size.height <= 0) return;

    final paint = Paint()
      ..color = waveColor
      ..strokeWidth = barWidth
      ..strokeCap = StrokeCap.round;

    final double effectiveDuration = totalAssetDuration > 0
        ? totalAssetDuration
        : (sourceStartTime + sourceDuration > 0
            ? sourceStartTime + sourceDuration
            : 1.0);

    final double startFraction = (sourceStartTime / effectiveDuration).clamp(0.0, 1.0);
    final double durationFraction = (sourceDuration / effectiveDuration).clamp(0.0, 1.0);
    final double endFraction = (startFraction + durationFraction).clamp(0.0, 1.0);

    final int startIndex = (startFraction * peaks.length).floor().clamp(0, peaks.length - 1);
    final int endIndex = (endFraction * peaks.length).ceil().clamp(startIndex + 1, peaks.length);
    final int sliceLength = endIndex - startIndex;

    if (sliceLength <= 0) return;

    final double step = barWidth + barSpacing;
    final int barCount = (size.width / step).floor();
    if (barCount <= 0) return;

    final double centerY = size.height / 2.0;
    final double maxHalfHeight = (size.height / 2.0) * 0.85;

    for (int i = 0; i < barCount; i++) {
      final double progress = i / barCount;
      final int peakIdx = (startIndex + (progress * sliceLength).floor()).clamp(
        startIndex,
        endIndex - 1,
      );

      final double peakVal = peaks[peakIdx].clamp(0.05, 1.0);
      final double barHeight = math.max(2.0, peakVal * maxHalfHeight);

      final double x = (i * step) + (barWidth / 2.0);
      canvas.drawLine(
        Offset(x, centerY - barHeight),
        Offset(x, centerY + barHeight),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant AudioWaveformPainter oldDelegate) {
    return oldDelegate.peaks != peaks ||
        oldDelegate.sourceStartTime != sourceStartTime ||
        oldDelegate.sourceDuration != sourceDuration ||
        oldDelegate.totalAssetDuration != totalAssetDuration ||
        oldDelegate.waveColor != waveColor;
  }
}
