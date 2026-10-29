import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/models/analysis_models.dart';

void main() {
  group('Analysis Models fromJson/toJson tests', () {
    test('ExcludedClip serialization', () {
      final json = {
        'id': 'c1',
        'start_time': 10.5,
        'end_time': 15.2,
        'opening_words': 'hello',
        'closing_words': 'world',
        'topic': 'intro',
      };

      final clip = ExcludedClip.fromJson(json);
      expect(clip.id, 'c1');
      expect(clip.startTime, 10.5);
      expect(clip.endTime, 15.2);
      expect(clip.openingWords, 'hello');
      expect(clip.closingWords, 'world');
      expect(clip.topic, 'intro');

      final toJ = clip.toJson();
      expect(toJ['id'], 'c1');
    });

    test('ScoreBreakdown serialization', () {
      final json = {
        'hook_strength': 8.5,
        'retention_potential': 9.0,
        'emotional_impact_or_usefulness': 7.5,
        'standalone_clarity': 8.0,
        'shareability_or_discussion_potential': 9.5,
      };

      final breakdown = ScoreBreakdown.fromJson(json);
      expect(breakdown.hookStrength, 8.5);
      expect(breakdown.shareabilityOrDiscussionPotential, 9.5);

      final toJ = breakdown.toJson();
      expect(toJ['hook_strength'], 8.5);
    });

    test('HighlightCandidate serialization with optionals', () {
      final json = {
        'rank': 1,
        'clip_id': 'C01',
        'suggested_title': 'Awesome Clip',
        'start_time': 1.0,
        'end_time': 10.0,
        'estimated_duration_seconds': 9.0,
        'opening_words': 'start',
        'closing_words': 'end',
        'core_moment': 'middle',
        'why_it_could_work': 'reason',
        'hook_assessment': 'good',
        'suggested_on_screen_hook': null, // test nullable
        'editing_notes': 'notes',
        'context_or_risk_notes': 'risks',
        'overall_score': 8.8,
        'score_rationale': 'rationale',
        'score_breakdown': {
          'hook_strength': 1.0,
          'retention_potential': 1.0,
          'emotional_impact_or_usefulness': 1.0,
          'standalone_clarity': 1.0,
          'shareability_or_discussion_potential': 1.0,
        },
      };

      final candidate = HighlightCandidate.fromJson(json);
      expect(candidate.suggestedTitle, 'Awesome Clip');
      expect(candidate.suggestedOnScreenHook, isNull);
      expect(candidate.scoreBreakdown.hookStrength, 1.0);

      final toJ = candidate.toJson();
      expect(toJ['suggested_on_screen_hook'], isNull);
      expect(toJ['clip_id'], 'C01');
    });

    test('AnalyzeHighlightsResponse serialization', () {
      final json = {'candidates': [], 'notice': 'Test notice'};

      final res = AnalyzeHighlightsResponse.fromJson(json);
      expect(res.candidates, isEmpty);
      expect(res.notice, 'Test notice');

      final toJ = res.toJson();
      expect(toJ['notice'], 'Test notice');
    });
  });
}
