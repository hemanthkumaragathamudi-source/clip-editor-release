import 'dart:convert';
import 'package:uuid/uuid.dart';
import '../models/project_models.dart';
import '../../models/transcript_item.dart';

/// Represents a parsed subtitle/caption entry.
class CaptionEntry {
  final int index;
  final double startTimeSeconds;
  final double endTimeSeconds;
  final String text;

  double get durationSeconds =>
      (endTimeSeconds - startTimeSeconds).clamp(0.0, double.infinity);

  CaptionEntry({
    required this.index,
    required this.startTimeSeconds,
    required this.endTimeSeconds,
    required this.text,
  });

  @override
  String toString() =>
      'CaptionEntry(#$index, $startTimeSeconds->$endTimeSeconds, "$text")';
}

/// Service to parse and generate SubRip (.srt) subtitles and convert them into timeline clips.
class SrtParser {
  /// Parses standard .srt subtitle text into a list of [CaptionEntry].
  static List<CaptionEntry> parseSrt(String srtContent) {
    final List<CaptionEntry> entries = [];
    if (srtContent.trim().isEmpty) return entries;

    // Normalize newlines and strip BOM if present
    final normalized = srtContent
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\uFEFF', '');

    final blocks = normalized.split(RegExp(r'\n\s*\n'));

    for (final block in blocks) {
      final lines = block
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isEmpty) continue;

      int lineIdx = 0;
      int entryIndex = entries.length + 1;

      // First line might be integer index
      final parsedIndex = int.tryParse(lines[0]);
      if (parsedIndex != null) {
        entryIndex = parsedIndex;
        lineIdx = 1;
      }

      if (lineIdx >= lines.length) continue;

      // Next line should be timestamp: "00:01:20,000 --> 00:01:23,500"
      final timeLine = lines[lineIdx];
      final timeParts = timeLine.split(RegExp(r'\s*-->\s*'));
      if (timeParts.length < 2) continue;

      final startSec = _parseTimestamp(timeParts[0]);
      final endSec = _parseTimestamp(timeParts[1]);
      if (startSec == null || endSec == null) continue;

      lineIdx++;
      final textLines = lines.sublist(lineIdx);
      final text = textLines.join('\n').trim();

      if (text.isNotEmpty) {
        entries.add(
          CaptionEntry(
            index: entryIndex,
            startTimeSeconds: startSec,
            endTimeSeconds: endSec,
            text: text,
          ),
        );
      }
    }

    return entries;
  }

  /// Converts a timestamp string like "00:01:23,456" or "00:01:23.456" into seconds.
  static double? _parseTimestamp(String raw) {
    final clean = raw.trim().replaceAll(',', '.');
    final parts = clean.split(':');
    if (parts.length == 3) {
      final hours = double.tryParse(parts[0]);
      final mins = double.tryParse(parts[1]);
      final secs = double.tryParse(parts[2]);
      if (hours != null && mins != null && secs != null) {
        return (hours * 3600.0) + (mins * 60.0) + secs;
      }
    } else if (parts.length == 2) {
      final mins = double.tryParse(parts[0]);
      final secs = double.tryParse(parts[1]);
      if (mins != null && secs != null) {
        return (mins * 60.0) + secs;
      }
    }
    return null;
  }

  /// Formats seconds into SRT timestamp string: "00:00:00,000".
  static String formatTimestamp(double seconds) {
    final totalMs = (seconds * 1000).round().clamp(0, 359999999);
    final hours = totalMs ~/ 3600000;
    final mins = (totalMs % 3600000) ~/ 60000;
    final secs = (totalMs % 60000) ~/ 1000;
    final ms = totalMs % 1000;

    final hStr = hours.toString().padLeft(2, '0');
    final mStr = mins.toString().padLeft(2, '0');
    final sStr = secs.toString().padLeft(2, '0');
    final msStr = ms.toString().padLeft(3, '0');

    return '$hStr:$mStr:$sStr,$msStr';
  }

  /// Serializes a list of [CaptionEntry] into standard SRT format.
  static String toSrt(List<CaptionEntry> entries) {
    final buffer = StringBuffer();
    for (int i = 0; i < entries.length; i++) {
      final e = entries[i];
      buffer.writeln('${i + 1}');
      buffer.writeln(
        '${formatTimestamp(e.startTimeSeconds)} --> ${formatTimestamp(e.endTimeSeconds)}',
      );
      buffer.writeln(e.text);
      buffer.writeln();
    }
    return buffer.toString().trimRight();
  }

  /// Converts a list of [CaptionEntry] into [TimelineClip]s configured with [CaptionSegment].
  static List<TimelineClip> entriesToTimelineClips(List<CaptionEntry> entries) {
    return entries.map((entry) {
      final duration = entry.durationSeconds > 0 ? entry.durationSeconds : 2.0;
      return TimelineClip(
        id: const Uuid().v4(),
        mediaAssetId: '',
        timelineStartTime: entry.startTimeSeconds,
        sourceStartTime: 0.0,
        sourceDuration: duration,
        captionConfig: CaptionSegment(
          text: entry.text,
          startOffset: 0.0,
          duration: duration,
        ),
      );
    }).toList();
  }

  /// Converts AI Clip Studio's [TranscriptItem] list into caption [TimelineClip]s.
  static List<TimelineClip> transcriptsToTimelineClips(
    List<TranscriptItem> transcripts,
  ) {
    return transcripts.map((item) {
      final startSec = item.startTime.inMilliseconds / 1000.0;
      final endSec = item.endTime.inMilliseconds / 1000.0;
      final duration = (endSec - startSec).clamp(0.1, double.infinity);

      return TimelineClip(
        id: const Uuid().v4(),
        mediaAssetId: '',
        timelineStartTime: startSec,
        sourceStartTime: 0.0,
        sourceDuration: duration,
        captionConfig: CaptionSegment(
          text: item.text.trim(),
          startOffset: 0.0,
          duration: duration,
        ),
      );
    }).toList();
  }

  /// Parses Whisper JSON transcription export into a list of [CaptionEntry].
  static List<CaptionEntry> parseWhisperJson(String jsonString) {
    final List<CaptionEntry> entries = [];
    try {
      final dynamic decoded = jsonDecode(jsonString);
      List<dynamic>? segments;
      if (decoded is List) {
        segments = decoded;
      } else if (decoded is Map<String, dynamic>) {
        segments = decoded['segments'] as List<dynamic>?;
      }

      if (segments != null) {
        for (int i = 0; i < segments.length; i++) {
          final seg = segments[i] as Map<String, dynamic>;
          final start = (seg['start'] as num?)?.toDouble() ?? 0.0;
          final end = (seg['end'] as num?)?.toDouble() ?? (start + 2.0);
          final text = (seg['text'] as String?)?.trim() ?? '';
          if (text.isNotEmpty) {
            entries.add(
              CaptionEntry(
                index: i + 1,
                startTimeSeconds: start,
                endTimeSeconds: end,
                text: text,
              ),
            );
          }
        }
      }
    } catch (_) {}
    return entries;
  }
}
