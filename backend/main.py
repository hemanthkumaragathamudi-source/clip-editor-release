import argparse
import uvicorn
import os
import shutil
from typing import List, Optional
from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel

app = FastAPI()

class TranscriptionRequest(BaseModel):
    file_path: str

class Segment(BaseModel):
    id: str
    start_time: float
    end_time: float
    topic: str
    summary: str
    key_points: List[str]

class TranscriptionResponse(BaseModel):
    segments: List[Segment]

@app.get("/health")
def health_check():
    return {"status": "ok"}

SUPPORTED_FORMATS = {".mp4", ".mkv", ".avi", ".mov"}

def validate_video_file(file_path: str):
    if not os.path.exists(file_path):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="File does not exist."
        )
    if not os.path.isfile(file_path):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Path is not a file."
        )

    ext = os.path.splitext(file_path)[1].lower()
    if ext not in SUPPORTED_FORMATS:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail=f"Unsupported file format. Supported formats: {', '.join(SUPPORTED_FORMATS)}"
        )

def check_ffmpeg():
    if not shutil.which("ffmpeg"):
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="FFmpeg is not installed or not found in PATH. Please install FFmpeg to process media."
        )

@app.post("/transcribe", response_model=TranscriptionResponse)
def transcribe_video(request: TranscriptionRequest):
    check_ffmpeg()
    validate_video_file(request.file_path)

    # Dummy transcription provider implementation
    # Later this will be replaced with real Whisper API (e.g. Groq free tier) or a local provider
    dummy_segments = [
        Segment(
            id="seg_1",
            start_time=135.0, # 2 min 15 sec
            end_time=340.0,   # 5 min 40 sec
            topic="Introduction to Flutter",
            summary="Speaker explains the basic concepts of Flutter and its advantages.",
            key_points=["Cross-platform", "Hot Reload", "Widget tree"]
        ),
        Segment(
            id="seg_2",
            start_time=920.0, # 15 min 20 sec
            end_time=1090.0,  # 18 min 10 sec
            topic="State Management",
            summary="A deep dive into managing state using Provider and Riverpod.",
            key_points=["Provider", "Riverpod", "StatefulWidget vs StatelessWidget"]
        )
    ]

    return TranscriptionResponse(segments=dummy_segments)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Clip Editor Backend")
    parser.add_argument("--port", type=int, default=8000, help="Port to run the server on")
    args = parser.parse_args()

    uvicorn.run(app, host="127.0.0.1", port=args.port)
