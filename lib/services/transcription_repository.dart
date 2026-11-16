import '../models/transcript_item.dart';

/// In-memory repository that retains transcription results from AI Clip Studio
/// or file imports so other editor screens can access and import them as captions.
class TranscriptionRepository {
  static final TranscriptionRepository _instance =
      TranscriptionRepository._internal();
  factory TranscriptionRepository() => _instance;
  static TranscriptionRepository get instance => _instance;

  TranscriptionRepository._internal();

  List<TranscriptItem> _latestTranscripts = [];

  List<TranscriptItem> get latestTranscripts =>
      List.unmodifiable(_latestTranscripts);

  bool get hasTranscripts => _latestTranscripts.isNotEmpty;

  void setTranscripts(List<TranscriptItem> items) {
    _latestTranscripts = List.from(items);
  }

  void clear() {
    _latestTranscripts.clear();
  }
}
