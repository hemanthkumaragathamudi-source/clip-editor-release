# Clip Editor

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Platform: Windows](https://img.shields.io/badge/Platform-Windows%2010%2F11-0078D6.svg)](#windows-installation-portable-release)
[![Flutter: 3.47+](https://img.shields.io/badge/Flutter-3.47.4-02569B.svg)](#flutter-setup)
[![Python: 3.14](https://img.shields.io/badge/Python-3.14-3776AB.svg)](#python-backend-setup)
[![Backend: FastAPI](https://img.shields.io/badge/Backend-FastAPI-009688.svg)](#architecture-overview)

Clip Editor is a Windows desktop AI-assisted video editor built with **Flutter/Dart** and a local **Python/FastAPI + FFmpeg** media backend. It combines an **AI Clip Studio** (speech-to-text transcription via Groq Whisper and highlight candidate discovery via Google Gemini) with a dark-mode **Multi-Track Video Editor** for manual refinement, overlays, captions, and local FFmpeg rendering.

---

## Table of Contents

- [Problem Solved](#problem-solved)
- [Features & Current Implementation Status](#features--current-implementation-status)
- [Screenshots](#screenshots)
- [Technology Stack](#technology-stack)
- [Architecture Overview](#architecture-overview)
- [Application Workflow](#application-workflow)
- [Windows Installation (Portable Release)](#windows-installation-portable-release)
- [Development Environment Setup](#development-environment-setup)
  - [Python Backend Setup](#python-backend-setup)
  - [Flutter Setup](#flutter-setup)
  - [FFmpeg Installation & Configuration](#ffmpeg-installation--configuration)
- [AI & Transcription Configuration](#ai--transcription-configuration)
  - [Whisper Configuration & Model Requirements](#whisper-configuration--model-requirements)
  - [Gemini API Configuration](#gemini-api-configuration)
  - [Groq API Configuration](#groq-api-configuration)
- [Environment Variable Configuration](#environment-variable-configuration)
- [Running Locally & Running Tests](#running-locally--running-tests)
- [Windows Release Packaging](#windows-release-packaging)
- [Troubleshooting](#troubleshooting)
- [Security & Privacy](#security--privacy)
- [License & Third-Party Notices](#license--third-party-notices)
- [Contributing](#contributing)
- [Known Limitations & Planned Features](#known-limitations--planned-features)

---

## Problem Solved

Turning long-form recordings into short clips or polished timeline edits often requires either heavy proprietary cloud editors that upload full raw video files or manual FFmpeg command-line scripting. Clip Editor keeps video decoding, previewing, trimming, compositing, and export execution **local on your machine with FFmpeg and `libmpv`**, while optionally sending only compressed audio chunks (for transcription) and transcript segments (for highlight discovery) to user-configured APIs—and always requiring explicit user review before any export is written.

---

## Features & Current Implementation Status

| Area | Implemented Capabilities | Current Status / Notes |
|---|---|---|
| **AI Clip Studio** | Local video import & `libmpv` preview; FFmpeg audio chunking; Groq `whisper-large-v3` transcription; Google Gemini highlight ranking with exclusion history; user-approved batch clip export to `ClipEditorExports\` | Implemented (`lib/screens/clip_editor_screen.dart`). Requires user-supplied Groq/Gemini keys for AI calls. |
| **Multi-Track Video Editor** | Multi-track timeline (`video`, `audio`, `caption`, `text`); drag/trim/split/snap; playback speed, opacity, transforms & fades; undo/redo command history; project save/load (`.clipproj` / `.json`) with relative path recovery | Implemented (`lib/editor/`). |
| **Media Visualization** | Async video filmstrip thumbnails, audio peak waveforms, and `ffprobe` duration probing via shared `MediaToolResolver` | Implemented (`lib/editor/services/`). |
| **Text & Captions** | On-screen text overlays with validated hex colors (`#RRGGBB` / `#RRGGBBAA`); caption tracks supporting `.srt`, Whisper JSON, or AI Clip Studio transcripts | Implemented. `Effects` tab in asset panel is currently a UI placeholder. |
| **Timeline Rendering** | Async FFmpeg rendering (`.mp4`, `.mkv`, `.mov`, `.webm`) with progress, ETA, timeout watchdog, job eviction, and cancellation | Implemented (`backend/timeline_renderer.py`). Defaults output to Windows `Videos` (then `Documents`). |
| **Process & Credential Security** | Win32 Job Object process guardian (`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`); `--auth-token-stdin` per-launch token; loopback `Host` header check; Windows Credential Manager (`flutter_secure_storage`) | Implemented (`WindowsProcessGuardian`, `backend/main.py`). |
| **Desktop Target** | Windows desktop app, tests, and standalone portable packager (`scripts/package_windows_release.ps1`) | **Windows Desktop primary.** macOS/Linux bundles not yet provided. |

---

## Screenshots

### AI Clip Studio
Manage Groq and Gemini API keys (stored securely in Windows Credential Manager), import local video, transcribe speech, review AI highlight candidates, and export approved clips:

![Clip Editor — AI Clip Studio](docs/screenshots/ai_clip_studio.png)

### Multi-Track Video Editor
Edit video, audio, caption, and text tracks with live preview, properties panel, undo/redo, project persistence, and async timeline export:

![Clip Editor — Multi-Track Video Editor](docs/screenshots/video_editor.png)

---

## Technology Stack

- **Desktop Frontend:** Flutter (`3.47.4` tested), Dart (`^3.11.0`), `media_kit` + `media_kit_video` + `media_kit_libs_video` (`libmpv` + ANGLE), `flutter_secure_storage`, `file_picker`, `desktop_drop`, `http`, `path`, `uuid`.
- **Local Media Backend:** Python `3.14`, FastAPI, Uvicorn, Pydantic v2, HTTPX, `google-genai` SDK.
- **Media Engine & Cloud APIs:** External `ffmpeg` / `ffprobe` (`9.x` / `8.x` compatible), Groq OpenAI-compatible Whisper API (`whisper-large-v3`), Google Gemini API (`gemini-3.5-flash-lite` default).
- **CI & Security Tooling:** GitHub Actions (`Backend Tests`, `Flutter Tests` on `windows-latest`, `Security Checks`), `pytest`, `flutter analyze`, `flutter test`, `bandit`, `pip-audit`, `gitleaks`.

---

## Architecture Overview

```mermaid
flowchart LR
    UI["Flutter Windows App<br/>(clip_editor.exe)"]
    WCM["Windows Credential<br/>Manager"]
    JOB["Win32 Job Object<br/>(WindowsProcessGuardian)"]
    API["Local FastAPI Backend<br/>127.0.0.1:&lt;port&gt;"]
    FF["FFmpeg / ffprobe<br/>(MediaToolResolver)"]
    GROQ["Groq Whisper API<br/>(Optional Cloud)"]
    GEM["Google Gemini API<br/>(Optional Cloud)"]

    UI <-->|"Read/Write API Keys"| WCM
    UI -->|"Spawns + stdin token"| JOB
    JOB -->|"Auto-terminates on exit"| API
    UI <-->|"HTTP + X-Clip-Editor-Token"| API
    API -->|"shell=False arg arrays"| FF
    UI -->|"Filmstrip / Waveform / Probe"| FF
    API -->|"10-min MP3 audio chunks"| GROQ
    API -->|"Transcript segments only"| GEM
```

- **Frontend (`lib/`):** Manages UI state, timeline command history (`Undo`/`Redo`), secure key persistence, and `MediaPlayerService` (`NativeMediaPlayerService` at runtime, `MockMediaPlayerService` in headless widget tests).
- **Managed Lifecycle (`lib/services/backend_service.dart`, `windows_process_guardian.dart`):** Spawns the Python backend on `127.0.0.1` using an ephemeral free port, passes a per-session random token via `stdin` (`--auth-token-stdin`) rather than CLI flags, and binds the child process to a Win32 Job Object so closing the window terminates orphaned Python/FFmpeg processes cleanly.
- **Backend (`backend/main.py`, `backend/timeline_renderer.py`):** Enforces loopback `Host` header validation (`403`) and `X-Clip-Editor-Token` authentication (`401`) on protected endpoints (`/transcribe`, `/analyze-highlights`, `/export-clips`, `/render-timeline*`), sanitizes filenames/clip IDs against path traversal, validates overlay hex colors, escapes subtitle paths, and applies explicit timeouts to HTTP calls and FFmpeg subprocesses.

---

## Application Workflow

1. **Launch:** Opening Clip Editor automatically launches the local FastAPI backend and probes `ffmpeg`/`ffprobe` readiness (`Backend Connected` badge in the top bar).
2. **Option A — AI Clip Studio:**
   - Save optional Groq and/or Gemini API keys in **Settings** (persisted in Windows Credential Manager).
   - Select a local `.mp4`, `.mkv`, `.avi`, or `.mov` file and preview it locally.
   - Click **Transcribe Video** to extract 10-minute mono MP3 chunks locally and receive timestamped segments from Groq Whisper.
   - Click **Analyze Highlights** to obtain ranked short-form candidates from Gemini (subsequent runs exclude previously generated intervals via `exclude_clips`).
   - Review candidates, check approved clips, and click **Create Clips** to cut and save `.mp4` clips into `ClipEditorExports\` beside the source video.
3. **Option B — Multi-Track Video Editor:**
   - Switch to **Video Editor** in the left navigation rail.
   - Import media assets, drag/arrange clips on `VIDEO`, `AUDIO`, `CAPTION`, and `TEXT` tracks, trim/split/snap, import `.srt` or Whisper `.json` captions, or add styled text overlays.
   - Click **Export Video**, choose target resolution/aspect/FPS and output path (defaults to your Windows `Videos` folder), monitor progress/ETA or cancel cleanly, and reveal the finished file in Windows Explorer.

---

## Windows Installation (Portable Release)

When running a packaged portable Windows distribution (built via `scripts/package_windows_release.ps1`):

1. Install **FFmpeg & ffprobe** on your system `PATH` (unless using a custom package staged with `-BundleFfmpeg`):
   ```powershell
   winget install Gyan.FFmpeg
   ```
   Open a new terminal and verify `ffmpeg -version` and `ffprobe -version` succeed.
2. Keep all files in the extracted release folder together (`clip_editor.exe`, DLLs, `data\`, `backend\`, `LICENSE`, `THIRD_PARTY_NOTICES.md`, `DEPLOYMENT_README.txt`).
3. Double-click **`clip_editor.exe`** to launch.
4. *(Optional)* Enter your Groq and/or Gemini API keys under **AI Clip Studio -> Settings**. Keys are never pre-packaged and are stored locally in Windows Credential Manager.

> **Note:** Portable packages are self-contained application folders, not MSI/EXE system installers. Do not delete the `backend\` or `data\` subdirectories alongside `clip_editor.exe`.

---

## Development Environment Setup

### Prerequisites
- **OS:** Windows 10 or Windows 11 (x64)
- **Visual Studio Build Tools:** Desktop development with C++ workload (`flutter doctor -v` should report no missing Windows toolchain components)
- **Flutter SDK:** `3.47.4` (`stable` channel, Windows desktop enabled)
- **Python:** `3.14` (with `venv` and `pip`)
- **FFmpeg & ffprobe:** Available on `PATH`, in `<AppDir>\tools\ffmpeg\bin\`, or via environment overrides
- **Git:** 2.40+

### Python Backend Setup

```powershell
cd backend
python -m venv venv
.\venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt
cd ..
```

Runtime-only production dependencies live in [backend/requirements.txt](backend/requirements.txt), while test/security tools (`pytest`, `bandit`, `pip-audit`) are separated into [backend/requirements-dev.txt](backend/requirements-dev.txt).

### Flutter Setup

```powershell
flutter config --enable-windows-desktop
flutter pub get
flutter doctor
```

### FFmpeg Installation & Configuration

1. Install FFmpeg via WinGet (or download a shared Windows build):
   ```powershell
   winget install Gyan.FFmpeg
   ```
2. Tool resolution order (consistent across Dart `MediaToolResolver` and Python `discover_media_executable`):
   1. `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH` environment variables (must point to existing executables)
   2. Bundled sidecar directories relative to the executable/backend (`tools\ffmpeg\bin\`, `tools\ffmpeg\`, or executable directory)
   3. System `PATH` lookup

---

## AI & Transcription Configuration

### Whisper Configuration & Model Requirements
- **No local Whisper `.pt` model files are required or bundled.**
- Automatic speech-to-text transcription extracts compressed mono MP3 audio (`16 kHz`, 10-minute segments) locally via FFmpeg so each chunk fits comfortably within Groq's **25 MB** API upload limit, and sends those chunks to Groq's hosted **`whisper-large-v3`** endpoint (`POST /transcribe`).
- Alternatively, you can work **100% offline** in the Video Editor by importing local `.srt` or Whisper `.json` subtitle files directly onto caption tracks.

### Gemini API Configuration
1. Obtain an API key from [Google AI Studio](https://aistudio.google.com/).
2. Paste it into **Gemini API Key** under **AI Clip Studio -> Settings** (saved to Windows Credential Manager), or export `GEMINI_API_KEY` for backend testing.
3. Default model is **`gemini-3.5-flash-lite`** (override with `GEMINI_MODEL`). Long transcripts automatically split into chunks and consolidate with bounded retries and exponential backoff.

### Groq API Configuration
1. Obtain an API key from [Groq Console](https://console.groq.com/).
2. Paste it into **Groq API Key** under **AI Clip Studio -> Settings** (stored in Windows Credential Manager).
3. Request timeouts default to `180.0s` read / `15.0s` connect (`CLIP_EDITOR_GROQ_TIMEOUT_SECONDS`, `CLIP_EDITOR_GROQ_CONNECT_TIMEOUT_SECONDS`).

---

## Environment Variable Configuration

All optional variables are documented with safe placeholders in [.env.example](.env.example). Never commit `.env` files containing real keys.

| Variable | Default | Purpose |
|---|---|---|
| `GEMINI_API_KEY` | *(unset)* | Optional fallback Gemini API key when not supplied in request body |
| `GEMINI_MODEL` | `gemini-3.5-flash-lite` | Google Gemini model ID for highlight analysis |
| `CLIP_EDITOR_GEMINI_TIMEOUT_MS` | `120000` | Gemini HTTP request timeout (ms) |
| `CLIP_EDITOR_GEMINI_RETRY_BASE_DELAY` | `1.0` | Base delay (seconds) for retryable Gemini 429/5xx errors |
| `CLIP_EDITOR_GROQ_TIMEOUT_SECONDS` | `180.0` | Groq Whisper total read timeout (seconds) |
| `CLIP_EDITOR_GROQ_CONNECT_TIMEOUT_SECONDS` | `15.0` | Groq HTTP connect timeout (seconds) |
| `CLIP_EDITOR_FFMPEG_PATH` | *(auto-detect)* | Explicit path override to `ffmpeg.exe` |
| `CLIP_EDITOR_FFPROBE_PATH` | *(auto-detect)* | Explicit path override to `ffprobe.exe` |
| `CLIP_EDITOR_MEDIA_TOOL_CHECK_TIMEOUT_SECONDS` | `5.0` | `/health` readiness `-version` timeout |
| `CLIP_EDITOR_MEDIA_TOOL_CACHE_TTL_SECONDS` | `30.0` | `/health` readiness probe cache TTL |
| `CLIP_EDITOR_FFMPEG_AUDIO_TIMEOUT_SECONDS` | `300.0` | FFmpeg audio extraction timeout for transcription |
| `CLIP_EDITOR_FFMPEG_EXPORT_TIMEOUT_SECONDS` | `300.0` | Per-clip FFmpeg export timeout |
| `CLIP_EDITOR_RENDER_TIMEOUT_SECONDS` | `3600.0` | Full timeline render watchdog timeout (seconds) |
| `CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS` | `3600.0` | Completed/failed/cancelled render job retention TTL |
| `CLIP_EDITOR_RENDER_JOB_MAX_RETAINED` | `100` | Maximum settled render jobs kept in memory |
| `CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS` | `30.0` | Minimum interval between render job cleanup sweeps |
| `CLIP_EDITOR_SESSION_TOKEN` | *(stdin handoff)* | Manual local-dev session token when launching `backend/main.py` directly |

---

## Running Locally & Running Tests

### Run the Desktop Application
```powershell
flutter run -d windows
```
*(In standard launch, `clip_editor.exe` manages its own Python backend process. For manual backend debugging on port `8000`, see [backend/README.md](backend/README.md).)*

### Run Test Suites & Security Checks

**Backend tests, vulnerability audit, and static security scan:**
```powershell
backend\venv\Scripts\python.exe -m pytest backend -q
pip-audit -r backend\requirements.txt
bandit -r backend -x backend\venv,backend\test_main.py,backend\test_timeline_renderer.py,backend\conftest.py -ll
```

**Flutter analysis and tests:**
```powershell
flutter analyze --no-pub
flutter test --no-pub
```
*(Flutter unit/widget tests inject `MockMediaPlayerService` so they execute without `libmpv-2.dll` on `PATH`.)*

**Secret scan (when `gitleaks` is installed locally):**
```powershell
gitleaks detect --source . --redact --config .gitleaks.toml
gitleaks git . --log-opts="main" --redact --config .gitleaks.toml
```

---

## Windows Release Packaging

Build a self-contained portable Windows folder under `build\windows\x64\runner\Release` (or pass `-OutputDir <path>`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts\package_windows_release.ps1
```

The packaging script:
1. Runs `flutter build windows --release --no-pub` (unless `-SkipFlutterBuild` is passed).
2. Stages `backend\main.py`, `backend\timeline_renderer.py`, `backend\requirements.txt`, and an isolated CPython runtime (`python.exe`, `python314.dll`, stdlib, `DLLs`, runtime `site-packages`, and a `._pth` isolation file), excluding development/test packages (`pytest`, `pluggy`, `iniconfig`, `pygments`, `pip`, `bandit`).
3. Copies `LICENSE` and `THIRD_PARTY_NOTICES.md`, and generates `DEPLOYMENT_README.txt` inside the package folder.
4. Verifies standalone backend CLI and runtime module imports.
5. Leaves external GPLv3 FFmpeg unbundled by default; pass `-BundleFfmpeg` (optionally with `-FfmpegBinDir`) **only** if distributing under GPLv3 compliance with the upstream FFmpeg notice files.

---

## Troubleshooting

- **`Backend Disconnected` or startup error:** Verify `backend\venv\Scripts\python.exe` exists in development builds (or `backend\runtime\python.exe` in packaged builds) and install backend requirements cleanly.
- **`ffmpeg` / `ffprobe` not found or `/health` degraded:** Ensure `ffmpeg.exe` and `ffprobe.exe` are on `PATH`, in `<AppDir>\tools\ffmpeg\bin\`, or set `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`. Restart the terminal/IDE after `winget install Gyan.FFmpeg`.
- **Windows Release build fails with `MSB4018` / `MAX_PATH` (>260 chars):** Visual Studio `media_kit` extraction targets create deep intermediate `.tlog` paths. Clone into a short path (e.g., `C:\Projects\clip-editor`) or enable Windows long paths.
- **Groq or Gemini errors (`401`, `429`, `504`):** Check your API key in Settings, inspect rate limits/quotas on your provider dashboard, or increase `CLIP_EDITOR_GEMINI_TIMEOUT_MS` / `CLIP_EDITOR_GROQ_TIMEOUT_SECONDS`.

---

## Security & Privacy

- **Localhost isolation:** The Python backend binds only to `127.0.0.1`, validates loopback `Host` headers, and authenticates protected routes with a per-launch cryptographic token passed via `stdin` (never via CLI args).
- **Credential storage:** User API keys are stored locally in Windows Credential Manager via `flutter_secure_storage`; `.env` files are gitignored and never packaged.
- **Media privacy:** Raw video rendering stays offline with FFmpeg. External APIs receive only compressed 10-minute audio chunks (when transcribing via Groq) or transcript text (when analyzing highlights via Gemini).
- **Vulnerability reporting:** Please do not disclose security vulnerabilities in public issues before maintainer review. Report concerns privately via GitHub Security Advisories or directly to the repository maintainer.

---

## License & Third-Party Notices

- Clip Editor's original source code is licensed under the **[MIT License](LICENSE)**.
- Third-party dependencies, native libraries (`libmpv`, `ANGLE`), external tools (`FFmpeg`/`ffprobe`), and cloud AI services remain governed by their own licenses. See **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)** for full details, including **GPLv3** obligations if bundling `Gyan.FFmpeg` with `-BundleFfmpeg` and upstream **LGPLv2.1+/GPLv2+** terms for `libmpv-2.dll`.

---

## Contributing

Contributions are welcome! Please read **[CONTRIBUTING.md](CONTRIBUTING.md)** for setup details, branching conventions, required local checks, and security guidelines before opening a pull request.

---

## Known Limitations & Planned Features

- **Windows-only desktop packaging:** Process guardianship (`WindowsProcessGuardian`) and `package_windows_release.ps1` target Windows desktop; macOS/Linux desktop bundles are not yet packaged or tested.
- **External AI dependencies:** Built-in transcription and highlight discovery require internet connectivity and user-supplied Groq/Gemini keys; local offline Whisper/LLM inference is not currently integrated (offline `.srt` / `.json` caption import is supported).
- **UI placeholder tabs:** The `Effects` asset-library tab in the Video Editor UI is currently a visual placeholder.
- **FFmpeg external prerequisite by default:** Users must have `ffmpeg` and `ffprobe` installed unless a custom build explicitly stages binaries via `-BundleFfmpeg` with GPLv3 notices.
