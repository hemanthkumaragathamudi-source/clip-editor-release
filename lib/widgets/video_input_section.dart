import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

class VideoInputSection extends StatelessWidget {
  final String? filePath;
  final bool isLoading;
  final VoidCallback onSelectVideo;
  final TextEditingController apiKeyController;
  final FocusNode apiKeyFocusNode;
  final VoidCallback onClearApiKey;
  final ValueChanged<String>? onApiKeyChanged;

  const VideoInputSection({
    super.key,
    this.filePath,
    this.isLoading = false,
    required this.onSelectVideo,
    required this.apiKeyController,
    required this.apiKeyFocusNode,
    required this.onClearApiKey,
    this.onApiKeyChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.all(16.0),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Settings', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16.0),
            TextField(
              controller: apiKeyController,
              focusNode: apiKeyFocusNode,
              onChanged: onApiKeyChanged,
              onSubmitted: (_) => apiKeyFocusNode.unfocus(),
              decoration: InputDecoration(
                labelText: 'Groq API Key',
                border: const OutlineInputBorder(),
                hintText: 'Enter your Groq Whisper API Key',
                suffixIcon: IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: onClearApiKey,
                  tooltip: 'Clear API Key',
                ),
              ),
              obscureText: true,
            ),
            const SizedBox(height: 24.0),
            Text('Video Input', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 16.0),
            Row(
              children: [
                ElevatedButton.icon(
                  onPressed: onSelectVideo,
                  icon: const Icon(Icons.file_upload),
                  label: const Text('Select Video'),
                ),
                const SizedBox(width: 16.0),
                Expanded(
                  child: isLoading
                      ? const Align(
                          alignment: Alignment.centerLeft,
                          child: CircularProgressIndicator(),
                        )
                      : filePath != null
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'File: ${p.basename(filePath!)}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              'Path: $filePath',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        )
                      : const Text(
                          'No video selected. (Placeholder UI)',
                          style: TextStyle(
                            fontStyle: FontStyle.italic,
                            color: Colors.grey,
                          ),
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
