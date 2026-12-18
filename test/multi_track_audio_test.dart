import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/controllers/timeline_controller.dart';
import 'package:clip_editor/editor/controllers/timeline_playback_controller.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/services/media_player_service.dart';

class MockAudioPlayer implements MediaPlayerService {
  final List<String> openedPaths = [];
  final List<Duration> seekPositions = [];
  int playCount = 0;
  int pauseCount = 0;
  bool isDisposed = false;
  double _volume = 1.0;

  @override
  double get volume => _volume;

  @override
  void setVolume(double vol) {
    _volume = vol.clamp(0.0, 1.0);
  }

  Duration currentPosition = Duration.zero;
  @override
  Duration get position => seekPositions.isNotEmpty ? seekPositions.last : currentPosition;

  double currentRate = 1.0;
  final List<double> rateHistory = [];
  @override
  double get playbackRate => currentRate;

  @override
  void setPlaybackRate(double rate) {
    currentRate = rate;
    rateHistory.add(rate);
  }

  @override
  void initialize() {}

  @override
  void dispose() {
    isDisposed = true;
  }

  @override
  void open(String path) {
    openedPaths.add(path);
  }

  @override
  void play() {
    playCount++;
  }

  @override
  void pause() {
    pauseCount++;
  }

  @override
  void seek(Duration position) {
    seekPositions.add(position);
  }

  @override
  Widget buildVideoWidget() => const SizedBox();

  @override
  Stream<Duration> get positionStream => const Stream.empty();

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<bool> get isPlayingStream => const Stream.empty();
}

void main() {
  group('Multi-track Audio Playback & Mixing Tests', () {
    late TimelineController timelineController;
    late MockAudioPlayer primaryVideoPlayer;
    final Map<String, MockAudioPlayer> createdSecondaryPlayers = {};

    setUp(() {
      timelineController = TimelineController();
      primaryVideoPlayer = MockAudioPlayer();
      createdSecondaryPlayers.clear();
    });

    TimelinePlaybackController createController(EditorProject project) {
      timelineController.setProject(project);
      return TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () {
          final p = MockAudioPlayer();
          createdSecondaryPlayers['player_${createdSecondaryPlayers.length}'] = p;
          return p;
        },
      );
    }

    test('calculateFadeFactor computes correct envelope', () {
      final clip = TimelineClip(
        id: 'clip-fade',
        mediaAssetId: 'a1',
        timelineStartTime: 10.0,
        sourceDuration: 10.0,
        fadeInSeconds: 2.0,
        fadeOutSeconds: 3.0,
      );

      final controller = createController(
        EditorProject(id: 'p1', name: 'P1', mediaAssets: [], tracks: []),
      );

      // Outside bounds
      expect(controller.calculateFadeFactor(clip, 9.9), 0.0);
      expect(controller.calculateFadeFactor(clip, 20.1), 0.0);

      // Fade in: from 10.0 to 12.0
      expect(controller.calculateFadeFactor(clip, 10.0), closeTo(0.0, 0.01));
      expect(controller.calculateFadeFactor(clip, 11.0), closeTo(0.5, 0.01));
      expect(controller.calculateFadeFactor(clip, 12.0), closeTo(1.0, 0.01));

      // Sustain: from 12.0 to 17.0
      expect(controller.calculateFadeFactor(clip, 14.0), closeTo(1.0, 0.01));

      // Fade out: from 17.0 to 20.0
      expect(controller.calculateFadeFactor(clip, 17.0), closeTo(1.0, 0.01));
      expect(controller.calculateFadeFactor(clip, 18.5), closeTo(0.5, 0.01));
      expect(controller.calculateFadeFactor(clip, 20.0), closeTo(0.0, 0.01));

      controller.dispose();
    });

    test('calculateEffectiveVolume respects track and clip mutes and volumes', () {
      final track = TimelineTrack(
        id: 't-aud',
        type: 'audio',
        volume: 0.8,
        isMuted: false,
        clips: [],
      );

      final clip = TimelineClip(
        id: 'c1',
        mediaAssetId: 'a1',
        timelineStartTime: 0.0,
        sourceDuration: 10.0,
        volume: 0.5,
        isMuted: false,
      );

      final controller = createController(
        EditorProject(id: 'p1', name: 'P1', mediaAssets: [], tracks: [track]),
      );

      // Normal effective volume: 0.8 * 0.5 = 0.4
      expect(controller.calculateEffectiveVolume(track, clip, 5.0), closeTo(0.4, 0.01));

      // Track muted -> 0.0
      track.isMuted = true;
      expect(controller.calculateEffectiveVolume(track, clip, 5.0), 0.0);
      track.isMuted = false;

      // Track hidden -> 0.0
      track.isHidden = true;
      expect(controller.calculateEffectiveVolume(track, clip, 5.0), 0.0);
      track.isHidden = false;

      // Clip muted -> 0.0
      final mutedClip = clip.copyWith(isMuted: true);
      expect(controller.calculateEffectiveVolume(track, mutedClip, 5.0), 0.0);

      controller.dispose();
    });

    test('Simultaneous audio track playback and sync with video', () {
      final videoAsset = MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 20.0);
      final audioAsset = MediaAsset(id: 'a1', path: 'music.mp3', type: 'audio', durationSeconds: 20.0);

      final videoClip = TimelineClip(
        id: 'cv1',
        mediaAssetId: 'v1',
        timelineStartTime: 0.0,
        sourceStartTime: 0.0,
        sourceDuration: 15.0,
      );

      final audioClip = TimelineClip(
        id: 'ca1',
        mediaAssetId: 'a1',
        timelineStartTime: 2.0,
        sourceStartTime: 5.0,
        sourceDuration: 10.0,
        volume: 0.7,
      );

      final videoTrack = TimelineTrack(id: 't-vid', type: 'video', clips: [videoClip]);
      final audioTrack = TimelineTrack(id: 't-aud', type: 'audio', clips: [audioClip]);

      final project = EditorProject(
        id: 'p-mix',
        name: 'Audio Mixing Test',
        mediaAssets: [videoAsset, audioAsset],
        tracks: [videoTrack, audioTrack],
      );

      final controller = createController(project);

      // Seek to 4.0s:
      // Video is at 4.0s into video.mp4
      // Audio clip is active (starts at 2.0s with sourceStartTime 5.0s -> source time = 5.0 + 2.0 = 7.0s)
      controller.seek(4.0);

      expect(primaryVideoPlayer.openedPaths, contains('video.mp4'));
      expect(primaryVideoPlayer.seekPositions.last.inMilliseconds, 4000);

      expect(controller.audioTrackPlayers.containsKey('t-aud'), isTrue);
      final audioPlayer = controller.audioTrackPlayers['t-aud'] as MockAudioPlayer;
      expect(audioPlayer.openedPaths, contains('music.mp3'));
      expect(audioPlayer.seekPositions.last.inMilliseconds, 7000);
      expect(audioPlayer.volume, closeTo(0.7, 0.01));

      // Play
      controller.play();
      expect(primaryVideoPlayer.playCount, greaterThan(0));
      expect(audioPlayer.playCount, greaterThan(0));

      // Pause
      controller.pause();
      expect(primaryVideoPlayer.pauseCount, greaterThan(0));
      expect(audioPlayer.pauseCount, greaterThan(0));

      controller.dispose();
      expect(audioPlayer.isDisposed, isTrue);
    });

    test('Audio player pauses during audio track gap while video continues', () {
      final videoAsset = MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 30.0);
      final audioAsset = MediaAsset(id: 'a1', path: 'bgm.mp3', type: 'audio', durationSeconds: 5.0);

      final videoClip = TimelineClip(
        id: 'cv1',
        mediaAssetId: 'v1',
        timelineStartTime: 0.0,
        sourceDuration: 25.0,
      );

      // Audio only from 5.0s to 10.0s
      final audioClip = TimelineClip(
        id: 'ca1',
        mediaAssetId: 'a1',
        timelineStartTime: 5.0,
        sourceDuration: 5.0,
      );

      final project = EditorProject(
        id: 'p-gap',
        name: 'Audio Gap',
        mediaAssets: [videoAsset, audioAsset],
        tracks: [
          TimelineTrack(id: 't-vid', type: 'video', clips: [videoClip]),
          TimelineTrack(id: 't-aud', type: 'audio', clips: [audioClip]),
        ],
      );

      final controller = createController(project);

      // Seek to 1.0s (Audio gap, video active)
      controller.seek(1.0);
      final audioPlayer = controller.audioTrackPlayers['t-aud'] as MockAudioPlayer?;
      // In gap, audio player should either not be playing or paused
      expect(audioPlayer?.playCount ?? 0, 0);

      // Seek to 7.0s (Audio clip active)
      controller.seek(7.0);
      final activeAudioPlayer = controller.audioTrackPlayers['t-aud'] as MockAudioPlayer;
      expect(activeAudioPlayer.openedPaths, contains('bgm.mp3'));
      expect(activeAudioPlayer.seekPositions.last.inMilliseconds, 2000);

      // Seek to 15.0s (Audio gap again)
      controller.seek(15.0);
      expect(activeAudioPlayer.pauseCount, greaterThan(0));

      controller.dispose();
    });

    test('Phase 3B-6: Audio clip boundary on one track does not force-seek unrelated continuous tracks', () async {
      final videoAsset = MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0);
      final audioAsset1 = MediaAsset(id: 'a1', path: 'sfx.mp3', type: 'audio', durationSeconds: 5.0);
      final audioAsset2 = MediaAsset(id: 'a2', path: 'bgm.mp3', type: 'audio', durationSeconds: 10.0);

      final project = EditorProject(
        id: 'p-3b6-audio-boundary',
        name: 'Audio Boundary Continuity',
        mediaAssets: [videoAsset, audioAsset1, audioAsset2],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(id: 'cv1', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
          TimelineTrack(
            id: 't-aud-transition',
            type: 'audio',
            clips: [
              TimelineClip(id: 'ca1', mediaAssetId: 'a1', timelineStartTime: 0.0, sourceDuration: 0.12),
              TimelineClip(id: 'ca2', mediaAssetId: 'a2', timelineStartTime: 0.12, sourceDuration: 5.0),
            ],
          ),
          TimelineTrack(
            id: 't-aud-continuous',
            type: 'audio',
            clips: [
              TimelineClip(id: 'cb1', mediaAssetId: 'a2', timelineStartTime: 0.0, sourceDuration: 8.0),
            ],
          ),
        ],
      );

      final playersByTrack = <int, MockAudioPlayer>{};
      int idx = 0;
      timelineController.setProject(project);
      final controller = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () {
          final p = MockAudioPlayer();
          playersByTrack[idx++] = p;
          return p;
        },
      );

      // Seek past 0.0 so primaryVideoPlayer.position > Duration.zero (skips 350ms startup buffer)
      controller.seek(0.05);
      controller.play();

      final transitionPlayer = playersByTrack[0]!;
      final continuousPlayer = playersByTrack[1]!;
      transitionPlayer.seekPositions.clear();
      continuousPlayer.seekPositions.clear();
      transitionPlayer.openedPaths.clear();
      continuousPlayer.openedPaths.clear();

      // Advance across 0.12s clip boundary on t-aud-transition while t-aud-continuous remains on cb1
      await Future<void>.delayed(const Duration(milliseconds: 140));

      expect(transitionPlayer.openedPaths, equals(['bgm.mp3']));
      expect(transitionPlayer.seekPositions.length, equals(1));
      expect(continuousPlayer.openedPaths, isEmpty);
      expect(continuousPlayer.seekPositions, isEmpty);

      controller.dispose();
    });

    test('Phase 3B-6: Multiple audio tracks crossing boundaries in the same tick sync once cleanly', () async {
      final videoAsset = MediaAsset(id: 'v1', path: 'video.mp4', type: 'video', durationSeconds: 10.0);
      final a1 = MediaAsset(id: 'a1', path: 'clip1.mp3', type: 'audio', durationSeconds: 5.0);
      final a2 = MediaAsset(id: 'a2', path: 'clip2.mp3', type: 'audio', durationSeconds: 5.0);

      final project = EditorProject(
        id: 'p-3b6-multi-boundary',
        name: 'Simultaneous Audio Transitions',
        mediaAssets: [videoAsset, a1, a2],
        tracks: [
          TimelineTrack(
            id: 't-vid',
            type: 'video',
            clips: [
              TimelineClip(id: 'cv1', mediaAssetId: 'v1', timelineStartTime: 0.0, sourceDuration: 10.0),
            ],
          ),
          TimelineTrack(
            id: 't-aud-1',
            type: 'audio',
            clips: [
              TimelineClip(id: 'ca1', mediaAssetId: 'a1', timelineStartTime: 0.0, sourceDuration: 0.12),
              TimelineClip(id: 'ca2', mediaAssetId: 'a2', timelineStartTime: 0.12, sourceDuration: 5.0),
            ],
          ),
          TimelineTrack(
            id: 't-aud-2',
            type: 'audio',
            clips: [
              TimelineClip(id: 'cb1', mediaAssetId: 'a1', timelineStartTime: 0.0, sourceDuration: 0.12),
              TimelineClip(id: 'cb2', mediaAssetId: 'a2', timelineStartTime: 0.12, sourceDuration: 5.0),
            ],
          ),
        ],
      );

      final players = <MockAudioPlayer>[];
      timelineController.setProject(project);
      final controller = TimelinePlaybackController(
        timelineController: timelineController,
        mediaPlayerService: primaryVideoPlayer,
        audioPlayerFactory: () {
          final p = MockAudioPlayer();
          players.add(p);
          return p;
        },
      );

      controller.seek(0.05);
      controller.play();

      for (final p in players) {
        p.seekPositions.clear();
        p.openedPaths.clear();
      }

      await Future<void>.delayed(const Duration(milliseconds: 140));

      expect(players.length, equals(2));
      expect(players[0].openedPaths, equals(['clip2.mp3']));
      expect(players[0].seekPositions.length, equals(1));
      expect(players[1].openedPaths, equals(['clip2.mp3']));
      expect(players[1].seekPositions.length, equals(1));

      controller.dispose();
    });
  });
}
