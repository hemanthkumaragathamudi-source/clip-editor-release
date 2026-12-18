import os
import sys
import re
import uuid
import time
import math
import shutil
import tempfile
import threading
import subprocess
import logging
from collections import deque
from typing import List, Optional, Dict, Any

from pydantic import BaseModel, Field, field_validator

logger = logging.getLogger(__name__)

DEFAULT_RENDER_JOB_RETENTION_SECONDS = 3600.0
DEFAULT_MAX_RETAINED_TERMINAL_JOBS = 100
DEFAULT_RENDER_JOB_CLEANUP_INTERVAL_SECONDS = 30.0
DEFAULT_RENDER_TIMEOUT_SECONDS = 3600.0
STDERR_TAIL_MAX_LINES = 200


def _parse_positive_int_env(env_name: str, default: int) -> int:
    raw_value = os.getenv(env_name, "").strip()
    if not raw_value:
        return default
    try:
        parsed = int(raw_value)
        return parsed if parsed >= 1 else default
    except ValueError:
        return default


def _parse_float_env(
    env_name: str,
    default: float,
    *,
    strict_positive: bool = True,
) -> float:
    raw_value = os.getenv(env_name, "").strip()
    if not raw_value:
        return default
    try:
        parsed = float(raw_value)
        if not math.isfinite(parsed):
            return default
        if strict_positive:
            return parsed if parsed > 0.0 else default
        return parsed if parsed >= 0.0 else default
    except ValueError:
        return default


def get_render_job_retention_seconds() -> float:
    """Retention window (seconds) for completed, failed, and cancelled jobs."""
    return _parse_float_env(
        "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS",
        DEFAULT_RENDER_JOB_RETENTION_SECONDS,
        strict_positive=True,
    )


def get_max_retained_terminal_jobs() -> int:
    """Maximum number of settled terminal jobs retained in memory."""
    return _parse_positive_int_env(
        "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED",
        DEFAULT_MAX_RETAINED_TERMINAL_JOBS,
    )


def get_render_job_cleanup_interval_seconds() -> float:
    """Minimum interval (seconds) between full TTL sweeps; 0 disables throttling."""
    return _parse_float_env(
        "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS",
        DEFAULT_RENDER_JOB_CLEANUP_INTERVAL_SECONDS,
        strict_positive=False,
    )


def get_render_timeout_seconds() -> float:
    """Maximum wall-clock runtime (seconds) allowed for a single FFmpeg timeline render."""
    return _parse_float_env(
        "CLIP_EDITOR_RENDER_TIMEOUT_SECONDS",
        DEFAULT_RENDER_TIMEOUT_SECONDS,
        strict_positive=True,
    )

# --- Pydantic Data Models ---

class MediaAssetModel(BaseModel):
    id: str
    path: str
    type: str = "video"  # 'video', 'audio', 'image'
    durationSeconds: float = 0.0
    isMissing: Optional[bool] = False


_HEX_COLOR_RE = re.compile(r"^(?:#|0[xX])([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$")


def normalize_drawtext_color(raw_color: Any) -> str:
    """
    Validates and normalizes a text overlay hex color (#RRGGBB, #RRGGBBAA,
    0xRRGGBB, or 0xRRGGBBAA) into FFmpeg's safe `0x...` format.
    Rejects empty/missing values and any filtergraph control characters.
    """
    if not isinstance(raw_color, str):
        raise ValueError("Text overlay colorHex must be a valid hex string (e.g. #FFFFFF).")
    trimmed = raw_color.strip()
    if not trimmed:
        raise ValueError("Text overlay colorHex cannot be empty.")
    match = _HEX_COLOR_RE.fullmatch(trimmed)
    if not match:
        raise ValueError(
            "Text overlay colorHex must be a valid 6-digit (#RRGGBB) or 8-digit (#RRGGBBAA) hex color."
        )
    return f"0x{match.group(1).upper()}"


class TextOverlayModel(BaseModel):
    text: str
    fontFamily: str = "Arial"
    fontSize: float = 24.0
    colorHex: str = "#FFFFFF"
    xPos: float = 0.5
    yPos: float = 0.5
    alignment: str = "center"

    @field_validator("colorHex", mode="before")
    @classmethod
    def _validate_color_hex(cls, value: Any) -> str:
        # Validate and canonicalize at the API/model boundary; keep canonical #RRGGBB(AA).
        normalized = normalize_drawtext_color(value)
        return f"#{normalized[2:]}"


class CaptionSegmentModel(BaseModel):
    text: str
    startOffset: float = 0.0
    duration: float = 0.0


class TimelineClipModel(BaseModel):
    id: str
    mediaAssetId: str = ""
    sourceStartTime: float = 0.0
    sourceDuration: float
    timelineStartTime: float
    posX: float = 0.0
    posY: float = 0.0
    scale: float = 1.0
    rotation: float = 0.0
    opacity: float = 1.0
    playbackSpeed: float = 1.0
    volume: float = 1.0
    isMuted: bool = False
    fadeInSeconds: float = 0.0
    fadeOutSeconds: float = 0.0
    captionConfig: Optional[CaptionSegmentModel] = None
    textConfig: Optional[TextOverlayModel] = None


class TimelineTrackModel(BaseModel):
    id: str
    type: str  # 'video', 'audio', 'caption', 'text'
    clips: List[TimelineClipModel] = []
    isMuted: bool = False
    isLocked: bool = False
    isHidden: bool = False
    volume: float = 1.0


class ExportSettingsModel(BaseModel):
    format: str = "mp4"
    resolutionWidth: int = 1920
    resolutionHeight: int = 1080
    fps: int = 30


class EditorProjectModel(BaseModel):
    id: str
    name: str = "Untitled Project"
    formatVersion: int = 1
    mediaAssets: List[MediaAssetModel] = []
    tracks: List[TimelineTrackModel] = []
    exportSettings: Optional[ExportSettingsModel] = None


class TimelineRenderRequest(BaseModel):
    project: EditorProjectModel
    output_path: str
    export_settings: Optional[ExportSettingsModel] = None
    overwrite: bool = False


class RenderJobStatus(BaseModel):
    job_id: str
    status: str  # 'queued', 'rendering', 'completed', 'cancelled', 'failed'
    progress: float = 0.0  # 0.0 to 100.0
    eta_seconds: Optional[float] = None
    output_path: str
    error: Optional[str] = None
    cleanup_error: Optional[str] = None


# --- Project Validation Layer ---

def _ensure_finite(value: float, label: str) -> None:
    if not math.isfinite(value):
        raise ValueError(f"{label} must be a finite number.")


def _get_required_asset_ids(project: EditorProjectModel) -> set[str]:
    """
    Returns media asset IDs required by active, visible clips during rendering.
    Matches build_ffmpeg_command's track visibility and audio enablement rules.
    """
    required_ids: set[str] = set()
    for track in project.tracks:
        if track.isHidden:
            continue
        if track.type == "video":
            for clip in track.clips:
                if clip.mediaAssetId and clip.mediaAssetId.strip():
                    required_ids.add(clip.mediaAssetId)
        elif track.type == "audio" and not track.isMuted and math.isfinite(track.volume) and track.volume > 0:
            for clip in track.clips:
                if (
                    clip.mediaAssetId
                    and clip.mediaAssetId.strip()
                    and not clip.isMuted
                    and math.isfinite(clip.volume)
                    and clip.volume > 0
                ):
                    required_ids.add(clip.mediaAssetId)
    return required_ids


def validate_project_and_output(request: TimelineRenderRequest) -> None:
    """
    Validates the incoming project and export destination before invoking FFmpeg.
    Raises ValueError with actionable, safe error message if validation fails.
    """
    out_path = request.output_path.strip()
    if not out_path:
        raise ValueError("Output path cannot be empty.")

    # Validate output extension
    valid_exts = (".mp4", ".mkv", ".mov", ".webm")
    if not any(out_path.lower().endswith(ext) for ext in valid_exts):
        raise ValueError(f"Output path must end with a valid video extension: {', '.join(valid_exts)}")

    # Check for existing destination file and overwrite policy
    if os.path.exists(out_path) and not request.overwrite:
        raise ValueError(f"Output file already exists: '{out_path}'. Overwrite was not confirmed.")

    out_dir = os.path.dirname(os.path.abspath(out_path))
    if not os.path.isdir(out_dir):
        try:
            os.makedirs(out_dir, exist_ok=True)
        except Exception as e:
            raise ValueError(f"Output directory cannot be created: {out_dir} ({e})")

    project = request.project

    # Export Settings Validation
    settings = request.export_settings or project.exportSettings or ExportSettingsModel()
    if settings.resolutionWidth <= 0 or settings.resolutionHeight <= 0:
        raise ValueError("Export resolution dimensions must be positive integers.")
    if settings.fps <= 0 or settings.fps > 120:
        raise ValueError("Export framerate must be between 1 and 120 FPS.")

    # Media Asset Map & File Existence (only check assets required by the rendered timeline)
    asset_map: Dict[str, MediaAssetModel] = {a.id: a for a in project.mediaAssets}
    required_asset_ids = _get_required_asset_ids(project)
    for asset_id in dict.fromkeys(a.id for a in project.mediaAssets if a.id in required_asset_ids):
        asset = asset_map[asset_id]
        if not asset.path or not os.path.exists(asset.path):
            raise ValueError(f"Media asset file not found or inaccessible: {asset.path}")
        if not os.path.isfile(asset.path):
            raise ValueError(f"Media asset path is not a regular file: {asset.path}")

    # Tracks & Clips Validation
    valid_track_types = {"video", "audio", "caption", "text"}
    has_clips = False
    has_visible_clips = False
    has_renderable_content = False
    candidate_audio_paths: List[str] = []

    for track in project.tracks:
        if track.type not in valid_track_types:
            raise ValueError(f"Invalid track type '{track.type}'. Must be one of {valid_track_types}.")
        _ensure_finite(track.volume, f"Track '{track.id}' volume")
        if track.volume < 0.0:
            raise ValueError(f"Track volume must be non-negative: {track.volume}")

        for clip in track.clips:
            has_clips = True
            if not track.isHidden:
                has_visible_clips = True

            _ensure_finite(clip.timelineStartTime, f"Clip '{clip.id}' timelineStartTime")
            _ensure_finite(clip.sourceDuration, f"Clip '{clip.id}' sourceDuration")
            _ensure_finite(clip.sourceStartTime, f"Clip '{clip.id}' sourceStartTime")
            _ensure_finite(clip.volume, f"Clip '{clip.id}' volume")
            _ensure_finite(clip.fadeInSeconds, f"Clip '{clip.id}' fadeInSeconds")
            _ensure_finite(clip.fadeOutSeconds, f"Clip '{clip.id}' fadeOutSeconds")
            _ensure_finite(clip.playbackSpeed, f"Clip '{clip.id}' playbackSpeed")
            _ensure_finite(clip.opacity, f"Clip '{clip.id}' opacity")
            _ensure_finite(clip.scale, f"Clip '{clip.id}' scale")
            _ensure_finite(clip.posX, f"Clip '{clip.id}' posX")
            _ensure_finite(clip.posY, f"Clip '{clip.id}' posY")
            _ensure_finite(clip.rotation, f"Clip '{clip.id}' rotation")

            if clip.timelineStartTime < 0.0:
                raise ValueError(f"Clip '{clip.id}' has invalid negative timeline start time: {clip.timelineStartTime}")
            if clip.sourceDuration <= 0.0:
                raise ValueError(f"Clip '{clip.id}' duration must be greater than zero.")
            if clip.sourceStartTime < 0.0:
                raise ValueError(f"Clip '{clip.id}' source start time cannot be negative.")
            if clip.volume < 0.0:
                raise ValueError(f"Clip '{clip.id}' volume cannot be negative.")
            if clip.fadeInSeconds < 0.0 or clip.fadeOutSeconds < 0.0:
                raise ValueError(f"Clip '{clip.id}' fade durations must be non-negative.")
            if clip.playbackSpeed <= 0.0 or clip.playbackSpeed > 16.0:
                raise ValueError(f"Clip '{clip.id}' playback speed must be between 0.1 and 16.0.")
            if clip.opacity < 0.0 or clip.opacity > 1.0:
                raise ValueError(f"Clip '{clip.id}' opacity must be between 0.0 and 1.0.")
            if clip.scale <= 0.0:
                raise ValueError(f"Clip '{clip.id}' scale must be positive.")

            if not track.isHidden and track.type in {"video", "audio"}:
                if not clip.mediaAssetId or not clip.mediaAssetId.strip():
                    raise ValueError(f"{track.type.capitalize()} clip '{clip.id}' is missing a mediaAssetId.")

            # If clip references a media asset, ensure asset exists and matches track compatibility
            asset: Optional[MediaAssetModel] = None
            if clip.mediaAssetId and clip.mediaAssetId.strip():
                if clip.mediaAssetId not in asset_map:
                    raise ValueError(f"Clip '{clip.id}' references unknown media asset ID '{clip.mediaAssetId}'.")
                asset = asset_map[clip.mediaAssetId]
                _ensure_finite(asset.durationSeconds, f"Media asset '{asset.id}' durationSeconds")
                if not track.isHidden:
                    asset_type = asset.type.strip().lower()
                    if track.type == "video" and asset_type == "audio":
                        raise ValueError(f"Clip '{clip.id}' on video track cannot reference audio asset '{asset.id}'.")
                    if track.type == "audio" and _is_image_asset(asset):
                        raise ValueError(f"Clip '{clip.id}' on audio track cannot reference image asset '{asset.id}'.")
                # Validate source bounds if duration is known
                if asset.durationSeconds > 0:
                    clip_end_source = clip.sourceStartTime + clip.sourceDuration
                    # Allow 0.5s tolerance for precision/rounding
                    if clip_end_source > asset.durationSeconds + 0.5:
                        raise ValueError(
                            f"Clip '{clip.id}' source boundary ({clip_end_source:.2f}s) "
                            f"exceeds asset duration ({asset.durationSeconds:.2f}s)."
                        )

            # Text clip validation
            if track.type == "text" or clip.textConfig is not None:
                cfg = clip.textConfig
                if cfg is None or cfg.text is None:
                    raise ValueError(f"Text clip '{clip.id}' missing text configuration.")
                _ensure_finite(cfg.fontSize, f"Text clip '{clip.id}' fontSize")
                _ensure_finite(cfg.xPos, f"Text clip '{clip.id}' xPos")
                _ensure_finite(cfg.yPos, f"Text clip '{clip.id}' yPos")
                if cfg.fontSize <= 0.0:
                    raise ValueError(f"Text clip '{clip.id}' font size must be positive.")
                try:
                    normalize_drawtext_color(cfg.colorHex)
                except ValueError as e:
                    raise ValueError(f"Text clip '{clip.id}' has invalid colorHex: {e}") from e

            # Caption clip validation
            if track.type == "caption" or clip.captionConfig is not None:
                cap = clip.captionConfig
                if cap is None or cap.text is None:
                    raise ValueError(f"Caption clip '{clip.id}' missing caption text configuration.")
                _ensure_finite(cap.startOffset, f"Caption clip '{clip.id}' startOffset")
                _ensure_finite(cap.duration, f"Caption clip '{clip.id}' duration")

            # Track renderable content across visible tracks matching build_ffmpeg_command()
            if not track.isHidden:
                if track.type == "video" and asset is not None:
                    has_renderable_content = True
                elif track.type == "text" and clip.textConfig is not None and clip.textConfig.text.strip():
                    has_renderable_content = True
                elif track.type == "caption" and clip.captionConfig is not None and clip.captionConfig.text.strip():
                    has_renderable_content = True
                elif (
                    track.type == "audio"
                    and not track.isMuted
                    and track.volume > 0
                    and not clip.isMuted
                    and clip.volume > 0
                    and asset is not None
                ):
                    candidate_audio_paths.append(asset.path)

    if not has_clips:
        raise ValueError("Project contains no timeline clips to render.")
    if not has_visible_clips:
        raise ValueError("All timeline tracks are hidden; at least one visible clip is required to render.")
    if not has_renderable_content:
        if any(has_audio_stream(p) for p in dict.fromkeys(candidate_audio_paths)):
            has_renderable_content = True
    if not has_renderable_content:
        raise ValueError("Project contains no renderable visible content to export.")


# --- FFmpeg Filtergraph Builder ---

def discover_media_executable(tool_name: str) -> Optional[str]:
    """
    Resolves FFmpeg/ffprobe across:
    1. Explicit `CLIP_EDITOR_<TOOL>_PATH` environment override
    2. Bundled sidecar directories relative to script or Python runtime
    3. System PATH (`shutil.which`)
    """
    env_key = f"CLIP_EDITOR_{tool_name.upper()}_PATH"
    env_override = os.environ.get(env_key, "").strip()
    if env_override and os.path.isfile(env_override):
        return env_override

    exe_name = f"{tool_name}.exe" if sys.platform == "win32" else tool_name
    script_dir = os.path.dirname(os.path.abspath(__file__))
    py_dir = os.path.dirname(os.path.abspath(sys.executable))
    candidate_roots = [
        script_dir,
        os.path.dirname(script_dir),
        py_dir,
        os.path.dirname(py_dir),
        os.path.dirname(os.path.dirname(py_dir)),
    ]

    seen_roots = set()
    for root in candidate_roots:
        if not root or root in seen_roots:
            continue
        seen_roots.add(root)
        for rel in (
            os.path.join("tools", "ffmpeg", "bin", exe_name),
            os.path.join("tools", "ffmpeg", exe_name),
            exe_name,
        ):
            candidate = os.path.join(root, rel)
            if os.path.isfile(candidate):
                return candidate

    return shutil.which(tool_name)


_audio_stream_cache: Dict[str, bool] = {}


def has_audio_stream(file_path: str) -> bool:
    """
    Checks if a media file contains at least one audio stream.
    Uses ffprobe with a fallback to ffmpeg inspection. Results are cached.
    """
    if file_path in _audio_stream_cache:
        return _audio_stream_cache[file_path]

    if not file_path or not os.path.isfile(file_path):
        return False

    ffprobe_exe = discover_media_executable("ffprobe") or "ffprobe"
    ffmpeg_exe = discover_media_executable("ffmpeg") or "ffmpeg"

    # 1. Try ffprobe
    try:
        res = subprocess.run(
            [
                ffprobe_exe,
                "-v", "error",
                "-select_streams", "a:0",
                "-show_entries", "stream=codec_type",
                "-of", "default=noprint_wrappers=1:nokey=1",
                file_path,
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=5.0,
        )
        has_audio = (res.returncode == 0 and "audio" in res.stdout.lower())
        _audio_stream_cache[file_path] = has_audio
        return has_audio
    except Exception as e:
        logger.warning("ffprobe audio stream check failed for %s: %s", file_path, e)

    # 2. Fallback: check ffmpeg -i output for 'Audio:'
    try:
        res = subprocess.run(
            [ffmpeg_exe, "-i", file_path],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=5.0,
        )
        has_audio = "Audio:" in res.stderr
        _audio_stream_cache[file_path] = has_audio
        return has_audio
    except Exception as e:
        logger.warning("ffmpeg stream check failed for %s: %s", file_path, e)
        _audio_stream_cache[file_path] = False
        return False


def _build_atempo_filter_chain(speed: float) -> List[str]:
    """
    Builds a list of atempo filter strings for FFmpeg.
    FFmpeg's atempo filter only supports values between 0.5 and 2.0.
    Values outside this range must be chained (e.g. 4.0 -> atempo=2.0,atempo=2.0).
    """
    if abs(speed - 1.0) < 0.001 or speed <= 0:
        return []

    filters: List[str] = []
    rem_speed = speed
    while rem_speed > 2.0:
        filters.append("atempo=2.0")
        rem_speed /= 2.0
    while rem_speed < 0.5:
        filters.append("atempo=0.5")
        rem_speed /= 0.5

    if abs(rem_speed - 1.0) >= 0.001:
        filters.append(f"atempo={rem_speed:.4f}")
    return filters


TEXT_REFERENCE_SHORT_SIDE = 360.0

_SYSTEM_FONT_FALLBACKS = {
    "win32": [
        "C:/Windows/Fonts/arial.ttf",
        "C:/Windows/Fonts/calibri.ttf",
        "C:/Windows/Fonts/segoeui.ttf",
    ],
    "darwin": [
        "/System/Library/Fonts/Helvetica.ttc",
        "/Library/Fonts/Arial.ttf",
    ],
    "linux": [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/TTF/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
    ],
}

_FONT_FAMILY_CANDIDATES = {
    "win32": {
        "arial": ["C:/Windows/Fonts/arial.ttf"],
        "roboto": [
            "C:/Windows/Fonts/Roboto-Regular.ttf",
            "C:/Windows/Fonts/roboto-regular.ttf",
        ],
        "courier": ["C:/Windows/Fonts/cour.ttf"],
        "courier new": ["C:/Windows/Fonts/cour.ttf"],
        "helvetica": [
            "C:/Windows/Fonts/Helvetica.ttf",
            "C:/Windows/Fonts/arial.ttf",
        ],
        "times new roman": ["C:/Windows/Fonts/times.ttf"],
        "times": ["C:/Windows/Fonts/times.ttf"],
        "calibri": ["C:/Windows/Fonts/calibri.ttf"],
        "segoe ui": ["C:/Windows/Fonts/segoeui.ttf"],
        "consolas": ["C:/Windows/Fonts/consola.ttf"],
    },
    "darwin": {
        "arial": [
            "/Library/Fonts/Arial.ttf",
            "/System/Library/Fonts/Supplemental/Arial.ttf",
        ],
        "roboto": [
            "/Library/Fonts/Roboto-Regular.ttf",
            "/System/Library/Fonts/Supplemental/Roboto-Regular.ttf",
        ],
        "courier": [
            "/Library/Fonts/Courier New.ttf",
            "/System/Library/Fonts/Supplemental/Courier New.ttf",
            "/System/Library/Fonts/Courier.ttc",
        ],
        "courier new": [
            "/Library/Fonts/Courier New.ttf",
            "/System/Library/Fonts/Supplemental/Courier New.ttf",
        ],
        "helvetica": [
            "/System/Library/Fonts/Helvetica.ttc",
            "/System/Library/Fonts/HelveticaNeue.ttc",
        ],
        "times new roman": [
            "/Library/Fonts/Times New Roman.ttf",
            "/System/Library/Fonts/Supplemental/Times New Roman.ttf",
            "/System/Library/Fonts/Times.ttc",
        ],
        "times": [
            "/Library/Fonts/Times New Roman.ttf",
            "/System/Library/Fonts/Supplemental/Times New Roman.ttf",
            "/System/Library/Fonts/Times.ttc",
        ],
    },
    "linux": {
        "arial": [
            "/usr/share/fonts/truetype/msttcorefonts/Arial.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        ],
        "roboto": [
            "/usr/share/fonts/truetype/roboto/unhinted/RobotoTTF/Roboto-Regular.ttf",
            "/usr/share/fonts/truetype/roboto/Roboto-Regular.ttf",
        ],
        "courier": [
            "/usr/share/fonts/truetype/msttcorefonts/Courier_New.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
        ],
        "courier new": [
            "/usr/share/fonts/truetype/msttcorefonts/Courier_New.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
        ],
        "helvetica": [
            "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        ],
        "times new roman": [
            "/usr/share/fonts/truetype/msttcorefonts/Times_New_Roman.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSerif-Regular.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf",
        ],
        "times": [
            "/usr/share/fonts/truetype/msttcorefonts/Times_New_Roman.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSerif-Regular.ttf",
            "/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf",
        ],
    },
}


def _format_drawtext_font_path(path: str) -> str:
    if sys.platform == "win32":
        return path.replace("\\", "/").replace(":", "\\:")
    return path


def _get_system_font_path(font_family: Optional[str] = None) -> str:
    """Resolves a TrueType font for drawtext, preferring the requested family with safe fallback."""
    platform_key = "win32" if sys.platform == "win32" else ("darwin" if sys.platform == "darwin" else "linux")
    family_map = _FONT_FAMILY_CANDIDATES.get(platform_key, {})
    normalized_family = font_family.strip().lower() if font_family else ""

    candidates: List[str] = []
    if normalized_family:
        candidates.extend(family_map.get(normalized_family, []))
    candidates.extend(_SYSTEM_FONT_FALLBACKS.get(platform_key, []))

    seen = set()
    for candidate in candidates:
        if candidate in seen:
            continue
        seen.add(candidate)
        if os.path.exists(candidate):
            return _format_drawtext_font_path(candidate)
    return ""


def _compute_scaled_text_fontsize(base_font_size: float, canvas_width: int, canvas_height: int) -> int:
    """Scales logical text font size proportionally to the export canvas short side."""
    short_side = min(canvas_width, canvas_height)
    scale = (short_side / TEXT_REFERENCE_SHORT_SIDE) if short_side > 0 else 1.0
    return max(10, int(round(base_font_size * scale)))


def _build_drawtext_alpha_expr(
    opacity: float,
    clip_start: float,
    clip_end: float,
    fade_in_seconds: float,
    fade_out_seconds: float,
) -> str:
    """Builds a drawtext alpha value or per-frame fade expression matching preview opacity."""
    base_alpha = max(0.0, min(1.0, opacity))
    fade_in = max(0.0, fade_in_seconds)
    fade_out = max(0.0, fade_out_seconds)

    if base_alpha <= 0.0 or (fade_in < 0.0001 and fade_out < 0.0001):
        return f"{base_alpha:.3f}"

    terms = [f"{base_alpha:.3f}"]
    if fade_in >= 0.0001:
        terms.append(f"clip((t-{clip_start:.4f})/{fade_in:.4f},0,1)")
    if fade_out >= 0.0001:
        terms.append(f"clip(({clip_end:.4f}-t)/{fade_out:.4f},0,1)")
    return "'" + "*".join(terms) + "'"


def _merge_time_intervals(
    intervals: List[tuple[float, float]],
    eps: float = 1e-4,
) -> List[tuple[float, float]]:
    """Merges overlapping or adjacent half-open [start, end) timeline intervals."""
    valid = sorted((s, e) for s, e in intervals if (e - s) > eps)
    if not valid:
        return []
    merged = [valid[0]]
    for start, end in valid[1:]:
        prev_start, prev_end = merged[-1]
        if start <= prev_end + eps:
            merged[-1] = (prev_start, max(prev_end, end))
        else:
            merged.append((start, end))
    return merged


def _compute_shadow_overlaps(
    clip_start: float,
    clip_end: float,
    shadow_intervals: List[tuple[float, float]],
    eps: float = 5e-4,
) -> tuple[bool, List[tuple[float, float]]]:
    """
    Evaluates [clip_start, clip_end) against active upper/earlier clip shadow intervals.
    Returns (has_unshadowed_portion, merged_shadow_overlaps_within_clip).
    """
    if clip_end - clip_start <= eps:
        return False, []

    overlaps: List[tuple[float, float]] = []
    for s_start, s_end in _merge_time_intervals(shadow_intervals, eps=eps):
        ov_start = max(clip_start, s_start)
        ov_end = min(clip_end, s_end)
        if ov_end - ov_start > eps:
            overlaps.append((ov_start, ov_end))

    if not overlaps:
        return True, []

    merged_overlaps = _merge_time_intervals(overlaps, eps=eps)
    covered = sum(e - s for s, e in merged_overlaps)
    if covered >= (clip_end - clip_start) - eps:
        return False, merged_overlaps
    return True, merged_overlaps


def _escape_drawtext(text: str) -> str:
    """Escapes special characters in text for FFmpeg drawtext."""
    return text.replace("\\", "\\\\").replace("'", "\u2019").replace(":", "\\:").replace("%", "\\%")


IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".bmp", ".gif"}


def _is_image_asset(asset: MediaAssetModel) -> bool:
    """Returns True if the media asset represents a still image rather than a video stream."""
    if asset.type.strip().lower() == "image":
        return True
    ext = os.path.splitext(asset.path)[1].lower()
    return ext in IMAGE_EXTENSIONS


def _is_gif_asset(asset: MediaAssetModel) -> bool:
    """Returns True if the media asset uses the GIF container/demuxer."""
    return os.path.splitext(asset.path)[1].lower() == ".gif"


def _escape_subtitles_filter_path(path: str) -> str:
    """
    Escapes a local SRT file path for FFmpeg's two-level `subtitles='...'` filtergraph parser.
    Handles Windows backslashes, drive colons, and apostrophes inside single-quoted options.
    """
    return (
        path.replace("\\", "/")
        .replace(":", "\\:")
        .replace("'", "\\'\\''")
    )


def _format_srt_timestamp(seconds: float) -> str:
    total_ms = max(0, int(round(seconds * 1000)))
    hours = total_ms // 3600000
    mins = (total_ms % 3600000) // 60000
    secs = (total_ms % 60000) // 1000
    ms = total_ms % 1000
    return f"{hours:02d}:{mins:02d}:{secs:02d},{ms:03d}"


def build_ffmpeg_command(
    request: TimelineRenderRequest,
    temp_dir: str,
) -> tuple[List[str], float, List[str]]:
    """
    Constructs the complete FFmpeg command with complex filtergraph.
    Returns: (ffmpeg_args_list, total_timeline_duration, temp_files_created).
    """
    project = request.project
    settings = request.export_settings or project.exportSettings or ExportSettingsModel()
    target_w = settings.resolutionWidth
    target_h = settings.resolutionHeight
    fps = settings.fps

    temp_files: List[str] = []

    # Map assets by ID
    asset_map: Dict[str, MediaAssetModel] = {a.id: a for a in project.mediaAssets}

    # Find total timeline duration
    total_duration = 0.0
    for track in project.tracks:
        if track.isHidden:
            continue
        for clip in track.clips:
            speed = clip.playbackSpeed if clip.playbackSpeed > 0 else 1.0
            clip_dur = clip.sourceDuration / speed
            end = clip.timelineStartTime + clip_dur
            if end > total_duration:
                total_duration = end
    total_duration = max(total_duration, 1.0)

    # Prepare inputs and track clips
    cmd_inputs: List[str] = []
    filter_chains: List[str] = []

    input_index = 0

    # 1. Base Canvas Filter: solid black background with target resolution, fps, duration
    filter_chains.append(f"color=c=black:s={target_w}x{target_h}:r={fps}:d={total_duration:.3f}[canvas_base]")
    current_video_label = "canvas_base"

    # 2. Video Clips
    video_tracks = [t for t in project.tracks if t.type == "video" and not t.isHidden]
    # Stacking order: upper video tracks (index 0) appear in foreground (highest z-index),
    # lower video tracks appear in background (lowest z-index, overlaid onto canvas first).
    num_video_tracks = len(video_tracks)
    track_z_order_map = {
        track.id: (num_video_tracks - 1 - idx)
        for idx, track in enumerate(video_tracks)
    }

    video_clips_to_render: List[tuple[TimelineTrackModel, TimelineClipModel]] = []
    for track in video_tracks:
        for clip in track.clips:
            if clip.mediaAssetId in asset_map:
                video_clips_to_render.append((track, clip))

    # Sort video clips primarily by Z-order (background tracks first, foreground tracks on top),
    # and secondary by timeline start time within each layer.
    video_clips_to_render.sort(
        key=lambda x: (track_z_order_map.get(x[0].id, 0), x[1].timelineStartTime)
    )

    video_clip_idx = 0
    for track, clip in video_clips_to_render:
        asset = asset_map[clip.mediaAssetId]
        clip_start = clip.timelineStartTime
        speed = clip.playbackSpeed if clip.playbackSpeed > 0 else 1.0
        effective_dur = clip.sourceDuration / speed
        clip_end = clip.timelineStartTime + effective_dur
        is_image = _is_image_asset(asset)

        if is_image:
            # Loop still images for the full effective clip duration at export FPS
            # so single-frame image inputs do not terminate after frame 1.
            if _is_gif_asset(asset):
                cmd_inputs.extend([
                    "-stream_loop", "-1",
                    "-t", f"{effective_dur:.3f}",
                    "-i", asset.path,
                ])
            else:
                cmd_inputs.extend([
                    "-loop", "1",
                    "-framerate", str(fps),
                    "-t", f"{effective_dur:.3f}",
                    "-i", asset.path,
                ])
        else:
            # Fast input seeking and duration for video streams
            cmd_inputs.extend([
                "-ss", f"{clip.sourceStartTime:.3f}",
                "-t", f"{clip.sourceDuration:.3f}",
                "-i", asset.path,
            ])
        v_in = f"{input_index}:v"
        input_index += 1

        # Video filter processing: speed, base fit, scale modifier, rotation, fade, opacity
        v_filters = []
        if not is_image and clip.playbackSpeed != 1.0:
            speed_mult = 1.0 / clip.playbackSpeed
            v_filters.append(f"setpts=(PTS-STARTPTS)*{speed_mult:.4f}+{clip_start:.3f}/TB")
        else:
            v_filters.append(f"setpts=PTS-STARTPTS+{clip_start:.3f}/TB")

        # 1. Scale maintaining aspect ratio to fit canvas dimensions
        v_filters.append(f"scale={target_w}:{target_h}:force_original_aspect_ratio=decrease,setsar=1")

        # 2. Scale modifier (uniform scale around center, enforcing even dimensions for yuv420p)
        if abs(clip.scale - 1.0) > 0.001 and clip.scale > 0:
            v_filters.append(f"scale=w='trunc(iw*{clip.scale:.4f}/2)*2':h='trunc(ih*{clip.scale:.4f}/2)*2'")

        # Ensure alpha channel is present for rotation and opacity blending
        v_filters.append("format=yuva420p")

        # 3. Rotation (around center, clockwise in radians with expanded transparent bounding box)
        if abs(clip.rotation) > 0.01:
            angle_rad = clip.rotation * math.pi / 180.0
            v_filters.append(
                f"rotate=a={angle_rad:.6f}:ow='rotw({angle_rad:.6f})':oh='roth({angle_rad:.6f})':c=none"
            )

        # 4. Fade in & out on alpha channel
        if clip.fadeInSeconds > 0:
            fade_in_d = min(clip.fadeInSeconds, effective_dur)
            v_filters.append(f"fade=t=in:st={clip_start:.3f}:d={fade_in_d:.3f}:alpha=1")
        if clip.fadeOutSeconds > 0:
            fade_out_d = min(clip.fadeOutSeconds, effective_dur)
            fade_out_st = max(clip_start, clip_end - fade_out_d)
            v_filters.append(f"fade=t=out:st={fade_out_st:.3f}:d={fade_out_d:.3f}:alpha=1")

        # 5. Base Opacity
        if clip.opacity < 1.0:
            clamped_opacity = max(0.0, min(1.0, clip.opacity))
            v_filters.append(f"colorchannelmixer=aa={clamped_opacity:.3f}")

        v_prep_label = f"v_prep_{video_clip_idx}"
        filter_chains.append(f"[{v_in}]{','.join(v_filters)}[{v_prep_label}]")

        # 6. Overlay onto canvas with position translation and timeline enable window
        x_offset = clip.posX * (target_w / 2.0)
        y_offset = clip.posY * (target_h / 2.0)
        if abs(x_offset) < 0.01 and abs(y_offset) < 0.01:
            overlay_xy = "x=(W-w)/2:y=(H-h)/2"
        else:
            overlay_xy = f"x='(W-w)/2+({x_offset:.2f})':y='(H-h)/2+({y_offset:.2f})'"

        # Overlay onto canvas with timeline enable window
        next_v_label = f"canvas_v_{video_clip_idx}"
        filter_chains.append(
            f"[{current_video_label}][{v_prep_label}]overlay={overlay_xy}:enable='between(t,{clip_start:.3f},{clip_end:.3f})':eof_action=pass[{next_v_label}]"
        )
        current_video_label = next_v_label
        video_clip_idx += 1

    # 3. Text Overlays
    text_tracks = [t for t in project.tracks if t.type == "text" and not t.isHidden]
    text_overlay_idx = 0

    for track in text_tracks:
        for clip in track.clips:
            cfg = clip.textConfig
            if not cfg or not cfg.text.strip():
                continue

            speed = clip.playbackSpeed if clip.playbackSpeed > 0 else 1.0
            effective_dur = max(0.0, clip.sourceDuration / speed)
            clip_start = clip.timelineStartTime
            clip_end = clip_start + effective_dur
            safe_text = _escape_drawtext(cfg.text.strip())
            fontsize = _compute_scaled_text_fontsize(cfg.fontSize, target_w, target_h)

            # Alignment and position
            # xPos and yPos are normalized (0.0 to 1.0)
            x_pos = max(0.0, min(1.0, cfg.xPos))
            y_pos = max(0.0, min(1.0, cfg.yPos))
            x_expr = f"(w-text_w)*{x_pos:.3f}"
            y_expr = f"(h-text_h)*{y_pos:.3f}"

            raw_align = (cfg.alignment or "center").strip().lower()
            text_align = raw_align if raw_align in {"left", "center", "right"} else "center"

            # Color handling: strictly validate and normalize to 0xRRGGBB(AA)
            color = normalize_drawtext_color(cfg.colorHex)

            font_path = _get_system_font_path(cfg.fontFamily)
            font_opt = f"fontfile='{font_path}':" if font_path else ""
            alpha_expr = _build_drawtext_alpha_expr(
                clip.opacity,
                clip_start,
                clip_end,
                clip.fadeInSeconds,
                clip.fadeOutSeconds,
            )

            dt_filter = (
                f"drawtext={font_opt}text='{safe_text}':fontsize={fontsize}:"
                f"fontcolor={color}:text_align={text_align}:alpha={alpha_expr}:"
                f"x={x_expr}:y={y_expr}:enable='between(t,{clip_start:.3f},{clip_end:.3f})'"
            )

            next_txt_label = f"canvas_txt_{text_overlay_idx}"
            filter_chains.append(f"[{current_video_label}]{dt_filter}[{next_txt_label}]")
            current_video_label = next_txt_label
            text_overlay_idx += 1

    # 4. Captions & Subtitles
    caption_tracks = [t for t in project.tracks if t.type == "caption" and not t.isHidden]
    caption_clips: List[TimelineClipModel] = []
    for track in caption_tracks:
        caption_clips.extend([c for c in track.clips if c.captionConfig and c.captionConfig.text.strip()])

    if caption_clips:
        caption_clips.sort(key=lambda c: c.timelineStartTime)
        srt_file_path = os.path.join(temp_dir, f"captions_{uuid.uuid4().hex[:8]}.srt")
        with open(srt_file_path, "w", encoding="utf-8") as srt_f:
            for idx, c in enumerate(caption_clips):
                c_start = c.timelineStartTime
                c_end = c.timelineStartTime + c.sourceDuration
                srt_f.write(f"{idx + 1}\n")
                srt_f.write(f"{_format_srt_timestamp(c_start)} --> {_format_srt_timestamp(c_end)}\n")
                srt_f.write(f"{c.captionConfig.text.strip()}\n\n")

        temp_files.append(srt_file_path)
        escaped_srt = _escape_subtitles_filter_path(srt_file_path)
        # Render subtitles via libass filter
        sub_filter = (
            f"subtitles='{escaped_srt}':force_style='FontSize=16,PrimaryColour=&H00FFFFFF,"
            f"BackColour=&H80000000,BorderStyle=4,Outline=1,Alignment=2,MarginV=30'"
        )
        filter_chains.append(f"[{current_video_label}]{sub_filter}[vout]")
    else:
        filter_chains.append(f"[{current_video_label}]null[vout]")

    # 5. Audio Pipeline & Mixing
    audio_clips_to_mix: List[tuple[TimelineTrackModel, TimelineClipModel, List[tuple[float, float]]]] = []

    # Dedicated audio tracks (only if enabled, positive volume, and the asset contains an audio stream)
    for track in project.tracks:
        if track.type == "audio" and not track.isHidden and not track.isMuted and track.volume > 0:
            for clip in track.clips:
                if not clip.isMuted and clip.volume > 0 and clip.mediaAssetId in asset_map:
                    asset = asset_map[clip.mediaAssetId]
                    if has_audio_stream(asset.path):
                        audio_clips_to_mix.append((track, clip, []))

    # Dynamic video-track embedded audio selection matching Flutter preview's top-down
    # getActiveClipAt() + _syncWithTimeline() semantics: any active visible clip (video,
    # image, muted clip, or clip on a muted visible track) shadows lower/later video clips
    # over its [clip_start, clip_end) interval, while gaps allow lower tracks to play.
    shadow_intervals: List[tuple[float, float]] = []
    for track in video_tracks:
        for clip in track.clips:
            speed = clip.playbackSpeed if clip.playbackSpeed > 0 else 1.0
            effective_dur = max(0.0, clip.sourceDuration / speed)
            clip_start = clip.timelineStartTime
            clip_end = clip_start + effective_dur
            if effective_dur <= 0.0:
                continue

            has_active_portion, muted_intervals = _compute_shadow_overlaps(
                clip_start,
                clip_end,
                shadow_intervals,
            )
            shadow_intervals.append((clip_start, clip_end))

            if (
                has_active_portion
                and not track.isMuted
                and track.volume > 0
                and not clip.isMuted
                and clip.volume > 0
                and clip.mediaAssetId in asset_map
            ):
                asset = asset_map[clip.mediaAssetId]
                if asset.type == "video" and not _is_image_asset(asset) and has_audio_stream(asset.path):
                    audio_clips_to_mix.append((track, clip, muted_intervals))

    audio_labels: List[str] = []
    audio_idx = 0

    for track, clip, muted_intervals in audio_clips_to_mix:
        asset = asset_map[clip.mediaAssetId]
        cmd_inputs.extend([
            "-ss", f"{clip.sourceStartTime:.3f}",
            "-t", f"{clip.sourceDuration:.3f}",
            "-i", asset.path,
        ])
        a_in = f"{input_index}:a"
        input_index += 1

        speed = clip.playbackSpeed if clip.playbackSpeed > 0 else 1.0
        effective_dur = clip.sourceDuration / speed

        a_filters = ["asetpts=PTS-STARTPTS"]

        # Playback speed adjustment via chained atempo filters
        if abs(speed - 1.0) >= 0.001:
            a_filters.extend(_build_atempo_filter_chain(speed))

        # Volume calculation
        eff_vol = track.volume * clip.volume
        if abs(eff_vol - 1.0) > 0.001:
            a_filters.append(f"volume={eff_vol:.3f}")

        # Fade in & out
        if clip.fadeInSeconds > 0:
            fade_in_d = min(clip.fadeInSeconds, effective_dur)
            a_filters.append(f"afade=t=in:st=0:d={fade_in_d:.3f}")
        if clip.fadeOutSeconds > 0:
            fade_out_d = min(clip.fadeOutSeconds, effective_dur)
            fade_out_st = max(0.0, effective_dur - fade_out_d)
            a_filters.append(f"afade=t=out:st={fade_out_st:.3f}:d={fade_out_d:.3f}")

        # Delay to timeline position
        delay_ms = max(0, int(round(clip.timelineStartTime * 1000)))
        a_filters.append(f"adelay={delay_ms}|{delay_ms}")

        # Silence intervals where higher-priority video clips or upper image overlays are active
        if muted_intervals:
            gate_terms = [
                f"gte(t,{m_start:.3f})*lt(t,{m_end:.3f})"
                for m_start, m_end in muted_intervals
            ]
            a_filters.append(f"volume=0:enable='{'+'.join(gate_terms)}'")

        a_filters.append(f"apad=whole_dur={total_duration:.3f}")

        a_out_label = f"a_clip_{audio_idx}"
        filter_chains.append(f"[{a_in}]{','.join(a_filters)}[{a_out_label}]")
        audio_labels.append(f"[{a_out_label}]")
        audio_idx += 1

    if audio_labels:
        mix_inputs = "".join(audio_labels)
        filter_chains.append(f"{mix_inputs}amix=inputs={len(audio_labels)}:dropout_transition=0:normalize=0[aout]")
    else:
        # Generate silent stereo audio track matching total duration
        filter_chains.append(f"anullsrc=r=44100:cl=stereo:d={total_duration:.3f}[aout]")

    full_filter_complex = ";".join(filter_chains)

    # Build full command
    cmd = [discover_media_executable("ffmpeg") or "ffmpeg"]
    if request.overwrite:
        cmd.append("-y")
    else:
        cmd.append("-n")

    cmd.extend(cmd_inputs)
    cmd.extend([
        "-filter_complex", full_filter_complex,
        "-map", "[vout]",
        "-map", "[aout]",
        "-c:v", "libx264",
        "-preset", "fast",
        "-pix_fmt", "yuv420p",
        "-c:a", "aac",
        "-b:a", "192k",
        "-r", str(fps),
        "-t", f"{total_duration:.3f}",
        "-progress", "pipe:1",
        request.output_path,
    ])

    return cmd, total_duration, temp_files


# --- Rendering Job Manager ---

class RenderJob:
    def __init__(self, job_id: str, output_path: str, total_duration: float, temp_files: List[str]):
        self.job_id = job_id
        self.output_path = output_path
        self.total_duration = total_duration
        self.temp_files = list(temp_files) if temp_files else []
        self.status = "queued"
        self.progress = 0.0
        self.eta_seconds: Optional[float] = None
        self.error: Optional[str] = None
        self.cleanup_error: Optional[str] = None
        self.process: Optional[subprocess.Popen] = None
        self.cancelled = False
        self.created_at: float = time.monotonic()
        self.finished_at: Optional[float] = None
        self._finalizing: bool = False
        self._execution_active: bool = False
        self._lock = threading.Lock()

    def mark_execution_started(self) -> None:
        with self._lock:
            self._execution_active = True

    def mark_execution_finished(self) -> None:
        with self._lock:
            self._execution_active = False

    def is_evictable(self) -> Optional[float]:
        """Returns terminal finished_at timestamp only once settled and inactive, else None."""
        with self._lock:
            if (
                self.status in ("completed", "failed", "cancelled")
                and not self._finalizing
                and not self._execution_active
                and self.finished_at is not None
            ):
                return self.finished_at
            return None

    def _finalize_terminal_state(self) -> None:
        with self._lock:
            self.process = None
            self.temp_files = []
            self._finalizing = False
            if self.finished_at is None:
                self.finished_at = time.monotonic()

    def update_progress(self, out_time_seconds: float, speed_factor: Optional[float] = None):
        with self._lock:
            if self.status in ("completed", "failed", "cancelled"):
                return
            pct = (out_time_seconds / self.total_duration) * 100.0 if self.total_duration > 0 else 0.0
            self.progress = max(0.0, min(99.0, pct))
            self.status = "rendering"

            if speed_factor and speed_factor > 0:
                rem_seconds = self.total_duration - out_time_seconds
                self.eta_seconds = max(0.0, rem_seconds / speed_factor)

    def cancel(self):
        with self._lock:
            if self.status in ("completed", "failed"):
                # Already finished or failed; do not alter completed status or delete output
                return
            if self.cancelled:
                return
            self.cancelled = True
            self.status = "cancelled"
            self._finalizing = True
            proc = self.process

        try:
            if proc and proc.poll() is None:
                try:
                    proc.kill()
                except Exception as e:
                    logger.warning("Error killing process for job %s: %s", self.job_id, e)
                try:
                    proc.wait(timeout=3.0)
                except Exception as e:
                    logger.warning("Timeout waiting for process termination for job %s: %s", self.job_id, e)

            self._cleanup()
        finally:
            self._finalize_terminal_state()

    def set_completed(self):
        with self._lock:
            if self.cancelled or self.status in ("completed", "failed", "cancelled"):
                return
            self.status = "completed"
            self.progress = 100.0
            self.eta_seconds = 0.0
            self._finalizing = True
        try:
            self._cleanup()
        finally:
            self._finalize_terminal_state()

    def set_failed(self, error: str):
        with self._lock:
            if self.cancelled or self.status in ("completed", "failed", "cancelled"):
                return
            self.status = "failed"
            self.error = error
            self._finalizing = True
        try:
            self._cleanup()
        finally:
            self._finalize_terminal_state()

    def _safe_remove(self, path: str, max_retries: int = 10, delay: float = 0.05) -> bool:
        """Safely removes a file with bounded retry logic for Windows file lock release."""
        if not path:
            return True
        for attempt in range(max_retries):
            if not os.path.exists(path):
                return True
            try:
                os.remove(path)
                return True
            except PermissionError:
                time.sleep(delay)
            except FileNotFoundError:
                return True
            except Exception as e:
                logger.warning("Attempt %d removing %s failed: %s", attempt + 1, path, e)
                time.sleep(delay)
        if os.path.exists(path):
            logger.error("Failed to delete %s after %d retries.", path, max_retries)
            return False
        return True

    def _cleanup(self):
        # 1. Clean up temporary files (e.g. temporary SRT files)
        for f in self.temp_files:
            try:
                if not self._safe_remove(f):
                    msg = f"Failed to clean up temporary file: {f}"
                    logger.error(msg)
                    if not self.cleanup_error:
                        self.cleanup_error = msg
            except Exception as e:
                logger.error("Error removing temp file %s: %s", f, e)
                if not self.cleanup_error:
                    self.cleanup_error = str(e)

        # 2. If cancelled or failed, remove partial output file
        if self.status in ("cancelled", "failed"):
            try:
                if not self._safe_remove(self.output_path):
                    msg = f"Failed to clean up incomplete output file: {self.output_path}"
                    logger.error(msg)
                    if not self.cleanup_error:
                        self.cleanup_error = msg
            except Exception as e:
                logger.error("Error removing incomplete output file %s: %s", self.output_path, e)
                if not self.cleanup_error:
                    self.cleanup_error = str(e)

    def to_status(self) -> RenderJobStatus:
        with self._lock:
            return RenderJobStatus(
                job_id=self.job_id,
                status=self.status,
                progress=round(self.progress, 1),
                eta_seconds=round(self.eta_seconds, 1) if self.eta_seconds is not None else None,
                output_path=self.output_path,
                error=self.error,
                cleanup_error=self.cleanup_error,
            )


class RenderJobManager:
    _instance = None
    _lock = threading.Lock()

    def __new__(cls):
        with cls._lock:
            if cls._instance is None:
                cls._instance = super(RenderJobManager, cls).__new__(cls)
                cls._instance.jobs: Dict[str, RenderJob] = {}
                cls._instance._last_cleanup_at: Optional[float] = None
            return cls._instance

    def cleanup_expired_jobs(self, force: bool = True) -> int:
        """
        Removes expired or excess terminal jobs while never touching queued, active,
        or finalizing jobs. Never deletes exported outputs or source media files.
        """
        retention_seconds = get_render_job_retention_seconds()
        max_retained = get_max_retained_terminal_jobs()
        cleanup_interval = get_render_job_cleanup_interval_seconds()
        now = time.monotonic()

        with self._lock:
            evictable: List[tuple[float, str]] = []
            for job_id, job in self.jobs.items():
                finished_at = job.is_evictable()
                if finished_at is not None:
                    evictable.append((finished_at, job_id))

            run_ttl_sweep = force or (
                self._last_cleanup_at is None
                or cleanup_interval == 0.0
                or (now - self._last_cleanup_at) >= cleanup_interval
            )
            over_capacity = len(evictable) > max_retained

            if not run_ttl_sweep and not over_capacity:
                return 0

            removed_ids: set[str] = set()
            remaining_terminal: List[tuple[float, str]] = []

            if run_ttl_sweep:
                for finished_at, job_id in evictable:
                    if (now - finished_at) >= retention_seconds:
                        removed_ids.add(job_id)
                    else:
                        remaining_terminal.append((finished_at, job_id))
                self._last_cleanup_at = now
            else:
                remaining_terminal = evictable

            if len(remaining_terminal) > max_retained:
                remaining_terminal.sort(key=lambda item: item[0])
                excess = len(remaining_terminal) - max_retained
                for _, job_id in remaining_terminal[:excess]:
                    removed_ids.add(job_id)

            for job_id in removed_ids:
                self.jobs.pop(job_id, None)

            return len(removed_ids)

    def _cleanup_safely(self, force: bool = False) -> int:
        try:
            return self.cleanup_expired_jobs(force=force)
        except Exception as e:
            logger.warning("Render job cleanup failed safely: %s", e)
            return 0

    def create_job(self, output_path: str, total_duration: float, temp_files: List[str]) -> RenderJob:
        self._cleanup_safely(force=False)
        job_id = uuid.uuid4().hex
        job = RenderJob(job_id, output_path, total_duration, temp_files)
        with self._lock:
            self.jobs[job_id] = job
        return job

    def get_job(self, job_id: str) -> Optional[RenderJob]:
        self._cleanup_safely(force=False)
        try:
            retention_seconds = get_render_job_retention_seconds()
            now = time.monotonic()
        except Exception:
            retention_seconds = DEFAULT_RENDER_JOB_RETENTION_SECONDS
            now = None

        with self._lock:
            job = self.jobs.get(job_id)
            if job is None:
                return None
            if now is not None:
                finished_at = job.is_evictable()
                if finished_at is not None and (now - finished_at) >= retention_seconds:
                    self.jobs.pop(job_id, None)
                    return None
            return job

    def cancel_all_active(self) -> int:
        """Cancels any queued or running FFmpeg render jobs on server shutdown."""
        with self._lock:
            active_jobs = [
                job
                for job in self.jobs.values()
                if job.status in ("queued", "rendering") and not job.cancelled
            ]
        cancelled_count = 0
        for job in active_jobs:
            try:
                job.cancel()
                cancelled_count += 1
            except Exception as e:
                logger.warning("Error cancelling job %s during shutdown: %s", job.job_id, e)
        return cancelled_count

    def start_render_job(self, job: RenderJob, ffmpeg_cmd: List[str]):
        """Runs the FFmpeg rendering process in a background thread."""
        job.mark_execution_started()
        thread = threading.Thread(
            target=self._run_ffmpeg_process,
            args=(job, ffmpeg_cmd),
            daemon=True,
        )
        try:
            thread.start()
        except Exception:
            job.mark_execution_finished()
            raise

    def _run_ffmpeg_process(self, job: RenderJob, ffmpeg_cmd: List[str]):
        watchdog_timer: Optional[threading.Timer] = None
        timed_out_event = threading.Event()
        try:
            logger.info("Starting FFmpeg render job %s", job.job_id)
            render_timeout = get_render_timeout_seconds()
            job.process = subprocess.Popen(
                ffmpeg_cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
                universal_newlines=True,
            )

            def _on_render_timeout():
                timed_out_event.set()
                proc = job.process
                if proc and proc.poll() is None:
                    logger.warning("Render job %s timed out after %.1fs; terminating FFmpeg.", job.job_id, render_timeout)
                    try:
                        proc.kill()
                    except Exception:
                        pass

            watchdog_timer = threading.Timer(render_timeout, _on_render_timeout)
            watchdog_timer.daemon = True
            watchdog_timer.start()

            stderr_lines: deque[str] = deque(maxlen=STDERR_TAIL_MAX_LINES)

            def _drain_stderr():
                if job.process and job.process.stderr:
                    try:
                        for l in iter(job.process.stderr.readline, ""):
                            stderr_lines.append(l)
                    except Exception:
                        pass

            stderr_thread = threading.Thread(target=_drain_stderr, daemon=True)
            stderr_thread.start()

            current_speed = None

            # Stream progress output from stdout until EOF
            if job.process.stdout:
                for line in iter(job.process.stdout.readline, ""):
                    line = line.strip()
                    if not line:
                        continue

                    if line.startswith("speed="):
                        speed_str = line.split("=")[1].replace("x", "").strip()
                        try:
                            current_speed = float(speed_str)
                        except ValueError:
                            pass

                    elif line.startswith("out_time_us=") or line.startswith("out_time_ms="):
                        val_str = line.split("=")[1].strip()
                        try:
                            val = int(val_str)
                            secs = val / 1000000.0 if line.startswith("out_time_us") else val / 1000.0
                            job.update_progress(secs, current_speed)
                        except ValueError:
                            pass

            job.process.wait(timeout=5.0)
            stderr_thread.join(timeout=2.0)

            if job.process.stdout:
                try:
                    job.process.stdout.close()
                except Exception:
                    pass
            if job.process.stderr:
                try:
                    job.process.stderr.close()
                except Exception:
                    pass

            return_code = job.process.returncode
            job.process = None

            if job.cancelled:
                return

            if timed_out_event.is_set():
                job.set_failed(f"FFmpeg render process timed out after {render_timeout:.0f}s.")
                return

            if return_code == 0:
                logger.info("Render job %s completed successfully", job.job_id)
                job.set_completed()
            else:
                stderr_output = "".join(stderr_lines) if stderr_lines else "Unknown error"
                logger.error("Render job %s failed with code %d: %s", job.job_id, return_code, stderr_output)
                job.set_failed(f"FFmpeg render process exited with code {return_code}: {stderr_output[-400:]}")

        except Exception as e:
            logger.exception("Exception in render job %s: %s", job.job_id, e)
            job.set_failed(f"Render process exception: {str(e)}")
        finally:
            if watchdog_timer is not None:
                watchdog_timer.cancel()
            job.mark_execution_finished()
            self._cleanup_safely(force=False)
