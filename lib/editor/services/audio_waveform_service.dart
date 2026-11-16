import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';

typedef ProcessRunner = Future<Process> Function(
  String executable,
  List<String> arguments,
);

/// Service for generating and caching audio waveform peak data from audio and video files.
class AudioWaveformService {
  static final AudioWaveformService _instance = AudioWaveformService._internal();
  factory AudioWaveformService() => _instance;

  AudioWaveformService._internal();

  @visibleForTesting
  AudioWaveformService.withRunner({this.processRunner});

  ProcessRunner? processRunner;

  final Map<String, List<double>> _cache = {};

  /// Returns cached peaks for [key] (file path or asset ID) if available.
  List<double>? getCachedPeaks(String key) => _cache[key];

  /// Manually sets peaks in cache (useful for preloaded project data or testing).
  void setCachedPeaks(String key, List<double> peaks) {
    _cache[key] = peaks;
  }

  /// Clears the peak cache.
  void clearCache() {
    _cache.clear();
  }

  /// Asynchronously extracts normalized waveform peaks (0.0 to 1.0) from [filePath].
  ///
  /// Uses FFmpeg to extract downsampled mono audio samples.
  /// If extraction fails or file is invalid, returns a safe fallback list or empty list.
  Future<List<double>> extractPeaks(
    String filePath, {
    String? assetId,
    int targetSamplesPerSecond = 50,
  }) async {
    final cacheKey = assetId ?? filePath;
    if (_cache.containsKey(cacheKey) && _cache[cacheKey]!.isNotEmpty) {
      return _cache[cacheKey]!;
    }

    if (!File(filePath).existsSync()) {
      return const [];
    }

    try {
      final starter = processRunner ?? Process.start;
      final process = await starter('ffmpeg', [
        '-i',
        filePath,
        '-vn',
        '-ac',
        '1',
        '-filter:a',
        'aresample=$targetSamplesPerSecond',
        '-f',
        's8',
        '-',
      ]);

      final List<int> rawBytes = [];
      final completer = Completer<int>();

      process.stdout.listen(
        (data) => rawBytes.addAll(data),
        onDone: () {},
        onError: (e) {
          if (kDebugMode) debugPrint('FFmpeg stdout error: $e');
        },
      );

      // Drain stderr to prevent pipe blocking
      process.stderr.drain();

      process.exitCode.then((code) {
        completer.complete(code);
      }).catchError((e) {
        completer.complete(-1);
      });

      final exitCode = await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          process.kill();
          return -1;
        },
      );

      if (exitCode == 0 && rawBytes.isNotEmpty) {
        final List<double> peaks = [];
        for (final byte in rawBytes) {
          final int signedVal = byte > 127 ? byte - 256 : byte;
          final double normalized = (signedVal.abs() / 128.0).clamp(0.0, 1.0);
          peaks.add(normalized);
        }

        _cache[cacheKey] = peaks;
        return peaks;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Waveform extraction failed for $filePath: $e');
      }
    }

    // Graceful fallback: generate synthetic gentle peak curve if audio file exists
    // but FFmpeg was unavailable or failed
    final fallbackPeaks = _generateFallbackPeaks();
    _cache[cacheKey] = fallbackPeaks;
    return fallbackPeaks;
  }

  /// Generates a gentle synthetic waveform as a safe fallback when FFmpeg is not available.
  List<double> _generateFallbackPeaks({int count = 100}) {
    final list = <double>[];
    for (int i = 0; i < count; i++) {
      final t = i / count * math.pi * 8;
      final val = (math.sin(t).abs() * 0.6 + 0.2).clamp(0.1, 0.9);
      list.add(val);
    }
    return list;
  }
}
