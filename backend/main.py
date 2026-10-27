import argparse
import uvicorn
import os
import shutil
import tempfile
import subprocess
import glob
import httpx
from typing import List, Optional
from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel

app = FastAPI()

class TranscriptionRequest(BaseModel):
    file_path: str
    api_key: Optional[str] = None

class TranscriptItem(BaseModel):
    start_time: float
    end_time: float
    text: str

class TranscriptionResponse(BaseModel):
    segments: List[TranscriptItem]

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

def extract_audio_chunks(video_path: str, output_dir: str) -> List[str]:
    """
    Extracts audio from video and chunks it into 10-minute (600 seconds) mp3 files.
    Groq Whisper API limits file size to 25MB. A 10-minute 16kHz mono mp3 is well within this limit.
    """
    output_pattern = os.path.join(output_dir, "chunk_%03d.mp3")
    command = [
        "ffmpeg",
        "-i", video_path,
        "-f", "segment",
        "-segment_time", "600",
        "-c:a", "libmp3lame",
        "-ar", "16000",
        "-ac", "1",
        "-vn",
        output_pattern
    ]

    try:
        subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except subprocess.CalledProcessError as e:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to extract audio from video using FFmpeg."
        )

    chunks = sorted(glob.glob(os.path.join(output_dir, "chunk_*.mp3")))
    return chunks

@app.post("/transcribe", response_model=TranscriptionResponse)
def transcribe_video(request: TranscriptionRequest):
    check_ffmpeg()
    validate_video_file(request.file_path)

    if not request.api_key or not request.api_key.strip():
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="API key is required for transcription."
        )

    all_segments = []
    chunk_duration = 600.0  # 10 minutes

    with tempfile.TemporaryDirectory() as temp_dir:
        chunks = extract_audio_chunks(request.file_path, temp_dir)

        headers = {
            "Authorization": f"Bearer {request.api_key.strip()}"
        }

        for i, chunk_path in enumerate(chunks):
            time_offset = i * chunk_duration

            with open(chunk_path, "rb") as audio_file:
                files = {
                    "file": (os.path.basename(chunk_path), audio_file, "audio/mpeg")
                }
                data = {
                    "model": "whisper-large-v3",
                    "response_format": "verbose_json"
                }

                try:
                    with httpx.Client(timeout=180.0) as client:
                        response = client.post(
                            "https://api.groq.com/openai/v1/audio/transcriptions",
                            headers=headers,
                            data=data,
                            files=files
                        )
                except httpx.RequestError as e:
                    raise HTTPException(
                        status_code=status.HTTP_502_BAD_GATEWAY,
                        detail=f"Failed to communicate with transcription API: {str(e)}"
                    )

                if response.status_code != 200:
                    try:
                        error_detail = response.json().get("error", {}).get("message", response.text)
                    except:
                        error_detail = response.text

                    if response.status_code == 401:
                         raise HTTPException(
                             status_code=status.HTTP_401_UNAUTHORIZED,
                             detail="Invalid API key."
                         )

                    raise HTTPException(
                        status_code=status.HTTP_502_BAD_GATEWAY,
                        detail=f"Transcription API returned an error: {error_detail}"
                    )

                result_json = response.json()
                segments = result_json.get("segments", [])

                for seg in segments:
                    start_time = seg.get("start")
                    end_time = seg.get("end")
                    text = seg.get("text", "").strip()

                    if start_time is not None and end_time is not None and text:
                        all_segments.append(
                            TranscriptItem(
                                start_time=start_time + time_offset,
                                end_time=end_time + time_offset,
                                text=text
                            )
                        )

    return TranscriptionResponse(segments=all_segments)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Clip Editor Backend")
    parser.add_argument("--port", type=int, default=8000, help="Port to run the server on")
    args = parser.parse_args()

    uvicorn.run(app, host="127.0.0.1", port=args.port)
