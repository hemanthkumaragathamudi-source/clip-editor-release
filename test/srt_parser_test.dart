import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/services/srt_parser.dart';
import 'package:clip_editor/models/transcript_item.dart';

void main() {
  group('SrtParser Tests', () {
    const sampleSrt = '''
1
00:00:01,250 --> 00:00:03,750
Welcome to Clip Editor!

2
00:00:04,000 --> 00:00:07,500
Line one of subtitle.
Line two of subtitle.

3
00:01:10.500 --> 00:01:15.000
Dot formatted timestamp.
''';

    test('parseSrt correctly parses blocks and timestamps', () {
      final entries = SrtParser.parseSrt(sampleSrt);

      expect(entries.length, 3);

      expect(entries[0].index, 1);
      expect(entries[0].startTimeSeconds, closeTo(1.25, 0.001));
      expect(entries[0].endTimeSeconds, closeTo(3.75, 0.001));
      expect(entries[0].durationSeconds, closeTo(2.5, 0.001));
      expect(entries[0].text, 'Welcome to Clip Editor!');

      expect(entries[1].index, 2);
      expect(entries[1].startTimeSeconds, closeTo(4.0, 0.001));
      expect(entries[1].endTimeSeconds, closeTo(7.5, 0.001));
      expect(entries[1].text, 'Line one of subtitle.\nLine two of subtitle.');

      expect(entries[2].index, 3);
      expect(entries[2].startTimeSeconds, closeTo(70.5, 0.001));
      expect(entries[2].endTimeSeconds, closeTo(75.0, 0.001));
      expect(entries[2].text, 'Dot formatted timestamp.');
    });

    test('toSrt formats entries back into valid SRT string', () {
      final entries = [
        CaptionEntry(
          index: 1,
          startTimeSeconds: 1.5,
          endTimeSeconds: 4.25,
          text: 'Hello World',
        ),
      ];

      final srt = SrtParser.toSrt(entries);
      expect(srt, contains('1'));
      expect(srt, contains('00:00:01,500 --> 00:00:04,250'));
      expect(srt, contains('Hello World'));

      final reparsed = SrtParser.parseSrt(srt);
      expect(reparsed.length, 1);
      expect(reparsed[0].text, 'Hello World');
      expect(reparsed[0].startTimeSeconds, closeTo(1.5, 0.001));
    });

    test('entriesToTimelineClips converts entries to valid TimelineClips', () {
      final entries = [
        CaptionEntry(
          index: 1,
          startTimeSeconds: 5.0,
          endTimeSeconds: 8.0,
          text: 'Caption Clip Test',
        ),
      ];

      final clips = SrtParser.entriesToTimelineClips(entries);
      expect(clips.length, 1);
      expect(clips[0].timelineStartTime, 5.0);
      expect(clips[0].sourceDuration, 3.0);
      expect(clips[0].captionConfig, isNotNull);
      expect(clips[0].captionConfig!.text, 'Caption Clip Test');
    });

    test('transcriptsToTimelineClips converts Whisper TranscriptItem list', () {
      final transcripts = [
        TranscriptItem(
          startTime: const Duration(seconds: 2),
          endTime: const Duration(seconds: 6),
          text: 'Whisper Segment',
        ),
      ];

      final clips = SrtParser.transcriptsToTimelineClips(transcripts);
      expect(clips.length, 1);
      expect(clips[0].timelineStartTime, 2.0);
      expect(clips[0].sourceDuration, 4.0);
      expect(clips[0].captionConfig?.text, 'Whisper Segment');
    });

    test('parseWhisperJson parses JSON segment list', () {
      const jsonStr = '''
      {
        "segments": [
          {"start": 10.0, "end": 14.5, "text": "AI generated caption."}
        ]
      }
      ''';

      final entries = SrtParser.parseWhisperJson(jsonStr);
      expect(entries.length, 1);
      expect(entries[0].startTimeSeconds, 10.0);
      expect(entries[0].endTimeSeconds, 14.5);
      expect(entries[0].text, 'AI generated caption.');
    });

    test('handles empty or invalid SRT string gracefully', () {
      expect(SrtParser.parseSrt(''), isEmpty);
      expect(SrtParser.parseSrt('   \n\n   '), isEmpty);
      expect(SrtParser.parseSrt('Invalid header without times'), isEmpty);
    });
  });
}
