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
