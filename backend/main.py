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
import json
import re
import time
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from google.genai import errors as genai_errors
from typing import List, Optional
from fastapi import FastAPI, HTTPException, status
from pydantic import BaseModel, Field
from google import genai
from google.genai import types

from timeline_renderer import (
    TimelineRenderRequest,
    RenderJobStatus,
    RenderJobManager,
    validate_project_and_output,
    build_ffmpeg_command,
)

logger = logging.getLogger(__name__)

DEFAULT_GEMINI_TIMEOUT_MS = 120_000
MAX_GEMINI_ATTEMPTS = 3
DEFAULT_BASE_BACKOFF_SECONDS = 1.0
MAX_BACKOFF_SECONDS = 30.0

def get_gemini_timeout_ms() -> int:
    raw_timeout = os.getenv("CLIP_EDITOR_GEMINI_TIMEOUT_MS", "").strip()
    if not raw_timeout:
        return DEFAULT_GEMINI_TIMEOUT_MS
    try:
        parsed = int(raw_timeout)
        return parsed if parsed > 0 else DEFAULT_GEMINI_TIMEOUT_MS
    except ValueError:
        return DEFAULT_GEMINI_TIMEOUT_MS


def _get_base_backoff_seconds() -> float:
    raw = os.getenv("CLIP_EDITOR_GEMINI_RETRY_BASE_DELAY", "").strip()
    if raw:
        try:
            value = float(raw)
            if value >= 0:
                return value
        except ValueError:
            pass
    return DEFAULT_BASE_BACKOFF_SECONDS

def _extract_retry_after(exc: Exception) -> Optional[float]:
    """
    Extract retry delay in seconds if provided by Gemini via Retry-After headers,
    Google RPC RetryInfo, or error messages.
    """
    response = getattr(exc, "response", None)
    if response is not None:
        headers = getattr(response, "headers", None)
        if headers:
            retry_header = headers.get("retry-after") or headers.get("Retry-After")
            if isinstance(retry_header, (int, float)):
                return max(0.0, float(retry_header))
            if isinstance(retry_header, str) and retry_header.strip():
                try:
                    return max(0.0, float(retry_header))
                except ValueError:
                    try:
                        dt = parsedate_to_datetime(retry_header)
                        diff = (dt - datetime.now(timezone.utc)).total_seconds()
                        return max(0.0, diff)
                    except (TypeError, ValueError, OverflowError):
                        pass
    details = getattr(exc, "details", None)
    raw_list: List[dict] = []
    if isinstance(details, dict):
        d_items = details.get("error", {}).get("details", []) or details.get("details", [])
        if isinstance(d_items, list):
            raw_list = [item for item in d_items if isinstance(item, dict)]
    elif isinstance(details, list):
        raw_list = [item for item in details if isinstance(item, dict)]

    for item in raw_list:
        delay = item.get("retryDelay") or item.get("retry_delay")
        if isinstance(delay, str) and delay.endswith("s"):
            try:
                return max(0.0, float(delay[:-1]))
            except ValueError:
                pass
        elif isinstance(delay, (int, float)):
            return max(0.0, float(delay))
        elif isinstance(delay, dict) and "seconds" in delay:
            try:
                return max(0.0, float(delay["seconds"]))
            except (ValueError, TypeError):
                pass

    message = str(getattr(exc, "message", "") or str(exc))
    match = re.search(r"retry (?:in|after) (\d+(?:\.\d+)?)\s*s?", message, re.IGNORECASE)
    if match:
        try:
            return max(0.0, float(match.group(1)))
        except ValueError:
            pass

    return None


def _is_retryable_error(exc: Exception) -> bool:
    """
    Determine whether an error is transient and safe to retry.
    Authentication errors (401/403) and client errors (400) are never retried.
    HTTP 503, 429, 5xx server errors, and network/timeout errors are retried.
    """
    if isinstance(exc, genai_errors.APIError):
        code = getattr(exc, "code", None)
        if code in (401, 403):
            return False
        if code == 400:
            return False
        if code == 404:
            return False
        if code == 429:
            return True
        if code == 503:
            return True
        if code is not None and 500 <= code < 600:
            return True
        return False

    if isinstance(exc, (httpx.TimeoutException, TimeoutError)):
        return True

    if isinstance(exc, (httpx.RequestError, OSError)):
        return True

    return False


def _sanitize_log_message(msg: str) -> str:
    if not msg:
        return ""
    sanitized = re.sub(r'AIza[0-9A-Za-z\-_]{20,}', '[REDACTED_API_KEY]', msg)
    sanitized = re.sub(r'(key|api_key|apikey)\s*=\s*[^\s&,;]+', r'\1=[REDACTED_KEY]', sanitized, flags=re.IGNORECASE)
    sanitized = re.sub(r'(Bearer\s+)[^\s]+', r'\1[REDACTED_TOKEN]', sanitized, flags=re.IGNORECASE)
    sanitized = re.sub(r'("?(?:api[-_]?key|key)"?\s*[:=]\s*"?[^"\'\s&,;]+"?);?', r'"api_key": "[REDACTED_KEY]"', sanitized, flags=re.IGNORECASE)
    return sanitized


def _raise_for_gemini_failure(exc: Exception, attempts: int = 1) -> None:
    attempt_suffix = f" after {attempts} attempts" if attempts > 1 else ""

    if isinstance(exc, genai_errors.APIError):
        code = getattr(exc, "code", None)
        message = str(getattr(exc, "message", "") or str(exc)).strip()
        lowered = message.lower()

        if code in (401, 403) or (
            code == 400 and ("api key" in lowered or "api_key_invalid" in lowered)
        ):
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid Gemini API key.",
            )

        if code == 400:
            logger.warning(
                "Gemini API returned 400 Bad Request%s: %s",
                attempt_suffix,
                _sanitize_log_message(message),
            )
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid request to Gemini API.",
            )

        if code == 429:
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail=f"Gemini API rate limit exceeded{attempt_suffix}. Please wait and try again.",
            )

        if code == 503:
            raise HTTPException(
                status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
                detail=f"Gemini API is temporarily unavailable (high demand / overloaded){attempt_suffix}. Please try again later.",
            )

        if code in (408, 504):
            raise HTTPException(
                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                detail=f"Gemini API request timed out{attempt_suffix}.",
            )

        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail="Gemini analysis service is temporarily unavailable.",
        )

    if isinstance(exc, (httpx.TimeoutException, TimeoutError)):
        raise HTTPException(
            status_code=status.HTTP_504_GATEWAY_TIMEOUT,
            detail=f"Gemini API request timed out{attempt_suffix}.",
        )

    if isinstance(exc, (httpx.RequestError, OSError)):
        raise HTTPException(
            status_code=status.HTTP_502_BAD_GATEWAY,
            detail=f"Failed to communicate with Gemini API{attempt_suffix}: {type(exc).__name__}",
        )

    raise HTTPException(
        status_code=status.HTTP_502_BAD_GATEWAY,
        detail="Gemini analysis service is temporarily unavailable.",
    )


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
    if not request.segments:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="Transcript segments are required for analysis."
        )

    # Validation: Ensure segments have valid timestamps
    for seg in request.segments:
        if (
            not math.isfinite(seg.start_time)
            or not math.isfinite(seg.end_time)
            or seg.start_time < 0
            or seg.end_time < 0
            or seg.start_time > seg.end_time
        ):
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="Invalid timestamps in transcript segments."
            )

    request_api_key = (request.api_key or "").strip()
    environment_api_key = (os.environ.get("GEMINI_API_KEY") or "").strip()
    api_key = request_api_key or environment_api_key
    if not api_key:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Gemini API key is required for analysis."
        )

    gemini_model = os.environ.get("GEMINI_MODEL", "gemini-3.5-flash-lite")
    gemini_timeout_ms = get_gemini_timeout_ms()
    client = genai.Client(
        api_key=api_key,
        http_options=types.HttpOptions(timeout=gemini_timeout_ms),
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

        response = None
        base_backoff = _get_base_backoff_seconds()

        for attempt in range(1, MAX_GEMINI_ATTEMPTS + 1):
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
                break

            except Exception as exc:
                is_retryable = _is_retryable_error(exc)

                if not is_retryable or attempt == MAX_GEMINI_ATTEMPTS:
                    logger.warning(
                        "Gemini API request failed on chunk %d (attempt %d/%d, retryable=%s): %s",
                        chunk_index,
                        attempt,
                        MAX_GEMINI_ATTEMPTS,
                        is_retryable,
                        _sanitize_log_message(str(getattr(exc, "message", "") or str(exc))),
                    )
                    _raise_for_gemini_failure(exc, attempts=attempt)

                retry_after = _extract_retry_after(exc)
                exp_delay = base_backoff * (2 ** (attempt - 1))
                delay = min(
                    MAX_BACKOFF_SECONDS,
                    max(retry_after if retry_after is not None else 0.0, exp_delay),
                )

                logger.info(
                    "Temporary failure on chunk %d (attempt %d/%d). Retrying in %.2fs (retry_after=%s)... Error: %s",
                    chunk_index,
                    attempt,
                    MAX_GEMINI_ATTEMPTS,
                    delay,
                    retry_after,
                    _sanitize_log_message(str(getattr(exc, "message", "") or str(exc))),
                )

                if delay > 0:
                    time.sleep(delay)
        if response is None:
            logger.warning("Gemini API returned no response for chunk %d.", chunk_index)
            continue

        raw_text = getattr(response, "text", None)
        if raw_text is None or not str(raw_text).strip():
            logger.warning("Gemini API returned empty text for chunk %d.", chunk_index)
            continue

        try:
            content = str(raw_text).strip()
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


@app.post("/render-timeline", response_model=RenderJobStatus)
def render_timeline(request: TimelineRenderRequest):
    check_ffmpeg()
    try:
        validate_project_and_output(request)
    except ValueError as e:
        raise HTTPException(status_code=400, detail=str(e))

    temp_dir = tempfile.gettempdir()
    try:
        cmd, duration, temp_files = build_ffmpeg_command(request, temp_dir)
    except Exception as e:
        logger.exception("Failed to build timeline render command: %s", e)
        raise HTTPException(status_code=400, detail=f"Failed to build render command: {str(e)}")

    job_manager = RenderJobManager()
    job = job_manager.create_job(request.output_path, duration, temp_files)
    job_manager.start_render_job(job, cmd)

    return job.to_status()


@app.get("/render-timeline/{job_id}", response_model=RenderJobStatus)
def get_render_job_status(job_id: str):
    job_manager = RenderJobManager()
    job = job_manager.get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail=f"Render job '{job_id}' not found.")
    return job.to_status()


@app.post("/render-timeline/{job_id}/cancel", response_model=RenderJobStatus)
def cancel_render_job(job_id: str):
    job_manager = RenderJobManager()
    job = job_manager.get_job(job_id)
    if not job:
        raise HTTPException(status_code=404, detail=f"Render job '{job_id}' not found.")
    job.cancel()
    return job.to_status()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Clip Editor Backend")
    parser.add_argument("--port", type=int, default=8000, help="Port to run the server on")
    args = parser.parse_args()

    uvicorn.run(app, host="127.0.0.1", port=args.port)
