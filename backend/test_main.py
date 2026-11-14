import os
import tempfile
import pytest
from unittest import mock
from fastapi.testclient import TestClient
from main import app

client = TestClient(app)

def test_read_health():
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}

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
