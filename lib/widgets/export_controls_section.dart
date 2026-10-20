import 'package:flutter/material.dart';

class ExportControlsSection extends StatelessWidget {
  final int selectedCount;
  final VoidCallback onCreateClips;

  const ExportControlsSection({
    super.key,
    required this.selectedCount,
    required this.onCreateClips,
  });

  void _showApprovalDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: const Text('Confirm Export'),
          content: Text(
            'Are you sure you want to export $selectedCount clip${selectedCount == 1 ? '' : 's'}? (Illustrative action)',
          ),
          actions: <Widget>[
            TextButton(
              child: const Text('Cancel'),
              onPressed: () {
                Navigator.of(context).pop();
              },
            ),
            ElevatedButton(
              child: const Text('Approve & Export'),
              onPressed: () {
                Navigator.of(context).pop();
                onCreateClips();
              },
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text('$selectedCount clip${selectedCount == 1 ? '' : 's'} selected'),
          const SizedBox(width: 16.0),
          ElevatedButton.icon(
            onPressed: selectedCount > 0
                ? () => _showApprovalDialog(context)
                : null,
            icon: const Icon(Icons.movie_creation),
            label: const Text('Create Clips'),
          ),
        ],
      ),
    );
  }
}
