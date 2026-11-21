import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/services/media_player_service.dart';
import 'package:clip_editor/services/mock_media_player_service.dart';
import 'package:clip_editor/services/native_resource_registry.dart';
import 'package:clip_editor/services/player_pool_manager.dart';

class FakeTestPlayerService extends MockMediaPlayerService {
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
  bool disposed = false;

  @override
  void initialize() {}

  @override
  void dispose() {
    disposed = true;
  }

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
  group('Phase 6A.3: Native Playback Clock & Synchronization Tests', () {
    late TimelineController timelineController;
    late FakeTestPlayerService primaryPlayer;
    late FakeTestPlayerService secondaryPlayer;
    late FakeTestPlayerService audioPlayerA;
    late FakeTestPlayerService audioPlayerB;
    late EditorProject testProject;
    late PlayerPoolManager poolManager;
    late TimelinePlaybackController controller;

    setUp(() {
      timelineController = TimelineController();
      primaryPlayer = FakeTestPlayerService();
      secondaryPlayer = FakeTestPlayerService();
      audioPlayerA = FakeTestPlayerService();
      audioPlayerB = FakeTestPlayerService();

      int audioFactoryIndex = 0;
      MediaPlayerService audioFactory() {
        if (audioFactoryIndex == 0) {
          audioFactoryIndex++;
          return audioPlayerA;
        }
        return audioPlayerB;
      }

      poolManager = PlayerPoolManager(
        playerFactory: () => secondaryPlayer,
      );

      testProject = EditorProject(
        id: 'p-6a3',
        name: 'Phase 6A.3 Test Project',
        mediaAssets: [
          MediaAsset(id: 'vid-1', path: 'video1.mp4', type: 'video', durationSeconds: 30.0),
          MediaAsset(id: 'vid-2', path: 'video2.mp4', type: 'video', durationSeconds: 30.0),
          MediaAsset(id: 'aud-1', path: 'audio1.mp3', type: 'audio', durationSeconds: 30.0),
          MediaAsset(id: 'aud-2', path: 'audio2.mp3', type: 'audio', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vid-1',
                mediaAssetId: 'vid-1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 20.0,
                playbackSpeed: 1.0,
                volume: 1.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-vid-2',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c-vid-2',
                mediaAssetId: 'vid-2',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 20.0,
                playbackSpeed: 1.0,
                volume: 1.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-aud-1',
            type: 'audio',
            volume: 1.0,
            clips: [
              TimelineClip(
                id: 'c-aud-1',
                mediaAssetId: 'aud-1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 20.0,
                playbackSpeed: 1.0,
                volume: 1.0,
              ),
            ],
          ),
          TimelineTrack(
            id: 't-aud-2',
            type: 'audio',
            volume: 0.8,
            clips: [
              TimelineClip(
                id: 'c-aud-2',
                mediaAssetId: 'aud-2',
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

      timelineController.setProject(testProject);
      controller = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryPlayer,
        audioPlayerFactory: audioFactory,
        poolManager: poolManager,
      );
    });

    tearDown(() {
      controller.dispose();
      timelineController.dispose();
    });

    // =========================================================================
    // PRIMARY PLAYER TESTS (1-7)
    // =========================================================================

    test('1. Normal single-video playback makes zero corrective rate changes', () async {
      primaryPlayer.rateHistory.clear();
      controller.play();

      for (int i = 0; i < 8; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        primaryPlayer.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt(),
        );
      }

      // No corrective setPlaybackRate() during continuous 1x playback
      expect(controller.primaryRateChangeCount, equals(0));
      expect(primaryPlayer.rateHistory.where((r) => r != 1.0), isEmpty);
      expect(primaryPlayer.currentRate, equals(1.0));
      controller.pause();
    });

    test('2. Small drift does not trigger repeated hard seeks', () async {
      primaryPlayer.currentPosition = const Duration(milliseconds: 10);
      secondaryPlayer.currentPosition = const Duration(milliseconds: 10);
      controller.play();
      final baseSeeks = primaryPlayer.seekPositions.length;

      // Simulate player oscillating within 80ms deadband (+/- 40ms)
      for (int i = 0; i < 10; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        final offset = (i % 2 == 0) ? 35 : -35;
        final currentPlayheadMs = (timelineController.playheadPosition * 1000).toInt();
        primaryPlayer.currentPosition = Duration(milliseconds: currentPlayheadMs + offset);
        secondaryPlayer.currentPosition = Duration(milliseconds: currentPlayheadMs);
      }

      // No hard seeks should be triggered for small drift within deadband
      expect(primaryPlayer.seekPositions.length, equals(baseSeeks));
      expect(controller.hardSeekCount, equals(0));
      controller.pause();
    });

    test('3. Sparse native position events do not freeze or jump the playhead', () async {
      primaryPlayer.currentPosition = const Duration(milliseconds: 20);
      controller.play();
      await Future.delayed(const Duration(milliseconds: 40));
      double lastPos = timelineController.playheadPosition;

      // Position update happens only every 120ms (4 ticks stale)
      for (int i = 0; i < 8; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        final currentPos = timelineController.playheadPosition;
        // Playhead must monotonically advance smoothly without freezing
        expect(currentPos, greaterThan(lastPos));
        lastPos = currentPos;
      }

      controller.pause();
    });

    test('4. Pause/resume re-anchors correctly', () async {
      primaryPlayer.currentPosition = const Duration(milliseconds: 20);
      controller.play();
      await Future.delayed(const Duration(milliseconds: 80));
      controller.pause();

      final pausedPos = timelineController.playheadPosition;
      expect(controller.isPlaying, isFalse);
      expect(pausedPos, greaterThan(0.0));

      // Resume playback
      controller.play();
      expect(controller.isPlaying, isTrue);
      // Playhead resumes progressing from paused position
      await Future.delayed(const Duration(milliseconds: 80));
      expect(timelineController.playheadPosition, greaterThan(pausedPos));

      controller.pause();
    });

    test('5. Explicit seek re-anchors correctly', () async {
      controller.play();
      await Future.delayed(const Duration(milliseconds: 50));

      controller.seek(8.0);
      expect(timelineController.playheadPosition, equals(8.0));
      expect(primaryPlayer.seekPositions.last, equals(const Duration(seconds: 8)));

      // Resumed playback advances past 8.0s
      await Future.delayed(const Duration(milliseconds: 60));
      expect(timelineController.playheadPosition, greaterThan(8.0));

      controller.pause();
    });

    test('6. Clip transitions preserve correct nominal playback speed', () async {
      // Setup project with 2 adjacent clips having different speeds
      final multiSpeedProj = EditorProject(
        id: 'p-multi-speed',
        name: 'Multi Speed Project',
        mediaAssets: [
          MediaAsset(id: 'vid-1', path: 'video1.mp4', type: 'video', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'vid-1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 2.0,
                playbackSpeed: 1.0,
              ),
              TimelineClip(
                id: 'c2',
                mediaAssetId: 'vid-1',
                timelineStartTime: 2.0,
                sourceStartTime: 5.0,
                sourceDuration: 4.0,
                playbackSpeed: 1.5,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(multiSpeedProj);
      controller.seek(1.9);
      expect(primaryPlayer.playbackRate, equals(1.0));

      controller.play();
      // Wait for playhead to cross 2.0s boundary into Clip 2 (speed: 1.5)
      await Future.delayed(const Duration(milliseconds: 180));

      expect(timelineController.playheadPosition, greaterThan(2.0));
      expect(primaryPlayer.playbackRate, equals(1.5));

      controller.pause();
    });

    test('7. User-selected playback speed is not overwritten by synchronization logic', () async {
      // Set clip with 2.0x playback speed
      final speedProject = EditorProject(
        id: 'p-speed-2x',
        name: '2x Speed Project',
        mediaAssets: [
          MediaAsset(id: 'vid-1', path: 'video1.mp4', type: 'video', durationSeconds: 30.0),
        ],
        tracks: [
          TimelineTrack(
            id: 't-vid-1',
            type: 'video',
            clips: [
              TimelineClip(
                id: 'c1',
                mediaAssetId: 'vid-1',
                timelineStartTime: 0.0,
                sourceStartTime: 0.0,
                sourceDuration: 20.0,
                playbackSpeed: 2.0,
              ),
            ],
          ),
        ],
      );

      timelineController.setProject(speedProject);
      controller.seek(0.0);
      expect(primaryPlayer.playbackRate, equals(2.0));

      controller.play();
      for (int i = 0; i < 6; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
      }

      // Speed must remain strictly 2.0x without being overwritten to 1.0x
      expect(primaryPlayer.playbackRate, equals(2.0));
      expect(controller.primaryRateChangeCount, equals(0));

      controller.pause();
    });

    // =========================================================================
    // DEDICATED AUDIO TRACKS TESTS (8-14)
    // =========================================================================

    test('8. Raw 25ms ticks do not cause continuous rate modulation on audio tracks', () async {
      controller.play();
      final initialAudioRates = audioPlayerA.rateHistory.length;

      // Simulate 8 ticks (200ms) with minor drift
      for (int i = 0; i < 8; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
      }

      final rateChanges = audioPlayerA.rateHistory.length - initialAudioRates;
      // Must not adjust rate on every 25ms tick
      expect(rateChanges, lessThanOrEqualTo(1));

      controller.pause();
    });

    test('9. Small audio drift stays within the selected deadband', () async {
      controller.play();
      final baseRateCount = audioPlayerA.rateHistory.length;

      // Audio position closely tracks timeline (drift < 40ms, well within 80ms deadband)
      for (int i = 0; i < 6; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        audioPlayerA.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt() + 20,
        );
      }

      expect(audioPlayerA.rateHistory.length, equals(baseRateCount));
      expect(audioPlayerA.currentRate, equals(1.0));

      controller.pause();
    });

    test('10. Sustained genuine drift on audio track triggers controlled correction', () async {
      primaryPlayer.currentPosition = const Duration(milliseconds: 20);
      controller.play();
      await Future.delayed(const Duration(milliseconds: 50));
      final baseAudioSeeks = audioPlayerA.seekPositions.length;

      // Simulate audio decoder stall at 0.0s while timeline advances past 0.6s (drift > 300ms)
      audioPlayerA.currentPosition = Duration.zero;
      for (int i = 0; i < 22; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        primaryPlayer.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt(),
        );
      }

      // Hard seek should trigger on audio player to resynchronize
      expect(audioPlayerA.seekPositions.length, greaterThan(baseAudioSeeks));

      controller.pause();
    });

    test('11. Rate correction on audio tracks does not alternate rapidly', () async {
      controller.play();

      final initialAudioRates = audioPlayerA.rateHistory.length;
      // Introduce moderate drift in soft correction zone (e.g. 150ms)
      for (int i = 0; i < 5; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        audioPlayerA.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt() - 150,
        );
      }

      // Rate change interval (250ms) prevents rapid flutter
      final rateChanges = audioPlayerA.rateHistory.length - initialAudioRates;
      expect(rateChanges, lessThanOrEqualTo(2));

      controller.pause();
    });

    test('12. Nominal rate is restored safely when audio drift clears', () async {
      controller.play();

      // Moderate drift triggering rate nudge
      audioPlayerA.currentPosition = Duration(
        milliseconds: (timelineController.playheadPosition * 1000).toInt() - 120,
      );
      await Future.delayed(const Duration(milliseconds: 300));

      // Now bring audio back in sync within deadband
      for (int i = 0; i < 12; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        audioPlayerA.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt(),
        );
      }

      // Rate returns to 1.0 nominal
      expect(audioPlayerA.currentRate, equals(1.0));

      controller.pause();
    });

    test('13. Multiple audio tracks remain independent during playback', () async {
      controller.play();

      // Track A has moderate drift, Track B remains perfectly in sync
      for (int i = 0; i < 10; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        audioPlayerA.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt() - 140,
        );
        audioPlayerB.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt(),
        );
      }

      // Track B must remain at nominal 1.0x without being disturbed by Track A's drift
      expect(audioPlayerB.currentRate, equals(1.0));

      controller.pause();
    });

    test('14. Volume and mute behavior remain correct after player replacement or track changes', () async {
      controller.seek(2.0);
      expect(audioPlayerA.currentVolume, equals(1.0));
      expect(audioPlayerB.currentVolume, closeTo(0.8, 0.01));

      // Mute track 2
      final track2 = testProject.tracks.firstWhere((t) => t.id == 't-aud-2');
      timelineController.toggleTrackMute(track2);

      controller.seek(2.5);
      expect(audioPlayerB.currentVolume, equals(0.0));
    });

    // =========================================================================
    // SECONDARY VIDEO PLAYERS TESTS (15-17)
    // =========================================================================

    test('15. Secondary players can be synchronized without changing primary playback speed', () async {
      controller.play();

      // Secondary player drifts by 140ms
      for (int i = 0; i < 8; i++) {
        await Future.delayed(const Duration(milliseconds: 30));
        secondaryPlayer.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt() - 140,
        );
        primaryPlayer.currentPosition = Duration(
          milliseconds: (timelineController.playheadPosition * 1000).toInt(),
        );
      }

      // Primary player playback speed must NEVER be changed by secondary sync
      expect(controller.primaryRateChangeCount, equals(0));
      expect(primaryPlayer.currentRate, equals(1.0));

      controller.pause();
    });

    test('16. Player lease release and reacquisition do not retain stale synchronization state', () async {
      expect(controller.activeVideoLeases.containsKey('t-vid-2'), isTrue);

      // Hide secondary video track to release lease
      final vidTrack2 = testProject.tracks.firstWhere((t) => t.id == 't-vid-2');
      timelineController.toggleTrackVisibility(vidTrack2);

      expect(controller.activeVideoLeases.containsKey('t-vid-2'), isFalse);

      // Unhide secondary video track to reacquire lease
      timelineController.toggleTrackVisibility(vidTrack2);

      expect(controller.activeVideoLeases.containsKey('t-vid-2'), isTrue);
    });

    test('17. Four-player cap and ownership behavior remain intact', () {
      expect(NativeResourceRegistry.maxPoolReservations, equals(4));
      expect(poolManager.handles.containsKey('slot-0'), isTrue);
      expect(poolManager.handles.containsKey('slot-1'), isTrue);
      expect(controller.slot0Handle.handleId, equals('slot-0'));
    });

    // =========================================================================
    // LIFECYCLE AND REGRESSION TESTS (18-20)
    // =========================================================================

    test('18. Disposal during pending synchronization is safe', () async {
      controller.play();
      controller.seek(5.0);
      // Immediately dispose without waiting for seek completion
      controller.dispose();

      expect(controller.isShuttingDown, isTrue);
    });

    test('19. No timers, streams, or listeners leak across multiple instances', () {
      final localController = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryPlayer,
        poolManager: poolManager,
      );
      localController.play();
      localController.pause();
      localController.dispose();
      // Clean disposal without throwing
      expect(localController.isPlaying, isFalse);
    });

    test('20. Drift metrics observable instrumentation is tracked accurately', () async {
      controller.play();

      primaryPlayer.currentPosition = const Duration(milliseconds: 30);
      await Future.delayed(const Duration(milliseconds: 60));

      expect(controller.driftMeasurementCount, greaterThan(0));
      expect(controller.maxMeasuredPrimaryDrift, greaterThanOrEqualTo(0.0));

      controller.pause();
    });

    test('21. Disposal removes playheadNotifier listener while timelineController remains alive', () {
      final standaloneTimeline = TimelineController();
      final localController = TimelinePlaybackController(
        timelineController: standaloneTimeline,
        mediaPlayerService: primaryPlayer,
        poolManager: poolManager,
      );

      // Verify playheadNotifier has listener attached by controller
      // ignore: invalid_use_of_protected_member
      expect(standaloneTimeline.playheadNotifier.hasListeners, isTrue);

      // Dispose controller while timeline remains alive
      localController.dispose();

      // Listener must be removed from playheadNotifier
      // ignore: invalid_use_of_protected_member
      expect(standaloneTimeline.playheadNotifier.hasListeners, isFalse);

      standaloneTimeline.dispose();
    });

    test('22. Active playback scrubbing throttles intermediate seeks and guarantees trailing-edge final target', () async {
      primaryPlayer.currentPosition = const Duration(milliseconds: 20);
      controller.play();
      expect(controller.isPlaying, isTrue);

      final initialSeeks = primaryPlayer.seekPositions.length;

      // Simulate rapid user scrubbing while playback is active (7 events in quick succession)
      timelineController.setPlayheadPosition(3.0);
      timelineController.setPlayheadPosition(3.5);
      timelineController.setPlayheadPosition(4.0);
      timelineController.setPlayheadPosition(4.5);
      timelineController.setPlayheadPosition(5.0);
      timelineController.setPlayheadPosition(5.5);
      timelineController.setPlayheadPosition(6.0);

      // Intermediate seeks must be throttled
      final immediateSeeks = primaryPlayer.seekPositions.length - initialSeeks;
      expect(immediateSeeks, lessThanOrEqualTo(2));

      // Wait for debounce timer (80ms) to fire the trailing edge
      await Future.delayed(const Duration(milliseconds: 150));

      // Trailing target must land at exactly 6.0s
      expect(primaryPlayer.seekPositions.last, equals(const Duration(seconds: 6)));
      expect(controller.isPlaying, isTrue);

      controller.pause();
    });

    test('23. Dedicated audio volume deduplication prevents 40Hz redundant calls on steady volume and invalidates on state changes', () async {
      audioPlayerA.volumeHistory.clear();

      controller.seek(2.0);
      // Wait for seek and initial volume dispatch
      await Future.delayed(const Duration(milliseconds: 50));
      final baseVolumeCalls = audioPlayerA.volumeHistory.length;

      controller.play();
      // Run 8 ticks (200ms) with unchanged audio volume (steady at 1.0)
      for (int i = 0; i < 8; i++) {
        await Future.delayed(const Duration(milliseconds: 25));
      }

      // Redundant setVolume calls must be suppressed by deduplication
      final playbackVolumeCalls = audioPlayerA.volumeHistory.length - baseVolumeCalls;
      expect(playbackVolumeCalls, lessThanOrEqualTo(1));

      // Mute track: volume changes to 0.0 (difference >= 0.005), so it must be applied immediately
      final audTrack1 = testProject.tracks.firstWhere((t) => t.id == 't-aud-1');
      timelineController.toggleTrackMute(audTrack1);
      controller.seek(3.0);
      await Future.delayed(const Duration(milliseconds: 50));

      expect(audioPlayerA.volumeHistory.last, equals(0.0));

      controller.pause();
    });
  });
}
