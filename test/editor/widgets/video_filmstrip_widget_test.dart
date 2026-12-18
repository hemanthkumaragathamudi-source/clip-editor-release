import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/services/video_thumbnail_service.dart';
import 'package:clip_editor/editor/widgets/video_filmstrip_widget.dart';

// Valid 1x1 PNG bytes that Flutter's image engine can decode without error
final List<int> _kValid1x1PngBytes = [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
  0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137,
  0, 0, 0, 11, 73, 68, 65, 84, 120, 156, 99, 96, 0, 0, 0, 2,
  0, 1, 229, 39, 222, 250, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66,
  96, 130,
];

class _FakeProcess implements Process {
  final Future<int> _exitCode;
  final Stream<List<int>> _stdout;
  final Stream<List<int>> _stderr;

  _FakeProcess({Future<int>? exitCode})
      : _exitCode = exitCode ?? Future.value(0),
        _stdout = const Stream.empty(),
        _stderr = const Stream.empty();

  @override
  Future<int> get exitCode => _exitCode;

  @override
  Stream<List<int>> get stdout => _stdout;

  @override
  Stream<List<int>> get stderr => _stderr;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 7777;

  @override
  IOSink get stdin => throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory cacheDir;
  late File sampleVideoFile;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('filmstrip_test_');
    cacheDir = Directory('${tempDir.path}/cache');
    await cacheDir.create(recursive: true);

    sampleVideoFile = File('${tempDir.path}/sample.mp4');
    await sampleVideoFile.writeAsString('sample_video_bytes');
  });

  tearDown(() async {
    try {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  group('VideoFilmstripWidget Geometry & Math (calculateTileData)', () {
    test('calculateTileData handles normal 1x clip correctly', () {
      // 200px width, 80px target tile width => ceil(200/80) = 3 tiles
      // effectivePixelsPerSecond = 50.0 (pixelsPerSecond: 50, zoom: 1.0)
      // timelineDuration: 4.0s, playbackSpeed: 1.0
      final tiles = VideoFilmstripWidget.calculateTileData(
        clipWidth: 200.0,
        sourceStartTime: 0.0,
        sourceDuration: 4.0,
        timelineDuration: 4.0,
        effectivePixelsPerSecond: 50.0,
        playbackSpeed: 1.0,
        targetTileWidth: 80.0,
        quantizationIntervalMs: 500,
      );

      expect(tiles.length, equals(3));

      // Tile 0: center X = 40px -> timelineOffset = 40/50 = 0.8s -> sourceTime = 0.8s -> quantizedMs = 1000ms
      expect(tiles[0].index, equals(0));
      expect(tiles[0].sourceTimeSeconds, closeTo(0.8, 0.01));
      expect(tiles[0].quantizedMs, equals(1000));

      // Tile 1: center X = 120px -> timelineOffset = 120/50 = 2.4s -> sourceTime = 2.4s -> quantizedMs = 2500ms
      expect(tiles[1].index, equals(1));
      expect(tiles[1].sourceTimeSeconds, closeTo(2.4, 0.01));
      expect(tiles[1].quantizedMs, equals(2500));

      // Tile 2: center X = 200px -> timelineOffset clamped to 4.0s -> sourceTime = 4.0s -> quantizedMs = 4000ms
      expect(tiles[2].index, equals(2));
      expect(tiles[2].sourceTimeSeconds, closeTo(4.0, 0.01));
      expect(tiles[2].quantizedMs, equals(4000));
    });

    test('calculateTileData preserves source-time offset for trimmed clips', () {
      // Trimmed clip: sourceStartTime is 10.0s
      final tiles = VideoFilmstripWidget.calculateTileData(
        clipWidth: 160.0,
        sourceStartTime: 10.0,
        sourceDuration: 5.0,
        timelineDuration: 5.0,
        effectivePixelsPerSecond: 50.0,
        playbackSpeed: 1.0,
        targetTileWidth: 80.0,
        quantizationIntervalMs: 500,
      );

      expect(tiles.length, equals(2));
      // Tile 0: offset 0.8s + 10.0s = 10.8s -> 11000ms
      expect(tiles[0].sourceTimeSeconds, closeTo(10.8, 0.01));
      expect(tiles[0].quantizedMs, equals(11000));

      // Tile 1: offset 2.4s + 10.0s = 12.4s -> 12500ms
      expect(tiles[1].sourceTimeSeconds, closeTo(12.4, 0.01));
      expect(tiles[1].quantizedMs, equals(12500));
    });

    test('calculateTileData applies playback speed scaling accurately', () {
      // 2x playback speed: timelineDuration 2.0s represents sourceDuration 4.0s
      // effectivePixels = 50.0 => clipWidth = 100.0px => 2 tiles
      final tiles = VideoFilmstripWidget.calculateTileData(
        clipWidth: 100.0,
        sourceStartTime: 0.0,
        sourceDuration: 4.0,
        timelineDuration: 2.0,
        effectivePixelsPerSecond: 50.0,
        playbackSpeed: 2.0,
        targetTileWidth: 80.0,
        quantizationIntervalMs: 500,
      );

      expect(tiles.length, equals(2));
      // Tile 0: center 40px -> timelineOffset 0.8s * 2.0x = 1.6s -> 1500ms
      expect(tiles[0].sourceTimeSeconds, closeTo(1.6, 0.01));
      expect(tiles[0].quantizedMs, equals(1500));

      // Tile 1: center 120px -> timelineOffset clamped to 2.0s * 2.0x = 4.0s -> 4000ms
      expect(tiles[1].sourceTimeSeconds, closeTo(4.0, 0.01));
      expect(tiles[1].quantizedMs, equals(4000));
    });

    test('calculateTileData adapts count on width and zoom changes', () {
      // Low zoom: effectivePixels = 10px/s, clipWidth = 50px -> 1 tile
      final lowZoomTiles = VideoFilmstripWidget.calculateTileData(
        clipWidth: 50.0,
        sourceStartTime: 0.0,
        sourceDuration: 5.0,
        timelineDuration: 5.0,
        effectivePixelsPerSecond: 10.0,
        targetTileWidth: 80.0,
      );
      expect(lowZoomTiles.length, equals(1));

      // High zoom: effectivePixels = 200px/s, clipWidth = 1000px -> 13 tiles
      final highZoomTiles = VideoFilmstripWidget.calculateTileData(
        clipWidth: 1000.0,
        sourceStartTime: 0.0,
        sourceDuration: 5.0,
        timelineDuration: 5.0,
        effectivePixelsPerSecond: 200.0,
        targetTileWidth: 80.0,
      );
      expect(highZoomTiles.length, equals(13));
    });

    test('calculateTileData returns empty for zero or negative dimensions', () {
      expect(
        VideoFilmstripWidget.calculateTileData(
          clipWidth: 0.0,
          sourceStartTime: 0.0,
          sourceDuration: 5.0,
          timelineDuration: 5.0,
          effectivePixelsPerSecond: 50.0,
        ),
        isEmpty,
      );
      expect(
        VideoFilmstripWidget.calculateTileData(
          clipWidth: 100.0,
          sourceStartTime: 0.0,
          sourceDuration: 0.0,
          timelineDuration: 0.0,
          effectivePixelsPerSecond: 50.0,
        ),
        isEmpty,
      );
    });
  });

  group('VideoFilmstripWidget Widget Tests', () {
    testWidgets('Renders placeholders immediately while extraction is pending', (tester) async {
      final completer = Completer<int>();

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          final targetFile = File(args.last);
          targetFile.parent.createSync(recursive: true);
          targetFile.writeAsBytesSync(_kValid1x1PngBytes);
          return _FakeProcess(exitCode: completer.future);
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoFilmstripWidget(
              filePath: sampleVideoFile.path,
              mediaAssetId: 'asset-pending',
              sourceStartTime: 0.0,
              sourceDuration: 4.0,
              timelineDuration: 4.0,
              pixelsPerSecond: 50.0,
              zoomLevel: 1.0,
              targetTileWidth: 80.0,
              thumbnailService: service,
            ),
          ),
        ),
      );

      // Verify that placeholders are rendered while process is pending
      expect(find.byKey(const ValueKey('filmstrip_placeholder_0')), findsOneWidget);
      expect(find.byKey(const ValueKey('filmstrip_placeholder_1')), findsOneWidget);

      // Complete process and pump
      completer.complete(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Placeholders transition to actual tiles
      expect(find.byKey(const ValueKey('filmstrip_tile_0')), findsOneWidget);
      expect(find.byKey(const ValueKey('filmstrip_tile_1')), findsOneWidget);
    });

    testWidgets('Filmstrip bounds and clipping matches exact clip width', (tester) async {
      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          final targetFile = File(args.last);
          await targetFile.parent.create(recursive: true);
          await targetFile.writeAsBytes(_kValid1x1PngBytes);
          return _FakeProcess();
        },
      );

      // 3.0s duration at 50px/s = 150.0px width
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: VideoFilmstripWidget(
                filePath: sampleVideoFile.path,
                mediaAssetId: 'asset-clip',
                sourceStartTime: 0.0,
                sourceDuration: 3.0,
                timelineDuration: 3.0,
                pixelsPerSecond: 50.0,
                zoomLevel: 1.0,
                thumbnailHeight: 52.0,
                thumbnailService: service,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Check size of the filmstrip widget
      final finder = find.byType(VideoFilmstripWidget);
      expect(finder, findsOneWidget);
      final RenderBox box = tester.renderObject(finder);
      expect(box.size.width, equals(150.0));
      expect(box.size.height, equals(52.0));

      // ClipRRect should wrap the content
      expect(find.byType(ClipRRect), findsOneWidget);
    });

    testWidgets('Rapid rebuilds with same inputs reuse loaded thumbnails without duplicate requests', (tester) async {
      int extractionCalls = 0;

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          extractionCalls++;
          final targetFile = File(args.last);
          targetFile.parent.createSync(recursive: true);
          targetFile.writeAsBytesSync(_kValid1x1PngBytes);
          return _FakeProcess();
        },
      );

      Widget buildWidget() => MaterialApp(
            home: Scaffold(
              body: VideoFilmstripWidget(
                filePath: sampleVideoFile.path,
                mediaAssetId: 'asset-rebuild',
                sourceStartTime: 0.0,
                sourceDuration: 2.0,
                timelineDuration: 2.0,
                pixelsPerSecond: 50.0,
                zoomLevel: 1.0,
                thumbnailService: service,
              ),
            ),
          );

      await tester.pumpWidget(buildWidget());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final initialCalls = extractionCalls;
      expect(initialCalls, greaterThan(0));

      // Rebuild 5 times rapidly (simulating playhead tick rebuilds in parent)
      for (int i = 0; i < 5; i++) {
        await tester.pumpWidget(buildWidget());
        await tester.pump(const Duration(milliseconds: 16));
      }

      // Extraction calls should NOT have increased because inputs did not change
      expect(extractionCalls, equals(initialCalls));
    });

    testWidgets('Disposal while requests are pending completes safely without errors', (tester) async {
      final completer = Completer<int>();

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          return _FakeProcess(exitCode: completer.future);
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoFilmstripWidget(
              filePath: sampleVideoFile.path,
              mediaAssetId: 'asset-dispose',
              sourceStartTime: 0.0,
              sourceDuration: 5.0,
              timelineDuration: 5.0,
              pixelsPerSecond: 50.0,
              zoomLevel: 1.0,
              thumbnailService: service,
            ),
          ),
        ),
      );

      // Dispose widget before extraction completes
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
      );

      // Now complete the pending extraction
      completer.complete(0);
      await tester.pumpAndSettle();

      // No unhandled exceptions occurred
      expect(tester.takeException(), isNull);
    });

    testWidgets('Missing file or extraction failure gracefully stays as placeholder without crash', (tester) async {
      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          return _FakeProcess(exitCode: Future.value(1)); // exit error
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoFilmstripWidget(
              filePath: '${tempDir.path}/non_existent.mp4',
              mediaAssetId: 'asset-missing',
              sourceStartTime: 0.0,
              sourceDuration: 2.0,
              timelineDuration: 2.0,
              pixelsPerSecond: 50.0,
              zoomLevel: 1.0,
              thumbnailService: service,
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      // Should render placeholder, no crash
      expect(find.byKey(const ValueKey('filmstrip_placeholder_0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Phase 3B-6: Source signature is computed once per fetch rather than once per tile', (tester) async {
      int signatureCalls = 0;
      int extractionCalls = 0;

      final service = VideoThumbnailService.custom(
        customCacheDir: cacheDir,
        processRunner: (exe, args) async {
          extractionCalls++;
          final targetFile = File(args.last);
          targetFile.parent.createSync(recursive: true);
          targetFile.writeAsBytesSync(_kValid1x1PngBytes);
          return _FakeProcess();
        },
      );

      // 6.0s clip at 50px/s and 50px tile width -> 6 distinct tiles
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoFilmstripWidget(
              filePath: sampleVideoFile.path,
              mediaAssetId: 'asset-single-stat',
              sourceStartTime: 0.0,
              sourceDuration: 6.0,
              timelineDuration: 6.0,
              pixelsPerSecond: 50.0,
              zoomLevel: 1.0,
              targetTileWidth: 50.0,
              thumbnailService: service,
              signatureProvider: (file) {
                signatureCalls++;
                return VideoThumbnailService.getSourceSignature(file);
              },
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();

      expect(extractionCalls, equals(6));
      expect(signatureCalls, equals(1));
      expect(find.byKey(const ValueKey('filmstrip_tile_0')), findsOneWidget);
      expect(find.byKey(const ValueKey('filmstrip_tile_5')), findsOneWidget);
    });
  });
}
