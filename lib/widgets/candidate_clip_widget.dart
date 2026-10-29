import 'package:flutter/material.dart';
import '../models/analysis_models.dart';

class CandidateClipWidget extends StatelessWidget {
  final HighlightCandidate candidate;
  final bool isSelected;
  final ValueChanged<bool?> onChanged;

  const CandidateClipWidget({
    super.key,
    required this.candidate,
    required this.isSelected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16.0),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Checkbox(value: isSelected, onChanged: onChanged),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '#${candidate.rank} - ${candidate.suggestedTitle}',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Time: ${candidate.startTime.toStringAsFixed(2)}s - ${candidate.endTime.toStringAsFixed(2)}s (Duration: ${candidate.estimatedDurationSeconds.toStringAsFixed(2)}s)',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text(
                        'Score: ${candidate.overallScore.toStringAsFixed(1)}/10',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: Colors.green[700],
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  candidate.clipId,
                  style: Theme.of(
                    context,
                  ).textTheme.labelSmall?.copyWith(color: Colors.grey),
                ),
              ],
            ),
            const Divider(),
            _buildSection(context, 'Rationale', candidate.scoreRationale),
            _buildSection(context, 'Core Moment', candidate.coreMoment),
            _buildSection(
              context,
              'Why It Could Work',
              candidate.whyItCouldWork,
            ),
            _buildSection(context, 'Hook Assessment', candidate.hookAssessment),
            if (candidate.suggestedOnScreenHook != null &&
                candidate.suggestedOnScreenHook!.isNotEmpty)
              _buildSection(
                context,
                'On-Screen Hook',
                candidate.suggestedOnScreenHook!,
              ),
            _buildSection(
              context,
              'Transcript',
              'Opening: "${candidate.openingWords}"\nClosing: "${candidate.closingWords}"',
            ),
            _buildSection(context, 'Editing Notes', candidate.editingNotes),
            _buildSection(
              context,
              'Context/Risk Notes',
              candidate.contextOrRiskNotes,
            ),

            const SizedBox(height: 8),
            ExpansionTile(
              title: Text(
                'Score Breakdown',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold),
              ),
              childrenPadding: const EdgeInsets.symmetric(
                horizontal: 16.0,
                vertical: 8.0,
              ),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildScoreRow(
                  'Hook Strength',
                  candidate.scoreBreakdown.hookStrength,
                ),
                _buildScoreRow(
                  'Retention Potential',
                  candidate.scoreBreakdown.retentionPotential,
                ),
                _buildScoreRow(
                  'Emotional Impact',
                  candidate.scoreBreakdown.emotionalImpactOrUsefulness,
                ),
                _buildScoreRow(
                  'Standalone Clarity',
                  candidate.scoreBreakdown.standaloneClarity,
                ),
                _buildScoreRow(
                  'Shareability',
                  candidate.scoreBreakdown.shareabilityOrDiscussionPotential,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection(BuildContext context, String title, String content) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.bold,
              color: Colors.blueGrey,
            ),
          ),
          const SizedBox(height: 2),
          Text(content, style: Theme.of(context).textTheme.bodyMedium),
        ],
      ),
    );
  }

  Widget _buildScoreRow(String title, double score) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(title, style: const TextStyle(fontSize: 12)),
          Text(
            score.toStringAsFixed(1),
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}
