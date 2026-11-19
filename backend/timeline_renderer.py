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
from typing import List, Optional, Dict, Any

from pydantic import BaseModel, Field

logger = logging.getLogger(__name__)

# --- Pydantic Data Models ---

class MediaAssetModel(BaseModel):
    id: str
    path: str
    type: str = "video"  # 'video', 'audio', 'image'
    durationSeconds: float = 0.0
    isMissing: Optional[bool] = False


class TextOverlayModel(BaseModel):
    text: str
    fontFamily: str = "Arial"
    fontSize: float = 24.0
    colorHex: str = "#FFFFFF"
    xPos: float = 0.5
    yPos: float = 0.5
    alignment: str = "center"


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

    # Media Asset Map & File Existence
    asset_map: Dict[str, MediaAssetModel] = {}
    for asset in project.mediaAssets:
        if not asset.path or not os.path.exists(asset.path):
            raise ValueError(f"Media asset file not found or inaccessible: {asset.path}")
        if not os.path.isfile(asset.path):
            raise ValueError(f"Media asset path is not a regular file: {asset.path}")
        asset_map[asset.id] = asset

    # Tracks & Clips Validation
    valid_track_types = {"video", "audio", "caption", "text"}
    has_clips = False

    for track in project.tracks:
        if track.type not in valid_track_types:
            raise ValueError(f"Invalid track type '{track.type}'. Must be one of {valid_track_types}.")
        if track.volume < 0.0:
            raise ValueError(f"Track volume must be non-negative: {track.volume}")

        for clip in track.clips:
            has_clips = True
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

            # If clip references a media asset, ensure asset exists
            if clip.mediaAssetId:
                if clip.mediaAssetId not in asset_map:
                    raise ValueError(f"Clip '{clip.id}' references unknown media asset ID '{clip.mediaAssetId}'.")
                asset = asset_map[clip.mediaAssetId]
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
                if cfg.fontSize <= 0.0:
                    raise ValueError(f"Text clip '{clip.id}' font size must be positive.")

            # Caption clip validation
            if track.type == "caption" or clip.captionConfig is not None:
                cap = clip.captionConfig
                if cap is None or cap.text is None:
                    raise ValueError(f"Caption clip '{clip.id}' missing caption text configuration.")

    if not has_clips:
        raise ValueError("Project contains no timeline clips to render.")


# --- FFmpeg Filtergraph Builder ---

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

    # 1. Try ffprobe
    try:
        res = subprocess.run(
            [
                "ffprobe",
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
            ["ffmpeg", "-i", file_path],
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


def _get_system_font_path() -> str:
    """Finds a valid TrueType font on Windows, Linux, or macOS for drawtext."""
    if sys.platform == "win32":
        candidates = [
            "C:/Windows/Fonts/arial.ttf",
            "C:/Windows/Fonts/calibri.ttf",
            "C:/Windows/Fonts/segoeui.ttf",
        ]
        for c in candidates:
            if os.path.exists(c):
                return c.replace("\\", "/").replace(":", "\\:")
    elif sys.platform == "darwin":
        candidates = [
            "/System/Library/Fonts/Helvetica.ttc",
            "/Library/Fonts/Arial.ttf",
        ]
        for c in candidates:
            if os.path.exists(c):
                return c
    else:
        candidates = [
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/TTF/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        ]
        for c in candidates:
            if os.path.exists(c):
                return c
    return ""


def _escape_drawtext(text: str) -> str:
    """Escapes special characters in text for FFmpeg drawtext."""
    return text.replace("\\", "\\\\").replace("'", "\u2019").replace(":", "\\:").replace("%", "\\%")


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
        # Fast input seeking and duration
        cmd_inputs.extend([
            "-ss", f"{clip.sourceStartTime:.3f}",
            "-t", f"{clip.sourceDuration:.3f}",
            "-i", asset.path,
        ])
        v_in = f"{input_index}:v"
        input_index += 1

        clip_start = clip.timelineStartTime
        speed = clip.playbackSpeed if clip.playbackSpeed > 0 else 1.0
        effective_dur = clip.sourceDuration / speed
        clip_end = clip.timelineStartTime + effective_dur

        # Video filter processing: speed, base fit, scale modifier, rotation, fade, opacity
        v_filters = []
        if clip.playbackSpeed != 1.0:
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
    font_path = _get_system_font_path()
    text_overlay_idx = 0

    for track in text_tracks:
        for clip in track.clips:
            cfg = clip.textConfig
            if not cfg or not cfg.text.strip():
                continue

            clip_start = clip.timelineStartTime
            clip_end = clip.timelineStartTime + clip.sourceDuration
            safe_text = _escape_drawtext(cfg.text.strip())
            fontsize = max(10, int(cfg.fontSize))

            # Alignment and position
            # xPos and yPos are normalized (0.0 to 1.0)
            x_expr = f"(w-text_w)*{cfg.xPos:.3f}"
            y_expr = f"(h-text_h)*{cfg.yPos:.3f}"

            # Color handling: parse hex #RRGGBB
            color = cfg.colorHex.strip()
            if color.startswith("#"):
                color = "0x" + color[1:]

            font_opt = f"fontfile='{font_path}':" if font_path else ""
            alpha = max(0.0, min(1.0, clip.opacity))

            dt_filter = (
                f"drawtext={font_opt}text='{safe_text}':fontsize={fontsize}:"
                f"fontcolor={color}:alpha={alpha:.2f}:x={x_expr}:y={y_expr}:"
                f"enable='between(t,{clip_start:.3f},{clip_end:.3f})'"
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
        escaped_srt = srt_file_path.replace("\\", "/").replace(":", "\\:")
        # Render subtitles via libass filter
        sub_filter = (
            f"subtitles='{escaped_srt}':force_style='FontSize=16,PrimaryColour=&H00FFFFFF,"
            f"BackColour=&H80000000,BorderStyle=4,Outline=1,Alignment=2,MarginV=30'"
        )
        filter_chains.append(f"[{current_video_label}]{sub_filter}[vout]")
    else:
        filter_chains.append(f"[{current_video_label}]null[vout]")

    # 5. Audio Pipeline & Mixing
    audio_clips_to_mix: List[tuple[TimelineTrackModel, TimelineClipModel]] = []

    # Dedicated audio tracks (only if the asset contains an audio stream)
    for track in project.tracks:
        if track.type == "audio" and not track.isHidden and not track.isMuted:
            for clip in track.clips:
                if not clip.isMuted and clip.volume > 0 and clip.mediaAssetId in asset_map:
                    asset = asset_map[clip.mediaAssetId]
                    if has_audio_stream(asset.path):
                        audio_clips_to_mix.append((track, clip))

    # Embedded audio from video tracks (only if track/clip not muted and asset has audio)
    for track in project.tracks:
        if track.type == "video" and not track.isHidden and not track.isMuted:
            for clip in track.clips:
                if not clip.isMuted and clip.volume > 0 and clip.mediaAssetId in asset_map:
                    asset = asset_map[clip.mediaAssetId]
                    if asset.type == "video" and has_audio_stream(asset.path):
                        audio_clips_to_mix.append((track, clip))

    audio_labels: List[str] = []
    audio_idx = 0

    for track, clip in audio_clips_to_mix:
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
    cmd = ["ffmpeg"]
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
        self.temp_files = temp_files
        self.status = "queued"
        self.progress = 0.0
        self.eta_seconds: Optional[float] = None
        self.error: Optional[str] = None
        self.cleanup_error: Optional[str] = None
        self.process: Optional[subprocess.Popen] = None
        self.cancelled = False
        self._lock = threading.Lock()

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
            proc = self.process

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

    def set_completed(self):
        with self._lock:
            if not self.cancelled:
                self.status = "completed"
                self.progress = 100.0
                self.eta_seconds = 0.0
        self._cleanup()

    def set_failed(self, error: str):
        with self._lock:
            if not self.cancelled:
                self.status = "failed"
                self.error = error
        self._cleanup()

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
            return cls._instance

    def create_job(self, output_path: str, total_duration: float, temp_files: List[str]) -> RenderJob:
        job_id = uuid.uuid4().hex
        job = RenderJob(job_id, output_path, total_duration, temp_files)
        with self._lock:
            self.jobs[job_id] = job
        return job

    def get_job(self, job_id: str) -> Optional[RenderJob]:
        with self._lock:
            return self.jobs.get(job_id)

    def start_render_job(self, job: RenderJob, ffmpeg_cmd: List[str]):
        """Runs the FFmpeg rendering process in a background thread."""
        thread = threading.Thread(
            target=self._run_ffmpeg_process,
            args=(job, ffmpeg_cmd),
            daemon=True,
        )
        thread.start()

    def _run_ffmpeg_process(self, job: RenderJob, ffmpeg_cmd: List[str]):
        try:
            logger.info("Starting FFmpeg render job %s", job.job_id)
            job.process = subprocess.Popen(
                ffmpeg_cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                bufsize=1,
                universal_newlines=True,
            )

            stderr_lines: List[str] = []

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

            job.process.wait()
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
