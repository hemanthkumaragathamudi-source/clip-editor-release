import argparse
import uvicorn
import os
import shutil
import tempfile
import subprocess
import glob
import httpx
import math
import logging
from typing import List, Optional
from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel, Field
from google import genai
from google.genai import types
from google.genai.errors import APIError

logger = logging.getLogger(__name__)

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
    hook_strength: float = Field(ge=0, le=10)
    retention_potential: float = Field(ge=0, le=10)
    emotional_impact_or_usefulness: float = Field(ge=0, le=10)
    standalone_clarity: float = Field(ge=0, le=10)
    shareability_or_discussion_potential: float = Field(ge=0, le=10)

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

class ScoreBreakdownOutput(BaseModel):
    hook_strength: float = Field(ge=0, le=10)
    retention_potential: float = Field(ge=0, le=10)
    emotional_impact_or_usefulness: float = Field(ge=0, le=10)
    standalone_clarity: float = Field(ge=0, le=10)
    shareability_or_discussion_potential: float = Field(ge=0, le=10)

class HighlightCandidateOutput(BaseModel):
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
    overall_score: float
    score_rationale: str
    score_breakdown: ScoreBreakdownOutput

class AnalyzeHighlightsOutput(BaseModel):
    candidates: List[HighlightCandidateOutput]

class ClipExportItem(BaseModel):
    id: str
    title: str
    start_time: float
    end_time: float

class ExportClipRequest(BaseModel):
    video_path: str
    clips: List[ClipExportItem]

class ExportClipResult(BaseModel):
    id: str
    filename: str
    output_path: str
    success: bool
    error: Optional[str] = None

class ExportClipResponse(BaseModel):
    results: List[ExportClipResult]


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
    api_key = os.environ.get("GEMINI_API_KEY")
    if not api_key or not api_key.strip():
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Gemini API key is not configured in the backend environment."
        )

    gemini_model = os.environ.get("GEMINI_MODEL", "gemini-3.5-flash-lite")
    client = genai.Client(api_key=api_key.strip())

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

    # Chunking strategy:
    # Target chunk size: 1200 words. Overlap: 150 words.
    chunks = []
    current_chunk_segments = []
    current_word_count = 0

    # Simple word counting
    for seg in request.segments:
        words = len(seg.text.split())
        current_chunk_segments.append(seg)
        current_word_count += words

        if current_word_count >= 1200:
            chunks.append(current_chunk_segments)
            # Retain the last 150 words as overlap
            overlap_segments = []
            overlap_word_count = 0
            for s in reversed(current_chunk_segments):
                w = len(s.text.split())
                if overlap_word_count + w > 150:
                    break
                overlap_segments.insert(0, s)
                overlap_word_count += w

            current_chunk_segments = overlap_segments
            current_word_count = overlap_word_count

    if current_chunk_segments and (not chunks or current_chunk_segments != chunks[-1]):
        chunks.append(current_chunk_segments)

    all_candidates: List[HighlightCandidate] = []
    global_notice = None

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

        # We request a small number of candidates per chunk (e.g. 2-3) to avoid exceeding token limits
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
            "9. Limit your response to 2 or 3 of the very best candidates.\n"
            f"{exclude_text}\n"
            "TRANSCRIPT:\n"
            f"{transcript_text}"
        )

        try:
            response = client.models.generate_content(
                model=gemini_model,
                contents=prompt,
                config=types.GenerateContentConfig(
                    response_mime_type="application/json",
                    response_schema=AnalyzeHighlightsOutput,
                    temperature=0.7,
                ),
            )

        except APIError as e:
            status_code = e.code if e.code else status.HTTP_502_BAD_GATEWAY

            # Keep provider diagnostics in server logs, not API responses.
            logger.error(
                "Gemini API request failed (status=%s): %s",
                status_code,
                e,
                exc_info=True,
            )

            # Map known status codes to safe client-facing messages.

            if status_code == 401 or status_code == 403:
                raise HTTPException(
                    status_code=status.HTTP_401_UNAUTHORIZED,
                    detail="Authentication failed. Please check your Gemini API key."
                )

            elif status_code == 429:
                raise HTTPException(
                    status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                    detail="Gemini API quota exceeded or rate limit reached."
                )

            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Gemini analysis service is temporarily unavailable."
            )
        except Exception:
            logger.exception("Unexpected error during Gemini analysis")
            raise HTTPException(
                status_code=status.HTTP_502_BAD_GATEWAY,
                detail="Gemini analysis service is temporarily unavailable."
            )

        try:
            content = response.text
            import json
            parsed_content = json.loads(content)
            chunk_candidates = []

            # Determine the valid timestamp range for this transcript chunk.
            chunk_min_time = min(seg.start_time for seg in chunk_segments)
            chunk_max_time = max(seg.end_time for seg in chunk_segments)

            for item in parsed_content.get("candidates", []):
                # Apply model validation dynamically
                try:
                    candidate = HighlightCandidate(**item)
                except Exception:
                    continue  # Skip invalid candidates

                # Validate timestamp values
                if not (
                    math.isfinite(candidate.start_time)
                    and math.isfinite(candidate.end_time)
                ):
                    continue

                if candidate.end_time <= candidate.start_time:
                    continue

                # Reject candidates outside their source chunk.
                if (
                    candidate.start_time < chunk_min_time
                    or candidate.end_time > chunk_max_time
                ):
                    continue

                # Calculate duration from the validated timestamps.
                candidate.estimated_duration_seconds = (
                    candidate.end_time - candidate.start_time
                )

                # Reject candidates that substantially overlap previously excluded clips.
                is_excluded = False

                for excluded in request.exclude_clips or []:
                    if (
                        not math.isfinite(excluded.start_time)
                        or not math.isfinite(excluded.end_time)
                        or excluded.end_time <= excluded.start_time
                    ):
                        continue

                    overlap_start = max(candidate.start_time, excluded.start_time)
                    overlap_end = min(candidate.end_time, excluded.end_time)

                    if overlap_end > overlap_start:
                        overlap_duration = overlap_end - overlap_start
                        candidate_duration = candidate.end_time - candidate.start_time
                        excluded_duration = excluded.end_time - excluded.start_time

                        if overlap_duration > 0.5 * min(
                            candidate_duration, excluded_duration
                        ):
                            is_excluded = True
                            break

                if is_excluded:
                    continue

                chunk_candidates.append(candidate)


            all_candidates.extend(chunk_candidates)

        except (json.JSONDecodeError, ValueError, TypeError):
            # For chunk processing, we can gracefully skip a malformed chunk response
            # but if it's the only one, we might return empty.
            pass

    if len(chunks) > 1:
        global_notice = "Transcript was long and processed in chunks. Recommendations were globally consolidated."

    # Deduplication: prioritize higher-scoring candidates.
    ranked_candidates = sorted(
        all_candidates,
        key=lambda candidate: candidate.overall_score,
        reverse=True,
    )

    unique_candidates = []

    for candidate in ranked_candidates:
        is_duplicate = False

        for existing in unique_candidates:
            # Calculate overlap between the two candidates.
            overlap_start = max(
                candidate.start_time,
                existing.start_time,
            )
            overlap_end = min(
                candidate.end_time,
                existing.end_time,
            )

            if overlap_end <= overlap_start:
                continue

            overlap_duration = overlap_end - overlap_start

            candidate_duration = (
                candidate.end_time - candidate.start_time
            )
            existing_duration = (
                existing.end_time - existing.start_time
            )

            shorter_duration = min(
                candidate_duration,
                existing_duration,
            )

            # More than 50% overlap of the shorter clip means duplicate.
            if overlap_duration > 0.5 * shorter_duration:
                is_duplicate = True
                break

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

@app.post("/export-clips", response_model=ExportClipResponse)
def export_clips(request: ExportClipRequest):
    check_ffmpeg()
    validate_video_file(request.video_path)

    # Use a specific output directory next to the video or a user document folder.
    # For now, let's create a directory called 'ClipEditorExports' next to the video.
    video_dir = os.path.dirname(request.video_path)
    export_dir = os.path.join(video_dir, "ClipEditorExports")
    os.makedirs(export_dir, exist_ok=True)

    results: List[ExportClipResult] = []

    for clip in request.clips:
        if not (math.isfinite(clip.start_time) and math.isfinite(clip.end_time)):
            results.append(ExportClipResult(
                id=clip.id,
                filename="",
                output_path="",
                success=False,
                error="Invalid timestamps: must be finite numbers."
            ))
            continue

        if clip.start_time < 0 or clip.end_time <= clip.start_time:
            results.append(ExportClipResult(
                id=clip.id,
                filename="",
                output_path="",
                success=False,
                error="Invalid timestamps: start and end must be >= 0, and end must be > start."
            ))
            continue

        # Sanitize filename
        import re
        safe_title = re.sub(r'[^\w\s-]', '', clip.title).strip().replace(' ', '_')
        if not safe_title:
            safe_title = f"clip_{clip.id}"

        filename = f"{safe_title}_{clip.id}.mp4"
        output_path = os.path.join(export_dir, filename)

        # Avoid overwriting
        counter = 1
        while os.path.exists(output_path):
            filename = f"{safe_title}_{clip.id}_{counter}.mp4"
            output_path = os.path.join(export_dir, filename)
            counter += 1

        duration = clip.end_time - clip.start_time

        # Use re-encoding to guarantee accurate frame/timestamp-based cutting
        command = [
            "ffmpeg",
            "-y",
            "-ss", str(clip.start_time),
            "-i", request.video_path,
            "-t", str(duration),
            "-c:v", "libx264",
            "-preset", "fast",
            "-c:a", "aac",
            output_path
        ]

        try:
            subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            results.append(ExportClipResult(
                id=clip.id,
                filename=filename,
                output_path=output_path,
                success=True
            ))
        except subprocess.CalledProcessError as e:
            logger.error("FFmpeg export failed for clip %s: %s", clip.id, e)
            results.append(ExportClipResult(
                id=clip.id,
                filename=filename,
                output_path=output_path,
                success=False,
                error="FFmpeg export failed."
            ))

    return ExportClipResponse(results=results)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Clip Editor Backend")
    parser.add_argument("--port", type=int, default=8000, help="Port to run the server on")
    args = parser.parse_args()

    uvicorn.run(app, host="127.0.0.1", port=args.port)
