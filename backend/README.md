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
- `POST /analyze-highlights`: Analyzes a transcript to generate promising short-form video clip candidates (e.g. for YouTube Shorts or Instagram Reels) via Groq's chat completion API.
  - Features strict non-repetition support using an `exclude_clips` array.
  - Automatically divides long transcripts into manageable chunks with overlap while preserving original timestamps, before globally deduplicating and ranking final candidates.
  - Ensures robust validation to catch provider errors, malformed outputs, and logical inconsistencies. Use `requested_count` to define the maximum number of candidates returned (between 1 and 20).
  - Keeps the backend stateless. Session history logic remains the responsibility of the client layer.
  - Requires the `api_key` in the request body. If the Groq provider fails or returns malformed outputs for chunks, it safely drops malformed candidates and warns with a `notice` in the response rather than fabricating fallback clips.

## Running Tests

From the `backend` directory, run:
```cmd
pytest
```
