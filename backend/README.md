# Python Backend

Minimal FastAPI backend serving local media processing, transcription, AI highlight analysis, and timeline rendering for Clip Editor.

## Setup Instructions (Windows)

1. Create a virtual environment inside `backend`:
   ```cmd
   python -m venv venv
   ```
2. Activate the virtual environment:
   ```cmd
   .\venv\Scripts\activate
   ```
3. Install runtime dependencies (or `requirements-dev.txt` for testing/security tools):
   ```cmd
   pip install -r requirements.txt
   pip install -r requirements-dev.txt
   ```
4. Run the server manually for local development:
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
- **Media tool resolution:** Resolves `ffmpeg` and `ffprobe` via `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`, bundled `tools\ffmpeg\bin\` sidecars, or system `PATH`.

## API Endpoints & Configuration

- `GET /health`: Health and FFmpeg/ffprobe readiness check (also reports `auth_required`).
- `POST /transcribe`: Extracts 10-minute mono MP3 audio chunks using FFmpeg and transcribes via the Groq Whisper API (`whisper-large-v3`).
- `POST /analyze-highlights`: Analyzes transcript segments to suggest short-form clip candidates via Google Gemini (`google-genai` SDK).
  - Supports `exclude_clips` non-repetition filtering and automatic chunked consolidation for long transcripts.
  - The Gemini API key can be supplied in the request body or via `GEMINI_API_KEY` (request key takes priority).
  - Model selection defaults to `gemini-3.5-flash-lite` and can be overridden via `GEMINI_MODEL`.
- `POST /export-clips`: Exports approved highlight clips with FFmpeg into a `ClipEditorExports` folder next to the source video.
- `POST /render-timeline`, `GET /render-timeline/{job_id}`, `POST /render-timeline/{job_id}/cancel`: Asynchronous multi-track timeline rendering, progress polling, and cancellation.

## Running Tests & Security Checks

From the repository root or `backend` directory:
```cmd
pytest -q
bandit -r . -x venv,test_main.py,test_timeline_renderer.py,conftest.py -ll
pip-audit -r requirements.txt
```
