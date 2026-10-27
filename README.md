# Clip Editor

Clip Editor is a Windows desktop media-editing application under development, built with Flutter and Dart.

## Project goals

- Select and inspect local video files.
- Use AI APIs to transcribe speech and suggest interesting video highlights.
- Let users review, select, and approve clips before export.
- Process media locally with FFmpeg.
- Keep development and AI processing within a ₹0 budget using free tools and eligible free API tiers.

## Planned technology stack

- **Desktop UI:** Flutter and Dart
- **Backend:** Python
- **Speech transcription:** Whisper through Groq Free API (`whisper-large-v3`)
- **Media processing:** FFmpeg
- **Source control and coding workflow:** Git, GitHub, and Google Jules

## Setup Instructions (Windows)

1. Ensure **Flutter** is installed and correctly configured for Windows Desktop development (`flutter doctor`).
2. Ensure **Python 3** is installed and accessible in the system PATH.
3. Install **FFmpeg** and add it to your system PATH. The backend uses FFmpeg to process and extract audio from selected video files.
4. Clone the repository.
5. Create a virtual environment inside the `backend` folder and install requirements:
   ```cmd
   cd backend
   python -m venv venv
   venv\Scripts\activate
   pip install -r requirements.txt
   ```
6. Obtain a free API key from [Groq](https://console.groq.com/).
7. Run the application: `flutter run -d windows`.
8. Supply the API key via the application's UI settings panel before transcribing. The API key is securely saved on your machine using Windows Credential Manager.

## Running Tests

### Flutter Tests
The `media_kit` library relies on native OS-specific binaries (e.g., `libmpv-2.dll` on Windows).
To run the Flutter unit tests via `flutter test`, we utilize a Mock implementation `MockMediaPlayerService` which prevents `Cannot find libmpv-2.dll in your system %PATH%` errors and cleanly separates UI verification from native playback testing without requiring you to install additional DLLs onto your dev machine's PATH.

### Backend Tests
Python tests can be executed sequentially using `pytest`:
```cmd
cd backend
python -m pytest test_main.py
```

## Privacy & Rate Limits

- **Privacy:** Media files are processed locally via FFmpeg. However, extracted audio is sent to the Groq API for transcription. Do not use this tool on sensitive or private videos.
- **Limits:** We chunk audio into segments. Be aware that the Groq free tier API has rate limits (both requests per minute and tokens per minute). Large videos may exceed these limits. Audio files are limited to 25MB per chunk by Groq API.

## Development status

The initial Flutter Windows desktop application has been created and runs locally. AI integration, clip selection, and video export are planned development milestones.

## Project principles

- Never export clips without explicit user approval.
- Never modify the original source video.
- Never silently switch to paid API usage.
- Keep API keys and secrets out of source control.

## License

No license has been selected yet.
