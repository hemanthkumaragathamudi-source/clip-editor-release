class ExcludedClip {
  final String id;
  final double startTime;
  final double endTime;
  final String openingWords;
  final String closingWords;
  final String topic;

  ExcludedClip({
    this.id = "",
    this.startTime = 0.0,
    this.endTime = 0.0,
    this.openingWords = "",
    this.closingWords = "",
    this.topic = "",
  });

  factory ExcludedClip.fromJson(Map<String, dynamic> json) {
    return ExcludedClip(
      id: json['id'] ?? "",
      startTime: (json['start_time'] as num?)?.toDouble() ?? 0.0,
      endTime: (json['end_time'] as num?)?.toDouble() ?? 0.0,
      openingWords: json['opening_words'] ?? "",
      closingWords: json['closing_words'] ?? "",
      topic: json['topic'] ?? "",
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'start_time': startTime,
      'end_time': endTime,
      'opening_words': openingWords,
      'closing_words': closingWords,
      'topic': topic,
    };
  }
}

class ScoreBreakdown {
  final double hookStrength;
  final double retentionPotential;
  final double emotionalImpactOrUsefulness;
  final double standaloneClarity;
  final double shareabilityOrDiscussionPotential;

  ScoreBreakdown({
    required this.hookStrength,
    required this.retentionPotential,
    required this.emotionalImpactOrUsefulness,
    required this.standaloneClarity,
    required this.shareabilityOrDiscussionPotential,
  });

  factory ScoreBreakdown.fromJson(Map<String, dynamic> json) {
    return ScoreBreakdown(
      hookStrength: (json['hook_strength'] as num?)?.toDouble() ?? 0.0,
      retentionPotential:
          (json['retention_potential'] as num?)?.toDouble() ?? 0.0,
      emotionalImpactOrUsefulness:
          (json['emotional_impact_or_usefulness'] as num?)?.toDouble() ?? 0.0,
      standaloneClarity:
          (json['standalone_clarity'] as num?)?.toDouble() ?? 0.0,
      shareabilityOrDiscussionPotential:
          (json['shareability_or_discussion_potential'] as num?)?.toDouble() ??
          0.0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'hook_strength': hookStrength,
      'retention_potential': retentionPotential,
      'emotional_impact_or_usefulness': emotionalImpactOrUsefulness,
      'standalone_clarity': standaloneClarity,
      'shareability_or_discussion_potential': shareabilityOrDiscussionPotential,
    };
  }
}

class HighlightCandidate {
  final int rank;
  final String clipId;
  final String suggestedTitle;
  final double startTime;
  final double endTime;
  final double estimatedDurationSeconds;
  final String openingWords;
  final String closingWords;
  final String coreMoment;
  final String whyItCouldWork;
  final String hookAssessment;
  final String? suggestedOnScreenHook;
  final String editingNotes;
  final String contextOrRiskNotes;
  final double overallScore;
  final String scoreRationale;
  final ScoreBreakdown scoreBreakdown;

  HighlightCandidate({
    this.rank = 0,
    this.clipId = "",
    required this.suggestedTitle,
    required this.startTime,
    required this.endTime,
    required this.estimatedDurationSeconds,
    required this.openingWords,
    required this.closingWords,
    required this.coreMoment,
    required this.whyItCouldWork,
    required this.hookAssessment,
    this.suggestedOnScreenHook,
    required this.editingNotes,
    required this.contextOrRiskNotes,
    required this.overallScore,
    required this.scoreRationale,
    required this.scoreBreakdown,
  });

  factory HighlightCandidate.fromJson(Map<String, dynamic> json) {
    return HighlightCandidate(
      rank: json['rank'] as int? ?? 0,
      clipId: json['clip_id'] as String? ?? "",
      suggestedTitle: json['suggested_title'] as String? ?? "",
      startTime: (json['start_time'] as num?)?.toDouble() ?? 0.0,
      endTime: (json['end_time'] as num?)?.toDouble() ?? 0.0,
      estimatedDurationSeconds:
          (json['estimated_duration_seconds'] as num?)?.toDouble() ?? 0.0,
      openingWords: json['opening_words'] as String? ?? "",
      closingWords: json['closing_words'] as String? ?? "",
      coreMoment: json['core_moment'] as String? ?? "",
      whyItCouldWork: json['why_it_could_work'] as String? ?? "",
      hookAssessment: json['hook_assessment'] as String? ?? "",
      suggestedOnScreenHook: json['suggested_on_screen_hook'] as String?,
      editingNotes: json['editing_notes'] as String? ?? "",
      contextOrRiskNotes: json['context_or_risk_notes'] as String? ?? "",
      overallScore: (json['overall_score'] as num?)?.toDouble() ?? 0.0,
      scoreRationale: json['score_rationale'] as String? ?? "",
      scoreBreakdown: json['score_breakdown'] != null
          ? ScoreBreakdown.fromJson(
              json['score_breakdown'] as Map<String, dynamic>,
            )
          : ScoreBreakdown(
              hookStrength: 0.0,
              retentionPotential: 0.0,
              emotionalImpactOrUsefulness: 0.0,
              standaloneClarity: 0.0,
              shareabilityOrDiscussionPotential: 0.0,
            ),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'rank': rank,
      'clip_id': clipId,
      'suggested_title': suggestedTitle,
      'start_time': startTime,
      'end_time': endTime,
      'estimated_duration_seconds': estimatedDurationSeconds,
      'opening_words': openingWords,
      'closing_words': closingWords,
      'core_moment': coreMoment,
      'why_it_could_work': whyItCouldWork,
      'hook_assessment': hookAssessment,
      'suggested_on_screen_hook': suggestedOnScreenHook,
      'editing_notes': editingNotes,
      'context_or_risk_notes': contextOrRiskNotes,
      'overall_score': overallScore,
      'score_rationale': scoreRationale,
      'score_breakdown': scoreBreakdown.toJson(),
    };
  }
}

class AnalyzeHighlightsResponse {
  final List<HighlightCandidate> candidates;
  final String? notice;

  AnalyzeHighlightsResponse({required this.candidates, this.notice});

  factory AnalyzeHighlightsResponse.fromJson(Map<String, dynamic> json) {
    var candidatesList = json['candidates'] as List<dynamic>? ?? [];
    List<HighlightCandidate> candidates = candidatesList
        .map((e) => HighlightCandidate.fromJson(e as Map<String, dynamic>))
        .toList();

    return AnalyzeHighlightsResponse(
      candidates: candidates,
      notice: json['notice'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'candidates': candidates.map((e) => e.toJson()).toList(),
      'notice': notice,
    };
  }
}
