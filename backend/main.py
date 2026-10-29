import argparse
import uvicorn
import os
import shutil
import tempfile
import subprocess
import glob
import httpx
import math
from typing import List, Optional
from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel, Field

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


class ExcludedClip(BaseModel):
    id: str = ""
    start_time: float = 0.0
    end_time: float = 0.0
    opening_words: str = ""
    closing_words: str = ""
    topic: str = ""

class AnalyzeHighlightsRequest(BaseModel):
    segments: List[TranscriptItem]
    api_key: Optional[str] = None
    requested_count: int = Field(default=5, ge=1, le=20)
    exclude_clips: Optional[List[ExcludedClip]] = None

class ScoreBreakdown(BaseModel):
    hook_strength: float
    retention_potential: float
    emotional_impact_or_usefulness: float
    standalone_clarity: float
    shareability_or_discussion_potential: float

class HighlightCandidate(BaseModel):
    rank: int = 0
    clip_id: str = ""
    suggested_title: str
    start_time: float
    end_time: float
    estimated_duration_seconds: float
    opening_words: str
    closing_words: str
    core_moment: str
    why_it_could_work: str
    hook_assessment: str
    suggested_on_screen_hook: Optional[str] = None
    editing_notes: str
    context_or_risk_notes: str
    overall_score: float = Field(ge=0, le=10)
    score_rationale: str
    score_breakdown: ScoreBreakdown

class AnalyzeHighlightsResponse(BaseModel):
    candidates: List[HighlightCandidate]
    notice: Optional[str] = None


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


@app.post("/analyze-highlights", response_model=AnalyzeHighlightsResponse)
def analyze_highlights(request: AnalyzeHighlightsRequest):
    if not request.api_key or not request.api_key.strip():
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="API key is required for analysis."
        )

    if not request.segments:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Transcript segments are required for analysis."
        )

    # Validation: Ensure segments have valid timestamps
    for seg in request.segments:
        if seg.start_time < 0 or seg.end_time < 0 or seg.start_time > seg.end_time:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid timestamps in transcript segments."
            )

    min_time = min(seg.start_time for seg in request.segments)
    max_time = max(seg.end_time for seg in request.segments)

    # Chunking strategy:
    # Target chunk size: 3000 words. Overlap: 500 words.
    chunks = []
    current_chunk_segments = []
    current_word_count = 0

    # Simple word counting
    for seg in request.segments:
        words = len(seg.text.split())
        current_chunk_segments.append(seg)
        current_word_count += words

        if current_word_count >= 3000:
            chunks.append(current_chunk_segments)
            # Retain the last 500 words as overlap
            overlap_segments = []
            overlap_word_count = 0
            for s in reversed(current_chunk_segments):
                w = len(s.text.split())
                if overlap_word_count + w > 500:
                    break
                overlap_segments.insert(0, s)
                overlap_word_count += w

            current_chunk_segments = overlap_segments
            current_word_count = overlap_word_count

    if current_chunk_segments and (not chunks or current_chunk_segments != chunks[-1]):
        chunks.append(current_chunk_segments)

    all_candidates: List[HighlightCandidate] = []
    global_notice = None

    headers = {
        "Authorization": f"Bearer {request.api_key.strip()}",
        "Content-Type": "application/json"
    }

    # Format exclude clips for the prompt
    exclude_text = ""
    if request.exclude_clips:
        exclude_lines = []
        for excl in request.exclude_clips:
            exclude_lines.append(f"- ID: {excl.id}, Time: {excl.start_time:.2f}-{excl.end_time:.2f}, Topic: {excl.topic}")
            exclude_lines.append(f"  Opening: '{excl.opening_words}' | Closing: '{excl.closing_words}'")
        exclude_text = "\nEXCLUSIONS (Do NOT recommend these moments or substantially overlapping moments again):\n" + "\n".join(exclude_lines)

    for chunk_index, chunk_segments in enumerate(chunks):
        transcript_text = "\n".join([f"[{seg.start_time:.2f} - {seg.end_time:.2f}] {seg.text}" for seg in chunk_segments])

        prompt = (
            "You are an expert short-form video editor, content strategist, and viral-moment researcher. "
            "Identify strong, self-contained moments from the transcript that would make great standalone clips (for YouTube Shorts or Instagram Reels).\n\n"
            "INSTRUCTIONS:\n"
            "1. Read and evaluate the complete available transcript. Look for strong hooks, unexpected revelations, funny exchanges, actionable lessons, strong opinions, and self-contained stories with a payoff.\n"
            "2. Use the exact provided timestamps. Choose the tightest usable segment preserving full meaning.\n"
            "3. Target duration is 15-45 seconds, but prioritize natural entry points and satisfying conclusions over a strict time range.\n"
            "4. Score candidates on hook_strength, retention_potential, emotional_impact_or_usefulness, standalone_clarity, and shareability_or_discussion_potential (0-10), and provide an overall_score (0-10) with a rationale.\n"
            "5. Provide practical editing notes and identify any contextual risks.\n"
            "6. Provide the opening and closing words of the clip.\n"
            "7. Never invent dialogue or timestamps. If timestamps are unreliable, estimate only when supported by structure.\n"
            "8. STRICT NON-REPETITION: Compare candidates with the exclusion list provided below (if any) and DO NOT include substantially overlapping moments or reworded versions of excluded clips.\n"
            f"9. Return ONLY a JSON object that matches this exact schema:\n"
            "{\n"
            '  "candidates": [\n'
            "    {\n"
            '      "suggested_title": "string",\n'
            '      "start_time": float,\n'
            '      "end_time": float,\n'
            '      "estimated_duration_seconds": float,\n'
            '      "opening_words": "string",\n'
            '      "closing_words": "string",\n'
            '      "core_moment": "string",\n'
            '      "why_it_could_work": "string",\n'
            '      "hook_assessment": "string",\n'
            '      "suggested_on_screen_hook": "string or null",\n'
            '      "editing_notes": "string",\n'
            '      "context_or_risk_notes": "string",\n'
            '      "overall_score": float,\n'
            '      "score_rationale": "string",\n'
            '      "score_breakdown": {\n'
            '          "hook_strength": float,\n'
            '          "retention_potential": float,\n'
            '          "emotional_impact_or_usefulness": float,\n'
            '          "standalone_clarity": float,\n'
            '          "shareability_or_discussion_potential": float\n'
            '      }\n'
            "    }\n"
            "  ]\n"
            "}\n"
            f"{exclude_text}\n"
            "TRANSCRIPT:\n"
            f"{transcript_text}"
        )

        data = {
            "model": "llama3-8b-8192",
            "messages": [
                {"role": "system", "content": "You are a helpful assistant that returns ONLY structured JSON as requested."},
                {"role": "user", "content": prompt}
            ],
            "response_format": {"type": "json_object"}
        }

        try:
            with httpx.Client(timeout=120.0) as client:
                response = client.post(
                    "https://api.groq.com/openai/v1/chat/completions",
                    headers=headers,
                    json=data
                )
        except httpx.RequestError as e:
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail=f"Failed to communicate with Groq API: {str(e)}"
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
                detail=f"Groq API returned an error: {error_detail}"
            )

        try:
            result_json = response.json()
            content = result_json.get("choices", [{}])[0].get("message", {}).get("content", "{}")
            import json
            parsed_content = json.loads(content)

            chunk_candidates = []
            for item in parsed_content.get("candidates", []):
                # Apply model validation dynamically
                try:
                    candidate = HighlightCandidate(**item)
                except Exception:
                    continue # Skip invalid candidates

                # Logic validation
                if not (math.isfinite(candidate.start_time) and math.isfinite(candidate.end_time)):
                    continue
                if candidate.end_time <= candidate.start_time:
                    continue
                if candidate.estimated_duration_seconds <= 0:
                    candidate.estimated_duration_seconds = candidate.end_time - candidate.start_time

                # Transcript boundary checks
                if candidate.start_time < min_time:
                    candidate.start_time = min_time
                if candidate.end_time > max_time:
                    candidate.end_time = max_time
                if candidate.start_time >= candidate.end_time:
                    continue

                chunk_candidates.append(candidate)

            all_candidates.extend(chunk_candidates)

        except (json.JSONDecodeError, ValueError, TypeError):
            # For chunk processing, we can gracefully skip a malformed chunk response
            # but if it's the only one, we might return empty.
            pass

    if len(chunks) > 1:
        global_notice = "Transcript was long and processed in chunks. Recommendations were globally consolidated."

    # Deduplication
    unique_candidates = []
    for candidate in all_candidates:
        is_duplicate = False
        to_remove = None
        for existing in unique_candidates:
            # Substantial overlap check (e.g., more than 50% of the shorter clip overlaps)
            overlap_start = max(candidate.start_time, existing.start_time)
            overlap_end = min(candidate.end_time, existing.end_time)
            if overlap_end > overlap_start:
                overlap_duration = overlap_end - overlap_start
                candidate_duration = candidate.end_time - candidate.start_time
                existing_duration = existing.end_time - existing.start_time
                if overlap_duration > 0.5 * min(candidate_duration, existing_duration):
                    is_duplicate = True
                    # Keep the one with the higher score
                    if candidate.overall_score > existing.overall_score:
                        to_remove = existing
                        is_duplicate = False # Add the new one instead
                    break

        if to_remove:
            unique_candidates.remove(to_remove)

        if not is_duplicate:
            unique_candidates.append(candidate)

    # Sort globally by score descending
    unique_candidates.sort(key=lambda c: c.overall_score, reverse=True)

    # Apply requested_count
    final_candidates = unique_candidates[:request.requested_count]

    # Assign ranks and clip_ids
    for i, candidate in enumerate(final_candidates):
        candidate.rank = i + 1
        candidate.clip_id = f"C{candidate.rank:02d}"

    # Return final response
    if not final_candidates:
        notice = "No suitable candidates found or response was malformed."
        if global_notice:
            notice = f"{global_notice} {notice}"
        return AnalyzeHighlightsResponse(candidates=[], notice=notice)

    return AnalyzeHighlightsResponse(candidates=final_candidates, notice=global_notice)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Clip Editor Backend")
    parser.add_argument("--port", type=int, default=8000, help="Port to run the server on")
    args = parser.parse_args()

    uvicorn.run(app, host="127.0.0.1", port=args.port)
