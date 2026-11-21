import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/services/media_player_service.dart';

class MockStabilizationPlayerService implements MediaPlayerService {
  final List<String> openedPaths = [];
  final List<Duration> seekPositions = [];
  final List<double> rateHistory = [];
  final List<double> volumeHistory = [];
  int playCallCount = 0;
  int pauseCallCount = 0;
  bool isPlaying = false;
  double currentRate = 1.0;
  double currentVolume = 1.0;
  Duration currentPosition = Duration.zero;

  @override
  void initialize() {}

  @override
  void dispose() {}

  @override
  void open(String path) {
    openedPaths.add(path);
  }

  @override
  Widget buildVideoWidget() => const SizedBox();

  @override
  void play() {
    playCallCount++;
    isPlaying = true;
  }

  @override
  void pause() {
    pauseCallCount++;
    isPlaying = false;
  }

  @override
  void seek(Duration position) {
    seekPositions.add(position);
    currentPosition = position;
  }

  @override
  double get volume => currentVolume;

  @override
  void setVolume(double volume) {
    currentVolume = volume.clamp(0.0, 1.0);
    volumeHistory.add(currentVolume);
  }

  @override
  Duration get position => currentPosition;

  @override
  double get playbackRate => currentRate;

  @override
  void setPlaybackRate(double rate) {
    currentRate = rate;
    rateHistory.add(rate);
  }

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}

void main() {
  group('Phase 6A.2: Playback Stabilization', () {
    late TimelineController timelineController;
    late MockStabilizationPlayerService player;
    late EditorProject project;
    late TimelinePlaybackController controller;

    setUp(() {
      timelineController = TimelineController();
      player = MockStabilizationPlayerService();

      project = EditorProject(
        id: 'stab-proj',
        name: 'Stabilization Test Project',
        mediaAssets: [
          MediaAsset(
            id: 'a1',
            path: 'test_asset.mp4',
            type: 'video',
            durationSeconds: 30.0,
          ),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-1',
            type: 'video',
            volume: 1.0,
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'a1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 20.0,
                playbackSpeed: 1.0,
                volume: 1.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(project);
      controller = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: player,
      );
    });

    tearDown(() {
      controller.dispose();
      timelineController.dispose();
    });

    test('1. Normal playback within deadband does NOT trigger hard-seeks or rate oscillation', () async {
      controller.play();
      expect(controller.isPlaying, isTrue);

      // Initial seek on playback start
      final initialSeeks = player.seekPositions.length;

      // Simulate 10 playback ticks (250ms) where player position advances smoothly with playhead
      for (int i = 0; i < 10; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        // Update player position closely matching timeline position (drift < 20ms)
        player.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt() + 10,
        );
      }

      // Hard seeks should NOT have been triggered
      expect(player.seekPositions.length, equals(initialSeeks));
      // Playback rate should remain nominal (1.0), not fluttering
      expect(player.currentRate, equals(1.0));

      controller.pause();
    });

    test('2. Rate-limiting and EMA smoothing prevent 40Hz rate jitter during discrete position jumps', () async {
      controller.play();

      final initialRateCount = player.rateHistory.length;

      // Simulate discrete step updates from media backend (e.g., updates every 100ms)
      for (int i = 0; i < 5; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        // No position update here (simulating stale position tick)
      }

      // Rate shouldn't be adjusted on every single 25ms tick because changes < 0.01 or < 200ms interval are suppressed
      final rateChanges = player.rateHistory.length - initialRateCount;
      expect(rateChanges, lessThanOrEqualTo(2));

      controller.pause();
    });

    test('3. Startup buffering holds clock and does not trigger false hard seeks', () async {
      player.currentPosition = Duration.zero;
      controller.play();
      final baseSeeks = player.seekPositions.length;

      // During initial buffering while player position is 0, ticks hold without triggering hard resync loops
      await Future.delayed(const Duration(milliseconds: 100));
      expect(player.seekPositions.length, equals(baseSeeks));

      controller.pause();
    });

    test('4. Large sustained desync during playback triggers corrective hard seek', () async {
      controller.seek(2.0);
      player.currentPosition = const Duration(milliseconds: 2000);
      controller.play();
      await Future.delayed(const Duration(milliseconds: 50));

      final baseSeeks = player.seekPositions.length;

      // Decoder stalls at 2000ms while timeline advances past 2500ms (drift > 500ms)
      for (int i = 0; i < 12; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
      }

      // Hard seek must have triggered to correct the large desync
      expect(player.seekPositions.length, greaterThan(baseSeeks));

      controller.pause();
    });

    test('5. Asynchronous seek sequence tracking and in-flight guard protect playhead', () async {
      controller.seek(5.0);
      expect(player.seekPositions.last, equals(const Duration(seconds: 5)));

      // While seek is in progress, requesting another seek advances sequence and dispatches correctly
      controller.seek(10.0);
      // Wait for debounce/throttle to flush
      await Future.delayed(const Duration(milliseconds: 120));
      expect(player.seekPositions.last, equals(const Duration(seconds: 10)));
    });

    test('6. Timeline scrubbing via playhead is throttled and debounced with guaranteed trailing target', () async {
      // Rapid scrubbing sequence via timeline controller
      timelineController.setPlayheadPosition(1.0);
      timelineController.setPlayheadPosition(1.5);
      timelineController.setPlayheadPosition(2.0);
      timelineController.setPlayheadPosition(2.5);
      timelineController.setPlayheadPosition(3.0);
      timelineController.setPlayheadPosition(3.5);
      timelineController.setPlayheadPosition(4.0);

      // Immediately, only the initial seek should have been dispatched (or debounced)
      expect(player.seekPositions.length, lessThanOrEqualTo(2));

      // Wait 150ms for debounce timer (80ms) to fire the trailing edge
      await Future.delayed(const Duration(milliseconds: 150));

      // Final seek MUST have landed at exactly 4.0 seconds (4000ms)
      expect(player.seekPositions.last, equals(const Duration(seconds: 4)));
    });

    test('7. External playhead dragging while playing re-anchors clock and seeks cleanly', () async {
      controller.play();
      expect(controller.isPlaying, isTrue);

      // User drags playhead directly to 12.0s while playing
      timelineController.setPlayheadPosition(12.0);

      // Allow listener / debouncer to process
      await Future.delayed(const Duration(milliseconds: 150));

      // Seeking to 12s occurred
      expect(player.seekPositions.last, equals(const Duration(seconds: 12)));
      // Still playing
      expect(controller.isPlaying, isTrue);

      controller.pause();
    });

    test('8. Redundant volume calls are deduplicated when volume is steady', () async {
      // Trigger sync multiple times
      controller.seek(2.0);
      await Future.delayed(const Duration(milliseconds: 100));

      final volCallsCount1 = player.volumeHistory.length;

      // Another seek on the same clip with unchanged volume
      controller.seek(3.0);
      await Future.delayed(const Duration(milliseconds: 100));

      final volCallsCount2 = player.volumeHistory.length;

      // Because clip and track volume did not change, volume FFI was not repeatedly flooded
      expect(volCallsCount2 - volCallsCount1, lessThanOrEqualTo(1));
    });
  });
}
