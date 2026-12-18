import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../services/media_tool_resolver.dart';

typedef ProcessRunner = Future<Process> Function(
  String executable,
  List<String> arguments,
);

class _ExtractionTask {
  final Future<String?> Function() run;
  final Completer<String?> completer;

  _ExtractionTask({
    required this.run,
    required this.completer,
  });
}

/// Service for generating, caching, and serving video thumbnail frames.
///
/// Designed specifically for the timeline video clip area (default height 52px).
/// Features:
/// - Asynchronous, non-blocking execution via external FFmpeg process.
/// - Two-tier caching: In-memory path cache + persistent disk cache.
/// - Stable timestamp quantization and source signature validation to avoid stale caches.
/// - Concurrency limiter ensuring FFmpeg does not overload CPU/disk.
/// - In-flight request deduplication for identical frames.
/// - Graceful degradation when media is missing or FFmpeg is unavailable.
class VideoThumbnailService {
  static final VideoThumbnailService _instance =
      VideoThumbnailService._internal();

  factory VideoThumbnailService() => _instance;

  static const int defaultMaxMemoryCacheEntries = 500;

  VideoThumbnailService._internal({
    Directory? customCacheDir,
  })  : cacheDir = customCacheDir ?? _defaultCacheDir(),
        processRunner = null,
        maxConcurrent = 2,
        maxMemoryCacheEntries = defaultMaxMemoryCacheEntries,
        ffmpegExecutable = MediaToolResolver.resolve('ffmpeg');

  @visibleForTesting
  VideoThumbnailService.custom({
    Directory? customCacheDir,
    this.processRunner,
    this.maxConcurrent = 2,
    this.maxMemoryCacheEntries = defaultMaxMemoryCacheEntries,
    this.ffmpegExecutable = 'ffmpeg',
  }) : cacheDir = customCacheDir ?? _defaultCacheDir();

  final Directory cacheDir;
  ProcessRunner? processRunner;
  final int maxConcurrent;
  final int maxMemoryCacheEntries;
  final String ffmpegExecutable;

  final Map<String, String> _memoryCache = {};
  final Map<String, Future<String?>> _inFlight = {};
  final Map<String, int> _inFlightAssetCounts = {};
  final List<_ExtractionTask> _queue = [];
  int _activeExtractions = 0;

  static Directory _defaultCacheDir() {
    return Directory(
      p.join(Directory.systemTemp.path, 'clip_editor_cache', 'thumbnails'),
    );
  }

  // --- Diagnostic & Testing Getters ---
  int get activeExtractionCount => _activeExtractions;
  int get inFlightCount => _inFlight.length;
  int get queueCount => _queue.length;
  int get memoryCacheCount => _memoryCache.length;

  /// Quantizes [seconds] into an integer millisecond timestamp based on [intervalMs].
  ///
  /// For example, with [intervalMs] = 500:
  /// - 0.2s -> 0ms
  /// - 0.4s -> 500ms
  /// - 2.34s -> 2500ms
  static int quantizeTimestampMs(double seconds, {int intervalMs = 500}) {
    if (seconds < 0) seconds = 0;
    final totalMs = (seconds * 1000).round();
    if (intervalMs <= 0) return totalMs;
    return ((totalMs + (intervalMs / 2)) ~/ intervalMs) * intervalMs;
  }

  /// Generates a stable signature for [file] using its size and modification timestamp.
  ///
  /// This prevents stale cache hits if a media file is edited or re-encoded.
  static String getSourceSignature(File file) {
    try {
      final stat = file.statSync();
      return '${stat.size}_${stat.modified.millisecondsSinceEpoch}';
    } catch (_) {
      return 'unknown_signature';
    }
  }

  /// Builds a deterministic cache key.
  static String buildCacheKey({
    required String assetId,
    required String sourceSignature,
    required int quantizedMs,
    int thumbnailHeight = 52,
  }) {
    return '${assetId}_${sourceSignature}_${quantizedMs}ms_h$thumbnailHeight';
  }

  void _writeMemoryCache(String cacheKey, String path) {
    if (maxMemoryCacheEntries <= 0) return;
    _memoryCache.remove(cacheKey);
    while (_memoryCache.length >= maxMemoryCacheEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
    _memoryCache[cacheKey] = path;
  }

  /// Checks if a thumbnail path is already in the in-memory cache and valid.
  String? getCachedThumbnailPath(String cacheKey) {
    final path = _memoryCache[cacheKey];
    if (path != null && File(path).existsSync()) {
      // Refresh LRU recency
      _memoryCache.remove(cacheKey);
      _memoryCache[cacheKey] = path;
      return path;
    }
    if (path != null) {
      _memoryCache.remove(cacheKey);
    }
    return null;
  }

  /// Retrieves or extracts a thumbnail frame for [filePath] at [sourceTimeSeconds].
  ///
  /// Returns the absolute file path to the extracted JPEG image, or `null` if extraction failed.
  Future<String?> getThumbnail({
    required String filePath,
    required String assetId,
    required double sourceTimeSeconds,
    int quantizationIntervalMs = 500,
    int thumbnailHeight = 52,
    Duration timeout = const Duration(seconds: 5),
    String? explicitSignature,
  }) async {
    final file = File(filePath);
    if (!file.existsSync()) {
      return null;
    }

    final signature = explicitSignature ?? getSourceSignature(file);
    final quantizedMs = quantizeTimestampMs(
      sourceTimeSeconds,
      intervalMs: quantizationIntervalMs,
    );

    final cacheKey = buildCacheKey(
      assetId: assetId,
      sourceSignature: signature,
      quantizedMs: quantizedMs,
      thumbnailHeight: thumbnailHeight,
    );

    // 1. Check in-memory cache
    final memHit = getCachedThumbnailPath(cacheKey);
    if (memHit != null) {
      return memHit;
    }

    // 2. Check disk cache
    final targetDir = Directory(
      p.join(cacheDir.path, _sanitizeFileName(assetId), signature),
    );
    final targetPath = p.join(
      targetDir.path,
      'frame_${quantizedMs.toString().padLeft(8, '0')}ms.jpg',
    );
    final targetFile = File(targetPath);

    if (targetFile.existsSync() && targetFile.lengthSync() > 0) {
      _writeMemoryCache(cacheKey, targetPath);
      return targetPath;
    }

    // 3. Deduplicate in-flight requests for the exact same frame
    if (_inFlight.containsKey(cacheKey)) {
      return _inFlight[cacheKey]!;
    }

    // 4. Schedule extraction task through bounded concurrency queue
    _inFlightAssetCounts[assetId] = (_inFlightAssetCounts[assetId] ?? 0) + 1;
    final future = _scheduleExtraction(
      file: file,
      targetDir: targetDir,
      targetPath: targetPath,
      quantizedMs: quantizedMs,
      thumbnailHeight: thumbnailHeight,
      timeout: timeout,
    );

    _inFlight[cacheKey] = future;

    try {
      final result = await future;
      if (result != null) {
        _writeMemoryCache(cacheKey, result);
      }
      return result;
    } finally {
      _inFlight.remove(cacheKey);
      final remaining = (_inFlightAssetCounts[assetId] ?? 1) - 1;
      if (remaining <= 0) {
        _inFlightAssetCounts.remove(assetId);
      } else {
        _inFlightAssetCounts[assetId] = remaining;
      }
    }
  }

  Future<String?> _scheduleExtraction({
    required File file,
    required Directory targetDir,
    required String targetPath,
    required int quantizedMs,
    required int thumbnailHeight,
    required Duration timeout,
  }) {
    final completer = Completer<String?>();

    _queue.add(
      _ExtractionTask(
        run: () => _executeExtractionProcess(
          file: file,
          targetDir: targetDir,
          targetPath: targetPath,
          quantizedMs: quantizedMs,
          thumbnailHeight: thumbnailHeight,
          timeout: timeout,
        ),
        completer: completer,
      ),
    );

    _processQueue();

    return completer.future;
  }

  void _processQueue() {
    while (_activeExtractions < maxConcurrent && _queue.isNotEmpty) {
      final task = _queue.removeAt(0);
      _activeExtractions++;

      task.run().then((result) {
        task.completer.complete(result);
      }).catchError((e) {
        task.completer.complete(null);
      }).whenComplete(() {
        _activeExtractions--;
        _processQueue();
      });
    }
  }

  Future<String?> _executeExtractionProcess({
    required File file,
    required Directory targetDir,
    required String targetPath,
    required int quantizedMs,
    required int thumbnailHeight,
    required Duration timeout,
  }) async {
    try {
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }

      final seekSeconds = (quantizedMs / 1000.0).toStringAsFixed(3);
      final args = [
        '-ss',
        seekSeconds,
        '-i',
        file.path,
        '-vframes',
        '1',
        '-vf',
        'scale=-1:$thumbnailHeight',
        '-q:v',
        '3',
        '-y',
        targetPath,
      ];

      final starter = processRunner ?? Process.start;
      final process = await starter(ffmpegExecutable, args);

      // Drain standard streams to prevent pipe deadlock
      process.stdout.drain();
      process.stderr.drain();

      final exitCode = await process.exitCode.timeout(
        timeout,
        onTimeout: () {
          try {
            process.kill();
          } catch (_) {}
          return -1;
        },
      );

      final resultFile = File(targetPath);
      if (exitCode == 0 && resultFile.existsSync() && resultFile.lengthSync() > 0) {
        return targetPath;
      } else {
        // Clean up partial or empty output
        if (await resultFile.exists()) {
          try {
            await resultFile.delete();
          } catch (_) {}
        }
        return null;
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[VideoThumbnailService] Extraction failed: $e');
      }
      return null;
    }
  }

  /// Clears only the transient in-memory cache.
  ///
  /// Retains all extracted files on disk.
  void clearMemoryCache() {
    _memoryCache.clear();
  }

  /// Clears cached thumbnails on disk and in memory for a specific [assetId].
  Future<void> clearCacheForAsset(String assetId) async {
    _memoryCache.removeWhere(
      (key, _) => key.startsWith('${assetId}_'),
    );

    final assetDir = Directory(
      p.join(cacheDir.path, _sanitizeFileName(assetId)),
    );
    if (await assetDir.exists()) {
      try {
        await assetDir.delete(recursive: true);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[VideoThumbnailService] Error clearing asset cache: $e');
        }
      }
    }
  }

  /// Prunes unused in-memory and disk thumbnail caches for assets no longer in
  /// [retainedAssetIds], safely skipping any asset with an active extraction.
  Future<void> pruneCache({Set<String> retainedAssetIds = const {}}) async {
    bool isRetainedKey(String key) {
      for (final id in retainedAssetIds) {
        if (key.startsWith('${id}_')) return true;
      }
      for (final id in _inFlightAssetCounts.keys) {
        if (key.startsWith('${id}_')) return true;
      }
      return false;
    }

    _memoryCache.removeWhere((key, _) => !isRetainedKey(key));

    if (!await cacheDir.exists()) return;
    final retainedFolders = <String>{
      for (final id in retainedAssetIds) _sanitizeFileName(id),
      for (final id in _inFlightAssetCounts.keys) _sanitizeFileName(id),
    };

    try {
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is Directory) {
          final folderName = p.basename(entity.path);
          if (!retainedFolders.contains(folderName)) {
            try {
              await entity.delete(recursive: true);
            } catch (e) {
              if (kDebugMode) {
                debugPrint('[VideoThumbnailService] Error pruning asset cache: $e');
              }
            }
          }
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[VideoThumbnailService] Error enumerating cache dir: $e');
      }
    }
  }

  /// Purges both the in-memory cache and the entire disk thumbnail directory.
  Future<void> clearDiskCache() async {
    _memoryCache.clear();
    if (await cacheDir.exists()) {
      try {
        await cacheDir.delete(recursive: true);
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[VideoThumbnailService] Error clearing disk cache: $e');
        }
      }
    }
  }

  static String _sanitizeFileName(String name) {
    return name.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_');
  }
}
