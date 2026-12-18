# Clip Editor

Clip Editor is a Windows desktop AI-assisted video editing application built with Flutter/Dart and a local Python/FastAPI media backend.

## Current Features

- **AI Clip Studio:**
  - Open and preview local video files (`media_kit` / `libmpv`).
  - Extract audio locally with FFmpeg and transcribe speech via the Groq Whisper API (`whisper-large-v3`).
  - Analyze transcripts with Google Gemini (`google-genai`) to generate ranked highlight clip suggestions with exclusion history for iterative discovery.
  - Export user-selected clips locally into a `ClipEditorExports` directory beside the source video.
- **Multi-Track Video Editor:**
  - Edit multi-track timelines (`video`, `audio`, `caption`, and `text` tracks) with trimming, splitting, snapping, playback speed, transforms, opacity, and fades.
  - Automatic filmstrip thumbnail generation, audio waveform extraction, and isolated duration probing via FFmpeg/ffprobe.
  - Import captions from `.srt` files, Whisper JSON, or AI Clip Studio transcripts, and style on-screen text overlays.
  - Save and load projects (`.clipproj` / `.json`) with relative media path recovery.
  - Render full timeline exports (`.mp4`, `.mkv`, `.mov`, `.webm`) asynchronously with real-time progress, ETA, and cancellation.

## Architecture

- **Desktop Frontend (Flutter / Dart):** Renders the UI, manages project state, stores user-supplied API keys in Windows Credential Manager via `flutter_secure_storage`, and manages the backend process lifecycle (`WindowsProcessGuardian` using a Win32 Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`).
- **Local Backend (Python / FastAPI):** Binds exclusively to `127.0.0.1` on an ephemeral port (or adopts a compatible local dev server on port `8000` if unauthenticated), validates loopback `Host` headers, authenticates requests via a per-launch random `X-Clip-Editor-Token` passed over `stdin`, and executes FFmpeg/ffprobe subprocesses safely without shell invocation.

## Requirements (Windows)

1. **Flutter SDK** (configured for Windows desktop: `flutter doctor`).
2. **Python 3.14** (or compatible Python 3) for the local backend.
3. **FFmpeg & ffprobe** available via:
   - `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`, or
   - Bundled `<AppDir>\tools\ffmpeg\bin\`, or
   - System `PATH` (e.g., `winget install Gyan.FFmpeg`).

## Setup & Running Locally

1. Clone the repository.
2. Install Flutter dependencies:
   ```cmd
   flutter pub get
   ```
3. Set up the Python backend virtual environment:
   ```cmd
   cd backend
   python -m venv venv
   venv\Scripts\activate
   pip install -r requirements-dev.txt
   cd ..
   ```
4. *(Optional)* Review `.env.example` for supported backend environment variables (`GEMINI_API_KEY`, `GEMINI_MODEL`, timeouts, and FFmpeg path overrides). Never commit real `.env` files.
5. Run the desktop app:
   ```cmd
   flutter run -d windows
   ```
6. Enter your **Groq API Key** (free tier at [Groq Console](https://console.groq.com/)) and/or **Gemini API Key** (from [Google AI Studio](https://aistudio.google.com/)) in the AI Clip Studio settings panel. Keys are stored locally in Windows Credential Manager, never hardcoded in the repository.

## Packaging a Standalone Windows Release

Use the packaging script to build the Windows release executable and stage an isolated Python runtime beside it:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\package_windows_release.ps1
```

Pass `-BundleFfmpeg` (with `-FfmpegBinDir` if needed) only if you intend to redistribute FFmpeg binaries in accordance with FFmpeg's GPLv3 license terms.

## Running Tests & Security Checks

### Flutter
```cmd
flutter analyze --no-pub
flutter test --no-pub
```
*(Note: Flutter unit/widget tests use `MockMediaPlayerService` so they run cleanly without `libmpv-2.dll` on PATH.)*

### Python Backend
```cmd
backend\venv\Scripts\python.exe -m pytest backend -q
bandit -r backend -x backend\venv,backend\test_main.py,backend\test_timeline_renderer.py,backend\conftest.py -ll
pip-audit -r backend\requirements.txt
```

## Privacy & Rate Limits

- Video and audio processing happens locally with FFmpeg.
- Only extracted audio chunks (when using transcription) are sent to Groq, and only transcript text/timestamps (when using highlight analysis) are sent to Google Gemini. Do not upload sensitive or private media to external AI APIs without consent.

## Security Reporting

If you discover a security vulnerability, please do not disclose it in a public issue before maintainers can review it. Report it privately through GitHub Security Advisories or by contacting the repository maintainer directly.

## License

Clip Editor's original source code in this repository is licensed under the [MIT License](LICENSE).

Third-party tools and dependencies (such as FFmpeg/ffprobe, Whisper, Google GenAI, Groq SDKs, Python packages, and Flutter/Dart packages including `media_kit`/`libmpv`) remain governed by their respective licenses. If you distribute standalone builds that bundle FFmpeg binaries, ensure compliance with the bundled FFmpeg build's license (for example, GPLv3 or LGPL depending on the FFmpeg build used).
