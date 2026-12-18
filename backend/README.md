# Python Backend

Minimal FastAPI backend serving local media processing, Groq Whisper transcription, Google Gemini highlight analysis, clip cutting, and multi-track timeline rendering for Clip Editor.

## Setup Instructions (Windows)

1. Create a virtual environment inside `backend`:
   ```cmd
   python -m venv venv
   ```
2. Activate the virtual environment:
   ```cmd
   .\venv\Scripts\activate
   ```
3. Install runtime dependencies (`requirements.txt`) or development/testing/security tools (`requirements-dev.txt`):
   ```cmd
   pip install -r requirements.txt
   pip install -r requirements-dev.txt
   ```
4. Ensure `ffmpeg` and `ffprobe` are installed on `PATH` (or configured via `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`).
5. Run the server manually for local development:
   - Authenticated (set `CLIP_EDITOR_SESSION_TOKEN` or supply token via `--auth-token-stdin`):
     ```cmd
     set CLIP_EDITOR_SESSION_TOKEN=your-local-dev-token
     python main.py --port 8000
     ```
   - Unauthenticated local-dev mode (allows Flutter discovery to adopt port `8000` without stdin token handoff):
     ```cmd
     python main.py --port 8000 --allow-unauthenticated
     ```

## Security Model

- **Loopback only:** Binds exclusively to `127.0.0.1`.
- **Host-header validation:** Rejects non-loopback `Host` headers (`403 Forbidden`) to prevent DNS rebinding.
- **Per-session authentication:** Protected endpoints require `X-Clip-Editor-Token` when authentication is enabled (default). When launched by the Flutter app, a cryptographically random token is passed over `stdin` (`--auth-token-stdin`) rather than CLI arguments.
- **Input & path safety:** Strict hex color validation (`normalize_drawtext_color`), clip ID path-traversal containment inside `ClipEditorExports\`, FFmpeg subtitle-path escaping, explicit bounded subprocess/HTTP timeouts, and argument-array (`shell=False`) invocation.
- **Media tool resolution:** Resolves `ffmpeg` and `ffprobe` via `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`, bundled `tools\ffmpeg\bin\` sidecars, or system `PATH`.

## API Endpoints & Configuration

- `GET /health`: Health and FFmpeg/ffprobe readiness check (reports `auth_required` without exposing host filesystem paths or raw stderr).
- `POST /transcribe`: Extracts 10-minute `16 kHz` mono MP3 audio chunks using FFmpeg (staying within Groq's 25 MB limit) and transcribes via the Groq Whisper API (`whisper-large-v3`). No local Whisper model weights are required.
- `POST /analyze-highlights`: Analyzes transcript segments to suggest short-form clip candidates via Google Gemini (`google-genai` SDK).
  - Supports `exclude_clips` non-repetition filtering and automatic chunked consolidation for long transcripts.
  - The Gemini API key can be supplied in the request body or via `GEMINI_API_KEY` (request key takes priority).
  - Model selection defaults to `gemini-3.5-flash-lite` and can be overridden via `GEMINI_MODEL`.
- `POST /export-clips`: Exports approved highlight clips with FFmpeg into a `ClipEditorExports` folder next to the source video.
- `POST /render-timeline`, `GET /render-timeline/{job_id}`, `POST /render-timeline/{job_id}/cancel`: Asynchronous multi-track timeline rendering, progress polling, watchdog timeout cleanup, and cancellation.

See root [../.env.example](../.env.example) and [../README.md](../README.md#environment-variable-configuration) for all supported environment variables.

## Running Tests & Security Checks

From the repository root or `backend` directory:
```cmd
pytest -q
bandit -r . -x venv,test_main.py,test_timeline_renderer.py,conftest.py -ll
pip-audit -r requirements.txt
```
