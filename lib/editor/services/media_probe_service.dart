import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../services/media_tool_resolver.dart';

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Isolated metadata and duration probing service for media files.
///
/// CRITICAL: This service operates independently of any live playback player
/// or video surface. It guarantees that probing imported audio or video files
/// will NEVER touch or disrupt the active preview monitor player.
class MediaProbeService {
  static final MediaProbeService _instance = MediaProbeService._internal();
  factory MediaProbeService() => _instance;

  MediaProbeService._internal();

  @visibleForTesting
  MediaProbeService.withRunner({this.processRunner});

  ProcessRunner? processRunner;

  static const List<String> videoExtensions = [
    'mp4',
    'mkv',
    'mov',
    'avi',
    'webm',
    'm4v',
    'wmv',
    'flv',
  ];

  static const List<String> audioExtensions = [
    'mp3',
    'wav',
    'aac',
    'm4a',
    'flac',
    'ogg',
    'wma',
    'aiff',
  ];

  static const List<String> imageExtensions = [
    'png',
    'jpg',
    'jpeg',
    'webp',
    'bmp',
    'gif',
  ];

  /// Classifies file path into 'video', 'audio', 'image', or null if unsupported.
  static String? detectMediaType(String filePath) {
    final ext = p.extension(filePath).toLowerCase().replaceAll('.', '');
    if (videoExtensions.contains(ext)) return 'video';
    if (audioExtensions.contains(ext)) return 'audio';
    if (imageExtensions.contains(ext)) return 'image';
    return null;
  }

  /// Probes the duration of [filePath] in seconds without using any MediaPlayerService.
  ///
  /// For images, returns default [defaultImageDuration] (5.0s).
  /// For video/audio, attempts extraction via FFprobe, then FFmpeg stderr fallback.
  /// If tools are unavailable, returns [defaultMediaDuration] (10.0s).
  Future<double> probeDuration(
    String filePath, {
    double defaultImageDuration = 5.0,
    double defaultMediaDuration = 10.0,
  }) async {
    final mediaType = detectMediaType(filePath);
    if (mediaType == 'image') {
      return defaultImageDuration;
    }

    final file = File(filePath);
    if (!file.existsSync()) {
      return defaultMediaDuration;
    }

    final runner = processRunner ?? Process.run;
    final ffprobeExe = processRunner != null
        ? 'ffprobe'
        : MediaToolResolver.resolve('ffprobe');
    final ffmpegExe = processRunner != null
        ? 'ffmpeg'
        : MediaToolResolver.resolve('ffmpeg');

    // 1. Try ffprobe (fastest, cleanest format=duration output)
    try {
      final probeResult = await runner(ffprobeExe, [
        '-v',
        'error',
        '-show_entries',
        'format=duration',
        '-of',
        'default=noprint_wrappers=1:nokey=1',
        filePath,
      ]).timeout(const Duration(seconds: 4));

      if (probeResult.exitCode == 0) {
        final outStr = probeResult.stdout.toString().trim();
        final parsed = double.tryParse(outStr);
        if (parsed != null && parsed > 0.0) {
          return parsed;
        }
      }
    } catch (_) {
      // ffprobe not installed or timed out
    }

    // 2. Try ffmpeg header parsing fallback
    try {
      final ffmpegResult = await runner(ffmpegExe, [
        '-i',
        filePath,
      ]).timeout(const Duration(seconds: 4));

      // ffmpeg prints metadata to stderr even on non-zero exit when no output file is given
      final stderrText = ffmpegResult.stderr.toString();
      final parsed = _parseDurationFromFfmpegOutput(stderrText);
      if (parsed != null && parsed > 0.0) {
        return parsed;
      }
    } catch (_) {
      // ffmpeg not installed or timed out
    }

    return defaultMediaDuration;
  }

  /// Parses "Duration: 00:01:23.45" from FFmpeg output string.
  double? _parseDurationFromFfmpegOutput(String text) {
    final match = RegExp(r'Duration:\s*(\d+):(\d+):(\d+\.?\d*)').firstMatch(text);
    if (match != null) {
      final hours = int.tryParse(match.group(1) ?? '0') ?? 0;
      final minutes = int.tryParse(match.group(2) ?? '0') ?? 0;
      final seconds = double.tryParse(match.group(3) ?? '0') ?? 0.0;
      return (hours * 3600.0) + (minutes * 60.0) + seconds;
    }
    return null;
  }

  /// Formats duration in seconds to standard timecode string (e.g. "00:15" or "01:23:45").
  static String formatDuration(double seconds) {
    if (seconds < 0) seconds = 0;
    final totalSec = seconds.toInt();
    final h = totalSec ~/ 3600;
    final m = (totalSec % 3600) ~/ 60;
    final s = totalSec % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
