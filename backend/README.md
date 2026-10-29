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

## Running Tests

From the `backend` directory, run:
```cmd
pytest
```
