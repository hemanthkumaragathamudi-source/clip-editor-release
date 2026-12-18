import os
import tempfile
import pytest
from unittest import mock
from fastapi.testclient import TestClient
from main import app

client = TestClient(app)

def test_read_health():
    import subprocess
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()

    def fake_which(name):
        return f"C:\\secret\\local\\bin\\{name}.exe"

    def fake_run(cmd, **kwargs):
        tool = "ffmpeg" if "ffmpeg" in cmd[0] else "ffprobe"
        return subprocess.CompletedProcess(
            args=cmd, returncode=0, stdout=f"{tool} version 7.0.1 Copyright\n", stderr=""
        )

    with mock.patch("shutil.which", side_effect=fake_which), \
         mock.patch("subprocess.run", side_effect=fake_run):
        response = client.get("/health")

    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "ok"
    assert data["service"] == "running"
    assert data["ready"] is True
    assert data["dependencies"]["ffmpeg"]["ready"] is True
    assert data["dependencies"]["ffprobe"]["ready"] is True
    clear_media_tool_readiness_cache()

def test_transcribe_missing_ffmpeg():
    with mock.patch('shutil.which', return_value=None):
        response = client.post("/transcribe", json={"file_path": "test.mp4"})
        assert response.status_code == 503
        assert "FFmpeg is not installed" in response.json()["detail"]

def test_transcribe_file_not_exist():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"):
        response = client.post("/transcribe", json={"file_path": "/path/to/nonexistent/file.mp4"})
        assert response.status_code == 400
        assert "File does not exist" in response.json()["detail"]

def test_transcribe_unsupported_format():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"):
        with tempfile.NamedTemporaryFile(suffix=".txt") as temp_file:
            response = client.post("/transcribe", json={"file_path": temp_file.name})
            assert response.status_code == 400
            assert "Unsupported file format" in response.json()["detail"]

def test_transcribe_missing_api_key():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"):
        with tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:
            response = client.post("/transcribe", json={"file_path": temp_file.name, "api_key": ""})
            assert response.status_code == 400
            assert "API key is required" in response.json()["detail"]

def test_transcribe_valid_file():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"), \
         mock.patch('main.extract_audio_chunks') as mock_extract:

        mock_extract.return_value = ["fake_chunk.mp3"]

        class FakeResponse:
            def __init__(self):
                self.status_code = 200
                self.text = ""
            def json(self):
                return {
                    "segments": [
                        {"start": 10.0, "end": 15.0, "text": "Hello world"}
                    ]
                }

        mock_client_instance = mock.MagicMock()
        mock_client_instance.post.return_value = FakeResponse()

        with mock.patch('main.httpx.Client') as MockClient:
            MockClient.return_value.__enter__.return_value = mock_client_instance

            with tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:
                # We need to create the fake audio chunk since we try to open it
                with open("fake_chunk.mp3", "w") as f:
                    f.write("fake audio data")

                try:
                    response = client.post("/transcribe", json={
                        "file_path": temp_file.name,
                        "api_key": "valid_key"
                    })

                    assert response.status_code == 200
                    data = response.json()
                    assert "segments" in data
                    assert len(data["segments"]) == 1
                    assert data["segments"][0]["text"] == "Hello world"

                finally:
                    if os.path.exists("fake_chunk.mp3"):
                        os.remove("fake_chunk.mp3")



@mock.patch.dict(os.environ, {}, clear=True)
def test_analyze_highlights_missing_api_key():
    response = client.post("/analyze-highlights", json={
        "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
    })
    assert response.status_code == 401
    assert response.json()["detail"] == "Gemini API key is required for analysis."

@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_empty_transcript():
    response = client.post("/analyze-highlights", json={
        "segments": [],
    })
    assert response.status_code == 400

@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_invalid_timestamps():
    response = client.post("/analyze-highlights", json={
        "segments": [{"start_time": 10.0, "end_time": 5.0, "text": "Test transcript"}], # start > end
    })
    assert response.status_code == 400
    assert "Invalid timestamps" in response.json()["detail"]


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_valid_contract():
    class FakeResponse:
        def __init__(self):
            import json
            self.text = json.dumps({
                "candidates": [
                    {
                        "suggested_title": "A Great Hook",
                        "start_time": 10.0,
                        "end_time": 20.0,
                        "estimated_duration_seconds": 10.0,
                        "opening_words": "Start here",
                        "closing_words": "End here",
                        "core_moment": "The middle part",
                        "why_it_could_work": "Because it's good",
                        "hook_assessment": "Strong hook",
                        "suggested_on_screen_hook": None,
                        "editing_notes": "Cut early",
                        "context_or_risk_notes": "None",
                        "overall_score": 9.5,
                        "score_rationale": "Perfect clip",
                        "score_breakdown": {
                            "hook_strength": 9.0,
                            "retention_potential": 9.0,
                            "emotional_impact_or_usefulness": 9.0,
                            "standalone_clarity": 9.0,
                            "shareability_or_discussion_potential": 9.0
                        }
                    }
                ]
            })

    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
        })

        assert response.status_code == 200
        data = response.json()
        assert len(data["candidates"]) == 1
        assert data["candidates"][0]["suggested_title"] == "A Great Hook"
        assert data["candidates"][0]["overall_score"] == 9.5


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_requested_count():
    class FakeResponse:
        def __init__(self):
            import json
            self.text = json.dumps({
                "candidates": [
                    {
                        "suggested_title": "T1", "start_time": 10.0, "end_time": 20.0,
                        "estimated_duration_seconds": 10.0, "opening_words": "A", "closing_words": "B",
                        "core_moment": "C", "why_it_could_work": "D", "hook_assessment": "E", "suggested_on_screen_hook": None,
                        "editing_notes": "F", "context_or_risk_notes": "G", "overall_score": 9.0, "score_rationale": "H",
                        "score_breakdown": {"hook_strength": 9,"retention_potential": 9,"emotional_impact_or_usefulness": 9,"standalone_clarity": 9,"shareability_or_discussion_potential": 9}
                    },
                    {
                        "suggested_title": "T2", "start_time": 30.0, "end_time": 40.0,
                        "estimated_duration_seconds": 10.0, "opening_words": "A", "closing_words": "B",
                        "core_moment": "C", "why_it_could_work": "D", "hook_assessment": "E", "suggested_on_screen_hook": None,
                        "editing_notes": "F", "context_or_risk_notes": "G", "overall_score": 8.0, "score_rationale": "H",
                        "score_breakdown": {"hook_strength": 8,"retention_potential": 8,"emotional_impact_or_usefulness": 8,"standalone_clarity": 8,"shareability_or_discussion_potential": 8}
                    },
                    {
                        "suggested_title": "T3", "start_time": 50.0, "end_time": 60.0,
                        "estimated_duration_seconds": 10.0, "opening_words": "A", "closing_words": "B",
                        "core_moment": "C", "why_it_could_work": "D", "hook_assessment": "E", "suggested_on_screen_hook": None,
                        "editing_notes": "F", "context_or_risk_notes": "G", "overall_score": 7.0, "score_rationale": "H",
                        "score_breakdown": {"hook_strength": 7,"retention_potential": 7,"emotional_impact_or_usefulness": 7,"standalone_clarity": 7,"shareability_or_discussion_potential": 7}
                    }
                ]
            })

    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 100.0, "text": "Test transcript"}],
            "requested_count": 2
        })

        assert response.status_code == 200
        data = response.json()
        assert len(data["candidates"]) == 2
        assert data["candidates"][0]["clip_id"] == "C01"
        assert data["candidates"][1]["clip_id"] == "C02"

        # Test out of bounds validation
        response_invalid = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "requested_count": 50
        })
        assert response_invalid.status_code == 422 # Pydantic validation error


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_exclusion_and_dedup():
    class FakeResponse:
        def __init__(self):
            import json
            self.text = json.dumps({
                "candidates": [
                    { # Should be kept
                        "suggested_title": "T1",
                        "start_time": 10.0,
                        "end_time": 20.0,
                        "estimated_duration_seconds": 10.0,
                        "opening_words": "A",
                        "closing_words": "B",
                        "core_moment": "C",
                        "why_it_could_work": "D",
                        "hook_assessment": "E",
                        "suggested_on_screen_hook": None,
                        "editing_notes": "F",
                        "context_or_risk_notes": "G",
                        "overall_score": 8.0,
                        "score_rationale": "H",
                        "score_breakdown": {"hook_strength": 8,"retention_potential": 8,"emotional_impact_or_usefulness": 8,"standalone_clarity": 8,"shareability_or_discussion_potential": 8}
                    },
                    { # Overlaps substantially with T1, should be deduplicated
                        "suggested_title": "T2",
                        "start_time": 12.0,
                        "end_time": 22.0,
                        "estimated_duration_seconds": 10.0,
                        "opening_words": "A",
                        "closing_words": "B",
                        "core_moment": "C",
                        "why_it_could_work": "D",
                        "hook_assessment": "E",
                        "suggested_on_screen_hook": None,
                        "editing_notes": "F",
                        "context_or_risk_notes": "G",
                        "overall_score": 7.0, # Lower score, so T1 is kept
                        "score_rationale": "H",
                        "score_breakdown": {"hook_strength": 8,"retention_potential": 8,"emotional_impact_or_usefulness": 8,"standalone_clarity": 8,"shareability_or_discussion_potential": 8}
                    }
                ]
            })

    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "exclude_clips": [{"id": "OLD1", "start_time": 0, "end_time": 5, "topic": "Old"}]
        })

        assert response.status_code == 200
        data = response.json()
        assert len(data["candidates"]) == 1
        assert data["candidates"][0]["suggested_title"] == "T1"


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_chunking():
    # Create a long transcript
    segments = []
    # 100 segments with 20 words each = 2000 words total. Should trigger chunking (1200 words).
    text_segment = "word " * 20
    for i in range(100):
        segments.append({
            "start_time": i * 1.0,
            "end_time": (i * 1.0) + 1.0,
            "text": text_segment.strip()
        })

    call_count = [0]
    class FakeResponse:
        @property
        def text(self):
            import json
            call_count[0] += 1
            return json.dumps({
                "candidates": [{
                    "suggested_title": f"Title {call_count[0]}",
                    "start_time": 10.0,
                    "end_time": 20.0,
                    "estimated_duration_seconds": 10.0,
                    "opening_words": "Start",
                    "closing_words": "End",
                    "core_moment": "Core",
                    "why_it_could_work": "Reason",
                    "hook_assessment": "Good",
                    "suggested_on_screen_hook": None,
                    "editing_notes": "Notes",
                    "context_or_risk_notes": "None",
                    "overall_score": 9.5,
                    "score_rationale": "Rationale",
                    "score_breakdown": {
                        "hook_strength": 9,"retention_potential": 9,"emotional_impact_or_usefulness": 9,"standalone_clarity": 9,"shareability_or_discussion_potential": 9
                    }
                }]
            })

    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post("/analyze-highlights", json={
            "segments": segments,
        })

        assert response.status_code == 200
        data = response.json()
        assert call_count[0] > 1 # Proves chunking occurred
        assert "globally consolidated" in data["notice"]


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_provider_failure():
    from google.genai.errors import APIError

    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value

        api_error = APIError(
            code=500, response_json={}, response=mock.Mock()
        )
        api_error.message = "Internal Server Error"

        mock_instance.models.generate_content.side_effect = api_error

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
        })

        assert response.status_code == 502
        assert response.json()["detail"] == (
            "Gemini analysis service is temporarily unavailable."
        )
        assert "Internal Server Error" not in response.json()["detail"]


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_unexpected_exception():
    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value

        mock_instance.models.generate_content.side_effect = Exception("Secret raw error message")

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
        })

        assert response.status_code == 502
        assert response.json()["detail"] == "Gemini analysis service is temporarily unavailable."
        assert "Secret raw error message" not in response.json()["detail"]


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_malformed_response():
    class FakeResponse:
        @property
        def text(self):
            return "This is not JSON"

    with mock.patch('main.genai.Client') as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
        })

        assert response.status_code == 200
        assert len(response.json()["candidates"]) == 0
        assert "response was malformed" in response.json()["notice"]
def test_transcribe_provider_failure():

    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"), \
         mock.patch('main.extract_audio_chunks') as mock_extract:

        mock_extract.return_value = ["fake_chunk.mp3"]

        class FakeResponse:
            def __init__(self):
                self.status_code = 500
                self.text = "Internal Server Error"
            def json(self):
                return {"error": {"message": "Internal Server Error"}}

        mock_client_instance = mock.MagicMock()
        mock_client_instance.post.return_value = FakeResponse()

        with mock.patch('main.httpx.Client') as MockClient:
            MockClient.return_value.__enter__.return_value = mock_client_instance

            with tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:
                with open("fake_chunk.mp3", "w") as f:
                    f.write("fake audio data")

                try:
                    response = client.post("/transcribe", json={
                        "file_path": temp_file.name,
                        "api_key": "valid_key"
                    })

                    assert response.status_code == 502
                    assert "Transcription API returned an error: Internal Server Error" in response.json()["detail"]

                finally:
                    if os.path.exists("fake_chunk.mp3"):
                        os.remove("fake_chunk.mp3")
def test_score_breakdown_accepts_valid_scores():
    from main import ScoreBreakdown

    scores = ScoreBreakdown(
        hook_strength=8.5,
        retention_potential=9.0,
        emotional_impact_or_usefulness=7.5,
        standalone_clarity=8.0,
        shareability_or_discussion_potential=9.5,
    )

    assert scores.hook_strength == 8.5


def test_score_breakdown_rejects_scores_above_10():
    from main import ScoreBreakdown
    from pydantic import ValidationError

    with pytest.raises(ValidationError):
        ScoreBreakdown(
            hook_strength=11,
            retention_potential=9,
            emotional_impact_or_usefulness=8,
            standalone_clarity=8,
            shareability_or_discussion_potential=9,
        )


def test_score_breakdown_rejects_scores_below_0():
    from main import ScoreBreakdown
    from pydantic import ValidationError

    with pytest.raises(ValidationError):
        ScoreBreakdown(
            hook_strength=-1,
            retention_potential=9,
            emotional_impact_or_usefulness=8,
            standalone_clarity=8,
            shareability_or_discussion_potential=9,
        )
@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_rejects_candidates_outside_source_chunk():
    import json

    def make_candidate(title, start, end, score):
        return {
            "suggested_title": title,
            "start_time": start,
            "end_time": end,
            "estimated_duration_seconds": 999,
            "opening_words": "Start",
            "closing_words": "End",
            "core_moment": "Core moment",
            "why_it_could_work": "Reason",
            "hook_assessment": "Good hook",
            "suggested_on_screen_hook": None,
            "editing_notes": "Editing notes",
            "context_or_risk_notes": "None",
            "overall_score": score,
            "score_rationale": "Strong moment",
            "score_breakdown": {
                "hook_strength": score,
                "retention_potential": score,
                "emotional_impact_or_usefulness": score,
                "standalone_clarity": score,
                "shareability_or_discussion_potential": score,
            },
        }

    class FakeResponse:
        @property
        def text(self):
            return json.dumps({
                "candidates": [
                    make_candidate("First chunk candidate", 10, 20, 9),
                    make_candidate("Second chunk candidate", 70, 80, 8),
                    make_candidate("Invalid candidate", 95, 110, 10),
                ]
            })

    segments = [
        {
            "start_time": float(i),
            "end_time": float(i + 1),
            "text": "word " * 20,
        }
        for i in range(100)
    ]

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={"segments": segments},
        )

    assert response.status_code == 200

    candidates = response.json()["candidates"]
    titles = {candidate["suggested_title"] for candidate in candidates}

    assert titles == {
        "First chunk candidate",
        "Second chunk candidate",
    }
    assert len(candidates) == 2
    for candidate in candidates:
        expected_duration = candidate["end_time"] - candidate["start_time"]
        assert candidate["estimated_duration_seconds"] == expected_duration
@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_replaces_all_lower_scoring_overlaps():
    import json

    def make_candidate(title, start, end, score):
        return {
            "suggested_title": title,
            "start_time": start,
            "end_time": end,
            "estimated_duration_seconds": end - start,
            "opening_words": "Start",
            "closing_words": "End",
            "core_moment": "Core",
            "why_it_could_work": "Reason",
            "hook_assessment": "Good",
            "suggested_on_screen_hook": None,
            "editing_notes": "Notes",
            "context_or_risk_notes": "None",
            "overall_score": score,
            "score_rationale": "Rationale",
            "score_breakdown": {
                "hook_strength": score,
                "retention_potential": score,
                "emotional_impact_or_usefulness": score,
                "standalone_clarity": score,
                "shareability_or_discussion_potential": score,
            },
        }

    class FakeResponse:
        def __init__(self, candidates):
            self.text = json.dumps({"candidates": candidates})

    segments = [
        {
            "start_time": float(i),
            "end_time": float(i + 1),
            "text": "word " * 20,
        }
        for i in range(100)
    ]

    first_chunk_response = FakeResponse([
        make_candidate("Candidate A", 53, 57, 7),
        make_candidate("Candidate B", 56, 60, 8),
    ])

    second_chunk_response = FakeResponse([
        make_candidate("Candidate C", 54, 59, 10),
    ])

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.side_effect = [
            first_chunk_response,
            second_chunk_response,
        ]

        response = client.post(
            "/analyze-highlights",
            json={"segments": segments},
        )

    assert response.status_code == 200

    candidates = response.json()["candidates"]

    assert len(candidates) == 1
    assert candidates[0]["suggested_title"] == "Candidate C"
    assert candidates[0]["overall_score"] == 10

def test_export_missing_ffmpeg():
    with mock.patch('shutil.which', return_value=None):
        response = client.post("/export-clips", json={
            "video_path": "test.mp4",
            "clips": []
        })
        assert response.status_code == 503
        assert "FFmpeg is not installed" in response.json()["detail"]

def test_export_missing_video():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"):
        response = client.post("/export-clips", json={
            "video_path": "/path/to/nonexistent/video.mp4",
            "clips": []
        })
        assert response.status_code == 400
        assert "File does not exist" in response.json()["detail"]

def test_export_invalid_timestamps():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"), \
         tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:

        response = client.post("/export-clips", json={
            "video_path": temp_file.name,
            "clips": [
                {"id": "C01", "title": "Test", "start_time": -1.0, "end_time": 5.0}, # Negative start
                {"id": "C02", "title": "Test", "start_time": 5.0, "end_time": 2.0}  # End < start
            ]
        })

        assert response.status_code == 200 # Returns 200 with result failures
        results = response.json()["results"]
        assert len(results) == 2
        for r in results:
            assert r["success"] is False
            assert "Invalid timestamps: start and end must be >= 0" in r["error"]

def test_export_non_finite_timestamps():
    import json

    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"), \
         tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:

        # TestClient uses json.dumps which by default rejects NaN if allow_nan is False.
        # But httpx client doesn't use allow_nan=True, it relies on stdlib.
        # We can bypass this by encoding json ourselves with allow_nan=True and sending as bytes.
        data = {
            "video_path": temp_file.name,
            "clips": [
                {"id": "C01", "title": "Test NaN", "start_time": float('nan'), "end_time": 5.0},
                {"id": "C02", "title": "Test Inf", "start_time": 0.0, "end_time": float('inf')},
                {"id": "C03", "title": "Test -Inf", "start_time": float('-inf'), "end_time": 5.0}
            ]
        }

        json_bytes = json.dumps(data, allow_nan=True).encode('utf-8')

        response = client.post("/export-clips", content=json_bytes, headers={"Content-Type": "application/json"})

        # FastAPI/Pydantic itself may reject NaN floats in standard parsing before our code runs
        # If it rejects them, it's a 422 Unprocessable Entity.
        # If it accepts them, our manual validation catches it.
        if response.status_code == 422:
            assert True
        else:
            assert response.status_code == 200
            results = response.json()["results"]
            assert len(results) == 3
            for r in results:
                assert r["success"] is False
                assert "must be finite numbers" in r["error"]

def test_export_success():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"), \
         mock.patch('subprocess.run') as mock_run, \
         tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:

        response = client.post("/export-clips", json={
            "video_path": temp_file.name,
            "clips": [
                {"id": "C01", "title": "Great Hook!", "start_time": 10.0, "end_time": 20.0}
            ]
        })

        assert response.status_code == 200
        results = response.json()["results"]
        assert len(results) == 1
        assert results[0]["success"] is True
        assert results[0]["id"] == "C01"
        assert "Great_Hook_C01" in results[0]["filename"]
        mock_run.assert_called_once()

def test_export_partial_failure():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"), \
         mock.patch('subprocess.run') as mock_run, \
         tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:

        import subprocess
        # First call fails, second succeeds
        mock_run.side_effect = [
            subprocess.CalledProcessError(1, "ffmpeg"),
            mock.DEFAULT # Succeeds normally
        ]

        response = client.post("/export-clips", json={
            "video_path": temp_file.name,
            "clips": [
                {"id": "C01", "title": "Failing", "start_time": 10.0, "end_time": 20.0},
                {"id": "C02", "title": "Succeeding", "start_time": 30.0, "end_time": 40.0}
            ]
        })

        assert response.status_code == 200
        results = response.json()["results"]
        assert len(results) == 2

        assert results[0]["id"] == "C01"
        assert results[0]["success"] is False

        assert results[1]["id"] == "C02"
        assert results[1]["success"] is True
@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"}, clear=True)
def test_analyze_highlights_uses_default_gemini_model():
    import json

    class FakeResponse:
        text = json.dumps({"candidates": []})

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                ]
            },
        )

        assert response.status_code == 200

        call_kwargs = mock_instance.models.generate_content.call_args.kwargs
        assert call_kwargs["model"] == "gemini-3.5-flash-lite"


@mock.patch.dict(
    os.environ,
    {"GEMINI_API_KEY": "valid_key", "GEMINI_MODEL": "custom-test-model"},
)
def test_analyze_highlights_respects_gemini_model_override():
    import json

    class FakeResponse:
        text = json.dumps({"candidates": []})

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                ]
            },
        )

        assert response.status_code == 200

        call_kwargs = mock_instance.models.generate_content.call_args.kwargs
        assert call_kwargs["model"] == "custom-test-model"
@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_rejects_excluded_overlap_but_keeps_new_clip():
    import json

    def make_candidate(title, start, end):
        return {
            "suggested_title": title,
            "start_time": start,
            "end_time": end,
            "estimated_duration_seconds": end - start,
            "opening_words": "Start",
            "closing_words": "End",
            "core_moment": "Core moment",
            "why_it_could_work": "Reason",
            "hook_assessment": "Good hook",
            "suggested_on_screen_hook": None,
            "editing_notes": "Notes",
            "context_or_risk_notes": "None",
            "overall_score": 9,
            "score_rationale": "Strong moment",
            "score_breakdown": {
                "hook_strength": 9,
                "retention_potential": 9,
                "emotional_impact_or_usefulness": 9,
                "standalone_clarity": 9,
                "shareability_or_discussion_potential": 9,
            },
        }

    class FakeResponse:
        text = json.dumps({
            "candidates": [
                make_candidate("Previously excluded moment", 10, 20),
                make_candidate("New moment", 30, 40),
            ]
        })

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                ],
                "exclude_clips": [
                    {
                        "id": "OLD1",
                        "start_time": 10,
                        "end_time": 20,
                        "topic": "Previously excluded",
                    }
                ],
            },
        )

    assert response.status_code == 200
    candidates = response.json()["candidates"]
    assert len(candidates) == 1
    assert candidates[0]["suggested_title"] == "New moment"
@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_ignores_invalid_exclusion_timestamps():
    import json

    class FakeResponse:
        text = json.dumps({
            "candidates": [
                {
                    "suggested_title": "Valid new moment",
                    "start_time": 10.0,
                    "end_time": 20.0,
                    "estimated_duration_seconds": 10.0,
                    "opening_words": "Start",
                    "closing_words": "End",
                    "core_moment": "Core moment",
                    "why_it_could_work": "Reason",
                    "hook_assessment": "Good hook",
                    "suggested_on_screen_hook": None,
                    "editing_notes": "Notes",
                    "context_or_risk_notes": "None",
                    "overall_score": 9,
                    "score_rationale": "Strong moment",
                    "score_breakdown": {
                        "hook_strength": 9,
                        "retention_potential": 9,
                        "emotional_impact_or_usefulness": 9,
                        "standalone_clarity": 9,
                        "shareability_or_discussion_potential": 9,
                    },
                }
            ]
        })

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                ],
                "exclude_clips": [
                    {
                        "id": "INVALID1",
                        "start_time": 20,
                        "end_time": 10,
                        "topic": "Invalid interval",
                    }
                ],
            },
        )

    assert response.status_code == 200
    candidates = response.json()["candidates"]
    assert len(candidates) == 1
    assert candidates[0]["suggested_title"] == "Valid new moment"

def test_analyze_highlights_validates_segments_before_client_init():
    with mock.patch("main.genai.Client") as mock_client:
        # Empty segments without API key -> 400 Bad Request, client never called
        res_empty = client.post("/analyze-highlights", json={"segments": []})
        assert res_empty.status_code == 400
        assert "Transcript segments are required" in res_empty.json()["detail"]
        mock_client.assert_not_called()

        # Invalid timestamps (start > end) without API key -> 400 Bad Request, client never called
        res_invalid = client.post(
            "/analyze-highlights",
            json={"segments": [{"start_time": 10.0, "end_time": 5.0, "text": "bad"}]},
        )
        assert res_invalid.status_code == 400
        assert "Invalid timestamps" in res_invalid.json()["detail"]
        mock_client.assert_not_called()

        # Negative timestamps without API key -> 400 Bad Request, client never called
        res_neg = client.post(
            "/analyze-highlights",
            json={"segments": [{"start_time": -1.0, "end_time": 5.0, "text": "bad"}]},
        )
        assert res_neg.status_code == 400
        assert "Invalid timestamps" in res_neg.json()["detail"]
        mock_client.assert_not_called()


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_gemini_400_does_not_expose_provider_error(caplog):
    from google.genai.errors import APIError

    with mock.patch("main.genai.Client") as mock_client:
        mock_instance = mock_client.return_value

        api_error = APIError(code=400, response_json={}, response=mock.Mock())
        secret_key = "AIzaSySecretApiKey123456789012345678"
        api_error.message = f"Detailed provider internal error with key={secret_key}"

        mock_instance.models.generate_content.side_effect = api_error

        with caplog.at_level("WARNING"):
            response = client.post(
                "/analyze-highlights",
                json={
                    "segments": [
                        {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                    ],
                },
            )

        assert response.status_code == 400
        assert response.json()["detail"] == "Invalid request to Gemini API."
        assert "Detailed provider internal error" not in response.json()["detail"]
        assert secret_key not in response.json()["detail"]
        # Ensure server-side logs do not contain the unredacted API key
        assert secret_key not in caplog.text


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_handles_none_response_safely():
    with mock.patch("main.genai.Client") as mock_client:
        mock_instance = mock_client.return_value
        mock_instance.models.generate_content.return_value = None

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                ],
            },
        )

        assert response.status_code == 200
        data = response.json()
        assert data["candidates"] == []
        assert "response was malformed" in data["notice"]


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "valid_key"})
def test_analyze_highlights_handles_empty_text_response_safely():
    class EmptyResponse:
        @property
        def text(self):
            return "   "

    with mock.patch("main.genai.Client") as mock_client:
        mock_instance = mock_client.return_value
        mock_instance.models.generate_content.return_value = EmptyResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}
                ],
            },
        )

        assert response.status_code == 200
        data = response.json()
        assert data["candidates"] == []
        assert "response was malformed" in data["notice"]


@mock.patch.dict(os.environ, {"GEMINI_API_KEY": "env_key"})
def test_analyze_highlights_request_key_takes_priority_over_env():
    with mock.patch("main.genai.Client") as mock_client:
        mock_instance = mock_client.return_value

        class FakeResponse:
            text = '{"candidates": []}'

        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [{"start_time": 0.0, "end_time": 10.0, "text": "hello"}],
                "api_key": "request_override_key",
            },
        )
        assert response.status_code == 200
        mock_client.assert_called_once()
        assert mock_client.call_args.kwargs["api_key"] == "request_override_key"


# --- Task 2A: Outbound HTTP Timeout & Resource Cleanup Tests ---


def test_groq_timeout_configuration_defaults_and_overrides():
    import httpx
    from main import (
        DEFAULT_GROQ_CONNECT_TIMEOUT_SECONDS,
        DEFAULT_GROQ_TIMEOUT_SECONDS,
        get_groq_timeout,
    )

    with mock.patch.dict(os.environ, {}, clear=True):
        default_timeout = get_groq_timeout()
        assert isinstance(default_timeout, httpx.Timeout)
        assert default_timeout.read == DEFAULT_GROQ_TIMEOUT_SECONDS
        assert default_timeout.write == DEFAULT_GROQ_TIMEOUT_SECONDS
        assert default_timeout.pool == DEFAULT_GROQ_TIMEOUT_SECONDS
        assert default_timeout.connect == DEFAULT_GROQ_CONNECT_TIMEOUT_SECONDS

    with mock.patch.dict(
        os.environ,
        {
            "CLIP_EDITOR_GROQ_TIMEOUT_SECONDS": "95.5",
            "CLIP_EDITOR_GROQ_CONNECT_TIMEOUT_SECONDS": "7.5",
        },
        clear=True,
    ):
        custom_timeout = get_groq_timeout()
        assert custom_timeout.read == 95.5
        assert custom_timeout.connect == 7.5

    # Invalid, negative, zero, and non-finite values fall back safely to defaults
    with mock.patch.dict(
        os.environ,
        {
            "CLIP_EDITOR_GROQ_TIMEOUT_SECONDS": "-5",
            "CLIP_EDITOR_GROQ_CONNECT_TIMEOUT_SECONDS": "nan",
        },
        clear=True,
    ):
        fallback_timeout = get_groq_timeout()
        assert fallback_timeout.read == DEFAULT_GROQ_TIMEOUT_SECONDS
        assert fallback_timeout.connect == DEFAULT_GROQ_CONNECT_TIMEOUT_SECONDS


def test_gemini_timeout_configuration_defaults_and_overrides():
    from main import DEFAULT_GEMINI_TIMEOUT_MS, get_gemini_timeout_ms

    with mock.patch.dict(os.environ, {}, clear=True):
        assert get_gemini_timeout_ms() == DEFAULT_GEMINI_TIMEOUT_MS

    with mock.patch.dict(
        os.environ, {"CLIP_EDITOR_GEMINI_TIMEOUT_MS": "45000"}, clear=True
    ):
        assert get_gemini_timeout_ms() == 45000

    with mock.patch.dict(
        os.environ, {"CLIP_EDITOR_GEMINI_TIMEOUT_MS": "0"}, clear=True
    ):
        assert get_gemini_timeout_ms() == DEFAULT_GEMINI_TIMEOUT_MS

    with mock.patch.dict(
        os.environ, {"CLIP_EDITOR_GEMINI_TIMEOUT_MS": "not-an-int"}, clear=True
    ):
        assert get_gemini_timeout_ms() == DEFAULT_GEMINI_TIMEOUT_MS


def test_transcribe_passes_configured_timeout_and_closes_client():
    import httpx

    with tempfile.TemporaryDirectory() as tmpdir:
        video_path = os.path.join(tmpdir, "sample.mp4")
        chunk_path = os.path.join(tmpdir, "chunk_000.mp3")
        with open(video_path, "wb") as f:
            f.write(b"video")
        with open(chunk_path, "wb") as f:
            f.write(b"audio")

        fake_response = mock.MagicMock()
        fake_response.status_code = 200
        fake_response.json.return_value = {
            "segments": [{"start": 0.0, "end": 2.0, "text": "Timed ok"}]
        }

        mock_client_instance = mock.MagicMock()
        mock_client_instance.post.return_value = fake_response

        with mock.patch("shutil.which", return_value="ffmpeg"), \
             mock.patch("main.extract_audio_chunks", return_value=[chunk_path]), \
             mock.patch("main.httpx.Client") as MockClient, \
             mock.patch.dict(
                 os.environ,
                 {
                     "CLIP_EDITOR_GROQ_TIMEOUT_SECONDS": "75.0",
                     "CLIP_EDITOR_GROQ_CONNECT_TIMEOUT_SECONDS": "12.0",
                 },
                 clear=True,
             ):
            MockClient.return_value.__enter__.return_value = mock_client_instance

            response = client.post(
                "/transcribe",
                json={"file_path": video_path, "api_key": "gsk_test_secret_123456"},
            )

            assert response.status_code == 200
            assert response.json()["segments"][0]["text"] == "Timed ok"
            MockClient.assert_called_once()
            passed_timeout = MockClient.call_args.kwargs["timeout"]
            assert isinstance(passed_timeout, httpx.Timeout)
            assert passed_timeout.read == 75.0
            assert passed_timeout.connect == 12.0
            MockClient.return_value.__exit__.assert_called_once()


def test_transcribe_timeout_returns_504_and_redacts_secrets(caplog):
    import httpx

    secret_key = "gsk_SuperSecretGroqKey987654321"
    with tempfile.TemporaryDirectory() as tmpdir:
        video_path = os.path.join(tmpdir, "sample.mp4")
        chunk_path = os.path.join(tmpdir, "chunk_000.mp3")
        with open(video_path, "wb") as f:
            f.write(b"video")
        with open(chunk_path, "wb") as f:
            f.write(b"audio")

        mock_client_instance = mock.MagicMock()
        mock_client_instance.post.side_effect = httpx.ReadTimeout(
            f"Read timed out with Bearer {secret_key}"
        )

        with mock.patch("shutil.which", return_value="ffmpeg"), \
             mock.patch("main.extract_audio_chunks", return_value=[chunk_path]), \
             mock.patch("main.httpx.Client") as MockClient, \
             caplog.at_level("WARNING"):
            MockClient.return_value.__enter__.return_value = mock_client_instance

            response = client.post(
                "/transcribe",
                json={"file_path": video_path, "api_key": secret_key},
            )

            assert response.status_code == 504
            assert response.json()["detail"] == "Transcription API request timed out."
            assert secret_key not in response.json()["detail"]
            assert secret_key not in caplog.text
            MockClient.return_value.__exit__.assert_called_once()


def test_transcribe_request_error_returns_502_without_exposing_secrets(caplog):
    import httpx

    secret_key = "gsk_AnotherSecretGroqKey123456"
    with tempfile.TemporaryDirectory() as tmpdir:
        video_path = os.path.join(tmpdir, "sample.mp4")
        chunk_path = os.path.join(tmpdir, "chunk_000.mp3")
        with open(video_path, "wb") as f:
            f.write(b"video")
        with open(chunk_path, "wb") as f:
            f.write(b"audio")

        mock_client_instance = mock.MagicMock()
        mock_client_instance.post.side_effect = httpx.ConnectError(
            f"Connection failed using key={secret_key}"
        )

        with mock.patch("shutil.which", return_value="ffmpeg"), \
             mock.patch("main.extract_audio_chunks", return_value=[chunk_path]), \
             mock.patch("main.httpx.Client") as MockClient, \
             caplog.at_level("WARNING"):
            MockClient.return_value.__enter__.return_value = mock_client_instance

            response = client.post(
                "/transcribe",
                json={"file_path": video_path, "api_key": secret_key},
            )

            assert response.status_code == 502
            assert (
                response.json()["detail"]
                == "Failed to communicate with transcription API: ConnectError"
            )
            assert secret_key not in response.json()["detail"]
            assert secret_key not in caplog.text
            MockClient.return_value.__exit__.assert_called_once()


@mock.patch.dict(
    os.environ,
    {
        "GEMINI_API_KEY": "AIzaSyTestSecretKey123456789012345",
        "CLIP_EDITOR_GEMINI_TIMEOUT_MS": "35000",
        "CLIP_EDITOR_GEMINI_RETRY_BASE_DELAY": "0",
    },
    clear=True,
)
def test_analyze_highlights_timeout_returns_504_redacts_secrets_and_closes_client(caplog):
    import httpx

    secret_key = "AIzaSyTestSecretKey123456789012345"
    with mock.patch("main.genai.Client") as MockClient, \
         caplog.at_level("WARNING"):
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.side_effect = httpx.ReadTimeout(
            f"Timeout while calling Gemini with key={secret_key}"
        )

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 20.0, "text": "Sample text"}
                ]
            },
        )

        assert response.status_code == 504
        assert "timed out" in response.json()["detail"].lower()
        assert secret_key not in response.json()["detail"]
        assert secret_key not in caplog.text
        MockClient.assert_called_once()
        assert MockClient.call_args.kwargs["http_options"].timeout == 35000
        mock_instance.close.assert_called_once()


@mock.patch.dict(
    os.environ,
    {
        "GEMINI_API_KEY": "valid_key",
        "CLIP_EDITOR_GEMINI_TIMEOUT_MS": "60000",
    },
    clear=True,
)
def test_analyze_highlights_closes_client_on_success():
    class FakeResponse:
        text = '{"candidates": []}'

    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        mock_instance.models.generate_content.return_value = FakeResponse()

        response = client.post(
            "/analyze-highlights",
            json={
                "segments": [
                    {"start_time": 0.0, "end_time": 10.0, "text": "Hello world"}
                ]
            },
        )

        assert response.status_code == 200
        assert MockClient.call_args.kwargs["http_options"].timeout == 60000
        mock_instance.close.assert_called_once()


# --- Task 2B: FFmpeg / ffprobe Readiness & Health Diagnostic Tests ---


def _completed_version(cmd, version="7.1.0"):
    import subprocess

    exe_name = str(cmd[0]).replace("\\", "/").rsplit("/", 1)[-1].lower()
    tool = "ffmpeg" if "ffmpeg" in exe_name else "ffprobe"
    return subprocess.CompletedProcess(
        args=cmd,
        returncode=0,
        stdout=f"{tool} version {version}-full_build Copyright (c)\n",
        stderr="",
    )


def test_health_both_tools_ready_hides_paths():
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()
    ffmpeg_local_path = r"C:\Users\dev\private\tools\ffmpeg.exe"
    ffprobe_local_path = r"C:\Users\dev\private\tools\ffprobe.exe"

    def fake_which(name):
        return ffmpeg_local_path if name == "ffmpeg" else ffprobe_local_path

    try:
        with mock.patch("shutil.which", side_effect=fake_which), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd)) as mock_run:
            response = client.get("/health")

        assert response.status_code == 200
        data = response.json()
        assert data["status"] == "ok"
        assert data["service"] == "running"
        assert data["ready"] is True
        assert data["dependencies"]["ffmpeg"] == {
            "available": True,
            "ready": True,
            "status": "ready",
            "version": "7.1.0-full_build",
        }
        assert data["dependencies"]["ffprobe"] == {
            "available": True,
            "ready": True,
            "status": "ready",
            "version": "7.1.0-full_build",
        }
        assert mock_run.call_count == 2
        for call in mock_run.call_args_list:
            assert call.args[0][1] == "-version"
            assert call.kwargs["timeout"] == 5.0
        serialized = response.text
        assert "Users" not in serialized
        assert ffmpeg_local_path not in serialized
        assert ffprobe_local_path not in serialized
    finally:
        clear_media_tool_readiness_cache()


@pytest.mark.parametrize(
    "missing_tool",
    ["ffmpeg", "ffprobe", "both"],
)
def test_health_degraded_when_tools_missing(missing_tool):
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()

    def fake_which(name):
        if missing_tool == "both" or missing_tool == name:
            return None
        return f"/usr/local/bin/{name}"

    try:
        with mock.patch("shutil.which", side_effect=fake_which), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd)):
            response = client.get("/health")

        assert response.status_code == 200
        data = response.json()
        assert data["status"] == "degraded"
        assert data["service"] == "running"
        assert data["ready"] is False

        for tool in ("ffmpeg", "ffprobe"):
            dep = data["dependencies"][tool]
            if missing_tool in ("both", tool):
                assert dep["available"] is False
                assert dep["ready"] is False
                assert dep["status"] == "unavailable"
                assert "not found" in dep["error"]
            else:
                assert dep["available"] is True
                assert dep["ready"] is True
                assert dep["status"] == "ready"
    finally:
        clear_media_tool_readiness_cache()


def test_health_handles_invalid_executable_path_and_permission_error():
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()
    try:
        with tempfile.TemporaryDirectory() as tmpdir:
            invalid_dir_path = tmpdir
            missing_binary_path = r"C:\secret\broken\ffprobe.exe"

            def fake_which(name):
                return invalid_dir_path if name == "ffmpeg" else missing_binary_path

            with mock.patch("shutil.which", side_effect=fake_which), \
                 mock.patch("subprocess.run", side_effect=FileNotFoundError("No such file")):
                response = client.get("/health")

            assert response.status_code == 200
            data = response.json()
            assert data["status"] == "degraded"
            assert data["ready"] is False
            assert data["dependencies"]["ffmpeg"]["ready"] is False
            assert data["dependencies"]["ffmpeg"]["status"] == "unavailable"
            assert data["dependencies"]["ffprobe"]["ready"] is False
            assert data["dependencies"]["ffprobe"]["status"] == "unavailable"
            assert invalid_dir_path not in response.text
            assert missing_binary_path not in response.text

        clear_media_tool_readiness_cache()
        with mock.patch("shutil.which", return_value=r"C:\locked\bin\tool.exe"), \
             mock.patch("subprocess.run", side_effect=PermissionError("Access denied")):
            response = client.get("/health")

        data = response.json()
        assert data["status"] == "degraded"
        assert data["dependencies"]["ffmpeg"]["available"] is False
        assert "permission denied" in data["dependencies"]["ffmpeg"]["error"].lower()
        assert r"C:\locked" not in response.text
    finally:
        clear_media_tool_readiness_cache()


def test_health_handles_version_command_timeout():
    import subprocess
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()

    def fake_run(cmd, **kwargs):
        if "ffmpeg" in cmd[0]:
            raise subprocess.TimeoutExpired(cmd=cmd, timeout=kwargs["timeout"])
        return _completed_version(cmd)

    try:
        with mock.patch.dict(os.environ, {"CLIP_EDITOR_MEDIA_TOOL_CHECK_TIMEOUT_SECONDS": "2.5"}), \
             mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=fake_run) as mock_run:
            response = client.get("/health")

        assert response.status_code == 200
        data = response.json()
        assert data["status"] == "degraded"
        assert data["service"] == "running"
        assert data["ready"] is False
        assert data["dependencies"]["ffmpeg"]["available"] is True
        assert data["dependencies"]["ffmpeg"]["ready"] is False
        assert data["dependencies"]["ffmpeg"]["status"] == "unavailable"
        assert "timed out" in data["dependencies"]["ffmpeg"]["error"]
        assert data["dependencies"]["ffprobe"]["ready"] is True
        assert mock_run.call_args_list[0].kwargs["timeout"] == 2.5
    finally:
        clear_media_tool_readiness_cache()


def test_health_handles_nonzero_exit_code_and_empty_version_output():
    import subprocess
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()

    def fake_run(cmd, **kwargs):
        if "ffmpeg" in cmd[0]:
            return subprocess.CompletedProcess(args=cmd, returncode=127, stdout="", stderr="bad library")
        return subprocess.CompletedProcess(args=cmd, returncode=0, stdout="   \n", stderr="")

    try:
        with mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=fake_run):
            response = client.get("/health")

        assert response.status_code == 200
        data = response.json()
        assert data["status"] == "degraded"
        assert data["ready"] is False
        assert data["dependencies"]["ffmpeg"]["ready"] is False
        assert "exit code 127" in data["dependencies"]["ffmpeg"]["error"]
        assert data["dependencies"]["ffprobe"]["ready"] is False
        assert "empty output" in data["dependencies"]["ffprobe"]["error"]
    finally:
        clear_media_tool_readiness_cache()


def test_health_readiness_uses_ttl_cache_and_invalidates_on_path_change():
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()
    try:
        with mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd)) as mock_run:
            r1 = client.get("/health")
            r2 = client.get("/health")

        assert r1.status_code == 200 and r1.json()["status"] == "ok"
        assert r2.status_code == 200 and r2.json()["status"] == "ok"
        # Only 2 subprocess calls total (1 ffmpeg + 1 ffprobe), second /health uses cache
        assert mock_run.call_count == 2

        # Changing executable path invalidates cached entry automatically
        with mock.patch("shutil.which", return_value=None), \
             mock.patch("subprocess.run") as mock_run_after:
            r3 = client.get("/health")

        assert r3.status_code == 200
        assert r3.json()["status"] == "degraded"
        assert r3.json()["ready"] is False
        mock_run_after.assert_not_called()
    finally:
        clear_media_tool_readiness_cache()


# --- Task 2D: Hardening Edge-Case Tests for Timeouts & Readiness ---


@pytest.mark.parametrize("upstream_status", [408, 504])
def test_transcribe_upstream_408_and_504_return_504_and_sanitize_error_body(upstream_status):
    with tempfile.TemporaryDirectory() as tmpdir:
        video_path = os.path.join(tmpdir, "sample.mp4")
        chunk_path = os.path.join(tmpdir, "chunk_000.mp3")
        with open(video_path, "wb") as f:
            f.write(b"video")
        with open(chunk_path, "wb") as f:
            f.write(b"audio")

        timeout_resp = mock.MagicMock()
        timeout_resp.status_code = upstream_status
        timeout_resp.text = "Upstream timeout"
        timeout_resp.json.return_value = {"error": {"message": "Gateway timed out"}}

        mock_client_instance = mock.MagicMock()
        mock_client_instance.post.return_value = timeout_resp

        with mock.patch("shutil.which", return_value="ffmpeg"), \
             mock.patch("main.extract_audio_chunks", return_value=[chunk_path]), \
             mock.patch("main.httpx.Client") as MockClient:
            MockClient.return_value.__enter__.return_value = mock_client_instance

            res = client.post(
                "/transcribe",
                json={"file_path": video_path, "api_key": "gsk_LiveSecret123456"},
            )

        assert res.status_code == 504
        assert res.json()["detail"] == "Transcription API request timed out."
        MockClient.return_value.__exit__.assert_called_once()

        # Also confirm non-200 error bodies redact leaked gsk_ secrets
        secret_key = "gsk_LeakedProviderKey987654"
        err_resp = mock.MagicMock()
        err_resp.status_code = 500
        err_resp.text = f"Failure using {secret_key}"
        err_resp.json.return_value = {"error": {"message": f"Failure using {secret_key}"}}
        mock_client_instance.post.return_value = err_resp

        with mock.patch("shutil.which", return_value="ffmpeg"), \
             mock.patch("main.extract_audio_chunks", return_value=[chunk_path]), \
             mock.patch("main.httpx.Client") as MockClient2:
            MockClient2.return_value.__enter__.return_value = mock_client_instance

            res_err = client.post(
                "/transcribe",
                json={"file_path": video_path, "api_key": secret_key},
            )

        assert res_err.status_code == 502
        assert secret_key not in res_err.json()["detail"]
        assert "[REDACTED_API_KEY]" in res_err.json()["detail"]
        MockClient2.return_value.__exit__.assert_called_once()


@mock.patch.dict(
    os.environ,
    {
        "GEMINI_API_KEY": "valid_key",
        "CLIP_EDITOR_GEMINI_RETRY_BASE_DELAY": "0",
    },
    clear=True,
)
def test_analyze_highlights_upstream_408_504_and_client_lifecycle_edges():
    from google.genai.errors import APIError

    # 1. Upstream APIError 504 maps to HTTP 504 and closes client
    with mock.patch("main.genai.Client") as MockClient:
        mock_instance = MockClient.return_value
        api_err = APIError(code=504, response_json={}, response=mock.Mock())
        api_err.message = "Deadline exceeded"
        mock_instance.models.generate_content.side_effect = api_err

        res = client.post(
            "/analyze-highlights",
            json={"segments": [{"start_time": 0.0, "end_time": 10.0, "text": "Hello"}]},
        )
        assert res.status_code == 504
        assert "timed out" in res.json()["detail"].lower()
        mock_instance.close.assert_called_once()

    # 2. Unexpected RuntimeError during generate_content still closes client cleanly
    with mock.patch("main.genai.Client") as MockClient2:
        mock_instance2 = MockClient2.return_value
        mock_instance2.models.generate_content.side_effect = RuntimeError("Unexpected crash")

        res2 = client.post(
            "/analyze-highlights",
            json={"segments": [{"start_time": 0.0, "end_time": 10.0, "text": "Hello"}]},
        )
        assert res2.status_code == 502
        mock_instance2.close.assert_called_once()

    # 3. Client initialization failure raises cleanly without secondary cleanup error
    with mock.patch("main.genai.Client", side_effect=RuntimeError("Init failed")):
        with pytest.raises(RuntimeError, match="Init failed"):
            client.post(
                "/analyze-highlights",
                json={"segments": [{"start_time": 0.0, "end_time": 10.0, "text": "Hello"}]},
            )


def test_health_cache_ttl_zero_bypasses_cache_reads_and_writes():
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()
    try:
        # Warm cache with TTL=30
        with mock.patch.dict(os.environ, {"CLIP_EDITOR_MEDIA_TOOL_CACHE_TTL_SECONDS": "30"}, clear=True), \
             mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd)) as warm_run:
            assert client.get("/health").status_code == 200
            assert warm_run.call_count == 2

        # With TTL=0, cached entry must be ignored and re-probed on every request
        with mock.patch.dict(os.environ, {"CLIP_EDITOR_MEDIA_TOOL_CACHE_TTL_SECONDS": "0"}, clear=True), \
             mock.patch("shutil.which", side_effect=lambda name: f"/usr/bin/{name}"), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd)) as bypass_run:
            assert client.get("/health").status_code == 200
            assert client.get("/health").status_code == 200
            assert bypass_run.call_count == 4
    finally:
        clear_media_tool_readiness_cache()


def test_health_cache_expires_after_ttl_and_invalidates_on_repath():
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()
    clock = [100.0]
    try:
        with mock.patch.dict(os.environ, {"CLIP_EDITOR_MEDIA_TOOL_CACHE_TTL_SECONDS": "10.0"}, clear=True), \
             mock.patch("main.time.monotonic", side_effect=lambda: clock[0]), \
             mock.patch("shutil.which", side_effect=lambda name: f"/opt/v1/{name}"), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd, "7.0")) as run1:
            r1 = client.get("/health")
            assert r1.status_code == 200
            assert run1.call_count == 2

            # Inside TTL (t=105): cache hits
            clock[0] = 105.0
            r2 = client.get("/health")
            assert r2.status_code == 200
            assert run1.call_count == 2

            # Past TTL (t=112): cache expires and probes again
            clock[0] = 112.0
            r3 = client.get("/health")
            assert r3.status_code == 200
            assert run1.call_count == 4

        # Changing executable path within TTL invalidates cache immediately
        clock[0] = 113.0
        with mock.patch.dict(os.environ, {"CLIP_EDITOR_MEDIA_TOOL_CACHE_TTL_SECONDS": "10.0"}, clear=True), \
             mock.patch("main.time.monotonic", side_effect=lambda: clock[0]), \
             mock.patch("shutil.which", side_effect=lambda name: f"/opt/v2/{name}"), \
             mock.patch("subprocess.run", side_effect=lambda cmd, **kw: _completed_version(cmd, "8.0")) as run2:
            r4 = client.get("/health")
            assert r4.status_code == 200
            assert r4.json()["dependencies"]["ffmpeg"]["version"] == "8.0-full_build"
            assert run2.call_count == 2
    finally:
        clear_media_tool_readiness_cache()


def test_health_unrecognized_version_output_marks_tool_unavailable():
    import subprocess
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()

    def fake_run(cmd, **kwargs):
        if "ffmpeg" in cmd[0]:
            return subprocess.CompletedProcess(
                args=cmd,
                returncode=0,
                stdout="Wrapper utility v1.0 (not ffmpeg)\n",
                stderr="",
            )
        return _completed_version(cmd)

    try:
        with mock.patch("shutil.which", side_effect=lambda name: rf"C:\hidden\tools\{name}.exe"), \
             mock.patch("subprocess.run", side_effect=fake_run):
            res = client.get("/health")

        assert res.status_code == 200
        data = res.json()
        assert data["status"] == "degraded"
        assert data["service"] == "running"
        assert data["ready"] is False
        assert data["dependencies"]["ffmpeg"]["available"] is True
        assert data["dependencies"]["ffmpeg"]["ready"] is False
        assert data["dependencies"]["ffmpeg"]["status"] == "unavailable"
        assert "unrecognized" in data["dependencies"]["ffmpeg"]["error"].lower()
        assert data["dependencies"]["ffprobe"]["ready"] is True
        assert r"C:\hidden\tools" not in res.text
    finally:
        clear_media_tool_readiness_cache()


@pytest.mark.parametrize("failing_tool", ["ffmpeg", "ffprobe"])
def test_health_independent_tool_failure_hides_paths_and_stderr(failing_tool):
    import subprocess
    from main import clear_media_tool_readiness_cache

    clear_media_tool_readiness_cache()
    secret_path_prefix = r"C:\Users\private_dev\AppData\Local\ffmpeg_bin"
    secret_stderr = f"FATAL error loading {secret_path_prefix}\\avcodec.dll"

    def fake_which(name):
        return f"{secret_path_prefix}\\{name}.exe"

    def fake_run(cmd, **kwargs):
        exe_name = str(cmd[0]).replace("\\", "/").rsplit("/", 1)[-1].lower()
        tool = "ffmpeg" if "ffmpeg" in exe_name else "ffprobe"
        if tool == failing_tool:
            return subprocess.CompletedProcess(
                args=cmd, returncode=1, stdout="", stderr=secret_stderr
            )
        return _completed_version(cmd)

    try:
        with mock.patch("shutil.which", side_effect=fake_which), \
             mock.patch("subprocess.run", side_effect=fake_run):
            res = client.get("/health")

        assert res.status_code == 200
        data = res.json()
        assert data["status"] == "degraded"
        assert data["ready"] is False

        healthy_tool = "ffprobe" if failing_tool == "ffmpeg" else "ffmpeg"
        assert data["dependencies"][failing_tool]["ready"] is False
        assert data["dependencies"][failing_tool]["status"] == "unavailable"
        assert data["dependencies"][healthy_tool]["ready"] is True
        assert data["dependencies"][healthy_tool]["status"] == "ready"
        assert secret_path_prefix not in res.text
        assert secret_stderr not in res.text
    finally:
        clear_media_tool_readiness_cache()


def test_discover_media_executable_prefers_env_override_and_bundled_sidecar(tmp_path):
    """discover_media_executable supports CLIP_EDITOR_<TOOL>_PATH and bundled tools/ffmpeg/bin."""
    from timeline_renderer import discover_media_executable

    env_exe = tmp_path / "custom_ffmpeg.exe"
    env_exe.write_text("", encoding="utf-8")

    with mock.patch.dict(os.environ, {"CLIP_EDITOR_FFMPEG_PATH": str(env_exe)}):
        assert discover_media_executable("ffmpeg") == str(env_exe)

    # Also verify bundled sidecar directory lookup when env override is unset
    sidecar_dir = tmp_path / "tools" / "ffmpeg" / "bin"
    sidecar_dir.mkdir(parents=True)
    exe_name = "ffprobe.exe" if os.name == "nt" else "ffprobe"
    sidecar_probe = sidecar_dir / exe_name
    sidecar_probe.write_text("", encoding="utf-8")

    fake_script = tmp_path / "backend" / "timeline_renderer.py"
    fake_script.parent.mkdir(parents=True)
    fake_script.write_text("", encoding="utf-8")

    with mock.patch.dict(os.environ, {}, clear=False):
        os.environ.pop("CLIP_EDITOR_FFPROBE_PATH", None)
        with mock.patch("timeline_renderer.__file__", str(fake_script)), \
             mock.patch("shutil.which", return_value=None):
            assert discover_media_executable("ffprobe") == str(sidecar_probe)


def test_render_job_manager_cancel_all_active_terminates_child_jobs():
    """Server shutdown cleanup cancels active render jobs and kills FFmpeg child processes."""
    from timeline_renderer import RenderJobManager

    mgr = RenderJobManager()
    job = mgr.create_job(output_path="out.mp4", total_duration=10.0, temp_files=[])
    job.status = "rendering"
    fake_proc = mock.MagicMock()
    fake_proc.poll.return_value = None
    job.process = fake_proc

    try:
        cancelled = mgr.cancel_all_active()
        assert cancelled >= 1
        assert job.status == "cancelled"
        fake_proc.kill.assert_called_once()
    finally:
        with mgr._lock:
            mgr.jobs.pop(job.job_id, None)


# --- Security Regression Tests (SEC-01, SEC-03, SEC-04, SEC-10) ---


def test_sec01_render_timeline_rejects_malicious_color_hex(tmp_path):
    """SEC-01: /render-timeline rejects filtergraph injection in colorHex at API boundary."""
    out_path = str(tmp_path / "sec01_out.mp4")
    with mock.patch("shutil.which", return_value="ffmpeg"):
        for bad_color in [
            "",
            "white",
            "#FFF",
            "#FFFFFF:box=1",
            "#FFFFFF;movie=/etc/passwd[x]",
            "#FFFFFF,drawbox=0",
            "#FFFFFF'quote",
        ]:
            res = client.post(
                "/render-timeline",
                json={
                    "output_path": out_path,
                    "overwrite": True,
                    "project": {
                        "id": "p-bad-color",
                        "tracks": [
                            {
                                "id": "tt",
                                "type": "text",
                                "clips": [
                                    {
                                        "id": "ct",
                                        "timelineStartTime": 0.0,
                                        "sourceDuration": 1.0,
                                        "textConfig": {
                                            "text": "Hello",
                                            "colorHex": bad_color,
                                        },
                                    }
                                ],
                            }
                        ],
                    },
                },
            )
            assert res.status_code == 422, f"Expected 422 for colorHex={bad_color!r}, got {res.status_code}"


def test_sec03_export_clips_clip_id_validation_and_path_containment(tmp_path):
    """SEC-03: Rejects traversal/separators/empty/unsafe IDs and preserves safe naming."""
    video_path = tmp_path / "source.mp4"
    video_path.write_bytes(b"video")

    with mock.patch("shutil.which", return_value="/usr/bin/ffmpeg"), \
         mock.patch("subprocess.run") as mock_run:
        res = client.post(
            "/export-clips",
            json={
                "video_path": str(video_path),
                "clips": [
                    {"id": "C01", "title": "Valid Clip", "start_time": 0.0, "end_time": 2.0},
                    {"id": "../evil", "title": "Traversal", "start_time": 0.0, "end_time": 2.0},
                    {"id": r"..\..\evil", "title": "WinTraversal", "start_time": 0.0, "end_time": 2.0},
                    {"id": "/etc/passwd", "title": "AbsPosix", "start_time": 0.0, "end_time": 2.0},
                    {"id": r"C:\Windows\evil", "title": "AbsWin", "start_time": 0.0, "end_time": 2.0},
                    {"id": "sub/clip", "title": "FwdSlash", "start_time": 0.0, "end_time": 2.0},
                    {"id": r"sub\clip", "title": "BackSlash", "start_time": 0.0, "end_time": 2.0},
                    {"id": "", "title": "Empty", "start_time": 0.0, "end_time": 2.0},
                    {"id": "!@#$%^&*", "title": "OnlySpecial", "start_time": 0.0, "end_time": 2.0},
                    {"id": "日本語", "title": "OnlyUnicode", "start_time": 0.0, "end_time": 2.0},
                    {"id": "clip_é_02", "title": "MixedUnicode", "start_time": 0.0, "end_time": 2.0},
                ],
            },
        )

    assert res.status_code == 200
    results = res.json()["results"]
    assert len(results) == 11

    export_dir_real = os.path.realpath(tmp_path / "ClipEditorExports")

    # 0: Normal ID succeeds inside ClipEditorExports
    assert results[0]["success"] is True
    assert results[0]["filename"] == "Valid_Clip_C01.mp4"
    assert os.path.commonpath([export_dir_real, os.path.realpath(results[0]["output_path"])]) == export_dir_real

    # 1..9: Unsafe/empty/pure-special/pure-Unicode IDs are rejected without calling FFmpeg
    for idx in range(1, 10):
        assert results[idx]["success"] is False, f"Index {idx} unexpectedly succeeded: {results[idx]}"
        assert results[idx]["output_path"] == ""

    # 10: Mixed safe+Unicode ID sanitizes safely inside ClipEditorExports
    assert results[10]["success"] is True
    assert results[10]["filename"] == "MixedUnicode_clip__02.mp4"
    assert os.path.commonpath([export_dir_real, os.path.realpath(results[10]["output_path"])]) == export_dir_real

    # FFmpeg only ran for the 2 valid/sanitized clips
    assert mock_run.call_count == 2


def test_sec04_session_token_auth_and_host_validation(caplog):
    """SEC-04: Protects endpoints with X-Clip-Editor-Token and validates Host header."""
    import main

    secret_token = "test-session-token-9876543210"
    main.configure_session_token(secret_token, require_auth=True)
    main._allow_testserver_host = False

    try:
        # 1. Invalid Host header (DNS rebinding attempt) is rejected with 403
        res_bad_host = client.get("/health", headers={"Host": "evil.com:8000"})
        assert res_bad_host.status_code == 403

        # 2. Valid localhost Host on /health succeeds and reports auth_required=True
        res_health = client.get("/health", headers={"Host": "127.0.0.1:8000"})
        assert res_health.status_code == 200
        assert res_health.json()["auth_required"] is True

        # 3. Protected endpoints reject missing and invalid tokens with 401
        protected_calls = [
            ("GET", "/openapi.json", None),
            ("POST", "/transcribe", {"file_path": "x.mp4"}),
            ("POST", "/analyze-highlights", {"segments": []}),
            ("POST", "/export-clips", {"video_path": "x.mp4", "clips": []}),
            ("POST", "/render-timeline", {"project": {"id": "p"}, "output_path": "out.mp4"}),
            ("GET", "/render-timeline/nonexistent", None),
            ("POST", "/render-timeline/nonexistent/cancel", None),
        ]
        with caplog.at_level("INFO"):
            for method, path, payload in protected_calls:
                res_missing = client.request(
                    method, path, json=payload, headers={"Host": "127.0.0.1:8000"}
                )
                assert res_missing.status_code == 401, f"{method} {path} expected 401 without token"

                res_invalid = client.request(
                    method,
                    path,
                    json=payload,
                    headers={"Host": "127.0.0.1:8000", main.AUTH_HEADER_NAME: "wrong-token"},
                )
                assert res_invalid.status_code == 401, f"{method} {path} expected 401 with wrong token"

            # 4. Valid token passes auth middleware and reaches endpoint handlers
            res_openapi = client.get(
                "/openapi.json",
                headers={"Host": "localhost:8000", main.AUTH_HEADER_NAME: secret_token},
            )
            assert res_openapi.status_code == 200

            res_job = client.get(
                "/render-timeline/nonexistent",
                headers={"Host": "[::1]:8000", main.AUTH_HEADER_NAME: secret_token},
            )
            assert res_job.status_code == 404

        assert secret_token not in caplog.text
    finally:
        main._allow_testserver_host = True
        main.configure_session_token(None, require_auth=False)


def test_sec04_subprocess_auth_token_stdin_lifecycle():
    """SEC-04: Real backend process reads token from stdin and enforces auth end-to-end."""
    import socket
    import subprocess
    import sys
    import time
    import httpx

    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]

    token = "e2e-stdin-session-token-xyz123"
    backend_dir = os.path.dirname(os.path.abspath(__file__))
    main_py = os.path.join(backend_dir, "main.py")

    proc = subprocess.Popen(
        [sys.executable, main_py, "--port", str(port), "--auth-token-stdin"],
        cwd=backend_dir,
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        assert proc.stdin is not None
        proc.stdin.write(token + "\n")
        proc.stdin.flush()
        proc.stdin.close()

        base = f"http://127.0.0.1:{port}"
        healthy = False
        for _ in range(40):
            if proc.poll() is not None:
                break
            try:
                r = httpx.get(f"{base}/health", timeout=0.5)
                if r.status_code == 200:
                    assert r.json()["auth_required"] is True
                    healthy = True
                    break
            except Exception:
                pass
            time.sleep(0.15)

        assert healthy, "Backend process failed to become healthy"

        # Missing or wrong token rejected
        assert httpx.get(f"{base}/render-timeline/missing", timeout=1.0).status_code == 401
        assert httpx.get(
            f"{base}/render-timeline/missing",
            headers={"X-Clip-Editor-Token": "invalid"},
            timeout=1.0,
        ).status_code == 401

        # Valid token succeeds (reaches 404 handler)
        r_ok = httpx.get(
            f"{base}/render-timeline/missing",
            headers={"X-Clip-Editor-Token": token},
            timeout=1.0,
        )
        assert r_ok.status_code == 404
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2.0)


def test_sec10_extract_audio_and_export_clips_handle_ffmpeg_timeouts(tmp_path):
    """SEC-10: Subprocess timeouts in /transcribe and /export-clips fail cleanly."""
    import subprocess

    video_path = tmp_path / "sample.mp4"
    video_path.write_bytes(b"video")

    with mock.patch("shutil.which", return_value="ffmpeg"), \
         mock.patch("subprocess.run", side_effect=subprocess.TimeoutExpired(cmd=["ffmpeg"], timeout=1)):
        res_transcribe = client.post(
            "/transcribe",
            json={"file_path": str(video_path), "api_key": "gsk_test_123"},
        )
        assert res_transcribe.status_code == 504
        assert "timed out" in res_transcribe.json()["detail"].lower()

        res_export = client.post(
            "/export-clips",
            json={
                "video_path": str(video_path),
                "clips": [{"id": "C01", "title": "Timeout Clip", "start_time": 0.0, "end_time": 2.0}],
            },
        )
        assert res_export.status_code == 200
        item = res_export.json()["results"][0]
        assert item["success"] is False
        assert "timed out" in item["error"].lower()
