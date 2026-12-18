import argparse
import hmac
import secrets
import sys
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
import threading
import time
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from pathlib import PurePosixPath, PureWindowsPath
from google.genai import errors as genai_errors
from typing import Any, Dict, List, Optional
from fastapi import FastAPI, HTTPException, Request, status
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from google import genai
from google.genai import types

from timeline_renderer import (
    TimelineRenderRequest,
    RenderJobStatus,
    RenderJobManager,
    validate_project_and_output,
    build_ffmpeg_command,
    discover_media_executable as _discover_bundled_media_executable,
)

logger = logging.getLogger(__name__)

DEFAULT_GEMINI_TIMEOUT_MS = 120_000
DEFAULT_GROQ_TIMEOUT_SECONDS = 180.0
DEFAULT_GROQ_CONNECT_TIMEOUT_SECONDS = 15.0
DEFAULT_MEDIA_TOOL_CHECK_TIMEOUT_SECONDS = 5.0
DEFAULT_MEDIA_TOOL_CACHE_TTL_SECONDS = 30.0
DEFAULT_FFMPEG_AUDIO_TIMEOUT_SECONDS = 300.0
DEFAULT_FFMPEG_EXPORT_TIMEOUT_SECONDS = 300.0
MAX_GEMINI_ATTEMPTS = 3
DEFAULT_BASE_BACKOFF_SECONDS = 1.0
MAX_BACKOFF_SECONDS = 30.0

AUTH_HEADER_NAME = "X-Clip-Editor-Token"
_ALLOWED_LOCAL_HOSTS = {"127.0.0.1", "localhost", "::1", "[::1]"}
_auth_lock = threading.Lock()
_env_session_token = os.environ.pop("CLIP_EDITOR_SESSION_TOKEN", "").strip()
_auth_enabled: bool = True
_session_token: Optional[str] = _env_session_token or secrets.token_urlsafe(32)
_allow_testserver_host: bool = False


def configure_session_token(
    token: Optional[str],
    *,
    require_auth: bool = True,
) -> None:
    """Configures local session authentication state for the FastAPI backend."""
    global _auth_enabled, _session_token
    with _auth_lock:
        _auth_enabled = require_auth
        if require_auth:
            cleaned = (token or "").strip()
            _session_token = cleaned or secrets.token_urlsafe(32)
        else:
            _session_token = None


def is_auth_required() -> bool:
    with _auth_lock:
        return _auth_enabled


def _verify_session_token(provided: Optional[str]) -> bool:
    if not provided:
        return False
    with _auth_lock:
        if not _auth_enabled:
            return True
        expected = _session_token
    if not expected:
        return False
    return hmac.compare_digest(provided.strip(), expected)


def _extract_host_without_port(host_header: str) -> str:
    raw = host_header.strip().lower()
    if not raw:
        return ""
    if raw.startswith("["):
        end_bracket = raw.find("]")
        if end_bracket == -1:
            return ""
        host_part = raw[: end_bracket + 1]
        rest = raw[end_bracket + 1 :]
        if rest and (not rest.startswith(":") or not rest[1:].isdigit()):
            return ""
        return host_part
    if ":" in raw:
        host_part, port_part = raw.rsplit(":", 1)
        if not port_part.isdigit():
            return ""
        return host_part
    return raw


def is_valid_host_header(
    host_header: Optional[str],
    *,
    allow_testserver: Optional[bool] = None,
) -> bool:
    """Validates HTTP Host header against loopback addresses to prevent DNS rebinding."""
    if not host_header:
        return False
    host = _extract_host_without_port(host_header)
    if host in _ALLOWED_LOCAL_HOSTS:
        return True
    use_testserver = _allow_testserver_host if allow_testserver is None else allow_testserver
    return bool(use_testserver and host == "testserver")

def get_gemini_timeout_ms() -> int:
    raw_timeout = os.getenv("CLIP_EDITOR_GEMINI_TIMEOUT_MS", "").strip()
    if not raw_timeout:
        return DEFAULT_GEMINI_TIMEOUT_MS
    try:
        parsed = int(raw_timeout)
        return parsed if parsed > 0 else DEFAULT_GEMINI_TIMEOUT_MS
    except ValueError:
        return DEFAULT_GEMINI_TIMEOUT_MS


def _parse_positive_float_env(env_name: str, default: float) -> float:
    raw_value = os.getenv(env_name, "").strip()
    if not raw_value:
        return default
    try:
        parsed = float(raw_value)
        return parsed if math.isfinite(parsed) and parsed > 0 else default
    except ValueError:
        return default


def get_groq_timeout() -> httpx.Timeout:
    """
    Returns an explicit httpx.Timeout for Groq audio transcription uploads.
    Uses a short connect timeout (15s default) and a longer read/write timeout (180s default).
    """
    read_timeout = _parse_positive_float_env(
        "CLIP_EDITOR_GROQ_TIMEOUT_SECONDS",
        DEFAULT_GROQ_TIMEOUT_SECONDS,
    )
    connect_timeout = _parse_positive_float_env(
        "CLIP_EDITOR_GROQ_CONNECT_TIMEOUT_SECONDS",
        DEFAULT_GROQ_CONNECT_TIMEOUT_SECONDS,
    )
    return httpx.Timeout(timeout=read_timeout, connect=connect_timeout)


def _get_media_tool_check_timeout_seconds() -> float:
    return _parse_positive_float_env(
        "CLIP_EDITOR_MEDIA_TOOL_CHECK_TIMEOUT_SECONDS",
        DEFAULT_MEDIA_TOOL_CHECK_TIMEOUT_SECONDS,
    )


def _get_media_tool_cache_ttl_seconds() -> float:
    raw = os.getenv("CLIP_EDITOR_MEDIA_TOOL_CACHE_TTL_SECONDS", "").strip()
    if not raw:
        return DEFAULT_MEDIA_TOOL_CACHE_TTL_SECONDS
    try:
        parsed = float(raw)
        return parsed if math.isfinite(parsed) and parsed >= 0 else DEFAULT_MEDIA_TOOL_CACHE_TTL_SECONDS
    except ValueError:
        return DEFAULT_MEDIA_TOOL_CACHE_TTL_SECONDS


def _get_ffmpeg_audio_timeout_seconds() -> float:
    return _parse_positive_float_env(
        "CLIP_EDITOR_FFMPEG_AUDIO_TIMEOUT_SECONDS",
        DEFAULT_FFMPEG_AUDIO_TIMEOUT_SECONDS,
    )


def _get_ffmpeg_export_timeout_seconds() -> float:
    return _parse_positive_float_env(
        "CLIP_EDITOR_FFMPEG_EXPORT_TIMEOUT_SECONDS",
        DEFAULT_FFMPEG_EXPORT_TIMEOUT_SECONDS,
    )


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
    sanitized = re.sub(r'gsk_[0-9A-Za-z\-_]{10,}', '[REDACTED_API_KEY]', sanitized)
    sanitized = re.sub(r'(key|api_key|apikey)\s*=\s*[^\s&,;]+', r'\1=[REDACTED_KEY]', sanitized, flags=re.IGNORECASE)
    sanitized = re.sub(r'(Bearer\s+)[^\s]+', r'\1[REDACTED_TOKEN]', sanitized, flags=re.IGNORECASE)
    sanitized = re.sub(r'(X-Clip-Editor-Token\s*[:=]\s*)[^\s&,;]+', r'\1[REDACTED_TOKEN]', sanitized, flags=re.IGNORECASE)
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


@asynccontextmanager
async def _lifespan(_app: FastAPI):
    try:
        yield
    finally:
        RenderJobManager().cancel_all_active()


app = FastAPI(lifespan=_lifespan)


@app.middleware("http")
async def _local_security_middleware(request: Request, call_next):
    if not is_valid_host_header(request.headers.get("host")):
        return JSONResponse(
            status_code=status.HTTP_403_FORBIDDEN,
            content={"detail": "Forbidden host header."},
        )

    if request.url.path == "/health" and request.method == "GET":
        return await call_next(request)

    if is_auth_required():
        provided_token = request.headers.get(AUTH_HEADER_NAME)
        if not _verify_session_token(provided_token):
            return JSONResponse(
                status_code=status.HTTP_401_UNAUTHORIZED,
                content={"detail": "Unauthorized: invalid or missing session token."},
            )

    return await call_next(request)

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


_media_tool_cache_lock = threading.Lock()
_media_tool_cache: Dict[str, tuple[float, Optional[str], Dict[str, Any]]] = {}


def clear_media_tool_readiness_cache() -> None:
    """Clears cached FFmpeg/ffprobe readiness probe results."""
    with _media_tool_cache_lock:
        _media_tool_cache.clear()


def discover_media_executable(tool_name: str) -> Optional[str]:
    """Resolves FFmpeg/ffprobe via env override, bundled sidecar layout, or PATH."""
    return _discover_bundled_media_executable(tool_name)


def _extract_tool_version(tool_name: str, stdout: str) -> Optional[str]:
    first_line = next((line.strip() for line in stdout.splitlines() if line.strip()), "")
    if not first_line:
        return None
    match = re.search(rf"\b{re.escape(tool_name)}\s+version\s+([^\s]+)", first_line, re.IGNORECASE)
    if match:
        return match.group(1)
    # Fallback without exposing paths
    return None


def _probe_media_tool_readiness(tool_name: str, exe_path: Optional[str]) -> Dict[str, Any]:
    if not exe_path or not isinstance(exe_path, str) or not exe_path.strip():
        return {
            "available": False,
            "ready": False,
            "status": "unavailable",
            "error": f"{tool_name} executable not found in PATH.",
        }

    if os.path.isdir(exe_path):
        return {
            "available": False,
            "ready": False,
            "status": "unavailable",
            "error": f"{tool_name} executable path is invalid.",
        }

    timeout_seconds = _get_media_tool_check_timeout_seconds()
    try:
        result = subprocess.run(
            [exe_path, "-version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout_seconds,
        )
    except subprocess.TimeoutExpired:
        logger.warning("Readiness check timed out for %s after %.2fs", tool_name, timeout_seconds)
        return {
            "available": True,
            "ready": False,
            "status": "unavailable",
            "error": f"{tool_name} version check timed out.",
        }
    except PermissionError:
        logger.warning("Permission denied running %s readiness check", tool_name)
        return {
            "available": False,
            "ready": False,
            "status": "unavailable",
            "error": f"{tool_name} executable permission denied.",
        }
    except OSError as e:
        logger.warning("Failed to execute %s readiness check: %s", tool_name, type(e).__name__)
        return {
            "available": False,
            "ready": False,
            "status": "unavailable",
            "error": f"{tool_name} executable path is invalid or cannot be executed.",
        }

    if result.returncode != 0:
        logger.warning("%s version check exited with code %d", tool_name, result.returncode)
        return {
            "available": True,
            "ready": False,
            "status": "unavailable",
            "error": f"{tool_name} version check failed with exit code {result.returncode}.",
        }

    version: Optional[str] = None
    if isinstance(result.stdout, str):
        if not result.stdout.strip():
            logger.warning("%s version check returned empty output", tool_name)
            return {
                "available": True,
                "ready": False,
                "status": "unavailable",
                "error": f"{tool_name} version check returned empty output.",
            }
        version = _extract_tool_version(tool_name, result.stdout)
        if not version:
            logger.warning("%s version check returned unrecognized output", tool_name)
            return {
                "available": True,
                "ready": False,
                "status": "unavailable",
                "error": f"{tool_name} version output was unrecognized.",
            }

    payload: Dict[str, Any] = {
        "available": True,
        "ready": True,
        "status": "ready",
    }
    if version:
        payload["version"] = version
    return payload


def get_media_tool_readiness(tool_name: str, force_refresh: bool = False) -> Dict[str, Any]:
    """
    Checks whether a media CLI tool (ffmpeg/ffprobe) is discoverable and executable,
    using a short TTL cache keyed by tool name and discovered executable path.
    """
    discovered_path = discover_media_executable(tool_name)
    ttl = _get_media_tool_cache_ttl_seconds()
    now = time.monotonic()

    if not force_refresh and ttl > 0:
        with _media_tool_cache_lock:
            cached = _media_tool_cache.get(tool_name)
            if cached is not None:
                cached_at, cached_path, cached_result = cached
                if cached_path == discovered_path and (now - cached_at) < ttl:
                    return dict(cached_result)

    result = _probe_media_tool_readiness(tool_name, discovered_path)

    if ttl > 0:
        with _media_tool_cache_lock:
            _media_tool_cache[tool_name] = (now, discovered_path, dict(result))

    return dict(result)


@app.get("/health")
def health_check():
    ffmpeg_status = get_media_tool_readiness("ffmpeg")
    ffprobe_status = get_media_tool_readiness("ffprobe")
    all_ready = bool(ffmpeg_status.get("ready") and ffprobe_status.get("ready"))
    return {
        "status": "ok" if all_ready else "degraded",
        "service": "running",
        "ready": all_ready,
        "auth_required": is_auth_required(),
        "dependencies": {
            "ffmpeg": ffmpeg_status,
            "ffprobe": ffprobe_status,
        },
    }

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
    if not discover_media_executable("ffmpeg"):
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
    ffmpeg_exe = discover_media_executable("ffmpeg") or "ffmpeg"
    command = [
        ffmpeg_exe,
        "-i", video_path,
        "-f", "segment",
        "-segment_time", "600",
        "-c:a", "libmp3lame",
        "-ar", "16000",
        "-ac", "1",
        "-vn",
        output_pattern
    ]

    timeout_seconds = _get_ffmpeg_audio_timeout_seconds()
    try:
        subprocess.run(
            command,
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout_seconds,
        )
    except subprocess.TimeoutExpired:
        raise HTTPException(
            status_code=status.HTTP_504_GATEWAY_TIMEOUT,
            detail="FFmpeg audio extraction timed out.",
        )
    except subprocess.CalledProcessError:
        raise HTTPException(
            status_code=status.HTTP_500_INTERNAL_SERVER_ERROR,
            detail="Failed to extract audio from video using FFmpeg.",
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

        if chunks:
            groq_timeout = get_groq_timeout()
            with httpx.Client(timeout=groq_timeout) as client:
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
                            response = client.post(
                                "https://api.groq.com/openai/v1/audio/transcriptions",
                                headers=headers,
                                data=data,
                                files=files
                            )
                        except httpx.TimeoutException as e:
                            logger.warning(
                                "Transcription API request timed out on chunk %d: %s",
                                i,
                                _sanitize_log_message(f"{type(e).__name__}: {e}"),
                            )
                            raise HTTPException(
                                status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                                detail="Transcription API request timed out.",
                            )
                        except httpx.RequestError as e:
                            logger.warning(
                                "Failed to communicate with transcription API on chunk %d: %s",
                                i,
                                _sanitize_log_message(f"{type(e).__name__}: {e}"),
                            )
                            raise HTTPException(
                                status_code=status.HTTP_502_BAD_GATEWAY,
                                detail=f"Failed to communicate with transcription API: {type(e).__name__}",
                            )

                        if response.status_code != 200:
                            try:
                                error_detail = response.json().get("error", {}).get("message", response.text)
                            except Exception:
                                error_detail = response.text

                            if response.status_code == 401:
                                raise HTTPException(
                                    status_code=status.HTTP_401_UNAUTHORIZED,
                                    detail="Invalid API key."
                                )

                            if response.status_code in (408, 504):
                                raise HTTPException(
                                    status_code=status.HTTP_504_GATEWAY_TIMEOUT,
                                    detail="Transcription API request timed out."
                                )

                            sanitized_detail = _sanitize_log_message(str(error_detail))
                            raise HTTPException(
                                status_code=status.HTTP_502_BAD_GATEWAY,
                                detail=f"Transcription API returned an error: {sanitized_detail}"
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

    try:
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
    finally:
        close_fn = getattr(client, "close", None)
        if callable(close_fn):
            close_fn()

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

_WINDOWS_RESERVED_NAMES = {
    "CON", "PRN", "AUX", "NUL",
    *(f"COM{i}" for i in range(1, 10)),
    *(f"LPT{i}" for i in range(1, 10)),
}


def validate_and_sanitize_clip_id(raw_id: Any) -> str:
    """
    Validates and sanitizes a clip ID for safe export filename construction.
    Rejects empty values, path separators, traversal sequences, and unsafe IDs.
    """
    if not isinstance(raw_id, str) or not raw_id.strip():
        raise ValueError("Invalid clip ID: clip ID cannot be empty.")

    trimmed = raw_id.strip()
    if "\x00" in raw_id:
        raise ValueError("Invalid clip ID: null bytes are not allowed.")
    if "/" in raw_id or "\\" in raw_id:
        raise ValueError("Invalid clip ID: path separators are not allowed.")
    if ".." in raw_id:
        raise ValueError("Invalid clip ID: path traversal sequences are not allowed.")
    if ":" in raw_id:
        raise ValueError("Invalid clip ID: invalid path character ':'.")
    if PurePosixPath(trimmed).is_absolute() or PureWindowsPath(trimmed).is_absolute():
        raise ValueError("Invalid clip ID: absolute paths are not allowed.")

    sanitized = re.sub(r"[^A-Za-z0-9_-]", "", trimmed)
    if not sanitized:
        raise ValueError("Invalid clip ID: must contain safe alphanumeric, '_' or '-' characters.")
    if sanitized.upper() in _WINDOWS_RESERVED_NAMES:
        raise ValueError("Invalid clip ID: reserved filename is not allowed.")
    return sanitized


def resolve_safe_export_output_path(export_dir: str, filename: str) -> str:
    """
    Resolves [filename] inside [export_dir] and verifies containment using realpath.
    """
    if not filename or "/" in filename or "\\" in filename or ".." in filename:
        raise ValueError("Unsafe export filename.")
    export_dir_real = os.path.realpath(export_dir)
    candidate_real = os.path.realpath(os.path.join(export_dir_real, filename))
    if (
        os.path.commonpath([export_dir_real, candidate_real]) != export_dir_real
        or os.path.dirname(candidate_real) != export_dir_real
    ):
        raise ValueError("Resolved output path escapes export directory.")
    return candidate_real


@app.post("/export-clips", response_model=ExportClipResponse)
def export_clips(request: ExportClipRequest):
    check_ffmpeg()
    validate_video_file(request.video_path)

    # Create a dedicated 'ClipEditorExports' directory next to the video.
    video_dir = os.path.dirname(os.path.realpath(request.video_path))
    export_dir = os.path.realpath(os.path.join(video_dir, "ClipEditorExports"))
    os.makedirs(export_dir, exist_ok=True)

    results: List[ExportClipResult] = []
    export_timeout = _get_ffmpeg_export_timeout_seconds()

    for clip in request.clips:
        try:
            safe_clip_id = validate_and_sanitize_clip_id(clip.id)
        except ValueError as e:
            results.append(ExportClipResult(
                id=clip.id,
                filename="",
                output_path="",
                success=False,
                error=str(e),
            ))
            continue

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

        safe_title = re.sub(r"[^A-Za-z0-9_-]", "", clip.title.strip().replace(" ", "_"))
        if not safe_title:
            safe_title = f"clip_{safe_clip_id}"

        try:
            filename = f"{safe_title}_{safe_clip_id}.mp4"
            output_path = resolve_safe_export_output_path(export_dir, filename)

            # Avoid overwriting
            counter = 1
            while os.path.exists(output_path):
                filename = f"{safe_title}_{safe_clip_id}_{counter}.mp4"
                output_path = resolve_safe_export_output_path(export_dir, filename)
                counter += 1
        except ValueError as e:
            results.append(ExportClipResult(
                id=clip.id,
                filename="",
                output_path="",
                success=False,
                error=str(e),
            ))
            continue

        duration = clip.end_time - clip.start_time

        # Use re-encoding to guarantee accurate frame/timestamp-based cutting
        ffmpeg_exe = discover_media_executable("ffmpeg") or "ffmpeg"
        command = [
            ffmpeg_exe,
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
            subprocess.run(
                command,
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=export_timeout,
            )
            results.append(ExportClipResult(
                id=clip.id,
                filename=filename,
                output_path=output_path,
                success=True
            ))
        except subprocess.TimeoutExpired:
            logger.error("FFmpeg export timed out for clip %s after %.1fs", safe_clip_id, export_timeout)
            results.append(ExportClipResult(
                id=clip.id,
                filename=filename,
                output_path=output_path,
                success=False,
                error="FFmpeg export timed out."
            ))
        except subprocess.CalledProcessError as e:
            logger.error("FFmpeg export failed for clip %s: %s", safe_clip_id, e)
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
    parser.add_argument(
        "--auth-token-stdin",
        action="store_true",
        help="Read the per-session authentication token from standard input",
    )
    parser.add_argument(
        "--allow-unauthenticated",
        action="store_true",
        help="Disable per-session authentication for local development",
    )
    args = parser.parse_args()

    if args.allow_unauthenticated:
        configure_session_token(None, require_auth=False)
    elif args.auth_token_stdin:
        stdin_token = sys.stdin.readline().strip()
        if not stdin_token:
            logger.error("Expected session authentication token on stdin, but received EOF/empty line.")
            sys.exit(1)
        configure_session_token(stdin_token, require_auth=True)

    uvicorn.run(app, host="127.0.0.1", port=args.port)
