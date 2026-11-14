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
  final ValueChanged<String>? onApiKeySubmitted;
  final TextEditingController geminiApiKeyController;
  final FocusNode geminiApiKeyFocusNode;
  final VoidCallback onClearGeminiApiKey;
  final ValueChanged<String>? onGeminiApiKeyChanged;
  final ValueChanged<String>? onGeminiApiKeySubmitted;

  const VideoInputSection({
    super.key,
    this.filePath,
    this.isLoading = false,
    required this.onSelectVideo,
    required this.apiKeyController,
    required this.apiKeyFocusNode,
    required this.onClearApiKey,
    this.onApiKeyChanged,
    this.onApiKeySubmitted,
    required this.geminiApiKeyController,
    required this.geminiApiKeyFocusNode,
    required this.onClearGeminiApiKey,
    this.onGeminiApiKeyChanged,
    this.onGeminiApiKeySubmitted,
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
              key: const Key('groq_api_key_field'),
              controller: apiKeyController,
              focusNode: apiKeyFocusNode,
              onChanged: onApiKeyChanged,
              onSubmitted: (value) {
                onApiKeySubmitted?.call(value);
                apiKeyFocusNode.unfocus();
              },
              decoration: InputDecoration(
                labelText: 'Groq API Key',
                border: const OutlineInputBorder(),
                hintText: 'Enter your Groq Whisper API Key',
                suffixIcon: IconButton(
                  key: const Key('clear_groq_api_key_button'),
                  icon: const Icon(Icons.clear),
                  onPressed: onClearApiKey,
                  tooltip: 'Clear API Key',
                ),
              ),
              obscureText: true,
            ),
            const SizedBox(height: 12.0),
            TextField(
              key: const Key('gemini_api_key_field'),
              controller: geminiApiKeyController,
              focusNode: geminiApiKeyFocusNode,
              onChanged: onGeminiApiKeyChanged,
              onSubmitted: (value) {
                onGeminiApiKeySubmitted?.call(value);
                geminiApiKeyFocusNode.unfocus();
              },
              decoration: InputDecoration(
                labelText: 'Gemini API Key',
                border: const OutlineInputBorder(),
                hintText: 'Enter your Google Gemini API Key',
                suffixIcon: IconButton(
                  key: const Key('clear_gemini_api_key_button'),
                  icon: const Icon(Icons.clear),
                  onPressed: onClearGeminiApiKey,
                  tooltip: 'Clear Gemini API Key',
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
