class Segment {
  final String id;
  final Duration startTime;
  final Duration endTime;
  final String topic;
  final String summary;
  final List<String> keyPoints;

  Segment({
    required this.id,
    required this.startTime,
    required this.endTime,
    required this.topic,
    required this.summary,
    required this.keyPoints,
  });
}
