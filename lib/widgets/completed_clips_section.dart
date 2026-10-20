import 'package:flutter/material.dart';

class CompletedClipsSection extends StatelessWidget {
  final List<String> completedClips;
  final VoidCallback onOpenFolder;

  const CompletedClipsSection({
    super.key,
    required this.completedClips,
    required this.onOpenFolder,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Completed Clips',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                TextButton.icon(
                  onPressed: onOpenFolder,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('Open Folder'),
                ),
              ],
            ),
            const SizedBox(height: 8.0),
            if (completedClips.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Text(
                  'No clips exported yet.',
                  style: TextStyle(
                    fontStyle: FontStyle.italic,
                    color: Colors.grey,
                  ),
                  textAlign: TextAlign.center,
                ),
              )
            else
              ListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: completedClips.length,
                itemBuilder: (context, index) {
                  return ListTile(
                    leading: const Icon(Icons.video_file),
                    title: Text(completedClips[index]),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
