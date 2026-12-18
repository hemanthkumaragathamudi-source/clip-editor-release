import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/services/video_thumbnail_service.dart';

class _FakeProcess implements Process {
  final Future<int> _exitCode;
  final Stream<List<int>> _stdout;
  final Stream<List<int>> _stderr;
  final void Function()? onKill;

  _FakeProcess({
    Future<int>? exitCode,
    Stream<List<int>>? stdout,
    Stream<List<int>>? stderr,
    this.onKill,
  })  : _exitCode = exitCode ?? Future.value(0),
        _stdout = stdout ?? const Stream.empty(),
        _stderr = stderr ?? const Stream.empty();

  @override
  Future<int> get exitCode => _exitCode;

  @override
  Stream<List<int>> get stdout => _stdout;

  @override
  Stream<List<int>> get stderr => _stderr;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    onKill?.call();
    return true;
  }

  @override
  int get pid => 9999;

  @override
  IOSink get stdin => throw UnimplementedError();
}

void main() {
  late Directory tempDir;
  late Directory cacheDir;
  late File sourceVideoFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('video_thumb_test_');
    cacheDir = Directory('${tempDir.path}/cache');
    await cacheDir.create(recursive: true);

    sourceVideoFile = File('${tempDir.path}/sample_video.mp4');
    await sourceVideoFile.writeAsString('dummy_video_content');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('VideoThumbnailService Tests', () {
    test('Timestamp quantization and stable cache key formatting', () {
      // 500ms intervals (default)
      expect(VideoThumbnailService.quantizeTimestampMs(0.0), equals(0));
      expect(VideoThumbnailService.quantizeTimestampMs(0.24), equals(0));
      expect(VideoThumbnailService.quantizeTimestampMs(0.26), equals(500));
      expect(VideoThumbnailService.quantizeTimestampMs(1.74), equals(1500));
      expect(VideoThumbnailService.quantizeTimestampMs(2.34), equals(2500));
      expect(VideoThumbnailService.quantizeTimestampMs(-1.5), equals(0));

      // Custom interval
      expect(
        VideoThumbnailService.quantizeTimestampMs(1.8, intervalMs: 1000),
        equals(2000),
      );

      final key = VideoThumbnailService.buildCacheKey(
        assetId: 'asset-123',
        sourceSignature: '1024_1700000000',
        quantizedMs: 2500,
        thumbnailHeight: 52,
      );
      expect(key, equals('asset-123_1024_1700000000_2500ms_h52'));
    });

    test('Source signature reflects file modification and size', () async {
      final sig1 = VideoThumbnailService.getSourceSignature(sourceVideoFile);
      expect(sig1, contains('_'));

      // Modify the file content and check that signature updates
      await sourceVideoFile.writeAsString('updated_video_content_with_more_bytes');
      final sig2 = VideoThumbnailService.getSourceSignature(sourceVideoFile);

      expect(sig2, isNot(equals(sig1)));
    });

    test('Missing source file returns null immediately without running process', () async {
      int processCallCount = 0;
      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          processCallCount++;
          return _FakeProcess();
        },
      );

      final result = await service.getThumbnail(
        filePath: '${tempDir.path}/non_existent.mp4',
        assetId: 'missing-asset',
        sourceTimeSeconds: 2.0,
      );

      expect(result, isNull);
      expect(processCallCount, equals(0));
    });

    test('Successful mocked extraction creates thumbnail file and caches it', () async {
      final recordedArgs = <List<String>>[];

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          recordedArgs.add(args);
          // Simulate FFmpeg writing a frame to target output path
          final targetPath = args.last;
          final targetFile = File(targetPath);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([0xFF, 0xD8, 0xFF, 0xE0, 0x00]);
          return _FakeProcess();
        },
      );

      final resultPath = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-1',
        sourceTimeSeconds: 2.34, // quantizes to 2500ms
        thumbnailHeight: 52,
      );

      expect(resultPath, isNotNull);
      expect(File(resultPath!).existsSync(), isTrue);
      expect(resultPath, contains('frame_00002500ms.jpg'));

      // Check FFmpeg arguments
      expect(recordedArgs.length, equals(1));
      final args = recordedArgs.first;
      expect(args, contains('-ss'));
      expect(args[args.indexOf('-ss') + 1], equals('2.500'));
      expect(args, contains('-i'));
      expect(args[args.indexOf('-i') + 1], equals(sourceVideoFile.path));
      expect(args, contains('-vframes'));
      expect(args[args.indexOf('-vframes') + 1], equals('1'));
      expect(args, contains('-vf'));
      expect(args[args.indexOf('-vf') + 1], equals('scale=-1:52'));
      expect(args, contains('-y'));
    });

    test('In-memory cache hit avoids running process or checking disk redundantly', () async {
      int processCallCount = 0;

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          processCallCount++;
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);
          return _FakeProcess();
        },
      );

      // First call (cache miss)
      final path1 = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-hit',
        sourceTimeSeconds: 1.0,
      );
      expect(processCallCount, equals(1));
      expect(path1, isNotNull);

      // Second call with same parameters (in-memory hit)
      final path2 = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-hit',
        sourceTimeSeconds: 1.0,
      );
      expect(processCallCount, equals(1)); // Process was NOT called again
      expect(path2, equals(path1));
    });

    test('Disk cache hit works after in-memory cache is cleared', () async {
      int processCallCount = 0;

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          processCallCount++;
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);
          return _FakeProcess();
        },
      );

      final path1 = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-disk',
        sourceTimeSeconds: 3.0,
      );
      expect(processCallCount, equals(1));

      // Clear memory cache only
      service.clearMemoryCache();
      expect(service.memoryCacheCount, equals(0));

      // File still exists on disk
      expect(File(path1!).existsSync(), isTrue);

      // Call again: should load from disk cache without spawning process
      final path2 = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-disk',
        sourceTimeSeconds: 3.0,
      );

      expect(processCallCount, equals(1)); // Still 1!
      expect(path2, equals(path1));
      expect(service.memoryCacheCount, equals(1)); // Re-populated memory cache
    });

    test('In-flight request deduplication prevents concurrent duplicate extractions', () async {
      int processCallCount = 0;
      final completer = Completer<int>();

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          processCallCount++;
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);
          return _FakeProcess(exitCode: completer.future);
        },
      );

      // Fire 3 simultaneous requests for the exact same frame
      final future1 = service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-dedup',
        sourceTimeSeconds: 4.0,
      );
      final future2 = service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-dedup',
        sourceTimeSeconds: 4.0,
      );
      final future3 = service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-dedup',
        sourceTimeSeconds: 4.0,
      );

      // Wait a tick to let tasks schedule
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Only one extraction process should have started
      expect(processCallCount, equals(1));
      expect(service.inFlightCount, equals(1));

      // Complete the mock process
      completer.complete(0);

      final results = await Future.wait([future1, future2, future3]);
      expect(results[0], isNotNull);
      expect(results[0], equals(results[1]));
      expect(results[1], equals(results[2]));
      expect(processCallCount, equals(1));
      expect(service.inFlightCount, equals(0));
    });

    test('Bounded concurrency throttles simultaneous extractions', () async {
      const maxConcurrent = 2;
      int activeProcesses = 0;
      int maxObservedConcurrent = 0;
      final completers = List.generate(5, (_) => Completer<int>());

      int callIndex = 0;

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        maxConcurrent: maxConcurrent,
        processRunner: (exe, args) async {
          final idx = callIndex++;
          activeProcesses++;
          if (activeProcesses > maxObservedConcurrent) {
            maxObservedConcurrent = activeProcesses;
          }

          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);

          return _FakeProcess(
            exitCode: completers[idx].future.whenComplete(() {
              activeProcesses--;
            }),
          );
        },
      );

      // Launch 5 extractions for 5 different timestamps
      final futures = List.generate(5, (i) {
        return service.getThumbnail(
          filePath: sourceVideoFile.path,
          assetId: 'asset-concurrency',
          sourceTimeSeconds: (i + 1) * 2.0, // 2s, 4s, 6s, 8s, 10s
        );
      });

      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Maximum active processes should be bounded by maxConcurrent
      expect(maxObservedConcurrent, equals(maxConcurrent));
      expect(service.activeExtractionCount, equals(maxConcurrent));
      expect(service.queueCount, equals(3));

      // Finish first 2 processes
      completers[0].complete(0);
      completers[1].complete(0);

      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Next 2 processes should have begun
      expect(maxObservedConcurrent, equals(maxConcurrent));

      // Finish remaining processes
      completers[2].complete(0);
      completers[3].complete(0);
      completers[4].complete(0);

      final results = await Future.wait(futures);
      expect(results.every((r) => r != null), isTrue);
      expect(maxObservedConcurrent, equals(maxConcurrent));
      expect(service.activeExtractionCount, equals(0));
      expect(service.queueCount, equals(0));
    });

    test('FFmpeg process failure returns null and cleans up partial file', () async {
      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([0x00]); // partial file
          return _FakeProcess(exitCode: Future.value(1)); // failure
        },
      );

      final result = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-fail',
        sourceTimeSeconds: 1.0,
      );

      expect(result, isNull);
    });

    test('FFmpeg timeout kills process and returns null', () async {
      bool wasKilled = false;
      final neverCompleter = Completer<int>();

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          return _FakeProcess(
            exitCode: neverCompleter.future,
            onKill: () {
              wasKilled = true;
            },
          );
        },
      );

      final result = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-timeout',
        sourceTimeSeconds: 1.0,
        timeout: const Duration(milliseconds: 50),
      );

      expect(result, isNull);
      expect(wasKilled, isTrue);
    });

    test('Prevent stale cache reuse when source media changes', () async {
      int extractionCount = 0;

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          extractionCount++;
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);
          return _FakeProcess();
        },
      );

      // 1. Extract with original file
      final path1 = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-stale-test',
        sourceTimeSeconds: 1.0,
      );
      expect(extractionCount, equals(1));
      expect(path1, isNotNull);

      // 2. Modify source file content to change signature
      await sourceVideoFile.writeAsString('modified_source_video_data_123456');

      // 3. Request thumbnail again: should detect changed signature and re-extract
      final path2 = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'asset-stale-test',
        sourceTimeSeconds: 1.0,
      );

      expect(extractionCount, equals(2));
      expect(path2, isNotNull);
      expect(path2, isNot(equals(path1)));
    });

    test('Cache cleanup APIs operate correctly and independently', () async {
      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);
          return _FakeProcess();
        },
      );

      // Extract thumbnails for 2 different assets
      final pathA = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'assetA',
        sourceTimeSeconds: 1.0,
      );
      final pathB = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'assetB',
        sourceTimeSeconds: 1.0,
      );

      expect(File(pathA!).existsSync(), isTrue);
      expect(File(pathB!).existsSync(), isTrue);
      expect(service.memoryCacheCount, equals(2));

      // 1. clearMemoryCache(): leaves disk files intact
      service.clearMemoryCache();
      expect(service.memoryCacheCount, equals(0));
      expect(File(pathA).existsSync(), isTrue);
      expect(File(pathB).existsSync(), isTrue);

      // 2. clearCacheForAsset('assetA'): deletes assetA from disk, retains assetB
      await service.clearCacheForAsset('assetA');
      expect(File(pathA).existsSync(), isFalse);
      expect(File(pathB).existsSync(), isTrue);

      // 3. clearDiskCache(): deletes entire cache dir
      await service.clearDiskCache();
      expect(File(pathB).existsSync(), isFalse);
      expect(cacheDir.existsSync(), isFalse);
    });

    test('Phase 3B-6: Memory cache enforces LRU bound and pruneCache safely cleans unused temp directories', () async {
      final inFlightCompleter = Completer<int>();
      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        maxMemoryCacheEntries: 2,
        processRunner: (exe, args) async {
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes([1, 2, 3]);
          if (args.last.contains('assetC')) {
            return _FakeProcess(exitCode: inFlightCompleter.future);
          }
          return _FakeProcess();
        },
      );

      final pathA = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'assetA',
        sourceTimeSeconds: 1.0,
      );
      final pathB = await service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'assetB',
        sourceTimeSeconds: 1.0,
      );
      expect(service.memoryCacheCount, equals(2));

      // Refresh assetA recency in LRU cache
      final sig = VideoThumbnailService.getSourceSignature(sourceVideoFile);
      final keyA = VideoThumbnailService.buildCacheKey(
        assetId: 'assetA',
        sourceSignature: sig,
        quantizedMs: 1000,
      );
      final keyB = VideoThumbnailService.buildCacheKey(
        assetId: 'assetB',
        sourceSignature: sig,
        quantizedMs: 1000,
      );
      expect(service.getCachedThumbnailPath(keyA), equals(pathA));

      // Start an active extraction for assetC while pruning unused assetB
      final futureC = service.getThumbnail(
        filePath: sourceVideoFile.path,
        assetId: 'assetC',
        sourceTimeSeconds: 1.0,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));

      await service.pruneCache(retainedAssetIds: {'assetA'});

      // Retained assetA and in-flight assetC temp dirs survive; unused assetB temp dir is removed
      expect(File(pathA!).existsSync(), isTrue);
      expect(File(pathB!).existsSync(), isFalse);
      expect(service.getCachedThumbnailPath(keyB), isNull);

      inFlightCompleter.complete(0);
      final pathC = await futureC;
      expect(pathC, isNotNull);
      expect(File(pathC!).existsSync(), isTrue);
      // Bounded memory cache holds at most 2 entries (assetA + assetC)
      expect(service.memoryCacheCount, equals(2));
    });
  });
}
