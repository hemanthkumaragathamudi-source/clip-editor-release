import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/services/audio_waveform_service.dart';
import 'package:clip_editor/editor/widgets/audio_waveform_painter.dart';

class _FakeProcess implements Process {
  final Stream<List<int>> _stdout;
  final Stream<List<int>> _stderr;
  final int exitCodeValue;

  _FakeProcess(this._stdout, this._stderr, this.exitCodeValue);

  @override
  Stream<List<int>> get stdout => _stdout;

  @override
  Stream<List<int>> get stderr => _stderr;

  @override
  Future<int> get exitCode => Future.value(exitCodeValue);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  int get pid => 1234;

  @override
  IOSink get stdin => throw UnimplementedError();
}

void main() {
  group('AudioWaveformService Tests', () {
    test('Cache operations work as expected', () {
      final service = AudioWaveformService();
      service.clearCache();

      expect(service.getCachedPeaks('asset-1'), isNull);

      final dummyPeaks = [0.1, 0.5, 0.9, 0.4];
      service.setCachedPeaks('asset-1', dummyPeaks);

      expect(service.getCachedPeaks('asset-1'), equals(dummyPeaks));

      service.clearCache();
      expect(service.getCachedPeaks('asset-1'), isNull);
    });

    test('extractPeaks returns empty list for non-existent file', () async {
      final service = AudioWaveformService();
      final result = await service.extractPeaks('non_existent_file_path_12345.mp3');
      expect(result, isEmpty);
    });

    test('extractPeaks parses raw audio bytes correctly with mock process', () async {
      // 4 signed 8-bit samples: 0 -> 0.0, 64 -> 0.5, -128 (128 unsigned) -> 1.0, -64 (192 unsigned) -> 0.5
      final rawSamples = [0, 64, 128, 192];
      final fakeStdout = Stream.value(rawSamples);
      final fakeStderr = Stream<List<int>>.empty();

      final service = AudioWaveformService.withRunner(
        processRunner: (exe, args) async => _FakeProcess(fakeStdout, fakeStderr, 0),
      );

      // Create a temporary file so existsSync() is true
      final tempFile = File('${Directory.systemTemp.path}/test_waveform_audio.wav');
      tempFile.writeAsStringSync('dummy');

      try {
        final peaks = await service.extractPeaks(
          tempFile.path,
          assetId: 'test-asset-pcm',
        );

        expect(peaks.length, 4);
        expect(peaks[0], closeTo(0.0, 0.01));
        expect(peaks[1], closeTo(0.5, 0.01));
        expect(peaks[2], closeTo(1.0, 0.01));
        expect(peaks[3], closeTo(0.5, 0.01));

        // Confirm caching
        expect(service.getCachedPeaks('test-asset-pcm'), equals(peaks));
      } finally {
        if (tempFile.existsSync()) tempFile.deleteSync();
      }
    });

    test('extractPeaks generates fallback peaks if process fails', () async {
      final fakeStdout = Stream<List<int>>.empty();
      final fakeStderr = Stream.value(utf8.encode('FFmpeg error'));

      final service = AudioWaveformService.withRunner(
        processRunner: (exe, args) async => _FakeProcess(fakeStdout, fakeStderr, 1),
      );

      final tempFile = File('${Directory.systemTemp.path}/test_waveform_err.wav');
      tempFile.writeAsStringSync('dummy');

      try {
        final peaks = await service.extractPeaks(tempFile.path);
        expect(peaks, isNotEmpty);
        expect(peaks.every((p) => p >= 0.0 && p <= 1.0), isTrue);
      } finally {
        if (tempFile.existsSync()) tempFile.deleteSync();
      }
    });

    test('Phase 3B-6: AudioWaveformService enforces LRU bound and retainAssets cleanup', () {
      final service = AudioWaveformService.withRunner(maxCacheEntries: 3);

      service.setCachedPeaks('asset-1', [0.1]);
      service.setCachedPeaks('asset-2', [0.2]);
      service.setCachedPeaks('asset-3', [0.3]);
      expect(service.cacheCount, equals(3));

      // Access asset-1 so asset-2 becomes least-recently-used
      expect(service.getCachedPeaks('asset-1'), equals([0.1]));

      // Adding asset-4 evicts asset-2 while preserving asset-1 and asset-3
      service.setCachedPeaks('asset-4', [0.4]);
      expect(service.cacheCount, equals(3));
      expect(service.getCachedPeaks('asset-2'), isNull);
      expect(service.getCachedPeaks('asset-1'), equals([0.1]));
      expect(service.getCachedPeaks('asset-3'), equals([0.3]));
      expect(service.getCachedPeaks('asset-4'), equals([0.4]));

      // retainAssets drops assets not in the active project
      service.retainAssets({'asset-1', 'asset-4'});
      expect(service.cacheCount, equals(2));
      expect(service.getCachedPeaks('asset-3'), isNull);
      expect(service.getCachedPeaks('asset-1'), equals([0.1]));
      expect(service.getCachedPeaks('asset-4'), equals([0.4]));
    });
  });

  group('AudioWaveformPainter Tests', () {
    testWidgets('paints waveform without throwing error', (tester) async {
      final peaks = List.generate(100, (i) => (i % 10) / 10.0);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                height: 50,
                child: CustomPaint(
                  painter: AudioWaveformPainter(
                    peaks: peaks,
                    sourceStartTime: 0.0,
                    sourceDuration: 10.0,
                    totalAssetDuration: 20.0,
                    waveColor: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is AudioWaveformPainter,
        ),
        findsOneWidget,
      );
    });

    testWidgets('handles empty peaks and zero size gracefully', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 0,
              height: 0,
              child: CustomPaint(
                painter: AudioWaveformPainter(
                  peaks: [],
                  sourceStartTime: 0.0,
                  sourceDuration: 5.0,
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is AudioWaveformPainter,
        ),
        findsOneWidget,
      );
    });
  });
}
