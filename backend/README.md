# Python Backend

Minimal FastAPI backend to serve as the local server for Clip Editor.

## Setup Instructions (Windows)

1. Create a virtual environment:
   ```cmd
   python -m venv venv
   ```
2. Activate the virtual environment:
   ```cmd
   .\venv\Scripts\activate
   ```
3. Install dependencies:
   ```cmd
   pip install -r requirements.txt
   ```
4. Run the server:
   ```cmd
   python main.py --port 8000
   ```
   (You can pass any other port using the `--port` argument to avoid conflicts)

## API Endpoints

- `GET /health`: Health check endpoint.
- `POST /transcribe`: Uploads a video file, extracts its audio chunks using FFmpeg, and retrieves transcripts via the Groq Whisper API.
- `POST /analyze-highlights`: Analyzes a transcript to generate promising short-form video clip candidates (e.g. for YouTube Shorts or Instagram Reels) via Google Gemini (`google-genai` SDK).
  - Features strict non-repetition support using an `exclude_clips` array.
  - Automatically divides long transcripts into manageable chunks with overlap while preserving original timestamps, before globally deduplicating and ranking final candidates.
  - Ensures robust validation to catch provider errors, malformed outputs, and logical inconsistencies. Use `requested_count` to define the maximum number of candidates returned (between 1 and 20).
  - Keeps the backend stateless. Session history logic remains the responsibility of the client layer.
  - The Gemini API key can be supplied in the request body or configured through the `GEMINI_API_KEY` environment variable. A request-level key takes priority over the environment variable. Model selection defaults to `gemini-3.5-flash-lite` and can be overridden via `CLIP_EDITOR_GEMINI_MODEL`. If Gemini returns malformed outputs for chunks, it safely drops malformed candidates and warns with a `notice` in the response rather than fabricating fallback clips.

## Running Tests

From the `backend` directory, run:
```cmd
pytest
```
