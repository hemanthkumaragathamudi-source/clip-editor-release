import os
import time
import tempfile
import subprocess
import pytest
from unittest import mock
from fastapi.testclient import TestClient

from main import app
from timeline_renderer import (
    EditorProjectModel,
    MediaAssetModel,
    TimelineTrackModel,
    TimelineClipModel,
    TextOverlayModel,
    CaptionSegmentModel,
    ExportSettingsModel,
    TimelineRenderRequest,
    RenderJob,
    RenderJobManager,
    validate_project_and_output,
    build_ffmpeg_command,
    has_audio_stream,
    _build_atempo_filter_chain,
    TEXT_REFERENCE_SHORT_SIDE,
    _get_system_font_path,
    _compute_scaled_text_fontsize,
    _build_drawtext_alpha_expr,
)

client = TestClient(app)

def _safe_remove(path: str) -> None:
    for _ in range(20):
        try:
            if os.path.exists(path):
                os.remove(path)
            return
        except (PermissionError, OSError):
            time.sleep(0.1)


@pytest.fixture
def temp_video_file():
    fd, path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    # Generate 1s minimal video using FFmpeg
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "color=c=blue:s=320x240:d=1",
            "-f", "lavfi", "-i", "sine=f=440:d=1",
            "-c:v", "libx264", "-c:a", "aac",
            path
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    yield path
    _safe_remove(path)


@pytest.fixture
def temp_silent_video_file():
    fd, path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    # Generate 1s minimal video WITHOUT audio
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "color=c=red:s=320x240:d=1",
            "-c:v", "libx264",
            path
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    yield path
    _safe_remove(path)


@pytest.fixture
def temp_audio_file():
    fd, path = tempfile.mkstemp(suffix=".mp3")
    os.close(fd)
    # Generate 2s audio-only file
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", "sine=f=880:d=2",
            "-c:a", "libmp3lame",
            path
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    yield path
    _safe_remove(path)


@pytest.fixture
def sample_valid_project(temp_video_file):
    return EditorProjectModel(
        id="proj-1",
        name="Test Project",
        mediaAssets=[
            MediaAssetModel(
                id="asset-1",
                path=temp_video_file,
                type="video",
                durationSeconds=1.0,
            )
        ],
        tracks=[
            TimelineTrackModel(
                id="t-vid",
                type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1",
                        mediaAssetId="asset-1",
                        sourceStartTime=0.0,
                        sourceDuration=1.0,
                        timelineStartTime=0.0,
                    )
                ],
            ),
            TimelineTrackModel(
                id="t-txt",
                type="text",
                clips=[
                    TimelineClipModel(
                        id="c-t1",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        textConfig=TextOverlayModel(text="Test Overlay"),
                    )
                ],
            ),
            TimelineTrackModel(
                id="t-cap",
                type="caption",
                clips=[
                    TimelineClipModel(
                        id="c-c1",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        captionConfig=CaptionSegmentModel(text="Test Caption"),
                    )
                ],
            ),
        ],
        exportSettings=ExportSettingsModel(
            resolutionWidth=640,
            resolutionHeight=360,
            fps=30,
        ),
    )


def test_validation_empty_output_path(sample_valid_project):
    req = TimelineRenderRequest(project=sample_valid_project, output_path="")
    with pytest.raises(ValueError, match="Output path cannot be empty"):
        validate_project_and_output(req)


def test_validation_invalid_extension(sample_valid_project):
    req = TimelineRenderRequest(project=sample_valid_project, output_path="out.txt")
    with pytest.raises(ValueError, match="valid video extension"):
        validate_project_and_output(req)


def test_validation_missing_media_file(sample_valid_project):
    sample_valid_project.mediaAssets[0].path = "/path/to/missing_media_12345.mp4"
    out_path = os.path.join(tempfile.gettempdir(), "out.mp4")
    req = TimelineRenderRequest(project=sample_valid_project, output_path=out_path)
    with pytest.raises(ValueError, match="Media asset file not found"):
        validate_project_and_output(req)


def test_validation_negative_timestamps(sample_valid_project):
    sample_valid_project.tracks[0].clips[0].timelineStartTime = -1.0
    out_path = os.path.join(tempfile.gettempdir(), "out.mp4")
    req = TimelineRenderRequest(project=sample_valid_project, output_path=out_path)
    with pytest.raises(ValueError, match="negative timeline start time"):
        validate_project_and_output(req)


def test_validation_source_boundary_exceeded(sample_valid_project):
    sample_valid_project.tracks[0].clips[0].sourceDuration = 10.0  # Asset is 1.0s
    out_path = os.path.join(tempfile.gettempdir(), "out.mp4")
    req = TimelineRenderRequest(project=sample_valid_project, output_path=out_path)
    with pytest.raises(ValueError, match="source boundary"):
        validate_project_and_output(req)


def test_validation_empty_project():
    empty_proj = EditorProjectModel(id="p-empty", tracks=[])
    out_path = os.path.join(tempfile.gettempdir(), "out.mp4")
    req = TimelineRenderRequest(project=empty_proj, output_path=out_path)
    with pytest.raises(ValueError, match="contains no timeline clips"):
        validate_project_and_output(req)


def test_filtergraph_generation(sample_valid_project):
    out_path = os.path.join(tempfile.gettempdir(), "out.mp4")
    req = TimelineRenderRequest(project=sample_valid_project, output_path=out_path)
    temp_dir = tempfile.gettempdir()

    cmd, duration, temp_files = build_ffmpeg_command(req, temp_dir)

    assert "ffmpeg" in cmd[0]
    assert "-filter_complex" in cmd
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Verify key filter components
    assert "color=c=black" in filter_complex
    assert "scale=640:360" in filter_complex
    assert "overlay=" in filter_complex
    assert "drawtext=" in filter_complex
    assert "subtitles=" in filter_complex
    assert "amix=" in filter_complex or "anullsrc=" in filter_complex
    assert duration == 1.0

    # Cleanup temp srt if created
    for f in temp_files:
        if os.path.exists(f):
            os.remove(f)


def test_render_job_progress_and_eta():
    job = RenderJob(
        job_id="test-job",
        output_path="out.mp4",
        total_duration=10.0,
        temp_files=[],
    )

    # Initial state
    status = job.to_status()
    assert status.status == "queued"
    assert status.progress == 0.0
    assert status.eta_seconds is None

    # Update progress at 5s with 2.0x speed
    job.update_progress(5.0, speed_factor=2.0)
    status = job.to_status()
    assert status.status == "rendering"
    assert status.progress == 50.0
    assert status.eta_seconds == 2.5  # (10 - 5) / 2.0

    # Complete
    job.set_completed()
    status = job.to_status()
    assert status.status == "completed"
    assert status.progress == 100.0


def test_render_job_cancellation_cleans_files():
    temp_f = tempfile.NamedTemporaryFile(delete=False)
    temp_f.close()
    out_f = tempfile.NamedTemporaryFile(delete=False)
    out_f.close()

    assert os.path.exists(temp_f.name)
    assert os.path.exists(out_f.name)

    job = RenderJob(
        job_id="test-cancel",
        output_path=out_f.name,
        total_duration=10.0,
        temp_files=[temp_f.name],
    )

    job.cancel()
    status = job.to_status()
    assert status.status == "cancelled"
    assert not os.path.exists(temp_f.name)
    assert not os.path.exists(out_f.name)


def test_api_render_timeline_validation_failure():
    # Invalid request: no output path
    res = client.post("/render-timeline", json={
        "project": {"id": "p1", "name": "P1", "mediaAssets": [], "tracks": []},
        "output_path": "",
    })
    assert res.status_code == 400
    assert "Output path cannot be empty" in res.json()["detail"]


def test_api_get_render_job_not_found():
    res = client.get("/render-timeline/non_existent_job_id_9999")
    assert res.status_code == 404
    assert "not found" in res.json()["detail"]


def test_api_cancel_render_job_not_found():
    res = client.post("/render-timeline/non_existent_job_id_9999/cancel")
    assert res.status_code == 404


def test_api_full_timeline_render_integration(sample_valid_project):
    out_path = os.path.join(tempfile.gettempdir(), f"rendered_test_{int(time.time())}.mp4")
    try:
        req_json = {
            "project": sample_valid_project.model_dump(),
            "output_path": out_path,
        }

        # Start render
        res = client.post("/render-timeline", json=req_json)
        assert res.status_code == 200
        job_id = res.json()["job_id"]
        assert job_id is not None

        # Poll for completion (timeout 15s)
        completed = False
        for _ in range(30):
            time.sleep(0.5)
            status_res = client.get(f"/render-timeline/{job_id}")
            assert status_res.status_code == 200
            data = status_res.json()
            if data["status"] == "completed":
                completed = True
                break
            elif data["status"] == "failed":
                pytest.fail(f"Render job failed: {data.get('error')}")

        assert completed is True
        assert os.path.exists(out_path)
        assert os.path.getsize(out_path) > 0
    finally:
        _safe_remove(out_path)

# =====================================================================
# Targeted Regression Tests for Bug Fixes 1, 2, and 3
# =====================================================================

def test_three_sequential_clips_pts(temp_video_file):
    """Bug 1: Verify 3 sequential clips have correct timeline PTS offsets."""
    project = EditorProjectModel(
        id="proj-seq",
        mediaAssets=[MediaAssetModel(id="a1", path=temp_video_file, type="video", durationSeconds=5.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(id="c1", mediaAssetId="a1", timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0),
                    TimelineClipModel(id="c2", mediaAssetId="a1", timelineStartTime=1.0, sourceStartTime=0.0, sourceDuration=1.0),
                    TimelineClipModel(id="c3", mediaAssetId="a1", timelineStartTime=2.0, sourceStartTime=0.0, sourceDuration=1.0),
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    assert "setpts=PTS-STARTPTS+0.000/TB" in filter_complex
    assert "setpts=PTS-STARTPTS+1.000/TB" in filter_complex
    assert "setpts=PTS-STARTPTS+2.000/TB" in filter_complex
    assert duration == 3.0


def test_clip_after_timeline_gap_pts(temp_video_file):
    """Bug 1: Verify clip after a 2-second timeline gap has correct PTS offset."""
    project = EditorProjectModel(
        id="proj-gap",
        mediaAssets=[MediaAssetModel(id="a1", path=temp_video_file, type="video", durationSeconds=5.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(id="c1", mediaAssetId="a1", timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0),
                    # Gap from 1.0s to 3.0s
                    TimelineClipModel(id="c2", mediaAssetId="a1", timelineStartTime=3.0, sourceStartTime=0.0, sourceDuration=1.0),
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    assert "setpts=PTS-STARTPTS+3.000/TB" in filter_complex
    assert "between(t,3.000,4.000)" in filter_complex
    assert duration == 4.0


def test_trimmed_clip_nonzero_source_start(temp_video_file):
    """Bug 1: Verify trimmed clip with nonzero sourceStartTime preserves trimming and timing."""
    project = EditorProjectModel(
        id="proj-trim",
        mediaAssets=[MediaAssetModel(id="a1", path=temp_video_file, type="video", durationSeconds=5.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c1", mediaAssetId="a1",
                        timelineStartTime=1.5, sourceStartTime=2.0, sourceDuration=1.5
                    ),
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Seeking inputs
    assert "-ss" in cmd
    ss_idx = cmd.index("-ss")
    assert cmd[ss_idx + 1] == "2.000"
    assert cmd[ss_idx + 3] == "1.500"

    # Timeline positioning
    assert "setpts=PTS-STARTPTS+1.500/TB" in filter_complex
    assert "between(t,1.500,3.000)" in filter_complex
    assert duration == 3.0


def test_variable_playback_speed_nonzero_start(temp_video_file):
    """Bug 1: Verify variable playback speed scales timestamps and duration correctly."""
    project = EditorProjectModel(
        id="proj-speed",
        mediaAssets=[MediaAssetModel(id="a1", path=temp_video_file, type="video", durationSeconds=5.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c1", mediaAssetId="a1",
                        timelineStartTime=2.0, sourceStartTime=0.0, sourceDuration=2.0,
                        playbackSpeed=2.0  # 2x speed -> takes 1.0s on timeline
                    ),
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    assert "setpts=(PTS-STARTPTS)*0.5000+2.000/TB" in filter_complex
    assert "between(t,2.000,3.000)" in filter_complex
    assert duration == 3.0


def test_cancellation_while_rendering_terminates_and_cleans():
    """Bug 2: Verify active FFmpeg cancellation terminates process and deletes partial file."""
    out_f = tempfile.NamedTemporaryFile(suffix=".mp4", delete=False)
    out_f.close()
    temp_srt = tempfile.NamedTemporaryFile(suffix=".srt", delete=False)
    temp_srt.close()

    assert os.path.exists(out_f.name)
    assert os.path.exists(temp_srt.name)

    job = RenderJob("test-active-cancel", out_f.name, 10.0, [temp_srt.name])

    # Start a dummy long-running ffmpeg process
    cmd = ["ffmpeg", "-y", "-f", "lavfi", "-i", "testsrc=size=640x360:rate=30:duration=30", "-c:v", "libx264", out_f.name]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    job.process = proc
    time.sleep(0.3)

    job.cancel()
    assert job.status == "cancelled"
    assert proc.poll() is not None  # Process terminated
    assert not os.path.exists(out_f.name)  # Cleaned up
    assert not os.path.exists(temp_srt.name)


def test_cancellation_when_process_already_finished():
    """Bug 2: Cancellation of already completed job is a no-op and preserves output file."""
    out_f = tempfile.NamedTemporaryFile(suffix=".mp4", delete=False)
    out_f.write(b"COMPLETED RENDER OUTPUT")
    out_f.close()

    job = RenderJob("test-finished", out_f.name, 5.0, [])
    job.set_completed()
    assert job.status == "completed"

    # Attempt to cancel after completion
    job.cancel()

    # Status must remain completed and output must be preserved!
    assert job.status == "completed"
    assert os.path.exists(out_f.name)
    with open(out_f.name, "rb") as f:
        assert f.read() == b"COMPLETED RENDER OUTPUT"

    _safe_remove(out_f.name)


def test_repeated_cancellation_is_idempotent():
    """Bug 2: Repeated cancellation requests are thread-safe and idempotent."""
    out_f = tempfile.NamedTemporaryFile(suffix=".mp4", delete=False)
    out_f.close()

    job = RenderJob("test-repeat-cancel", out_f.name, 5.0, [])
    job.cancel()
    assert job.status == "cancelled"

    # Second cancel call
    job.cancel()
    assert job.status == "cancelled"
    assert not os.path.exists(out_f.name)


def test_validation_existing_file_overwrite_declined(sample_valid_project):
    """Bug 3: When destination file exists and overwrite=False, validation rejects request."""
    out_f = tempfile.NamedTemporaryFile(suffix=".mp4", delete=False)
    out_f.close()
    try:
        req = TimelineRenderRequest(
            project=sample_valid_project,
            output_path=out_f.name,
            overwrite=False
        )
        with pytest.raises(ValueError, match="already exists"):
            validate_project_and_output(req)
    finally:
        _safe_remove(out_f.name)


def test_validation_existing_file_overwrite_confirmed(sample_valid_project):
    """Bug 3: When destination file exists and overwrite=True, validation succeeds and passes -y."""
    out_f = tempfile.NamedTemporaryFile(suffix=".mp4", delete=False)
    out_f.close()
    try:
        req = TimelineRenderRequest(
            project=sample_valid_project,
            output_path=out_f.name,
            overwrite=True
        )
        # Should not raise
        validate_project_and_output(req)

        cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
        assert "-y" in cmd
        assert "-n" not in cmd
    finally:
        _safe_remove(out_f.name)


def test_failed_cleanup_reporting():
    """Bug 2: If file deletion fails, cleanup_error is recorded and reported."""
    job = RenderJob("test-cleanup-err", "non_writable_path_XYZ", 5.0, ["temp_file_1"])
    job.status = "cancelled"

    # Mock _safe_remove to return False
    with mock.patch.object(job, "_safe_remove", return_value=False):
        job._cleanup()

    assert job.cleanup_error is not None
    assert "Failed to clean up" in job.cleanup_error
    status = job.to_status()
    assert status.cleanup_error == job.cleanup_error


# =====================================================================
# Targeted Regression Tests for Audio Speed & Silent Video Fixes
# =====================================================================

def test_atempo_filter_chaining():
    """Unit test: _build_atempo_filter_chain correctly chains atempo within [0.5, 2.0]."""
    assert _build_atempo_filter_chain(1.0) == []
    assert _build_atempo_filter_chain(2.0) == ["atempo=2.0000"]
    assert _build_atempo_filter_chain(0.5) == ["atempo=0.5000"]
    assert _build_atempo_filter_chain(4.0) == ["atempo=2.0", "atempo=2.0000"]
    assert _build_atempo_filter_chain(0.25) == ["atempo=0.5", "atempo=0.5000"]
    assert _build_atempo_filter_chain(3.0) == ["atempo=2.0", "atempo=1.5000"]


def test_has_audio_stream_detection(temp_video_file, temp_silent_video_file):
    """Unit test: has_audio_stream accurately identifies presence of audio streams."""
    assert has_audio_stream(temp_video_file) is True
    assert has_audio_stream(temp_silent_video_file) is False
    assert has_audio_stream("non_existent_media_path_9999.mp4") is False


def test_video_2x_speed_with_embedded_audio(temp_video_file):
    """Fix 1: Video at 2x speed with embedded audio uses atempo=2.0 and syncs duration."""
    project = EditorProjectModel(
        id="proj-speed-2x",
        mediaAssets=[MediaAssetModel(id="a1", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c1", mediaAssetId="a1",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        playbackSpeed=2.0  # 1.0s source / 2x = 0.5s timeline duration
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Video PTS scaled by 0.5 (1 / 2.0)
    assert "setpts=(PTS-STARTPTS)*0.5000+0.000/TB" in filter_complex
    assert "between(t,0.000,0.500)" in filter_complex

    # Audio has atempo=2.0
    assert "atempo=2.0000" in filter_complex
    assert "adelay=0|0" in filter_complex
    assert duration == 1.0  # Min duration clamped to 1.0s

    # End-to-end integration test
    out_path = os.path.join(tempfile.gettempdir(), f"rendered_speed_2x_{int(time.time())}.mp4")
    try:
        req.output_path = out_path
        res = client.post("/render-timeline", json={"project": project.model_dump(), "output_path": out_path})
        assert res.status_code == 200
        job_id = res.json()["job_id"]

        for _ in range(30):
            time.sleep(0.5)
            status_res = client.get(f"/render-timeline/{job_id}")
            if status_res.json()["status"] == "completed":
                break
        assert status_res.json()["status"] == "completed"
        assert os.path.exists(out_path)
        assert os.path.getsize(out_path) > 0
    finally:
        _safe_remove(out_path)

def test_video_05x_speed_with_embedded_audio(temp_video_file):
    """Fix 1: Video at 0.5x speed with embedded audio uses atempo=0.5 and doubles duration."""
    project = EditorProjectModel(
        id="proj-speed-05x",
        mediaAssets=[MediaAssetModel(id="a1", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c1", mediaAssetId="a1",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        playbackSpeed=0.5  # 1.0s source / 0.5x = 2.0s timeline duration
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Video PTS scaled by 2.0 (1 / 0.5)
    assert "setpts=(PTS-STARTPTS)*2.0000+0.000/TB" in filter_complex
    assert "between(t,0.000,2.000)" in filter_complex

    # Audio has atempo=0.5
    assert "atempo=0.5000" in filter_complex
    assert duration == 2.0

    # End-to-end integration test
    out_path = os.path.join(tempfile.gettempdir(), f"rendered_speed_05x_{int(time.time())}.mp4")
    try:
        req.output_path = out_path
        res = client.post("/render-timeline", json={"project": project.model_dump(), "output_path": out_path})
        assert res.status_code == 200
        job_id = res.json()["job_id"]

        for _ in range(30):
            time.sleep(0.5)
            status_res = client.get(f"/render-timeline/{job_id}")
            if status_res.json()["status"] == "completed":
                break
        assert status_res.json()["status"] == "completed"
        assert os.path.exists(out_path)
    finally:
        _safe_remove(out_path)

def test_video_without_audio_stream(temp_silent_video_file):
    """Fix 2: Video file with NO audio stream renders cleanly with silent audio fallback."""
    project = EditorProjectModel(
        id="proj-silent-vid",
        mediaAssets=[MediaAssetModel(id="a-sil", path=temp_silent_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c1", mediaAssetId="a-sil",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Video stream is mapped from input 0:v
    assert "[0:v]" in filter_complex
    # Audio stream 0:a is NOT mapped because file has no audio!
    assert "[0:a]" not in filter_complex
    # Silent audio fallback is active
    assert "anullsrc=r=44100:cl=stereo:d=1.000[aout]" in filter_complex

    # End-to-end integration render
    out_path = os.path.join(tempfile.gettempdir(), f"rendered_silent_{int(time.time())}.mp4")
    try:
        req.output_path = out_path
        res = client.post("/render-timeline", json={"project": project.model_dump(), "output_path": out_path})
        assert res.status_code == 200
        job_id = res.json()["job_id"]

        for _ in range(30):
            time.sleep(0.5)
            status_res = client.get(f"/render-timeline/{job_id}")
            if status_res.json()["status"] == "completed":
                break
        assert status_res.json()["status"] == "completed"
        assert os.path.exists(out_path)
    finally:
        _safe_remove(out_path)

def test_silent_video_combined_with_separate_audio_track(temp_silent_video_file, temp_audio_file):
    """Fix 2: Silent video combined with a separate audio track maps audio without failing."""
    project = EditorProjectModel(
        id="proj-silent-plus-audio",
        mediaAssets=[
            MediaAssetModel(id="a-sil", path=temp_silent_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a-aud", path=temp_audio_file, type="audio", durationSeconds=2.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-sil",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0
                    )
                ]
            ),
            TimelineTrackModel(
                id="t-aud", type="audio",
                clips=[
                    TimelineClipModel(
                        id="c-a1", mediaAssetId="a-aud",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.5
                    )
                ]
            ),
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Video input is index 0:v
    assert "[0:v]" in filter_complex
    # Silent video does NOT produce [0:a]
    assert "[0:a]" not in filter_complex
    # Audio input is index 1:a
    assert "[1:a]" in filter_complex
    # Audio mix includes the separate audio track
    assert "amix=inputs=1:dropout_transition=0:normalize=0[aout]" in filter_complex

    # End-to-end integration render
    out_path = os.path.join(tempfile.gettempdir(), f"rendered_silent_plus_aud_{int(time.time())}.mp4")
    try:
        req.output_path = out_path
        res = client.post("/render-timeline", json={"project": project.model_dump(), "output_path": out_path})
        assert res.status_code == 200
        job_id = res.json()["job_id"]

        for _ in range(30):
            time.sleep(0.5)
            status_res = client.get(f"/render-timeline/{job_id}")
            if status_res.json()["status"] == "completed":
                break
        assert status_res.json()["status"] == "completed"
        assert os.path.exists(out_path)
    finally:
        _safe_remove(out_path)

def test_multiple_audio_tracks_with_speed_adjusted_video(temp_video_file, temp_audio_file):
    """Fix 1 & 2: Multiple audio tracks with 2x speed-adjusted video mix correctly."""
    project = EditorProjectModel(
        id="proj-multi-audio-speed",
        mediaAssets=[
            MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a-aud", path=temp_audio_file, type="audio", durationSeconds=2.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        playbackSpeed=2.0  # Embedded audio gets atempo=2.0
                    )
                ]
            ),
            TimelineTrackModel(
                id="t-aud", type="audio",
                clips=[
                    TimelineClipModel(
                        id="c-a1", mediaAssetId="a-aud",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        playbackSpeed=1.0  # Dedicated audio at normal 1x speed
                    )
                ]
            ),
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Embedded audio gets atempo=2.0000
    assert "atempo=2.0000" in filter_complex
    # 2 audio streams are mixed
    assert "amix=inputs=2:dropout_transition=0:normalize=0[aout]" in filter_complex

    # End-to-end integration render
    out_path = os.path.join(tempfile.gettempdir(), f"rendered_multi_audio_{int(time.time())}.mp4")
    try:
        req.output_path = out_path
        res = client.post("/render-timeline", json={"project": project.model_dump(), "output_path": out_path})
        assert res.status_code == 200
        job_id = res.json()["job_id"]

        for _ in range(30):
            time.sleep(0.5)
            status_res = client.get(f"/render-timeline/{job_id}")
            if status_res.json()["status"] == "completed":
                break
        assert status_res.json()["status"] == "completed"
        assert os.path.exists(out_path)
    finally:
        _safe_remove(out_path)

def test_existing_1x_playback_and_audio_unchanged(temp_video_file):
    """Baseline: Normal 1.0x playback produces standard PTS and asetpts with no atempo."""
    project = EditorProjectModel(
        id="proj-normal-1x",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        playbackSpeed=1.0
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, duration, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    filter_complex = cmd[cmd.index("-filter_complex") + 1]

    # Video PTS has standard formula without speed multiplier
    assert "setpts=PTS-STARTPTS+0.000/TB" in filter_complex
    # Audio has asetpts without any atempo
    assert "asetpts=PTS-STARTPTS" in filter_complex
    assert "atempo" not in filter_complex


# --- Batch 3: Preview Transforms & Export Parity Tests ---

def test_batch_3_video_clip_transforms_default(temp_video_file):
    """Verify default clip transforms produce clean centered overlay without extra transform filters."""
    project = EditorProjectModel(
        id="proj-b3-default",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
        exportSettings=ExportSettingsModel(resolutionWidth=640, resolutionHeight=360, fps=30),
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        posX=0.0, posY=0.0, scale=1.0, rotation=0.0, opacity=1.0,
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    assert "scale=640:360:force_original_aspect_ratio=decrease,setsar=1" in fc
    assert "format=yuva420p" in fc
    assert "overlay=x=(W-w)/2:y=(H-h)/2" in fc
    assert "rotate=" not in fc
    assert "fade=t=in" not in fc
    assert "colorchannelmixer" not in fc


def test_batch_3_video_clip_scale(temp_video_file):
    """Verify clip scale modifier generates scaled dimensions with even integer truncation for yuv420p."""
    project = EditorProjectModel(
        id="proj-b3-scale",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        scale=1.5,
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    assert "scale=w='trunc(iw*1.5000/2)*2':h='trunc(ih*1.5000/2)*2'" in fc


def test_batch_3_video_clip_rotation(temp_video_file):
    """Verify rotation converts degrees to radians, expands bounding box and uses transparent background."""
    project = EditorProjectModel(
        id="proj-b3-rot",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        rotation=45.0,
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    # 45 deg = 0.785398 rad
    assert "rotate=a=0.785398:ow='rotw(0.785398)':oh='roth(0.785398)':c=none" in fc


def test_batch_3_video_clip_translation(temp_video_file):
    """Verify normalized posX and posY [-1.0, 1.0] are mapped to half-extent canvas offsets."""
    project = EditorProjectModel(
        id="proj-b3-pos",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
        exportSettings=ExportSettingsModel(resolutionWidth=640, resolutionHeight=360, fps=30),
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        posX=0.5, posY=-0.25,
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    # target_w=640 -> posX=0.5 -> x_offset = +160.00
    # target_h=360 -> posY=-0.25 -> y_offset = -45.00
    assert "overlay=x='(W-w)/2+(160.00)':y='(H-h)/2+(-45.00)'" in fc


def test_batch_3_video_clip_opacity(temp_video_file):
    """Verify opacity < 1.0 applies colorchannelmixer with alpha multiplier."""
    project = EditorProjectModel(
        id="proj-b3-opacity",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                        opacity=0.6,
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    assert "colorchannelmixer=aa=0.600" in fc


def test_batch_3_video_clip_fade_in_and_out(temp_video_file):
    """Verify video fadeInSeconds and fadeOutSeconds generate alpha fades at timeline timestamps."""
    project = EditorProjectModel(
        id="proj-b3-fade",
        mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=2.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-v1", mediaAssetId="a-vid",
                        timelineStartTime=1.0, sourceStartTime=0.0, sourceDuration=2.0,
                        fadeInSeconds=0.5, fadeOutSeconds=0.8,
                    )
                ]
            )
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    # Timeline start=1.0, duration=2.0 -> end=3.0
    # Fade in: st=1.000, d=0.500
    # Fade out: st=3.000 - 0.800 = 2.200, d=0.800
    assert "fade=t=in:st=1.000:d=0.500:alpha=1" in fc
    assert "fade=t=out:st=2.200:d=0.800:alpha=1" in fc


def test_batch_3_combined_transforms_ffmpeg_render_execution(temp_video_file):
    """End-to-end integration test: execute FFmpeg render with combined scale, rotation, translation, fade, and opacity."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    try:
        project = EditorProjectModel(
            id="proj-b3-render",
            mediaAssets=[MediaAssetModel(id="a-vid", path=temp_video_file, type="video", durationSeconds=1.0)],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=25),
            tracks=[
                TimelineTrackModel(
                    id="t-vid", type="video",
                    clips=[
                        TimelineClipModel(
                            id="c-v1", mediaAssetId="a-vid",
                            timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                            posX=0.2, posY=-0.1, scale=1.2, rotation=30.0, opacity=0.8,
                            fadeInSeconds=0.2, fadeOutSeconds=0.2,
                        )
                    ]
                )
            ]
        )
        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        cmd, _, temp_files = build_ffmpeg_command(req, tempfile.gettempdir())

        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert result.returncode == 0, f"FFmpeg failed with stderr:\n{result.stderr}"
        assert os.path.exists(out_path)
        assert os.path.getsize(out_path) > 0

        for f in temp_files:
            if os.path.exists(f):
                os.remove(f)
    finally:
        _safe_remove(out_path)


# --- Phase 5C: Multi-Video Layer Compositing & Stacking Order Tests ---

def test_multi_video_stacking_order_upper_tracks_on_top(temp_video_file):
    """Verify that upper video tracks (index 0) composite on top of lower video tracks (index 1),
    regardless of clip start times."""
    project = EditorProjectModel(
        id="proj-p5c-stacking",
        mediaAssets=[
            MediaAssetModel(id="a-vid-1", path=temp_video_file, type="video", durationSeconds=5.0),
            MediaAssetModel(id="a-vid-2", path=temp_video_file, type="video", durationSeconds=5.0),
        ],
        tracks=[
            # Upper track (index 0): Foreground layer, starts at t=2.0
            TimelineTrackModel(
                id="t-foreground", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-fg", mediaAssetId="a-vid-1",
                        timelineStartTime=2.0, sourceStartTime=0.0, sourceDuration=3.0,
                        scale=0.5,
                    )
                ]
            ),
            # Lower track (index 1): Background layer, starts earlier at t=0.0
            TimelineTrackModel(
                id="t-background", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-bg", mediaAssetId="a-vid-2",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=5.0,
                        scale=1.0,
                    )
                ]
            ),
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    # In filter complex, canvas_base must be overlaid with background first, then foreground
    # v_prep_0 corresponds to t-background (z-order 0), next_v_label canvas_v_0
    # v_prep_1 corresponds to t-foreground (z-order 1), overlaid onto canvas_v_0 -> canvas_v_1
    assert "[canvas_base][v_prep_0]overlay=" in fc
    assert "[canvas_v_0][v_prep_1]overlay=" in fc


def test_multi_video_stacking_order_reverse_start_times(temp_video_file):
    """Verify that stacking order holds even when foreground clip starts before background clip."""
    project = EditorProjectModel(
        id="proj-p5c-reverse",
        mediaAssets=[
            MediaAssetModel(id="a-vid-1", path=temp_video_file, type="video", durationSeconds=5.0),
            MediaAssetModel(id="a-vid-2", path=temp_video_file, type="video", durationSeconds=5.0),
        ],
        tracks=[
            # Foreground clip starts at t=0.0
            TimelineTrackModel(
                id="t-fg", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-fg", mediaAssetId="a-vid-1",
                        timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=4.0,
                    )
                ]
            ),
            # Background clip starts later at t=1.0
            TimelineTrackModel(
                id="t-bg", type="video",
                clips=[
                    TimelineClipModel(
                        id="c-bg", mediaAssetId="a-vid-2",
                        timelineStartTime=1.0, sourceStartTime=0.0, sourceDuration=4.0,
                    )
                ]
            ),
        ]
    )
    req = TimelineRenderRequest(project=project, output_path="out.mp4")
    cmd, _, _ = build_ffmpeg_command(req, tempfile.gettempdir())
    fc = cmd[cmd.index("-filter_complex") + 1]

    # Background track is overlaid onto canvas_base first, then foreground is overlaid on top
    assert "[canvas_base][v_prep_0]overlay=" in fc
    assert "[canvas_v_0][v_prep_1]overlay=" in fc


def test_multi_video_render_execution_with_overlapping_layers(temp_video_file):
    """End-to-end integration test: execute FFmpeg render with overlapping video layers in Z-order."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    try:
        project = EditorProjectModel(
            id="proj-p5c-render",
            mediaAssets=[
                MediaAssetModel(id="a-vid-1", path=temp_video_file, type="video", durationSeconds=1.0),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=25),
            tracks=[
                # Foreground PiP (scale 0.5, translated)
                TimelineTrackModel(
                    id="t-pip", type="video",
                    clips=[
                        TimelineClipModel(
                            id="c-pip", mediaAssetId="a-vid-1",
                            timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                            posX=0.3, posY=0.3, scale=0.5,
                        )
                    ]
                ),
                # Background full-screen
                TimelineTrackModel(
                    id="t-bg", type="video",
                    clips=[
                        TimelineClipModel(
                            id="c-bg", mediaAssetId="a-vid-1",
                            timelineStartTime=0.0, sourceStartTime=0.0, sourceDuration=1.0,
                            scale=1.0,
                        )
                    ]
                ),
            ]
        )
        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        cmd, _, temp_files = build_ffmpeg_command(req, tempfile.gettempdir())

        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert result.returncode == 0, f"FFmpeg failed with stderr:\n{result.stderr}"
        assert os.path.exists(out_path)
        assert os.path.getsize(out_path) > 0

        for f in temp_files:
            if os.path.exists(f):
                os.remove(f)
    finally:
        _safe_remove(out_path)


def _create_temp_image(suffix: str, color: str = "green", size: str = "160x120") -> str:
    """Generates a single-frame temporary image file using FFmpeg."""
    fd, path = tempfile.mkstemp(suffix=suffix)
    os.close(fd)
    subprocess.run(
        [
            "ffmpeg", "-y",
            "-f", "lavfi", "-i", f"color=c={color}:s={size}:d=0.1",
            "-frames:v", "1",
            path,
        ],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return path


def _sample_center_rgb(video_path: str, timestamp: float) -> tuple[int, int, int]:
    """Decodes a single 1x1 center-cropped frame at timestamp as (R, G, B)."""
    res = subprocess.run(
        [
            "ffmpeg",
            "-ss", f"{timestamp:.3f}",
            "-i", video_path,
            "-frames:v", "1",
            "-vf", "format=rgb24,crop=1:1:iw/2:ih/2",
            "-f", "rawvideo",
            "-pix_fmt", "rgb24",
            "pipe:1",
        ],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert res.returncode == 0, (
        f"FFmpeg frame sample failed at t={timestamp}: {res.stderr.decode(errors='replace')}"
    )
    assert len(res.stdout) >= 3, f"Expected RGB24 bytes at t={timestamp}, got {len(res.stdout)} bytes"
    return (res.stdout[0], res.stdout[1], res.stdout[2])


def _probe_duration(media_path: str) -> float:
    """Returns container/stream duration in seconds via ffprobe."""
    res = subprocess.run(
        [
            "ffprobe",
            "-v", "error",
            "-show_entries", "format=duration",
            "-of", "default=noprint_wrappers=1:nokey=1",
            media_path,
        ],
        check=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    return float(res.stdout.strip())


@pytest.mark.parametrize("ext", [".png", ".jpg", ".jpeg", ".webp", ".bmp"])
def test_image_clip_uses_loop_and_preserves_transforms(ext):
    """Still-image clips should use -loop 1 -framerate <fps> -t <dur> without -ss."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    img_path = _create_temp_image(ext, color="lime")
    try:
        project = EditorProjectModel(
            id="proj_img_cmd",
            name="Image Command Test",
            mediaAssets=[
                MediaAssetModel(id="img1", path=img_path, type="image", durationSeconds=0.0)
            ],
            tracks=[
                TimelineTrackModel(
                    id="v1",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="clip_img_1",
                            mediaAssetId="img1",
                            timelineStartTime=1.5,
                            sourceStartTime=0.0,
                            sourceDuration=3.0,
                            playbackSpeed=1.5,  # effective_dur = 2.0s, clip_end = 3.5s
                            scale=0.8,
                            rotation=15.0,
                            opacity=0.75,
                            posX=0.25,
                            posY=-0.25,
                            fadeInSeconds=0.5,
                            fadeOutSeconds=0.5,
                        )
                    ],
                )
            ],
            exportSettings=ExportSettingsModel(
                resolutionWidth=640,
                resolutionHeight=360,
                fps=24,
            ),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, _ = build_ffmpeg_command(req, tmpdir)

        assert abs(duration - 3.5) < 0.001

        img_i_idx = cmd.index(img_path)
        assert cmd[img_i_idx - 7:img_i_idx + 1] == [
            "-loop", "1",
            "-framerate", "24",
            "-t", "2.000",
            "-i", img_path,
        ]
        # Must not apply stream-seeking -ss to single-frame image inputs
        assert "-ss" not in cmd[:img_i_idx]

        fc = cmd[cmd.index("-filter_complex") + 1]
        assert "setpts=PTS-STARTPTS+1.500/TB" in fc
        assert "scale=w='trunc(iw*0.8000/2)*2':h='trunc(ih*0.8000/2)*2'" in fc
        assert "rotate=a=" in fc
        assert "fade=t=in:st=1.500:d=0.500:alpha=1" in fc
        assert "fade=t=out:st=3.000:d=0.500:alpha=1" in fc
        assert "colorchannelmixer=aa=0.750" in fc
        assert "overlay=x='(W-w)/2+(80.00)':y='(H-h)/2+(-45.00)':enable='between(t,1.500,3.500)':eof_action=pass" in fc
    finally:
        _safe_remove(img_path)
        _safe_remove(out_path)


def test_image_overlay_over_video_z_order_and_audio_exclusion(temp_video_file):
    """Upper-track image overlay stays in foreground over video and skips audio probing."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    img_path = _create_temp_image(".png", color="red")
    try:
        project = EditorProjectModel(
            id="proj_img_overlay",
            name="Image Overlay Z-Order",
            mediaAssets=[
                MediaAssetModel(id="vid1", path=temp_video_file, type="video", durationSeconds=1.0),
                # Even if type were mislabeled as 'video', image extension prevents audio probing
                MediaAssetModel(id="img_ov", path=img_path, type="video", durationSeconds=0.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="v_overlay",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="ov_clip",
                            mediaAssetId="img_ov",
                            timelineStartTime=0.5,
                            sourceStartTime=0.0,
                            sourceDuration=2.0,
                            scale=0.5,
                            opacity=0.9,
                        )
                    ],
                ),
                TimelineTrackModel(
                    id="v_base",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="base_clip",
                            mediaAssetId="vid1",
                            timelineStartTime=0.0,
                            sourceStartTime=0.0,
                            sourceDuration=1.0,
                            playbackSpeed=1.0,
                        )
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(
                resolutionWidth=320,
                resolutionHeight=240,
                fps=30,
            ),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        with mock.patch("timeline_renderer.has_audio_stream", return_value=True) as mock_audio_check:
            with tempfile.TemporaryDirectory() as tmpdir:
                cmd, duration, _ = build_ffmpeg_command(req, tmpdir)

        # Only vid1 should be probed for audio, not img_path
        probed_paths = [call.args[0] for call in mock_audio_check.call_args_list]
        assert temp_video_file in probed_paths
        assert img_path not in probed_paths

        assert abs(duration - 2.5) < 0.001

        # Base video retains normal -ss/-t input handling without -loop 1
        vid_i_idx = cmd.index(temp_video_file)
        assert cmd[vid_i_idx - 5:vid_i_idx + 1] == [
            "-ss", "0.000",
            "-t", "1.000",
            "-i", temp_video_file,
        ]
        # Overlay image uses -loop 1 -framerate 30 -t 2.000
        img_i_idx = cmd.index(img_path)
        assert cmd[img_i_idx - 7:img_i_idx + 1] == [
            "-loop", "1",
            "-framerate", "30",
            "-t", "2.000",
            "-i", img_path,
        ]

        # Z-order: v_base (canvas_v_0) is drawn before v_overlay (canvas_v_1)
        fc = cmd[cmd.index("-filter_complex") + 1]
        assert "[canvas_base][v_prep_0]overlay=x=(W-w)/2:y=(H-h)/2:enable='between(t,0.000,1.000)':eof_action=pass[canvas_v_0]" in fc
        assert "[canvas_v_0][v_prep_1]overlay=x=(W-w)/2:y=(H-h)/2:enable='between(t,0.500,2.500)':eof_action=pass[canvas_v_1]" in fc
    finally:
        _safe_remove(img_path)
        _safe_remove(out_path)


def test_multiple_image_clips_and_gif_input_handling():
    """Multiple sequential image clips and GIFs generate independent finite loop inputs."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    png_path = _create_temp_image(".png", color="blue")
    jpg_path = _create_temp_image(".jpg", color="yellow")
    gif_path = _create_temp_image(".gif", color="cyan")
    try:
        project = EditorProjectModel(
            id="proj_multi_img",
            name="Multi Image Sequence",
            mediaAssets=[
                MediaAssetModel(id="a_png", path=png_path, type="image", durationSeconds=0.0),
                MediaAssetModel(id="a_jpg", path=jpg_path, type="image", durationSeconds=0.0),
                MediaAssetModel(id="a_gif", path=gif_path, type="image", durationSeconds=0.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="v1",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c_png",
                            mediaAssetId="a_png",
                            timelineStartTime=0.0,
                            sourceStartTime=0.0,
                            sourceDuration=1.5,
                        ),
                        TimelineClipModel(
                            id="c_jpg",
                            mediaAssetId="a_jpg",
                            timelineStartTime=1.5,
                            sourceStartTime=0.0,
                            sourceDuration=1.5,
                        ),
                        TimelineClipModel(
                            id="c_gif",
                            mediaAssetId="a_gif",
                            timelineStartTime=3.0,
                            sourceStartTime=0.0,
                            sourceDuration=1.0,
                        ),
                    ],
                )
            ],
            exportSettings=ExportSettingsModel(
                resolutionWidth=320,
                resolutionHeight=240,
                fps=30,
            ),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, _ = build_ffmpeg_command(req, tmpdir)

        assert abs(duration - 4.0) < 0.001

        png_i = cmd.index(png_path)
        assert cmd[png_i - 7:png_i + 1] == ["-loop", "1", "-framerate", "30", "-t", "1.500", "-i", png_path]

        jpg_i = cmd.index(jpg_path)
        assert cmd[jpg_i - 7:jpg_i + 1] == ["-loop", "1", "-framerate", "30", "-t", "1.500", "-i", jpg_path]

        gif_i = cmd.index(gif_path)
        assert cmd[gif_i - 5:gif_i + 1] == ["-stream_loop", "-1", "-t", "1.000", "-i", gif_path]

        fc = cmd[cmd.index("-filter_complex") + 1]
        assert "enable='between(t,0.000,1.500)'" in fc
        assert "enable='between(t,1.500,3.000)'" in fc
        assert "enable='between(t,3.000,4.000)'" in fc
        assert "[canvas_v_2]" in fc
    finally:
        _safe_remove(png_path)
        _safe_remove(jpg_path)
        _safe_remove(gif_path)
        _safe_remove(out_path)


def test_real_ffmpeg_render_image_clip_persists_full_duration():
    """Real FFmpeg render keeps a still PNG image visible through the end of its clip window."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    # Bright green image placed from 0.25s to 2.25s on a 2.25s canvas
    img_path = _create_temp_image(".png", color="#00FF00", size="320x240")
    try:
        project = EditorProjectModel(
            id="proj_real_img",
            name="Real Image Duration",
            mediaAssets=[
                MediaAssetModel(id="img1", path=img_path, type="image", durationSeconds=0.0)
            ],
            tracks=[
                TimelineTrackModel(
                    id="v1",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c_img",
                            mediaAssetId="img1",
                            timelineStartTime=0.25,
                            sourceStartTime=0.0,
                            sourceDuration=2.0,
                        )
                    ],
                )
            ],
            exportSettings=ExportSettingsModel(
                resolutionWidth=320,
                resolutionHeight=240,
                fps=24,
            ),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, temp_files = build_ffmpeg_command(req, tmpdir)

        assert abs(duration - 2.25) < 0.001
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert res.returncode == 0, f"FFmpeg failed with stderr:\n{res.stderr}"

        rendered_duration = _probe_duration(out_path)
        assert abs(rendered_duration - 2.25) < 0.2

        # Before clip starts (t=0.1s), canvas is black
        r0, g0, b0 = _sample_center_rgb(out_path, 0.1)
        assert max(r0, g0, b0) < 30, f"Expected black canvas before clip start, got {(r0, g0, b0)}"

        # Late inside clip window (t=2.0s, well past single frame), image must still be bright green
        r1, g1, b1 = _sample_center_rgb(out_path, 2.0)
        assert g1 > 180 and r1 < 60 and b1 < 60, (
            f"Image disappeared before clip end! Expected green at t=2.0s, got {(r1, g1, b1)}"
        )

        for f in temp_files:
            if os.path.exists(f):
                os.remove(f)
    finally:
        _safe_remove(img_path)
        _safe_remove(out_path)


def test_real_ffmpeg_render_webp_and_jpg_overlay_over_video():
    """Real FFmpeg render composites WEBP/JPG image overlays over video cleanly across timing windows."""
    fd_vid, bg_video = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_vid)
    fd_out, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_out)
    webp_img = _create_temp_image(".webp", color="#0000FF", size="160x120")
    jpg_img = _create_temp_image(".jpg", color="#FF0000", size="320x240")
    try:
        # 2.5s solid green background video with audio
        subprocess.run(
            [
                "ffmpeg", "-y",
                "-f", "lavfi", "-i", "color=c=#00FF00:s=320x240:d=2.5",
                "-f", "lavfi", "-i", "sine=f=440:d=2.5",
                "-c:v", "libx264", "-c:a", "aac",
                bg_video,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

        project = EditorProjectModel(
            id="proj_real_overlay",
            name="Real WEBP JPG Overlay",
            mediaAssets=[
                MediaAssetModel(id="bg_vid", path=bg_video, type="video", durationSeconds=2.5),
                MediaAssetModel(id="ov_webp", path=webp_img, type="image", durationSeconds=0.0),
                MediaAssetModel(id="clip_jpg", path=jpg_img, type="image", durationSeconds=0.0),
            ],
            tracks=[
                # Foreground overlay track
                TimelineTrackModel(
                    id="v_fg",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c_ov_webp",
                            mediaAssetId="ov_webp",
                            timelineStartTime=0.5,
                            sourceStartTime=0.0,
                            sourceDuration=1.5,
                            scale=1.0,
                            opacity=1.0,
                        )
                    ],
                ),
                # Background track: video [0..2.5] + trailing JPG image [2.5..3.5]
                TimelineTrackModel(
                    id="v_bg",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c_bg_vid",
                            mediaAssetId="bg_vid",
                            timelineStartTime=0.0,
                            sourceStartTime=0.0,
                            sourceDuration=2.5,
                        ),
                        TimelineClipModel(
                            id="c_tail_jpg",
                            mediaAssetId="clip_jpg",
                            timelineStartTime=2.5,
                            sourceStartTime=0.0,
                            sourceDuration=1.0,
                        ),
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(
                resolutionWidth=320,
                resolutionHeight=240,
                fps=24,
            ),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, temp_files = build_ffmpeg_command(req, tmpdir)

        assert abs(duration - 3.5) < 0.001
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert res.returncode == 0, f"FFmpeg failed with stderr:\n{res.stderr}"

        rendered_duration = _probe_duration(out_path)
        assert abs(rendered_duration - 3.5) < 0.25

        # t=0.2s: green background video visible
        r0, g0, b0 = _sample_center_rgb(out_path, 0.2)
        assert g0 > 180 and r0 < 60 and b0 < 60, f"Expected green bg video at t=0.2s, got {(r0, g0, b0)}"

        # t=1.8s: near end of blue WEBP overlay window [0.5, 2.0]
        r1, g1, b1 = _sample_center_rgb(out_path, 1.8)
        assert b1 > 180 and r1 < 60 and g1 < 60, f"Expected blue WEBP overlay at t=1.8s, got {(r1, g1, b1)}"

        # t=3.2s: near end of red JPG tail clip [2.5, 3.5]
        r2, g2, b2 = _sample_center_rgb(out_path, 3.2)
        assert r2 > 180 and g2 < 60 and b2 < 60, f"Expected red JPG clip at t=3.2s, got {(r2, g2, b2)}"

        for f in temp_files:
            if os.path.exists(f):
                os.remove(f)
    finally:
        _safe_remove(bg_video)
        _safe_remove(webp_img)
        _safe_remove(jpg_img)
        _safe_remove(out_path)


# --- Task 1B: Unused Missing Media Validation Tests ---


def test_validation_unused_missing_asset_does_not_block(sample_valid_project):
    """Unused missing media in mediaAssets must not block export validation."""
    sample_valid_project.mediaAssets.append(
        MediaAssetModel(
            id="unused_missing",
            path="/nonexistent/unused_media_12345.mp4",
            type="video",
            durationSeconds=5.0,
            isMissing=True,
        )
    )
    out_path = os.path.join(tempfile.gettempdir(), "out_unused_missing.mp4")
    req = TimelineRenderRequest(project=sample_valid_project, output_path=out_path, overwrite=True)
    validate_project_and_output(req)


def test_validation_referenced_missing_asset_still_blocks(temp_video_file, temp_audio_file):
    """Active visible video or enabled audio clips referencing missing files must still fail."""
    missing_audio_project = EditorProjectModel(
        id="proj_missing_audio_ref",
        mediaAssets=[
            MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a_missing", path="/nonexistent/missing_track.mp3", type="audio", durationSeconds=1.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t_v",
                type="video",
                clips=[TimelineClipModel(id="cv1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="t_a",
                type="audio",
                clips=[TimelineClipModel(id="ca1", mediaAssetId="a_missing", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
        ],
    )
    out_path = os.path.join(tempfile.gettempdir(), "out_ref_missing.mp4")
    req = TimelineRenderRequest(project=missing_audio_project, output_path=out_path, overwrite=True)
    with pytest.raises(ValueError, match="Media asset file not found"):
        validate_project_and_output(req)


def test_validation_duplicate_asset_references_and_mixed_tracks(temp_video_file):
    """Assets referenced by multiple clips validate once; visible+hidden still requires file."""
    out_path = os.path.join(tempfile.gettempdir(), "out_dup_refs.mp4")

    # 1. Multiple clips referencing the same valid asset pass
    valid_dup_project = EditorProjectModel(
        id="proj_dup_valid",
        mediaAssets=[
            MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="unused_missing", path="/nonexistent/unused.mp4", type="video", isMissing=True),
        ],
        tracks=[
            TimelineTrackModel(
                id="t1",
                type="video",
                clips=[
                    TimelineClipModel(id="c1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=0.5),
                    TimelineClipModel(id="c2", mediaAssetId="v1", timelineStartTime=0.5, sourceDuration=0.5),
                ],
            ),
            TimelineTrackModel(
                id="t_hidden",
                type="video",
                isHidden=True,
                clips=[
                    TimelineClipModel(id="c3", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0),
                ],
            ),
        ],
    )
    validate_project_and_output(TimelineRenderRequest(project=valid_dup_project, output_path=out_path, overwrite=True))

    # 2. Missing asset referenced on both hidden and visible tracks must still reject
    mixed_missing_project = EditorProjectModel(
        id="proj_dup_missing",
        mediaAssets=[
            MediaAssetModel(id="m1", path="/nonexistent/required_dup.mp4", type="video", durationSeconds=0.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t_hidden",
                type="video",
                isHidden=True,
                clips=[TimelineClipModel(id="ch1", mediaAssetId="m1", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="t_visible",
                type="video",
                isHidden=False,
                clips=[TimelineClipModel(id="cv1", mediaAssetId="m1", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
        ],
    )
    with pytest.raises(ValueError, match="Media asset file not found"):
        validate_project_and_output(TimelineRenderRequest(project=mixed_missing_project, output_path=out_path, overwrite=True))


def test_validation_hidden_and_muted_track_semantics(temp_video_file):
    """Track/clip visibility and audio mute semantics match build_ffmpeg_command."""
    out_path = os.path.join(tempfile.gettempdir(), "out_track_semantics.mp4")
    missing_vid = "/nonexistent/hidden_video.mp4"
    missing_aud = "/nonexistent/muted_audio.mp3"

    # Hidden video track, hidden audio track, muted audio track, and muted/0-vol audio clip
    # should NOT block export when active video track has valid media.
    project = EditorProjectModel(
        id="proj_hidden_muted",
        mediaAssets=[
            MediaAssetModel(id="v_ok", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="v_missing", path=missing_vid, type="video", durationSeconds=0.0),
            MediaAssetModel(id="a_missing", path=missing_aud, type="audio", durationSeconds=0.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="v_active",
                type="video",
                clips=[TimelineClipModel(id="c_ok", mediaAssetId="v_ok", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="v_hidden",
                type="video",
                isHidden=True,
                clips=[TimelineClipModel(id="c_vhid", mediaAssetId="v_missing", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="a_hidden",
                type="audio",
                isHidden=True,
                clips=[TimelineClipModel(id="c_ahid", mediaAssetId="a_missing", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="a_muted_track",
                type="audio",
                isMuted=True,
                clips=[TimelineClipModel(id="c_amut", mediaAssetId="a_missing", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="a_active_muted_clips",
                type="audio",
                isMuted=False,
                clips=[
                    TimelineClipModel(id="c_cmut", mediaAssetId="a_missing", timelineStartTime=0.0, sourceDuration=0.5, isMuted=True),
                    TimelineClipModel(id="c_cvol0", mediaAssetId="a_missing", timelineStartTime=0.5, sourceDuration=0.5, volume=0.0),
                ],
            ),
        ],
    )
    validate_project_and_output(TimelineRenderRequest(project=project, output_path=out_path, overwrite=True))

    # Conversely, a visible video track that is muted (isMuted=True, isHidden=False) still renders
    # its video stream in build_ffmpeg_command, so missing media on it MUST fail validation.
    muted_visible_video_project = EditorProjectModel(
        id="proj_muted_visible_video",
        mediaAssets=[
            MediaAssetModel(id="v_missing", path=missing_vid, type="video", durationSeconds=0.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="v_muted_visible",
                type="video",
                isMuted=True,
                isHidden=False,
                clips=[TimelineClipModel(id="c_vm", mediaAssetId="v_missing", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
        ],
    )
    with pytest.raises(ValueError, match="Media asset file not found"):
        validate_project_and_output(
            TimelineRenderRequest(project=muted_visible_video_project, output_path=out_path, overwrite=True)
        )


def test_validation_and_export_with_mixed_existing_and_unused_missing_assets(temp_video_file):
    """Validates and executes real FFmpeg render when unused/hidden missing assets remain in project."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    try:
        project = EditorProjectModel(
            id="proj_mixed_export",
            mediaAssets=[
                MediaAssetModel(id="v_ok", path=temp_video_file, type="video", durationSeconds=1.0),
                MediaAssetModel(id="unused_missing", path="/nonexistent/unused_ghost.mp4", type="video", isMissing=True),
                MediaAssetModel(id="hidden_missing", path="/nonexistent/hidden_ghost.png", type="image", isMissing=True),
            ],
            tracks=[
                TimelineTrackModel(
                    id="v_main",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c_main",
                            mediaAssetId="v_ok",
                            timelineStartTime=0.0,
                            sourceStartTime=0.0,
                            sourceDuration=1.0,
                        )
                    ],
                ),
                TimelineTrackModel(
                    id="v_hidden",
                    type="video",
                    isHidden=True,
                    clips=[
                        TimelineClipModel(
                            id="c_hidden",
                            mediaAssetId="hidden_missing",
                            timelineStartTime=0.0,
                            sourceStartTime=0.0,
                            sourceDuration=2.0,
                        )
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(
                resolutionWidth=320,
                resolutionHeight=240,
                fps=24,
            ),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        validate_project_and_output(req)

        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, temp_files = build_ffmpeg_command(req, tmpdir)

        assert abs(duration - 1.0) < 0.001
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        assert res.returncode == 0, f"FFmpeg failed with stderr:\n{res.stderr}"
        assert os.path.exists(out_path)
        assert os.path.getsize(out_path) > 0

        for f in temp_files:
            if os.path.exists(f):
                os.remove(f)
    finally:
        _safe_remove(out_path)


# --- Task 2C: Render-Job Cleanup, Retention, and Memory Bound Tests ---


@pytest.fixture
def isolated_job_manager():
    """Provides a clean RenderJobManager singleton state per test without cross-test leaks."""
    mgr = RenderJobManager()
    with mgr._lock:
        saved_jobs = dict(mgr.jobs)
        saved_last_cleanup = mgr._last_cleanup_at
        mgr.jobs.clear()
        mgr._last_cleanup_at = None
    try:
        yield mgr
    finally:
        with mgr._lock:
            mgr.jobs.clear()
            mgr.jobs.update(saved_jobs)
            mgr._last_cleanup_at = saved_last_cleanup


def test_render_job_retention_env_config_validation():
    from timeline_renderer import (
        DEFAULT_MAX_RETAINED_TERMINAL_JOBS,
        DEFAULT_RENDER_JOB_CLEANUP_INTERVAL_SECONDS,
        DEFAULT_RENDER_JOB_RETENTION_SECONDS,
        get_max_retained_terminal_jobs,
        get_render_job_cleanup_interval_seconds,
        get_render_job_retention_seconds,
    )

    with mock.patch.dict(os.environ, {}, clear=True):
        assert get_render_job_retention_seconds() == DEFAULT_RENDER_JOB_RETENTION_SECONDS
        assert get_max_retained_terminal_jobs() == DEFAULT_MAX_RETAINED_TERMINAL_JOBS
        assert get_render_job_cleanup_interval_seconds() == DEFAULT_RENDER_JOB_CLEANUP_INTERVAL_SECONDS

    with mock.patch.dict(
        os.environ,
        {
            "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "120.5",
            "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "25",
            "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "0",
        },
        clear=True,
    ):
        assert get_render_job_retention_seconds() == 120.5
        assert get_max_retained_terminal_jobs() == 25
        assert get_render_job_cleanup_interval_seconds() == 0.0

    with mock.patch.dict(
        os.environ,
        {
            "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "nan",
            "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "0",
            "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "-5",
        },
        clear=True,
    ):
        assert get_render_job_retention_seconds() == DEFAULT_RENDER_JOB_RETENTION_SECONDS
        assert get_max_retained_terminal_jobs() == DEFAULT_MAX_RETAINED_TERMINAL_JOBS
        assert get_render_job_cleanup_interval_seconds() == DEFAULT_RENDER_JOB_CLEANUP_INTERVAL_SECONDS

    with mock.patch.dict(
        os.environ,
        {
            "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "-10",
            "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "3.5",
            "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "inf",
        },
        clear=True,
    ):
        assert get_render_job_retention_seconds() == DEFAULT_RENDER_JOB_RETENTION_SECONDS
        assert get_max_retained_terminal_jobs() == DEFAULT_MAX_RETAINED_TERMINAL_JOBS
        assert get_render_job_cleanup_interval_seconds() == DEFAULT_RENDER_JOB_CLEANUP_INTERVAL_SECONDS


def test_active_and_queued_jobs_are_never_removed_by_cleanup(isolated_job_manager):
    mgr = isolated_job_manager
    clock = [100.0]

    with mock.patch("timeline_renderer.time.monotonic", side_effect=lambda: clock[0]), \
         mock.patch.dict(
             os.environ,
             {
                 "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "5.0",
                 "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "1",
                 "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "0",
             },
             clear=True,
         ):
        queued_job = mgr.create_job("out_q.mp4", 10.0, [])
        active_job = mgr.create_job("out_r.mp4", 10.0, [])
        active_job.update_progress(2.0, 1.0)
        assert queued_job.status == "queued"
        assert active_job.status == "rendering"

        # Even far past retention window and after repeated cleanup, queued and rendering stay
        clock[0] = 100000.0
        removed = mgr.cleanup_expired_jobs(force=True)
        assert removed == 0
        assert mgr.get_job(queued_job.job_id) is queued_job
        assert mgr.get_job(active_job.job_id) is active_job


def test_completed_failed_and_cancelled_jobs_expire_after_retention(isolated_job_manager):
    mgr = isolated_job_manager
    clock = [1000.0]

    fd_done, done_out = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_done)
    with open(done_out, "wb") as f:
        f.write(b"EXPORTED_VIDEO")

    try:
        with mock.patch("timeline_renderer.time.monotonic", side_effect=lambda: clock[0]), \
             mock.patch.dict(
                 os.environ,
                 {
                     "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "60.0",
                     "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "10",
                     "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "0",
                 },
                 clear=True,
             ):
            completed_job = mgr.create_job(done_out, 5.0, [])
            failed_job = mgr.create_job("nonexistent_fail.mp4", 5.0, [])
            cancelled_job = mgr.create_job("nonexistent_cancel.mp4", 5.0, [])

            clock[0] = 1010.0
            completed_job.set_completed()
            clock[0] = 1020.0
            failed_job.set_failed("encode error")
            clock[0] = 1030.0
            cancelled_job.cancel()

            # Before any expire (t=1065): completed finished at 1010 (age 55 < 60)
            clock[0] = 1065.0
            assert mgr.cleanup_expired_jobs(force=True) == 0
            assert mgr.get_job(completed_job.job_id) is completed_job
            assert mgr.get_job(failed_job.job_id) is failed_job
            assert mgr.get_job(cancelled_job.job_id) is cancelled_job

            # API retrieval works before expiry
            res_before = client.get(f"/render-timeline/{completed_job.job_id}")
            assert res_before.status_code == 200
            assert res_before.json()["status"] == "completed"

            # t=1075: completed expired (age 65 >= 60), failed/cancelled still alive
            clock[0] = 1075.0
            assert mgr.cleanup_expired_jobs(force=True) == 1
            assert completed_job.job_id not in mgr.jobs
            assert mgr.get_job(failed_job.job_id) is failed_job
            assert mgr.get_job(cancelled_job.job_id) is cancelled_job

            # Exported user file for completed job must NOT be deleted when record expires
            assert os.path.exists(done_out)
            with open(done_out, "rb") as f:
                assert f.read() == b"EXPORTED_VIDEO"

            # t=1095: failed and cancelled expire too, returning 404 on API lookup & cancel
            clock[0] = 1095.0
            assert client.get(f"/render-timeline/{completed_job.job_id}").status_code == 404
            assert client.get(f"/render-timeline/{failed_job.job_id}").status_code == 404
            assert client.post(f"/render-timeline/{cancelled_job.job_id}/cancel").status_code == 404

            # Idempotent repeated cleanup
            assert mgr.cleanup_expired_jobs(force=True) == 0
            assert mgr.cleanup_expired_jobs(force=True) == 0
    finally:
        _safe_remove(done_out)


def test_max_retained_terminal_limit_evicts_oldest_and_preserves_active_jobs(isolated_job_manager):
    mgr = isolated_job_manager
    clock = [500.0]

    with mock.patch("timeline_renderer.time.monotonic", side_effect=lambda: clock[0]), \
         mock.patch.dict(
             os.environ,
             {
                 "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "3600.0",
                 "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "2",
                 "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "300.0",
             },
             clear=True,
         ):
        active_job = mgr.create_job("active.mp4", 10.0, [])
        active_job.update_progress(3.0, 1.0)
        queued_job = mgr.create_job("queued.mp4", 10.0, [])

        j1 = mgr.create_job("out1.mp4", 1.0, [])
        clock[0] = 501.0
        j1.set_completed()

        j2 = mgr.create_job("out2.mp4", 1.0, [])
        clock[0] = 502.0
        j2.set_failed("err")

        j3 = mgr.create_job("out3.mp4", 1.0, [])
        clock[0] = 503.0
        j3.cancel()

        # Creating a 4th job enforces max_retained=2 even inside the cleanup interval
        clock[0] = 504.0
        j4 = mgr.create_job("out4.mp4", 1.0, [])
        j4.set_completed()

        removed = mgr.cleanup_expired_jobs(force=True)
        # Out of 4 terminal jobs (j1, j2, j3, j4), only the 2 newest (j3, j4) remain;
        # active_job and queued_job are both preserved.
        assert j1.job_id not in mgr.jobs
        assert j2.job_id not in mgr.jobs
        assert j3.job_id in mgr.jobs
        assert j4.job_id in mgr.jobs
        assert active_job.job_id in mgr.jobs
        assert queued_job.job_id in mgr.jobs
        assert removed >= 0


def test_cleanup_does_not_evict_job_during_execution_or_finalization(isolated_job_manager):
    import threading

    mgr = isolated_job_manager
    clock = [200.0]
    cleanup_entered = threading.Event()
    allow_cleanup_finish = threading.Event()

    with mock.patch("timeline_renderer.time.monotonic", side_effect=lambda: clock[0]), \
         mock.patch.dict(
             os.environ,
             {
                 "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "1.0",
                 "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "1",
                 "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "0",
             },
             clear=True,
         ):
        job = mgr.create_job("fin.mp4", 5.0, ["tmp_a.srt"])
        job.mark_execution_started()

        def slow_cleanup():
            cleanup_entered.set()
            allow_cleanup_finish.wait(timeout=5.0)

        with mock.patch.object(job, "_cleanup", side_effect=slow_cleanup):
            fin_thread = threading.Thread(target=job.set_completed)
            fin_thread.start()
            assert cleanup_entered.wait(timeout=5.0)

            # Status is already 'completed', yet _finalizing=True & _execution_active=True
            clock[0] = 9999.0
            assert mgr.cleanup_expired_jobs(force=True) == 0
            assert mgr.get_job(job.job_id) is job

            allow_cleanup_finish.set()
            fin_thread.join(timeout=5.0)

        # Still protected while _execution_active is True
        assert mgr.cleanup_expired_jobs(force=True) == 0
        assert mgr.get_job(job.job_id) is job

        # Once worker thread finishes execution, internal temp_files were cleared & expiry applies
        assert job.temp_files == []
        job.mark_execution_finished()
        clock[0] = 20000.0
        assert mgr.cleanup_expired_jobs(force=True) == 1
        assert job.job_id not in mgr.jobs


def test_concurrent_cleanup_creation_updates_and_completion_do_not_corrupt_state(isolated_job_manager):
    import threading

    mgr = isolated_job_manager
    errors: List[Exception] = []
    created_jobs: List[RenderJob] = []
    list_lock = threading.Lock()
    barrier = threading.Barrier(6)

    with mock.patch.dict(
        os.environ,
        {
            "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "0.01",
            "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "3",
            "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "0",
        },
        clear=True,
    ):
        def producer(worker_id: int):
            try:
                barrier.wait(timeout=5.0)
                for idx in range(15):
                    j = mgr.create_job(f"nonexistent_concurrent_{worker_id}_{idx}.mp4", 4.0, [])
                    with list_lock:
                        created_jobs.append(j)
                    j.update_progress(2.0, 1.0)
                    _ = j.to_status()
                    if idx % 3 == 0:
                        j.set_completed()
                    elif idx % 3 == 1:
                        j.set_failed("simulated error")
                    else:
                        j.cancel()
            except Exception as exc:
                errors.append(exc)

        def cleaner():
            try:
                barrier.wait(timeout=5.0)
                for _ in range(40):
                    mgr.cleanup_expired_jobs(force=True)
                    with list_lock:
                        sample = list(created_jobs[-5:])
                    for j in sample:
                        _ = mgr.get_job(j.job_id)
                        _ = j.to_status()
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=producer, args=(i,)) for i in range(4)]
        threads.extend([threading.Thread(target=cleaner) for _ in range(2)])
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10.0)

        assert errors == []
        mgr.cleanup_expired_jobs(force=True)
        # Terminal retained jobs must never exceed configured cap (3)
        assert len(mgr.jobs) <= 3
        for j in created_jobs:
            assert j.temp_files == []
            assert j.process is None


# --- Task 2D: Lifecycle Edge Cases, Task 1B Guard Checks & End-to-End Integration ---


def test_validation_preserves_unknown_asset_and_bounds_with_unused_missing_media(temp_video_file):
    """Unused missing media does not bypass unknown ID, source-bounds, or ffmpeg input omission."""
    out_path = os.path.join(tempfile.gettempdir(), "out_unused_bounds.mp4")

    # 1. Unknown mediaAssetId still rejected even when unused missing asset exists
    unknown_id_proj = EditorProjectModel(
        id="p_unk",
        mediaAssets=[
            MediaAssetModel(id="unused_missing", path="/nonexistent/unused.mp4", type="video", isMissing=True),
        ],
        tracks=[
            TimelineTrackModel(
                id="v1",
                type="video",
                clips=[TimelineClipModel(id="c1", mediaAssetId="no_such_id", timelineStartTime=0.0, sourceDuration=1.0)],
            )
        ],
    )
    with pytest.raises(ValueError, match="unknown media asset ID"):
        validate_project_and_output(TimelineRenderRequest(project=unknown_id_proj, output_path=out_path, overwrite=True))

    # 2. Source boundary check still enforced on active clip alongside unused missing asset
    bounds_proj = EditorProjectModel(
        id="p_bounds",
        mediaAssets=[
            MediaAssetModel(id="v_ok", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="unused_missing", path="/nonexistent/unused.mp4", type="video", isMissing=True),
        ],
        tracks=[
            TimelineTrackModel(
                id="v1",
                type="video",
                clips=[TimelineClipModel(id="c1", mediaAssetId="v_ok", timelineStartTime=0.0, sourceDuration=5.0)],
            )
        ],
    )
    with pytest.raises(ValueError, match="source boundary"):
        validate_project_and_output(TimelineRenderRequest(project=bounds_proj, output_path=out_path, overwrite=True))

    # 3. build_ffmpeg_command omits hidden/muted missing inputs without probing them for audio
    hidden_muted_proj = EditorProjectModel(
        id="p_omit",
        mediaAssets=[
            MediaAssetModel(id="v_ok", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a_muted", path="/nonexistent/muted.mp3", type="audio"),
            MediaAssetModel(id="v_hid", path="/nonexistent/hidden.mp4", type="video"),
        ],
        tracks=[
            TimelineTrackModel(
                id="v1",
                type="video",
                clips=[TimelineClipModel(id="c1", mediaAssetId="v_ok", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="a1",
                type="audio",
                isMuted=True,
                clips=[TimelineClipModel(id="ca1", mediaAssetId="a_muted", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="vh1",
                type="video",
                isHidden=True,
                clips=[TimelineClipModel(id="ch1", mediaAssetId="v_hid", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
        ],
    )
    req_omit = TimelineRenderRequest(project=hidden_muted_proj, output_path=out_path, overwrite=True)
    validate_project_and_output(req_omit)
    with mock.patch("timeline_renderer.has_audio_stream", return_value=True) as mock_probe:
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, _ = build_ffmpeg_command(req_omit, tmpdir)
    probed = [c.args[0] for c in mock_probe.call_args_list]
    assert "/nonexistent/muted.mp3" not in probed
    assert "/nonexistent/hidden.mp4" not in probed
    assert "/nonexistent/muted.mp3" not in cmd
    assert "/nonexistent/hidden.mp4" not in cmd
    assert abs(duration - 1.0) < 0.001


def test_popen_failure_sets_failed_cleans_temp_files_and_clears_execution_active(isolated_job_manager):
    mgr = isolated_job_manager
    fd_srt, tmp_srt = tempfile.mkstemp(suffix=".srt")
    os.close(fd_srt)
    try:
        job = mgr.create_job("nonexistent_popen_out.mp4", 3.0, [tmp_srt])
        job.mark_execution_started()
        with mock.patch("timeline_renderer.subprocess.Popen", side_effect=FileNotFoundError("ffmpeg missing")):
            mgr._run_ffmpeg_process(job, ["ffmpeg", "-version"])

        assert job.status == "failed"
        assert "Render process exception" in (job.error or "")
        assert job._execution_active is False
        assert job._finalizing is False
        assert job.finished_at is not None
        assert job.process is None
        assert job.temp_files == []
        assert not os.path.exists(tmp_srt)
        assert job.is_evictable() == job.finished_at
    finally:
        _safe_remove(tmp_srt)


def test_thread_start_failure_rolls_back_execution_active(isolated_job_manager):
    mgr = isolated_job_manager
    job = mgr.create_job("out_thread_fail.mp4", 3.0, [])

    with mock.patch("timeline_renderer.threading.Thread.start", side_effect=RuntimeError("thread exhausted")):
        with pytest.raises(RuntimeError, match="thread exhausted"):
            mgr.start_render_job(job, ["ffmpeg"])

    assert job._execution_active is False
    assert job.status == "queued"
    job.set_failed("startup aborted")
    assert job.is_evictable() is not None


def test_stderr_exceeding_max_lines_is_bounded_and_preserves_error_tail(isolated_job_manager):
    import io
    from timeline_renderer import STDERR_TAIL_MAX_LINES

    mgr = isolated_job_manager
    job = mgr.create_job("nonexistent_stderr_out.mp4", 2.0, [])

    total_lines = STDERR_TAIL_MAX_LINES + 150
    stderr_payload = "".join([f"frame warning line {i:04d}\n" for i in range(total_lines)])

    fake_proc = mock.MagicMock()
    fake_proc.stdout = io.StringIO("out_time_us=1000000\n")
    fake_proc.stderr = io.StringIO(stderr_payload)
    fake_proc.returncode = 1
    fake_proc.wait.return_value = 1

    with mock.patch("timeline_renderer.subprocess.Popen", return_value=fake_proc):
        job.mark_execution_started()
        mgr._run_ffmpeg_process(job, ["ffmpeg"])

    assert job.status == "failed"
    assert job.error is not None
    # Error keeps only the last 400 chars from the bounded deque tail (early lines discarded)
    assert f"line {total_lines - 1:04d}" in job.error
    assert "line 0000" not in job.error
    assert len(job.error) <= 450
    assert job.process is None
    assert job._execution_active is False


def test_cleanup_safely_catches_unexpected_cleanup_errors(isolated_job_manager):
    mgr = isolated_job_manager
    with mock.patch.object(mgr, "cleanup_expired_jobs", side_effect=RuntimeError("unexpected cleanup crash")):
        assert mgr._cleanup_safely(force=True) == 0
        # Subsequent job creation still succeeds without raising
        with mock.patch.object(mgr, "_cleanup_safely", return_value=0):
            j = mgr.create_job("safe_out.mp4", 2.0, [])
        assert j.job_id in mgr.jobs


def test_cleanup_interval_throttles_ttl_sweeps_while_get_job_expires_and_capacity_evicts(isolated_job_manager):
    mgr = isolated_job_manager
    clock = [100.0]

    with mock.patch("timeline_renderer.time.monotonic", side_effect=lambda: clock[0]), \
         mock.patch.dict(
             os.environ,
             {
                 "CLIP_EDITOR_RENDER_JOB_RETENTION_SECONDS": "10.0",
                 "CLIP_EDITOR_RENDER_JOB_MAX_RETAINED": "2",
                 "CLIP_EDITOR_RENDER_JOB_CLEANUP_INTERVAL_SECONDS": "30.0",
             },
             clear=True,
         ):
        j1 = mgr.create_job("out1.mp4", 1.0, [])  # sets _last_cleanup_at = 100.0
        clock[0] = 101.0
        j1.set_completed()  # finished_at = 101.0

        j2 = mgr.create_job("out2.mp4", 1.0, [])
        clock[0] = 109.0
        j2.set_completed()  # finished_at = 109.0

        # At t=115: j1 is expired (115 - 101 = 14 >= 10), but interval 30s has NOT elapsed (115 - 100 = 15 < 30).
        # cleanup_expired_jobs(force=False) skips full TTL sweep, yet get_job(j1) still expires j1!
        clock[0] = 115.0
        assert mgr.cleanup_expired_jobs(force=False) == 0
        assert j1.job_id in mgr.jobs
        assert mgr.get_job(j1.job_id) is None
        assert j1.job_id not in mgr.jobs
        assert mgr.get_job(j2.job_id) is j2

        # Adding 2 more terminal jobs within the same cleanup interval still triggers capacity eviction (max=2)
        j3 = mgr.create_job("out3.mp4", 1.0, [])
        clock[0] = 116.0
        j3.set_completed()
        j4 = mgr.create_job("out4.mp4", 1.0, [])
        clock[0] = 117.0
        j4.set_completed()
        assert mgr.cleanup_expired_jobs(force=False) == 1
        assert j2.job_id not in mgr.jobs
        assert j3.job_id in mgr.jobs
        assert j4.job_id in mgr.jobs

        # Once full interval elapses (t=140 >= 100 + 30), TTL sweep clears remaining expired jobs
        clock[0] = 140.0
        assert mgr.cleanup_expired_jobs(force=False) == 2
        assert len(mgr.jobs) == 0


def test_repeated_terminal_transitions_are_idempotent_and_preserve_finished_at():
    clock = [50.0]
    with mock.patch("timeline_renderer.time.monotonic", side_effect=lambda: clock[0]):
        j_comp = RenderJob("id-c", "nonexistent_rc.mp4", 2.0, [])
        with mock.patch.object(j_comp, "_cleanup") as mock_clean_c:
            j_comp.set_completed()
            first_fin = j_comp.finished_at
            clock[0] = 999.0
            j_comp.set_completed()
            j_comp.set_failed("late error")
            j_comp.cancel()
        assert mock_clean_c.call_count == 1
        assert j_comp.status == "completed"
        assert j_comp.finished_at == first_fin

        j_fail = RenderJob("id-f", "nonexistent_rf.mp4", 2.0, [])
        clock[0] = 60.0
        with mock.patch.object(j_fail, "_cleanup") as mock_clean_f:
            j_fail.set_failed("initial error")
            fail_fin = j_fail.finished_at
            clock[0] = 999.0
            j_fail.set_failed("second error")
            j_fail.set_completed()
            j_fail.cancel()
        assert mock_clean_f.call_count == 1
        assert j_fail.status == "failed"
        assert j_fail.error == "initial error"
        assert j_fail.finished_at == fail_fin


def test_all_five_milestones_end_to_end_integration(isolated_job_manager, temp_video_file):
    """Verifies health diagnostics, HTTP timeouts, image render, missing-media rules, and job retention together."""
    import httpx
    import subprocess as sp
    from main import clear_media_tool_readiness_cache

    mgr = isolated_job_manager
    clear_media_tool_readiness_cache()
    fd_out, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_out)
    img_path = _create_temp_image(".png", color="#00FF00", size="160x120")

    try:
        # 1. Task 2B: /health reports ready without interfering with render endpoints
        def fake_run_version(cmd, **kwargs):
            if len(cmd) >= 2 and cmd[1] == "-version":
                tool = "ffmpeg" if "ffmpeg" in cmd[0].lower() else "ffprobe"
                return sp.CompletedProcess(args=cmd, returncode=0, stdout=f"{tool} version 7.1.0\n", stderr="")
            return sp.run(cmd, **kwargs)

        health_res = None
        with mock.patch("shutil.which", side_effect=lambda name: name), \
             mock.patch("subprocess.run", side_effect=fake_run_version):
            health_res = client.get("/health")
        assert health_res.status_code == 200
        assert health_res.json()["status"] == "ok"

        # 2. Active queued job + Task 2A HTTP timeout must not disturb job manager
        active_job = mgr.create_job("active_keep.mp4", 5.0, [])
        with mock.patch.dict(
            os.environ,
            {"GEMINI_API_KEY": "AIzaSyTestKey12345678901234567890", "CLIP_EDITOR_GEMINI_RETRY_BASE_DELAY": "0"},
            clear=True,
        ), mock.patch("main.genai.Client") as MockGemini:
            MockGemini.return_value.models.generate_content.side_effect = httpx.ReadTimeout("timeout")
            ai_res = client.post(
                "/analyze-highlights",
                json={"segments": [{"start_time": 0.0, "end_time": 5.0, "text": "hello"}]},
            )
            assert ai_res.status_code == 504
        assert mgr.get_job(active_job.job_id) is active_job

        # 3. Task 1B validation rejects missing *required* media
        bad_req = {
            "project": {
                "id": "proj_bad_req",
                "mediaAssets": [{"id": "req_miss", "path": "/nonexistent/req.mp4", "type": "video"}],
                "tracks": [{
                    "id": "v1",
                    "type": "video",
                    "clips": [{"id": "c1", "mediaAssetId": "req_miss", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                }],
            },
            "output_path": out_path,
            "overwrite": True,
        }
        assert client.post("/render-timeline", json=bad_req).status_code == 400

        # 4. Tasks 1A + 1B: Render project with real video + real PNG image + unused missing media
        render_req = {
            "project": {
                "id": "proj_integrated",
                "mediaAssets": [
                    {"id": "vid1", "path": temp_video_file, "type": "video", "durationSeconds": 1.0},
                    {"id": "img1", "path": img_path, "type": "image", "durationSeconds": 0.0},
                    {"id": "unused_missing", "path": "/nonexistent/unused.mov", "type": "video", "isMissing": True},
                ],
                "tracks": [
                    {
                        "id": "v_img",
                        "type": "video",
                        "clips": [{"id": "c_img", "mediaAssetId": "img1", "timelineStartTime": 0.2, "sourceDuration": 1.0, "scale": 0.5}],
                    },
                    {
                        "id": "v_vid",
                        "type": "video",
                        "clips": [{"id": "c_vid", "mediaAssetId": "vid1", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                    },
                ],
                "exportSettings": {"resolutionWidth": 320, "resolutionHeight": 240, "fps": 24},
            },
            "output_path": out_path,
            "overwrite": True,
        }
        start_res = client.post("/render-timeline", json=render_req)
        assert start_res.status_code == 200
        job_id = start_res.json()["job_id"]

        # Wait deterministically for worker thread completion
        job = mgr.get_job(job_id)
        deadline = time.monotonic() + 20.0
        while time.monotonic() < deadline:
            poll = client.get(f"/render-timeline/{job_id}")
            assert poll.status_code == 200
            body = poll.json()
            if body["status"] == "completed" and job.is_evictable() is not None:
                break
            if body["status"] == "failed":
                pytest.fail(f"Integrated render failed: {body.get('error')}")
            time.sleep(0.1)
        else:
            pytest.fail("Integrated render did not settle within timeout")

        assert os.path.exists(out_path) and os.path.getsize(out_path) > 0
        assert abs(_probe_duration(out_path) - 1.2) < 0.25

        # 5. Task 2C: Advancing clock past retention expires completed job record (404),
        # preserves active queued job, and keeps exported output file intact on disk.
        future_t = (job.finished_at or time.monotonic()) + 4000.0
        with mock.patch("timeline_renderer.time.monotonic", return_value=future_t):
            assert client.get(f"/render-timeline/{job_id}").status_code == 404
            assert mgr.get_job(active_job.job_id) is active_job
        assert os.path.exists(out_path) and os.path.getsize(out_path) > 0
    finally:
        clear_media_tool_readiness_cache()
        _safe_remove(img_path)
        _safe_remove(out_path)


# ==============================================================================
# Milestone 3B-1: Text Overlay Preview/Export Consistency Regression Tests
# ==============================================================================


def _build_filter_complex(project: EditorProjectModel, out_path: str = "out.mp4"):
    req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
    cmd, duration, temp_files = build_ffmpeg_command(req, tempfile.gettempdir())
    for tf in temp_files:
        _safe_remove(tf)
    return cmd[cmd.index("-filter_complex") + 1], duration


def test_text_overlay_font_size_scales_across_resolutions_and_orientations(temp_video_file):
    """Font size scales proportionally by short canvas side (matching Flutter preview)."""
    def _build_for_size(width: int, height: int, font_size: float) -> str:
        project = EditorProjectModel(
            id="p-scale",
            mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
            tracks=[
                TimelineTrackModel(
                    id="t-vid",
                    type="video",
                    clips=[TimelineClipModel(id="c1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
                ),
                TimelineTrackModel(
                    id="t-txt",
                    type="text",
                    clips=[
                        TimelineClipModel(
                            id="tx1",
                            mediaAssetId="",
                            timelineStartTime=0.0,
                            sourceDuration=1.0,
                            textConfig=TextOverlayModel(text="Scale Test", fontSize=font_size),
                        )
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=width, resolutionHeight=height),
        )
        fc, _ = _build_filter_complex(project)
        return fc

    fc_720p = _build_for_size(1280, 720, 24.0)
    fc_1080p = _build_for_size(1920, 1080, 24.0)
    fc_9_16 = _build_for_size(1080, 1920, 24.0)
    fc_1080p_default_add = _build_for_size(1920, 1080, 32.0)

    assert f"fontsize={int(round(24.0 * (720 / TEXT_REFERENCE_SHORT_SIDE)))}:" in fc_720p
    assert ":fontsize=48:" in fc_720p
    assert ":fontsize=72:" in fc_1080p
    assert ":fontsize=72:" in fc_9_16
    assert ":fontsize=96:" in fc_1080p_default_add
    assert _compute_scaled_text_fontsize(24.0, 1280, 720) / 720.0 == pytest.approx(24.0 / TEXT_REFERENCE_SHORT_SIDE)
    assert _compute_scaled_text_fontsize(24.0, 1080, 1920) / 1080.0 == pytest.approx(24.0 / TEXT_REFERENCE_SHORT_SIDE)


def test_text_overlay_font_family_resolution_and_fallback():
    """Requested font families resolve cleanly when present and fall back safely when unknown."""
    available_win = {
        "C:/Windows/Fonts/arial.ttf",
        "C:/Windows/Fonts/cour.ttf",
        "C:/Windows/Fonts/times.ttf",
        "C:/Windows/Fonts/Roboto-Regular.ttf",
    }
    with mock.patch("timeline_renderer.sys.platform", "win32"), mock.patch(
        "timeline_renderer.os.path.exists",
        side_effect=lambda p: p in available_win,
    ):
        assert _get_system_font_path("Arial") == "C\\:/Windows/Fonts/arial.ttf"
        assert _get_system_font_path("Courier") == "C\\:/Windows/Fonts/cour.ttf"
        assert _get_system_font_path("Times New Roman") == "C\\:/Windows/Fonts/times.ttf"
        assert _get_system_font_path("Roboto") == "C\\:/Windows/Fonts/Roboto-Regular.ttf"
        # Unknown font falls back safely to default Windows Arial
        assert _get_system_font_path("NonExistentFont") == "C\\:/Windows/Fonts/arial.ttf"

    # When family font is absent on disk, falls back to an available system font
    with mock.patch("timeline_renderer.sys.platform", "win32"), mock.patch(
        "timeline_renderer.os.path.exists",
        side_effect=lambda p: p == "C:/Windows/Fonts/segoeui.ttf",
    ):
        assert _get_system_font_path("Roboto") == "C\\:/Windows/Fonts/segoeui.ttf"


def test_text_overlay_alignment_and_normalized_position(temp_video_file):
    """drawtext receives text_align=left|center|right alongside normalized x/y expressions."""
    project = EditorProjectModel(
        id="p-align",
        mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid",
                type="video",
                clips=[TimelineClipModel(id="c1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="t-txt",
                type="text",
                clips=[
                    TimelineClipModel(
                        id="tx-left",
                        mediaAssetId="",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        textConfig=TextOverlayModel(text="L", alignment="left", xPos=0.0, yPos=0.25),
                    ),
                    TimelineClipModel(
                        id="tx-center",
                        mediaAssetId="",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        textConfig=TextOverlayModel(text="C", alignment="center", xPos=0.5, yPos=0.5),
                    ),
                    TimelineClipModel(
                        id="tx-right",
                        mediaAssetId="",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        textConfig=TextOverlayModel(text="R", alignment="right", xPos=1.0, yPos=0.75),
                    ),
                ],
            ),
        ],
        exportSettings=ExportSettingsModel(resolutionWidth=1280, resolutionHeight=720),
    )

    fc, _ = _build_filter_complex(project)

    assert "text='L'" in fc and ":text_align=left:" in fc and "x=(w-text_w)*0.000:y=(h-text_h)*0.250:" in fc
    assert "text='C'" in fc and ":text_align=center:" in fc and "x=(w-text_w)*0.500:y=(h-text_h)*0.500:" in fc
    assert "text='R'" in fc and ":text_align=right:" in fc and "x=(w-text_w)*1.000:y=(h-text_h)*0.750:" in fc


def test_text_overlay_fade_in_out_and_playback_speed(temp_video_file):
    """drawtext honors fadeInSeconds, fadeOutSeconds, zero-duration fades, and playbackSpeed."""
    project = EditorProjectModel(
        id="p-fade-speed",
        mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
        tracks=[
            TimelineTrackModel(
                id="t-vid",
                type="video",
                clips=[TimelineClipModel(id="c1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="t-txt",
                type="text",
                clips=[
                    TimelineClipModel(
                        id="tx-fade-fast",
                        mediaAssetId="",
                        timelineStartTime=1.0,
                        sourceDuration=6.0,
                        playbackSpeed=2.0,
                        opacity=0.8,
                        fadeInSeconds=0.5,
                        fadeOutSeconds=0.75,
                        textConfig=TextOverlayModel(text="Fast Fade", fontFamily="Courier"),
                    ),
                    TimelineClipModel(
                        id="tx-zero-fade",
                        mediaAssetId="",
                        timelineStartTime=0.0,
                        sourceDuration=2.0,
                        playbackSpeed=0.5,
                        opacity=0.6,
                        fadeInSeconds=0.0,
                        fadeOutSeconds=0.0,
                        textConfig=TextOverlayModel(text="Static Slow", fontFamily="Times New Roman"),
                    ),
                ],
            ),
        ],
        exportSettings=ExportSettingsModel(resolutionWidth=1280, resolutionHeight=720),
    )

    fc, duration = _build_filter_complex(project)
    assert duration == pytest.approx(4.0)

    # tx-fade-fast: effective duration = 6.0 / 2.0 = 3.0s => clip_end = 4.0s
    assert "enable='between(t,1.000,4.000)'" in fc
    assert "alpha='0.800*clip((t-1.0000)/0.5000,0,1)*clip((4.0000-t)/0.7500,0,1)'" in fc

    # tx-zero-fade: effective duration = 2.0 / 0.5 = 4.0s => clip_end = 4.0s, static alpha without /0
    assert "alpha=0.600:" in fc
    assert "enable='between(t,0.000,4.000)'" in fc
    assert "/0.0000" not in fc

    # Helper safety for half-zero / negative fade edge cases
    assert _build_drawtext_alpha_expr(1.0, 0.0, 2.0, 0.0, 0.5) == "'1.000*clip((2.0000-t)/0.5000,0,1)'"
    assert _build_drawtext_alpha_expr(0.5, 0.0, 2.0, -1.0, 0.0) == "0.500"


def test_text_overlay_real_ffmpeg_execution_with_fade_align_and_speed(temp_video_file):
    """Execute FFmpeg end-to-end with drawtext font, scaling, text_align, fade alpha, and speed."""
    fd, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd)
    try:
        project = EditorProjectModel(
            id="p-e2e-text",
            mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
            tracks=[
                TimelineTrackModel(
                    id="t-vid",
                    type="video",
                    clips=[TimelineClipModel(id="c1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
                ),
                TimelineTrackModel(
                    id="t-txt",
                    type="text",
                    clips=[
                        TimelineClipModel(
                            id="tx1",
                            mediaAssetId="",
                            timelineStartTime=0.0,
                            sourceDuration=2.0,
                            playbackSpeed=2.0,
                            opacity=0.85,
                            fadeInSeconds=0.25,
                            fadeOutSeconds=0.25,
                            textConfig=TextOverlayModel(
                                text="Line One\nLine Two",
                                fontFamily="Courier",
                                fontSize=24.0,
                                alignment="right",
                                xPos=0.8,
                                yPos=0.2,
                            ),
                        )
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=640, resolutionHeight=360, fps=24),
        )
        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        cmd, duration, temp_files = build_ffmpeg_command(req, tempfile.gettempdir())
        assert duration == pytest.approx(1.0)
        try:
            proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
            assert proc.returncode == 0, f"FFmpeg failed: {proc.stderr}"
            assert os.path.exists(out_path) and os.path.getsize(out_path) > 0
        finally:
            for tf in temp_files:
                _safe_remove(tf)
    finally:
        _safe_remove(out_path)


# ==============================================================================
# Milestone 3B-2: Secondary Video Track Audio Parity Regression Tests
# ==============================================================================


def _probe_max_volume_db(media_path: str) -> float:
    """Returns max_volume (dB) measured across the exported audio stream via FFmpeg volumedetect."""
    import re
    res = subprocess.run(
        ["ffmpeg", "-i", media_path, "-af", "volumedetect", "-f", "null", "-"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert res.returncode == 0, f"volumedetect failed: {res.stderr}"
    match = re.search(r"max_volume:\s*(-?\d+(?:\.\d+)?)\s*dB", res.stderr)
    assert match is not None, f"Could not parse max_volume from stderr:\n{res.stderr}"
    return float(match.group(1))


def test_secondary_video_track_audio_excluded_while_primary_preserved_and_video_rendered(
    temp_video_file,
    temp_silent_video_file,
):
    """Primary visible video track keeps embedded audio; visible unmuted secondary video tracks render video-only."""
    project = EditorProjectModel(
        id="p-sec-vid-audio",
        mediaAssets=[
            MediaAssetModel(id="v-fg", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="v-bg", path=temp_video_file, type="video", durationSeconds=1.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t-fg",
                type="video",
                clips=[
                    TimelineClipModel(
                        id="c-fg",
                        mediaAssetId="v-fg",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        volume=0.8,
                        scale=0.5,
                    )
                ],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                isMuted=False,
                isHidden=False,
                clips=[
                    TimelineClipModel(
                        id="c-bg",
                        mediaAssetId="v-bg",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        isMuted=False,
                        volume=1.0,
                    )
                ],
            ),
        ],
    )

    fc, _ = _build_filter_complex(project)

    # Both video tracks still composite onto canvas (bg first, then fg)
    assert "[canvas_base][v_prep_0]overlay=" in fc
    assert "[canvas_v_0][v_prep_1]overlay=" in fc

    # Only primary track's embedded audio enters amix (amix inputs=1, not 2; only fg volume=0.800)
    assert "amix=inputs=1:" in fc
    assert "volume=0.800" in fc
    assert "[a_clip_1]" not in fc

    # If primary video track uses silent video and secondary has audio, export uses anullsrc silence
    silent_fg_project = EditorProjectModel(
        id="p-silent-fg-loud-bg",
        mediaAssets=[
            MediaAssetModel(id="v-fg-silent", path=temp_silent_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="v-bg-loud", path=temp_video_file, type="video", durationSeconds=1.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t-fg",
                type="video",
                clips=[TimelineClipModel(id="c-fg", mediaAssetId="v-fg-silent", timelineStartTime=0.0, sourceDuration=1.0)],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                clips=[TimelineClipModel(id="c-bg", mediaAssetId="v-bg-loud", timelineStartTime=0.0, sourceDuration=1.0, volume=1.0)],
            ),
        ],
    )
    fc_silent, _ = _build_filter_complex(silent_fg_project)
    assert "amix=" not in fc_silent
    assert "anullsrc=" in fc_silent


def test_hidden_primary_promotes_next_visible_video_track_and_excludes_hidden_and_lower(
    temp_video_file,
    temp_audio_file,
):
    """Hidden top track is excluded; next visible track becomes primary for audio; muted tracks/clips stay excluded."""
    project = EditorProjectModel(
        id="p-hidden-promotion",
        mediaAssets=[
            MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a1", path=temp_audio_file, type="audio", durationSeconds=2.0),
        ],
        tracks=[
            # Track 0 hidden: must produce neither video nor audio
            TimelineTrackModel(
                id="t-hidden",
                type="video",
                isHidden=True,
                clips=[TimelineClipModel(id="c-hid", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.25)],
            ),
            # Track 1 is the first visible video track => primary (volume 0.65 preserved, muted clip excluded)
            TimelineTrackModel(
                id="t-vis-primary",
                type="video",
                clips=[
                    TimelineClipModel(id="c-vis1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=0.5, volume=0.65),
                    TimelineClipModel(id="c-vis1-muted", mediaAssetId="v1", timelineStartTime=0.5, sourceDuration=0.5, isMuted=True, volume=0.45),
                ],
            ),
            # Track 2 is secondary visible video => video renders, embedded audio excluded
            TimelineTrackModel(
                id="t-vis-secondary",
                type="video",
                clips=[TimelineClipModel(id="c-vis2", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.95)],
            ),
            # Dedicated audio track unmuted (volume 0.40) and one muted audio track (volume 0.55)
            TimelineTrackModel(
                id="t-aud-active",
                type="audio",
                clips=[TimelineClipModel(id="c-a1", mediaAssetId="a1", timelineStartTime=0.5, sourceDuration=1.0, volume=0.40)],
            ),
            TimelineTrackModel(
                id="t-aud-muted",
                type="audio",
                isMuted=True,
                clips=[TimelineClipModel(id="c-a-muted", mediaAssetId="a1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.55)],
            ),
        ],
    )

    fc, _ = _build_filter_complex(project)

    # Secondary & primary visible tracks render all 3 visible clips visuals (1 bg + 2 fg); hidden track skipped
    assert "[canvas_base][v_prep_0]overlay=" in fc
    assert "[canvas_v_0][v_prep_1]overlay=" in fc
    assert "[canvas_v_1][v_prep_2]overlay=" in fc
    assert "[v_prep_3]" not in fc

    # Audio mixes exactly 2 streams: c-a1 (audio track, volume=0.400, adelay=500) + c-vis1 (primary video track, volume=0.650)
    assert "amix=inputs=2:" in fc
    assert "volume=0.400" in fc
    assert "adelay=500|500" in fc
    assert "volume=0.650" in fc
    assert "volume=0.250" not in fc
    assert "volume=0.450" not in fc
    assert "volume=0.950" not in fc
    assert "volume=0.550" not in fc


def test_muted_primary_video_track_does_not_promote_secondary_video_audio(temp_video_file, temp_audio_file):
    """Muting the foreground video track mutes it without unmuting secondary video tracks, while preserving audio tracks."""
    project = EditorProjectModel(
        id="p-muted-fg",
        mediaAssets=[
            MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a1", path=temp_audio_file, type="audio", durationSeconds=2.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t-fg-muted",
                type="video",
                isMuted=True,
                clips=[TimelineClipModel(id="c-fg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.9)],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                isMuted=False,
                clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.7)],
            ),
            TimelineTrackModel(
                id="t-aud",
                type="audio",
                clips=[
                    TimelineClipModel(id="c-aud-1", mediaAssetId="a1", timelineStartTime=0.2, sourceDuration=0.8, volume=0.5),
                    TimelineClipModel(id="c-aud-2", mediaAssetId="a1", timelineStartTime=1.0, sourceDuration=0.5, playbackSpeed=2.0, volume=0.35),
                ],
            ),
        ],
    )

    fc, duration = _build_filter_complex(project)
    assert duration == pytest.approx(1.25)

    # Secondary video visuals still composite with primary video visuals
    assert "[canvas_base][v_prep_0]overlay=" in fc
    assert "[canvas_v_0][v_prep_1]overlay=" in fc

    # Only the two audio-track clips enter amix (c-fg and c-bg excluded)
    assert "amix=inputs=2:" in fc
    assert "volume=0.500" in fc
    assert "adelay=200|200" in fc
    assert "volume=0.350" in fc
    assert "adelay=1000|1000" in fc
    assert "atempo=2.0000" in fc
    assert "volume=0.900" not in fc
    assert "volume=0.700" not in fc


def test_real_ffmpeg_secondary_video_audio_exclusion_and_visual_composite(temp_silent_video_file, temp_video_file):
    """Real FFmpeg execution: silent foreground video over loud secondary video exports silent audio while keeping secondary visuals."""
    fd_green, green_loud_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_green)
    fd_out, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_out)
    fd_pip_out, pip_out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_pip_out)

    try:
        # Generate green 1s video with loud 0dB 880Hz audio for the secondary background track
        subprocess.run(
            [
                "ffmpeg", "-y",
                "-f", "lavfi", "-i", "color=c=green:s=320x240:d=1",
                "-f", "lavfi", "-i", "sine=f=880:d=1",
                "-c:v", "libx264", "-c:a", "aac",
                green_loud_path,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

        # Case A: Silent foreground PiP (left-offset small box) over loud green secondary background -> output audio is silent!
        proj_silent_fg = EditorProjectModel(
            id="p-real-silent-fg",
            mediaAssets=[
                MediaAssetModel(id="fg-silent", path=temp_silent_video_file, type="video", durationSeconds=1.0),
                MediaAssetModel(id="bg-loud", path=green_loud_path, type="video", durationSeconds=1.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="t-fg",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c-fg",
                            mediaAssetId="fg-silent",
                            timelineStartTime=0.0,
                            sourceDuration=1.0,
                            scale=0.3,
                            posX=-0.6,
                        )
                    ],
                ),
                TimelineTrackModel(
                    id="t-bg",
                    type="video",
                    clips=[
                        TimelineClipModel(
                            id="c-bg",
                            mediaAssetId="bg-loud",
                            timelineStartTime=0.0,
                            sourceDuration=1.0,
                            volume=1.0,
                        )
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
        )
        req_silent = TimelineRenderRequest(project=proj_silent_fg, output_path=out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd_silent, _, _ = build_ffmpeg_command(req_silent, tmpdir)
        res_silent = subprocess.run(cmd_silent, capture_output=True, text=True, timeout=30)
        assert res_silent.returncode == 0, f"FFmpeg failed: {res_silent.stderr}"
        assert has_audio_stream(out_path)
        assert abs(_probe_duration(out_path) - 1.0) < 0.2

        # Secondary video's loud 880Hz audio must NOT leak into the exported audio stream
        max_db_silent = _probe_max_volume_db(out_path)
        assert max_db_silent < -60.0, f"Expected silent audio from anullsrc, got max_volume={max_db_silent} dB"

        # Center pixel must be green (#008000 -> ~0,127,0) from secondary background track (fg PiP is shifted to posX=-0.6)
        r, g, b = _sample_center_rgb(out_path, 0.5)
        assert g > 100 and r < 40 and b < 40, f"Expected green secondary video at center, got {(r, g, b)}"

        # Case B: Foreground track with real audio (440Hz) + loud secondary video -> audio stream is audible
        proj_audio_fg = EditorProjectModel(
            id="p-real-audio-fg",
            mediaAssets=[
                MediaAssetModel(id="fg-audio", path=temp_video_file, type="video", durationSeconds=1.0),
                MediaAssetModel(id="bg-loud", path=green_loud_path, type="video", durationSeconds=1.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="t-fg",
                    type="video",
                    clips=[TimelineClipModel(id="c-fg", mediaAssetId="fg-audio", timelineStartTime=0.0, sourceDuration=1.0, volume=1.0)],
                ),
                TimelineTrackModel(
                    id="t-bg",
                    type="video",
                    clips=[TimelineClipModel(id="c-bg", mediaAssetId="bg-loud", timelineStartTime=0.0, sourceDuration=1.0, volume=1.0)],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
        )
        req_fg = TimelineRenderRequest(project=proj_audio_fg, output_path=pip_out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd_fg, _, _ = build_ffmpeg_command(req_fg, tmpdir)
        res_fg = subprocess.run(cmd_fg, capture_output=True, text=True, timeout=30)
        assert res_fg.returncode == 0, f"FFmpeg failed: {res_fg.stderr}"
        assert _probe_max_volume_db(pip_out_path) > -20.0
    finally:
        _safe_remove(green_loud_path)
        _safe_remove(out_path)
        _safe_remove(pip_out_path)


def _probe_segment_max_volume_db(media_path: str, start_s: float, end_s: float, bandpass_hz: Optional[int] = None) -> float:
    """Measures max_volume (dB) in [start_s, end_s] (optionally through a narrow bandpass filter)."""
    import re
    af_parts = [f"atrim=start={start_s:.3f}:end={end_s:.3f}", "asetpts=PTS-STARTPTS"]
    if bandpass_hz is not None:
        af_parts.append(f"bandpass=f={bandpass_hz}:t=q:w=15")
        af_parts.append(f"bandpass=f={bandpass_hz}:t=q:w=15")
    af_parts.append("volumedetect")
    res = subprocess.run(
        ["ffmpeg", "-i", media_path, "-af", ",".join(af_parts), "-f", "null", "-"],
        capture_output=True,
        text=True,
        timeout=30,
    )
    assert res.returncode == 0, f"Segment volumedetect failed: {res.stderr}"
    match = re.search(r"max_volume:\s*(-?\d+(?:\.\d+)?)\s*dB", res.stderr)
    assert match is not None, f"Could not parse segment max_volume from stderr:\n{res.stderr}"
    return float(match.group(1))


def test_dynamic_upper_video_gaps_allow_lower_video_audio(temp_video_file, temp_audio_file):
    """Upper video clips shadow lower video audio only on overlap intervals; lower audio plays in gaps alongside audio tracks."""
    # Single upper clip [0, 1) followed by gap over continuous lower video [0, 3)
    single_gap_project = EditorProjectModel(
        id="p-single-gap",
        mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=3.0)],
        tracks=[
            TimelineTrackModel(
                id="t-fg",
                type="video",
                clips=[TimelineClipModel(id="c-fg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.8)],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=3.0, volume=0.6)],
            ),
        ],
    )
    fc_single, _ = _build_filter_complex(single_gap_project)
    assert "amix=inputs=2:" in fc_single
    assert "volume=0.800" in fc_single
    assert "volume=0.600" in fc_single
    assert "volume=0:enable='gte(t,0.000)*lt(t,1.000)'" in fc_single

    # Two upper clips [0, 1) and [2.5, 4.0) separated by gap over lower video [0, 5) + dedicated audio track
    split_gap_project = EditorProjectModel(
        id="p-split-gaps",
        mediaAssets=[
            MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=5.0),
            MediaAssetModel(id="a1", path=temp_audio_file, type="audio", durationSeconds=5.0),
        ],
        tracks=[
            TimelineTrackModel(
                id="t-fg",
                type="video",
                clips=[
                    TimelineClipModel(id="c-fg1", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, volume=0.9),
                    TimelineClipModel(id="c-fg2", mediaAssetId="v1", timelineStartTime=2.5, sourceDuration=1.5, volume=0.75),
                ],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                clips=[
                    TimelineClipModel(
                        id="c-bg",
                        mediaAssetId="v1",
                        timelineStartTime=0.0,
                        sourceDuration=5.0,
                        volume=0.55,
                        fadeInSeconds=0.5,
                        fadeOutSeconds=0.5,
                    )
                ],
            ),
            TimelineTrackModel(
                id="t-aud",
                type="audio",
                clips=[TimelineClipModel(id="c-aud", mediaAssetId="a1", timelineStartTime=0.0, sourceDuration=5.0, volume=0.35)],
            ),
        ],
    )
    fc_split, _ = _build_filter_complex(split_gap_project)
    assert "amix=inputs=4:" in fc_split
    assert "volume=0.900" in fc_split
    assert "volume=0.750" in fc_split
    assert "volume=0.550" in fc_split
    assert "volume=0.350" in fc_split
    assert "volume=0:enable='gte(t,0.000)*lt(t,1.000)+gte(t,2.500)*lt(t,4.000)'" in fc_split
    # Dedicated audio track stream (last before amix) must NOT be shadowed by video intervals
    a_aud_chain = [seg for seg in fc_split.split(";") if "[a_clip_0]" in seg][0]
    assert "volume=0:enable=" not in a_aud_chain


def test_dynamic_image_overlays_and_mixed_track_pause_lower_video_audio(temp_video_file):
    """Upper image overlays suppress lower video audio while active, matching preview pause semantics."""
    img_path = _create_temp_image(".png", color="red")
    try:
        # 1. Full image overlay [0, 2) over lower video [0, 2) -> total video silence (anullsrc)
        full_img_project = EditorProjectModel(
            id="p-full-img-shadow",
            mediaAssets=[
                MediaAssetModel(id="img1", path=img_path, type="image", durationSeconds=0.0),
                MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=2.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="t-img",
                    type="video",
                    clips=[TimelineClipModel(id="c-img", mediaAssetId="img1", timelineStartTime=0.0, sourceDuration=2.0)],
                ),
                TimelineTrackModel(
                    id="t-bg",
                    type="video",
                    clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=2.0, volume=1.0)],
                ),
            ],
        )
        fc_full_img, _ = _build_filter_complex(full_img_project)
        assert "amix=" not in fc_full_img
        assert "anullsrc=" in fc_full_img

        # 2. Mixed upper track: image [0, 1) -> gap [1, 2) -> video [2, 3) over continuous lower video [0, 4)
        mixed_project = EditorProjectModel(
            id="p-mixed-fg",
            mediaAssets=[
                MediaAssetModel(id="img1", path=img_path, type="image", durationSeconds=0.0),
                MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=4.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="t-fg-mixed",
                    type="video",
                    clips=[
                        TimelineClipModel(id="c-img", mediaAssetId="img1", timelineStartTime=0.0, sourceDuration=1.0),
                        TimelineClipModel(id="c-vid", mediaAssetId="v1", timelineStartTime=2.0, sourceDuration=1.0, volume=0.85),
                    ],
                ),
                TimelineTrackModel(
                    id="t-bg",
                    type="video",
                    clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=4.0, volume=0.65)],
                ),
            ],
        )
        fc_mixed, _ = _build_filter_complex(mixed_project)
        assert "amix=inputs=2:" in fc_mixed
        assert "volume=0.850" in fc_mixed
        assert "volume=0.650" in fc_mixed
        assert "volume=0:enable='gte(t,0.000)*lt(t,1.000)+gte(t,2.000)*lt(t,3.000)'" in fc_mixed
    finally:
        _safe_remove(img_path)


def test_dynamic_muted_upper_clip_muted_upper_track_and_hidden_upper_track(temp_video_file):
    """Muted clips/tracks suppress lower video only during their clip windows while gaps fall through; hidden tracks are ignored."""
    # 1. Muted clip [0, 1) on unmuted upper track over lower [0, 2) -> silent on [0, 1), plays on [1, 2)
    muted_clip_proj = EditorProjectModel(
        id="p-muted-clip-gap",
        mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=2.0)],
        tracks=[
            TimelineTrackModel(
                id="t-fg",
                type="video",
                clips=[TimelineClipModel(id="c-fg-m", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0, isMuted=True, volume=0.9)],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=2.0, volume=0.7)],
            ),
        ],
    )
    fc_mc, _ = _build_filter_complex(muted_clip_proj)
    assert "amix=inputs=1:" in fc_mc
    assert "volume=0.700" in fc_mc
    assert "volume=0.900" not in fc_mc
    assert "volume=0:enable='gte(t,0.000)*lt(t,1.000)'" in fc_mc

    # 2. Muted upper track with clip [0.5, 1.5) over lower [0, 2.5) -> lower muted on [0.5, 1.5), plays on [0, 0.5) & [1.5, 2.5)
    muted_track_gap_proj = EditorProjectModel(
        id="p-muted-track-gap",
        mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=2.5)],
        tracks=[
            TimelineTrackModel(
                id="t-fg-muted",
                type="video",
                isMuted=True,
                clips=[TimelineClipModel(id="c-fg", mediaAssetId="v1", timelineStartTime=0.5, sourceDuration=1.0, volume=0.9)],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=2.5, volume=0.6)],
            ),
        ],
    )
    fc_mtg, _ = _build_filter_complex(muted_track_gap_proj)
    assert "amix=inputs=1:" in fc_mtg
    assert "volume=0.600" in fc_mtg
    assert "volume=0.900" not in fc_mtg
    assert "volume=0:enable='gte(t,0.500)*lt(t,1.500)'" in fc_mtg

    # 3. Hidden upper track [0, 2) over lower [0, 2) -> ignored visually and does not shadow lower audio
    hidden_proj = EditorProjectModel(
        id="p-hidden-fg",
        mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=2.0)],
        tracks=[
            TimelineTrackModel(
                id="t-fg-hidden",
                type="video",
                isHidden=True,
                clips=[TimelineClipModel(id="c-fg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=2.0, volume=0.9)],
            ),
            TimelineTrackModel(
                id="t-bg",
                type="video",
                clips=[TimelineClipModel(id="c-bg", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=2.0, volume=0.6)],
            ),
        ],
    )
    fc_hid, _ = _build_filter_complex(hidden_proj)
    assert "amix=inputs=1:" in fc_hid
    assert "volume=0.600" in fc_hid
    assert "volume=0.900" not in fc_hid
    assert "volume=0:enable=" not in fc_hid


def test_real_ffmpeg_dynamic_video_audio_transitions_across_gap_and_image_overlay():
    """End-to-end FFmpeg test verifying frequency-isolated audio transitions across upper video, gap fallthrough, and upper image pause."""
    fd_fg, fg_440_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_fg)
    fd_bg, bg_880_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_bg)
    fd_out, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_out)
    img_path = _create_temp_image(".png", color="blue")

    try:
        # Foreground clip (1.0s): blue video + 440Hz tone
        subprocess.run(
            [
                "ffmpeg", "-y",
                "-f", "lavfi", "-i", "color=c=blue:s=320x240:d=1",
                "-f", "lavfi", "-i", "sine=f=440:d=1",
                "-c:v", "libx264", "-c:a", "aac",
                fg_440_path,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        # Background continuous clip (3.0s): green video + 880Hz tone
        subprocess.run(
            [
                "ffmpeg", "-y",
                "-f", "lavfi", "-i", "color=c=green:s=320x240:d=3",
                "-f", "lavfi", "-i", "sine=f=880:d=3",
                "-c:v", "libx264", "-c:a", "aac",
                bg_880_path,
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

        # Timeline [0.0..3.0]:
        #   Upper track: 440Hz video [0.0..1.0], GAP [1.0..2.0], PNG image [2.0..3.0]
        #   Lower track: continuous 880Hz video [0.0..3.0]
        project = EditorProjectModel(
            id="p-real-dynamic-audio",
            mediaAssets=[
                MediaAssetModel(id="fg440", path=fg_440_path, type="video", durationSeconds=1.0),
                MediaAssetModel(id="img_ov", path=img_path, type="image", durationSeconds=0.0),
                MediaAssetModel(id="bg880", path=bg_880_path, type="video", durationSeconds=3.0),
            ],
            tracks=[
                TimelineTrackModel(
                    id="t-fg",
                    type="video",
                    clips=[
                        TimelineClipModel(id="c-fg-vid", mediaAssetId="fg440", timelineStartTime=0.0, sourceDuration=1.0, volume=1.0),
                        TimelineClipModel(id="c-fg-img", mediaAssetId="img_ov", timelineStartTime=2.0, sourceDuration=1.0),
                    ],
                ),
                TimelineTrackModel(
                    id="t-bg",
                    type="video",
                    clips=[
                        TimelineClipModel(id="c-bg-vid", mediaAssetId="bg880", timelineStartTime=0.0, sourceDuration=3.0, volume=1.0),
                    ],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
        )

        req = TimelineRenderRequest(project=project, output_path=out_path, overwrite=True)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, temp_files = build_ffmpeg_command(req, tmpdir)
        assert duration == pytest.approx(3.0)
        try:
            res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
            assert res.returncode == 0, f"FFmpeg failed: {res.stderr}"
            assert has_audio_stream(out_path)
            assert abs(_probe_duration(out_path) - 3.0) < 0.2

            # [0.15..0.85]: Upper 440Hz video active -> 440Hz audible, lower 880Hz suppressed
            assert _probe_segment_max_volume_db(out_path, 0.15, 0.85, bandpass_hz=440) > -25.0
            assert _probe_segment_max_volume_db(out_path, 0.15, 0.85, bandpass_hz=880) < -45.0

            # [1.15..1.85]: Upper track gap -> lower 880Hz resumes, 440Hz silent
            assert _probe_segment_max_volume_db(out_path, 1.15, 1.85, bandpass_hz=880) > -25.0
            assert _probe_segment_max_volume_db(out_path, 1.15, 1.85, bandpass_hz=440) < -45.0

            # [2.15..2.85]: Upper image overlay active -> both 440Hz and 880Hz suppressed (silence)
            assert _probe_segment_max_volume_db(out_path, 2.15, 2.85) < -50.0
        finally:
            for tf in temp_files:
                _safe_remove(tf)
    finally:
        _safe_remove(fg_440_path)
        _safe_remove(bg_880_path)
        _safe_remove(img_path)
        _safe_remove(out_path)


# ==============================================================================
# Milestone 3B-3: Hidden-Track Duration Consistency Regression Tests
# ==============================================================================


def test_all_hidden_projects_rejected_with_http_400(temp_video_file, temp_audio_file):
    """Projects whose tracks are all hidden fail validation and return HTTP 400 (while visible text/caption/empty behave cleanly)."""
    out_path = os.path.join(tempfile.gettempdir(), "out_all_hidden.mp4")

    # 1. All-hidden video project
    all_hidden_video = {
        "project": {
            "id": "p-hid-vid",
            "mediaAssets": [{"id": "v1", "path": temp_video_file, "type": "video", "durationSeconds": 1.0}],
            "tracks": [{
                "id": "tv1",
                "type": "video",
                "isHidden": True,
                "clips": [{"id": "cv1", "mediaAssetId": "v1", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
            }],
        },
        "output_path": out_path,
        "overwrite": True,
    }
    res_vid = client.post("/render-timeline", json=all_hidden_video)
    assert res_vid.status_code == 400
    assert "hidden" in res_vid.json()["detail"].lower()

    # 2. All-hidden audio project
    all_hidden_audio = {
        "project": {
            "id": "p-hid-aud",
            "mediaAssets": [{"id": "a1", "path": temp_audio_file, "type": "audio", "durationSeconds": 2.0}],
            "tracks": [{
                "id": "ta1",
                "type": "audio",
                "isHidden": True,
                "clips": [{"id": "ca1", "mediaAssetId": "a1", "timelineStartTime": 0.0, "sourceDuration": 2.0}],
            }],
        },
        "output_path": out_path,
        "overwrite": True,
    }
    res_aud = client.post("/render-timeline", json=all_hidden_audio)
    assert res_aud.status_code == 400
    assert "hidden" in res_aud.json()["detail"].lower()

    # 3. All-hidden text & caption projects
    all_hidden_text = {
        "project": {
            "id": "p-hid-txt",
            "tracks": [
                {
                    "id": "tt1",
                    "type": "text",
                    "isHidden": True,
                    "clips": [{
                        "id": "ct1",
                        "mediaAssetId": "",
                        "timelineStartTime": 0.0,
                        "sourceDuration": 2.0,
                        "textConfig": {"text": "Hidden Text"},
                    }],
                },
                {
                    "id": "tc1",
                    "type": "caption",
                    "isHidden": True,
                    "clips": [{
                        "id": "cc1",
                        "mediaAssetId": "",
                        "timelineStartTime": 0.0,
                        "sourceDuration": 2.0,
                        "captionConfig": {"text": "Hidden Caption", "startOffset": 0.0, "duration": 2.0},
                    }],
                },
            ],
        },
        "output_path": out_path,
        "overwrite": True,
    }
    res_txt = client.post("/render-timeline", json=all_hidden_text)
    assert res_txt.status_code == 400
    assert "hidden" in res_txt.json()["detail"].lower()

    # 4. Truly empty project retains original validation error
    empty_req = {
        "project": {"id": "p-empty", "tracks": []},
        "output_path": out_path,
        "overwrite": True,
    }
    res_empty = client.post("/render-timeline", json=empty_req)
    assert res_empty.status_code == 400
    assert "contains no timeline clips" in res_empty.json()["detail"].lower()


def test_visible_text_and_caption_clips_and_muted_visible_clips_export_cleanly():
    """Visible text/caption projects and muted visible clips retain valid export duration and validation."""
    out_path = os.path.join(tempfile.gettempdir(), "out_vis_txt_cap.mp4")

    text_only_proj = EditorProjectModel(
        id="p-vis-text-only",
        tracks=[
            TimelineTrackModel(
                id="t-txt",
                type="text",
                clips=[
                    TimelineClipModel(
                        id="ct",
                        mediaAssetId="",
                        timelineStartTime=0.5,
                        sourceDuration=2.0,
                        textConfig=TextOverlayModel(text="Visible Title"),
                    )
                ],
            ),
            TimelineTrackModel(
                id="t-cap-vis",
                type="caption",
                clips=[
                    TimelineClipModel(
                        id="cc",
                        mediaAssetId="",
                        timelineStartTime=0.0,
                        sourceDuration=1.5,
                        captionConfig=CaptionSegmentModel(text="Visible Cap", startOffset=0.0, duration=1.5),
                    )
                ],
            ),
        ],
    )
    req = TimelineRenderRequest(project=text_only_proj, output_path=out_path, overwrite=True)
    validate_project_and_output(req)
    fc, duration = _build_filter_complex(text_only_proj, out_path)
    assert duration == pytest.approx(2.5)
    assert "drawtext=" in fc
    assert "subtitles=" in fc


def test_hidden_long_video_audio_and_nonzero_offset_do_not_extend_export_duration(
    temp_video_file,
    temp_audio_file,
):
    """Hidden longer tracks (including nonzero start offsets) do not inflate exported duration; visible muted tracks still do."""
    fd_out, out_path = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_out)
    try:
        # Real FFmpeg verification: visible short 1.5s video + muted 1.5s clip vs hidden 4.0s video & audio with nonzero offsets
        fd_v15, v15_path = tempfile.mkstemp(suffix=".mp4")
        os.close(fd_v15)
        try:
            subprocess.run(
                [
                    "ffmpeg", "-y",
                    "-f", "lavfi", "-i", "color=c=blue:s=320x240:d=1.5",
                    "-f", "lavfi", "-i", "sine=f=440:d=1.5",
                    "-c:v", "libx264", "-c:a", "aac",
                    v15_path,
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

            proj = EditorProjectModel(
                id="p-hid-long-export",
                mediaAssets=[
                    MediaAssetModel(id="v15", path=v15_path, type="video", durationSeconds=1.5),
                    MediaAssetModel(id="v_hid", path=temp_video_file, type="video", durationSeconds=1.0),
                    MediaAssetModel(id="a_hid", path=temp_audio_file, type="audio", durationSeconds=2.0),
                ],
                tracks=[
                    # Visible video ends at 1.5s (one active 0..1.0 + visible muted clip 1.0..1.5)
                    TimelineTrackModel(
                        id="t-vid-vis",
                        type="video",
                        clips=[
                            TimelineClipModel(id="c-v1", mediaAssetId="v15", timelineStartTime=0.0, sourceDuration=1.0),
                            TimelineClipModel(id="c-v2-muted", mediaAssetId="v15", timelineStartTime=1.0, sourceDuration=0.5, isMuted=True),
                        ],
                    ),
                    # Hidden long video with nonzero start offset (ends at 12.0s)
                    TimelineTrackModel(
                        id="t-vid-hid",
                        type="video",
                        isHidden=True,
                        clips=[TimelineClipModel(id="c-vhid", mediaAssetId="v_hid", timelineStartTime=11.0, sourceDuration=1.0)],
                    ),
                    # Hidden long audio with nonzero start offset (ends at 15.0s)
                    TimelineTrackModel(
                        id="t-aud-hid",
                        type="audio",
                        isHidden=True,
                        clips=[TimelineClipModel(id="c-ahid", mediaAssetId="a_hid", timelineStartTime=13.0, sourceDuration=2.0)],
                    ),
                ],
                exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
            )
            req = TimelineRenderRequest(project=proj, output_path=out_path, overwrite=True)
            validate_project_and_output(req)
            with tempfile.TemporaryDirectory() as tmpdir:
                cmd, duration, temp_files = build_ffmpeg_command(req, tmpdir)

            assert duration == pytest.approx(1.5)
            fc = cmd[cmd.index("-filter_complex") + 1]
            assert "color=c=black:s=320x240:r=24:d=1.500[canvas_base]" in fc
            assert "apad=whole_dur=1.500" in fc
            assert cmd[cmd.index("-progress") - 2:cmd.index("-progress")] == ["-t", "1.500"]

            res = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
            assert res.returncode == 0, f"FFmpeg failed: {res.stderr}"
            rendered_dur = _probe_duration(out_path)
            assert abs(rendered_dur - 1.5) < 0.25, f"Expected ~1.5s visible duration, got {rendered_dur}s"
            for tf in temp_files:
                _safe_remove(tf)
        finally:
            _safe_remove(v15_path)
    finally:
        _safe_remove(out_path)


# ==============================================================================
# Phase 3B-4: Renderable Content Validation Regression Tests
# ==============================================================================


def test_renderable_validation_text_and_caption_empty_or_whitespace(temp_video_file):
    """Empty/whitespace text or caption alone fails with HTTP 400, but succeeds alongside renderable media."""
    out_path = os.path.join(tempfile.gettempdir(), "out_empty_txt_cap.mp4")

    for bad_text in ("", "   \n\t "):
        res_txt = client.post(
            "/render-timeline",
            json={
                "project": {
                    "id": "p-empty-txt",
                    "tracks": [{
                        "id": "tt",
                        "type": "text",
                        "clips": [{
                            "id": "ct",
                            "mediaAssetId": "",
                            "timelineStartTime": 0.0,
                            "sourceDuration": 1.0,
                            "textConfig": {"text": bad_text},
                        }],
                    }],
                },
                "output_path": out_path,
                "overwrite": True,
            },
        )
        assert res_txt.status_code == 400
        assert "renderable" in res_txt.json()["detail"].lower()

        res_cap = client.post(
            "/render-timeline",
            json={
                "project": {
                    "id": "p-empty-cap",
                    "tracks": [{
                        "id": "tc",
                        "type": "caption",
                        "clips": [{
                            "id": "cc",
                            "mediaAssetId": "",
                            "timelineStartTime": 0.0,
                            "sourceDuration": 1.0,
                            "captionConfig": {"text": bad_text, "startOffset": 0.0, "duration": 1.0},
                        }],
                    }],
                },
                "output_path": out_path,
                "overwrite": True,
            },
        )
        assert res_cap.status_code == 400
        assert "renderable" in res_cap.json()["detail"].lower()

    # Valid video combined with empty text & caption overlays remains exportable and renders cleanly
    fd_out, mixed_out = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_out)
    try:
        mixed_proj = EditorProjectModel(
            id="p-vid-plus-empty-txt",
            mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
            tracks=[
                TimelineTrackModel(
                    id="tv",
                    type="video",
                    clips=[TimelineClipModel(id="cv", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
                ),
                TimelineTrackModel(
                    id="tt",
                    type="text",
                    clips=[TimelineClipModel(id="ct", mediaAssetId="", timelineStartTime=0.0, sourceDuration=1.0, textConfig=TextOverlayModel(text="   "))],
                ),
                TimelineTrackModel(
                    id="tc",
                    type="caption",
                    clips=[TimelineClipModel(id="cc", mediaAssetId="", timelineStartTime=0.0, sourceDuration=1.0, captionConfig=CaptionSegmentModel(text=""))],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
        )
        req = TimelineRenderRequest(project=mixed_proj, output_path=mixed_out, overwrite=True)
        validate_project_and_output(req)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, temp_files = build_ffmpeg_command(req, tmpdir)
        assert duration == pytest.approx(1.0)
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        assert proc.returncode == 0, f"FFmpeg failed: {proc.stderr}"
        assert os.path.exists(mixed_out) and os.path.getsize(mixed_out) > 0
        for tf in temp_files:
            _safe_remove(tf)
    finally:
        _safe_remove(mixed_out)


def test_renderable_validation_missing_empty_or_whitespace_media_asset_ids(temp_audio_file):
    """Visible video or audio clips with empty or whitespace mediaAssetId are rejected with HTTP 400."""
    out_path = os.path.join(tempfile.gettempdir(), "out_empty_id.mp4")

    for bad_id in ("", "   "):
        res_vid = client.post(
            "/render-timeline",
            json={
                "project": {
                    "id": "p-empty-vid-id",
                    "mediaAssets": [],
                    "tracks": [{
                        "id": "tv",
                        "type": "video",
                        "clips": [{"id": "cv", "mediaAssetId": bad_id, "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                    }],
                },
                "output_path": out_path,
                "overwrite": True,
            },
        )
        assert res_vid.status_code == 400
        assert "mediaassetid" in res_vid.json()["detail"].lower()

        res_aud = client.post(
            "/render-timeline",
            json={
                "project": {
                    "id": "p-empty-aud-id",
                    "mediaAssets": [{"id": "a1", "path": temp_audio_file, "type": "audio", "durationSeconds": 2.0}],
                    "tracks": [{
                        "id": "ta",
                        "type": "audio",
                        "clips": [{"id": "ca", "mediaAssetId": bad_id, "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                    }],
                },
                "output_path": out_path,
                "overwrite": True,
            },
        )
        assert res_aud.status_code == 400
        assert "mediaassetid" in res_aud.json()["detail"].lower()


def test_renderable_validation_audio_only_projects_and_muted_or_silent_rejection(
    temp_video_file,
    temp_silent_video_file,
    temp_audio_file,
):
    """Muted, zero-volume, or non-audio sole audio projects return HTTP 400; valid audio-only and muted visible video export cleanly."""
    out_path = os.path.join(tempfile.gettempdir(), "out_audio_only.mp4")

    # 1. Muted audio track as sole visible content -> HTTP 400
    res_muted_track = client.post(
        "/render-timeline",
        json={
            "project": {
                "id": "p-muted-aud-track",
                "mediaAssets": [{"id": "a1", "path": temp_audio_file, "type": "audio", "durationSeconds": 2.0}],
                "tracks": [{
                    "id": "ta",
                    "type": "audio",
                    "isMuted": True,
                    "clips": [{"id": "ca", "mediaAssetId": "a1", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                }],
            },
            "output_path": out_path,
            "overwrite": True,
        },
    )
    assert res_muted_track.status_code == 400
    assert "renderable" in res_muted_track.json()["detail"].lower()

    # 2. Zero-volume audio track as sole visible content -> HTTP 400
    res_vol0_track = client.post(
        "/render-timeline",
        json={
            "project": {
                "id": "p-vol0-aud-track",
                "mediaAssets": [{"id": "a1", "path": temp_audio_file, "type": "audio", "durationSeconds": 2.0}],
                "tracks": [{
                    "id": "ta",
                    "type": "audio",
                    "volume": 0.0,
                    "clips": [{"id": "ca", "mediaAssetId": "a1", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                }],
            },
            "output_path": out_path,
            "overwrite": True,
        },
    )
    assert res_vol0_track.status_code == 400
    assert "renderable" in res_vol0_track.json()["detail"].lower()

    # 3. Zero-volume audio clip as sole visible content -> HTTP 400
    res_vol0_clip = client.post(
        "/render-timeline",
        json={
            "project": {
                "id": "p-vol0-aud-clip",
                "mediaAssets": [{"id": "a1", "path": temp_audio_file, "type": "audio", "durationSeconds": 2.0}],
                "tracks": [{
                    "id": "ta",
                    "type": "audio",
                    "clips": [{"id": "ca", "mediaAssetId": "a1", "timelineStartTime": 0.0, "sourceDuration": 1.0, "volume": 0.0}],
                }],
            },
            "output_path": out_path,
            "overwrite": True,
        },
    )
    assert res_vol0_clip.status_code == 400
    assert "renderable" in res_vol0_clip.json()["detail"].lower()

    # 4. Audio track referencing silent video (no audio stream) as sole visible content -> HTTP 400
    res_silent_aud = client.post(
        "/render-timeline",
        json={
            "project": {
                "id": "p-silent-vid-on-aud",
                "mediaAssets": [{"id": "vs", "path": temp_silent_video_file, "type": "video", "durationSeconds": 1.0}],
                "tracks": [{
                    "id": "ta",
                    "type": "audio",
                    "clips": [{"id": "ca", "mediaAssetId": "vs", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                }],
            },
            "output_path": out_path,
            "overwrite": True,
        },
    )
    assert res_silent_aud.status_code == 400
    assert "renderable" in res_silent_aud.json()["detail"].lower()

    # 5. Valid audible audio-only project (with hidden video track) executes real FFmpeg and preserves audible audio
    fd_aud_out, aud_out = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_aud_out)
    try:
        aud_only_proj = EditorProjectModel(
            id="p-valid-audio-only",
            mediaAssets=[
                MediaAssetModel(id="a1", path=temp_audio_file, type="audio", durationSeconds=2.0),
                MediaAssetModel(id="v_hid", path="/nonexistent/hidden.mp4", type="video", isMissing=True),
            ],
            tracks=[
                TimelineTrackModel(
                    id="tv-hid",
                    type="video",
                    isHidden=True,
                    clips=[TimelineClipModel(id="ch", mediaAssetId="v_hid", timelineStartTime=0.0, sourceDuration=5.0)],
                ),
                TimelineTrackModel(
                    id="ta",
                    type="audio",
                    clips=[TimelineClipModel(id="ca", mediaAssetId="a1", timelineStartTime=0.0, sourceDuration=1.5, volume=0.9)],
                ),
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
        )
        req_aud = TimelineRenderRequest(project=aud_only_proj, output_path=aud_out, overwrite=True)
        validate_project_and_output(req_aud)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd, duration, temp_files = build_ffmpeg_command(req_aud, tmpdir)
        assert duration == pytest.approx(1.5)
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        assert proc.returncode == 0, f"FFmpeg failed: {proc.stderr}"
        assert has_audio_stream(aud_out)
        assert abs(_probe_duration(aud_out) - 1.5) < 0.25
        assert _probe_max_volume_db(aud_out) > -20.0
        for tf in temp_files:
            _safe_remove(tf)
    finally:
        _safe_remove(aud_out)

    # 6. Muted visible video still renders its video frames even without audio
    fd_mut_out, mut_out = tempfile.mkstemp(suffix=".mp4")
    os.close(fd_mut_out)
    try:
        muted_vid_proj = EditorProjectModel(
            id="p-muted-visible-vid",
            mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
            tracks=[
                TimelineTrackModel(
                    id="tv",
                    type="video",
                    isMuted=True,
                    clips=[TimelineClipModel(id="cv", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
                )
            ],
            exportSettings=ExportSettingsModel(resolutionWidth=320, resolutionHeight=240, fps=24),
        )
        req_mut = TimelineRenderRequest(project=muted_vid_proj, output_path=mut_out, overwrite=True)
        validate_project_and_output(req_mut)
        with tempfile.TemporaryDirectory() as tmpdir:
            cmd_mut, _, temp_files = build_ffmpeg_command(req_mut, tmpdir)
        proc_mut = subprocess.run(cmd_mut, capture_output=True, text=True, timeout=30)
        assert proc_mut.returncode == 0, f"FFmpeg failed: {proc_mut.stderr}"
        assert _probe_max_volume_db(mut_out) < -60.0
        r, g, b = _sample_center_rgb(mut_out, 0.5)
        assert b > 150 and r < 40 and g < 40
        for tf in temp_files:
            _safe_remove(tf)
    finally:
        _safe_remove(mut_out)


def test_renderable_validation_track_asset_compatibility(temp_audio_file, temp_video_file):
    """Incompatible visible track/asset pairs return HTTP 400, while valid video/image/audio assignments pass."""
    out_path = os.path.join(tempfile.gettempdir(), "out_compat.mp4")
    img_path = _create_temp_image(".png", color="red")
    try:
        # 1. Audio asset on visible video track -> HTTP 400
        res_aud_on_vid = client.post(
            "/render-timeline",
            json={
                "project": {
                    "id": "p-aud-on-vid",
                    "mediaAssets": [{"id": "a1", "path": temp_audio_file, "type": "audio", "durationSeconds": 2.0}],
                    "tracks": [{
                        "id": "tv",
                        "type": "video",
                        "clips": [{"id": "cv", "mediaAssetId": "a1", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                    }],
                },
                "output_path": out_path,
                "overwrite": True,
            },
        )
        assert res_aud_on_vid.status_code == 400
        assert "audio asset" in res_aud_on_vid.json()["detail"].lower()

        # 2. Image asset on visible audio track -> HTTP 400
        res_img_on_aud = client.post(
            "/render-timeline",
            json={
                "project": {
                    "id": "p-img-on-aud",
                    "mediaAssets": [{"id": "i1", "path": img_path, "type": "image", "durationSeconds": 0.0}],
                    "tracks": [{
                        "id": "ta",
                        "type": "audio",
                        "clips": [{"id": "ca", "mediaAssetId": "i1", "timelineStartTime": 0.0, "sourceDuration": 1.0}],
                    }],
                },
                "output_path": out_path,
                "overwrite": True,
            },
        )
        assert res_img_on_aud.status_code == 400
        assert "image asset" in res_img_on_aud.json()["detail"].lower()

        # 3. Valid assignments: image on video, video on audio, audio on audio
        valid_proj = EditorProjectModel(
            id="p-valid-compat",
            mediaAssets=[
                MediaAssetModel(id="i1", path=img_path, type="image", durationSeconds=0.0),
                MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0),
                MediaAssetModel(id="a1", path=temp_audio_file, type="audio", durationSeconds=2.0),
            ],
            tracks=[
                TimelineTrackModel(id="tv", type="video", clips=[TimelineClipModel(id="ci", mediaAssetId="i1", timelineStartTime=0.0, sourceDuration=1.0)]),
                TimelineTrackModel(id="ta1", type="audio", clips=[TimelineClipModel(id="cv_aud", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)]),
                TimelineTrackModel(id="ta2", type="audio", clips=[TimelineClipModel(id="ca", mediaAssetId="a1", timelineStartTime=0.0, sourceDuration=1.0)]),
            ],
        )
        validate_project_and_output(TimelineRenderRequest(project=valid_proj, output_path=out_path, overwrite=True))
    finally:
        _safe_remove(img_path)


def test_validation_rejects_non_finite_numeric_fields(temp_video_file):
    """NaN, +inf, and -inf numeric values across tracks, clips, text, and captions raise ValueError."""
    out_path = os.path.join(tempfile.gettempdir(), "out_nonfinite.mp4")

    def _base_proj() -> EditorProjectModel:
        return EditorProjectModel(
            id="p-finite",
            mediaAssets=[MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0)],
            tracks=[
                TimelineTrackModel(
                    id="tv",
                    type="video",
                    clips=[TimelineClipModel(id="cv", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)],
                ),
                TimelineTrackModel(
                    id="tt",
                    type="text",
                    clips=[TimelineClipModel(id="ct", mediaAssetId="", timelineStartTime=0.0, sourceDuration=1.0, textConfig=TextOverlayModel(text="Hi"))],
                ),
                TimelineTrackModel(
                    id="tc",
                    type="caption",
                    clips=[TimelineClipModel(id="cc", mediaAssetId="", timelineStartTime=0.0, sourceDuration=1.0, captionConfig=CaptionSegmentModel(text="Cap"))],
                ),
            ],
        )

    for bad_val in (float("nan"), float("inf"), float("-inf")):
        for attr in (
            "timelineStartTime",
            "sourceDuration",
            "sourceStartTime",
            "playbackSpeed",
            "volume",
            "fadeInSeconds",
            "fadeOutSeconds",
            "scale",
            "opacity",
            "posX",
            "posY",
            "rotation",
        ):
            proj = _base_proj()
            setattr(proj.tracks[0].clips[0], attr, bad_val)
            with pytest.raises(ValueError, match="finite"):
                validate_project_and_output(TimelineRenderRequest(project=proj, output_path=out_path, overwrite=True))

        # Track volume
        proj_tv = _base_proj()
        proj_tv.tracks[0].volume = bad_val
        with pytest.raises(ValueError, match="finite"):
            validate_project_and_output(TimelineRenderRequest(project=proj_tv, output_path=out_path, overwrite=True))

        # Text numeric fields
        for text_attr in ("fontSize", "xPos", "yPos"):
            proj_t = _base_proj()
            setattr(proj_t.tracks[1].clips[0].textConfig, text_attr, bad_val)
            with pytest.raises(ValueError, match="finite"):
                validate_project_and_output(TimelineRenderRequest(project=proj_t, output_path=out_path, overwrite=True))

        # Caption numeric fields
        for cap_attr in ("startOffset", "duration"):
            proj_c = _base_proj()
            setattr(proj_c.tracks[2].clips[0].captionConfig, cap_attr, bad_val)
            with pytest.raises(ValueError, match="finite"):
                validate_project_and_output(TimelineRenderRequest(project=proj_c, output_path=out_path, overwrite=True))

    # Zero-volume visible audio track skips probing/decoding in build_ffmpeg_command too
    proj_zero_vol_aud = EditorProjectModel(
        id="p-zvol-ok",
        mediaAssets=[
            MediaAssetModel(id="v1", path=temp_video_file, type="video", durationSeconds=1.0),
            MediaAssetModel(id="a_missing", path="/nonexistent/ignored_vol0.mp3", type="audio"),
        ],
        tracks=[
            TimelineTrackModel(id="tv", type="video", clips=[TimelineClipModel(id="cv", mediaAssetId="v1", timelineStartTime=0.0, sourceDuration=1.0)]),
            TimelineTrackModel(id="ta", type="audio", volume=0.0, clips=[TimelineClipModel(id="ca", mediaAssetId="a_missing", timelineStartTime=0.0, sourceDuration=1.0)]),
        ],
    )
    validate_project_and_output(TimelineRenderRequest(project=proj_zero_vol_aud, output_path=out_path, overwrite=True))
    with mock.patch("timeline_renderer.has_audio_stream", return_value=True) as mock_probe:
        fc, _ = _build_filter_complex(proj_zero_vol_aud, out_path)
    probed = [c.args[0] for c in mock_probe.call_args_list]
    assert "/nonexistent/ignored_vol0.mp3" not in probed
    assert "amix=inputs=1:" in fc


# --- Security Regression Tests (SEC-01 & SEC-10) ---


def test_sec01_text_overlay_color_hex_validation_and_normalization(temp_video_file, tmp_path):
    """SEC-01: Accepts valid 6/8-digit hex colors and rejects injection or malformed colors."""
    from pydantic import ValidationError
    from timeline_renderer import normalize_drawtext_color

    out_path = str(tmp_path / "color_ok.mp4")

    # Valid 6-digit and 8-digit hex colors (case-insensitive, # or 0x prefix)
    for raw_color, expected_ffmpeg in [
        ("#FFFFFF", "0xFFFFFF"),
        ("#1a2b3c", "0x1A2B3C"),
        ("0x00ff88", "0x00FF88"),
        ("#FF00AA80", "0xFF00AA80"),
        ("0x11223344", "0x11223344"),
    ]:
        assert normalize_drawtext_color(raw_color) == expected_ffmpeg
        proj = EditorProjectModel(
            id="p-col-ok",
            tracks=[
                TimelineTrackModel(
                    id="tt",
                    type="text",
                    clips=[
                        TimelineClipModel(
                            id="ct",
                            timelineStartTime=0.0,
                            sourceDuration=1.0,
                            textConfig=TextOverlayModel(text="Hi", colorHex=raw_color),
                        )
                    ],
                )
            ],
        )
        req = TimelineRenderRequest(project=proj, output_path=out_path, overwrite=True)
        validate_project_and_output(req)
        fc, _ = _build_filter_complex(proj, out_path)
        assert f"fontcolor={expected_ffmpeg}:" in fc

    # Invalid, missing, or filtergraph-injection color values must be rejected at model,
    # validate_project_and_output, and build_ffmpeg_command boundaries.
    malicious_colors = [
        None,
        "",
        "   ",
        "white",
        "#FFF",
        "#GGGGGG",
        "#12345",
        "#1234567",
        "#FFFFFF:box=1",
        "#FFFFFF;movie=/etc/passwd[x]",
        "#FFFFFF,drawbox=0",
        "#FFFFFF'bad'",
        '#FFFFFF"bad"',
        "#FFFFFF:fontcolor=red",
    ]
    for bad_color in malicious_colors:
        with pytest.raises((ValidationError, ValueError)):
            TextOverlayModel(text="Hi", colorHex=bad_color)

        bad_overlay = TextOverlayModel.model_construct(
            text="Hi",
            fontFamily="Arial",
            fontSize=24.0,
            colorHex=bad_color,
            xPos=0.5,
            yPos=0.5,
            alignment="center",
        )
        bad_proj = EditorProjectModel(
            id="p-col-bad",
            tracks=[
                TimelineTrackModel(
                    id="tt",
                    type="text",
                    clips=[
                        TimelineClipModel(
                            id="ct",
                            timelineStartTime=0.0,
                            sourceDuration=1.0,
                            textConfig=bad_overlay,
                        )
                    ],
                )
            ],
        )
        with pytest.raises(ValueError):
            validate_project_and_output(
                TimelineRenderRequest(project=bad_proj, output_path=out_path, overwrite=True)
            )
        with pytest.raises(ValueError):
            build_ffmpeg_command(
                TimelineRenderRequest(project=bad_proj, output_path=out_path, overwrite=True),
                str(tmp_path),
            )


def test_sec10_subtitle_path_escaping_handles_apostrophe_and_special_chars(tmp_path):
    """SEC-10: Escapes Windows colons and apostrophes safely in subtitles filter paths."""
    from timeline_renderer import _escape_subtitles_filter_path
    import shutil as _shutil

    special_dir = tmp_path / "O'Brien [clips];a,b"
    special_dir.mkdir(parents=True)
    proj = EditorProjectModel(
        id="p-sub-esc",
        tracks=[
            TimelineTrackModel(
                id="tc",
                type="caption",
                clips=[
                    TimelineClipModel(
                        id="cc",
                        timelineStartTime=0.0,
                        sourceDuration=1.0,
                        captionConfig=CaptionSegmentModel(text="Hello world"),
                    )
                ],
            )
        ],
    )
    out_path = str(tmp_path / "sub_out.mp4")
    req = TimelineRenderRequest(project=proj, output_path=out_path, overwrite=True)
    cmd, _, temp_files = build_ffmpeg_command(req, str(special_dir))
    assert len(temp_files) == 1
    fc = cmd[cmd.index("-filter_complex") + 1]
    assert "O\\'\\''Brien [clips];a,b" in fc
    assert _escape_subtitles_filter_path(r"C:\Users\O'Brien\cap.srt") == r"C\:/Users/O\'\''Brien/cap.srt"

    if _shutil.which("ffmpeg"):
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=30)
        assert proc.returncode == 0, f"FFmpeg subtitle render failed: {proc.stderr[-400:]}"
        assert os.path.isfile(out_path) and os.path.getsize(out_path) > 0


def test_sec10_render_job_timeout_watchdog_kills_hung_process(tmp_path):
    """SEC-10: RenderJobManager kills a hung FFmpeg process when render timeout expires."""
    import sys as _sys
    import time as _time

    mgr = RenderJobManager()
    out_path = str(tmp_path / "hung_out.mp4")
    job = mgr.create_job(output_path=out_path, total_duration=5.0, temp_files=[])

    # Spawn a silent process that blocks until killed
    hung_proc = subprocess.Popen(
        [_sys.executable, "-c", "import time; time.sleep(10)"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )

    try:
        with mock.patch.dict(os.environ, {"CLIP_EDITOR_RENDER_TIMEOUT_SECONDS": "0.25"}), \
             mock.patch("timeline_renderer.subprocess.Popen", return_value=hung_proc):
            mgr.start_render_job(job, ["fake_ffmpeg"])
            deadline = _time.monotonic() + 5.0
            while _time.monotonic() < deadline and job.status not in ("failed", "completed", "cancelled"):
                _time.sleep(0.05)

        assert job.status == "failed"
        assert "timed out" in (job.error or "").lower()
        assert hung_proc.poll() is not None
    finally:
        if hung_proc.poll() is None:
            hung_proc.kill()
            hung_proc.wait(timeout=2)
        with mgr._lock:
            mgr.jobs.pop(job.job_id, None)
