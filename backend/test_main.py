import os
import tempfile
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


def test_analyze_highlights_missing_api_key():
    response = client.post("/analyze-highlights", json={
        "segments": [{"start_time": 0.0, "end_time": 5.0, "text": "Hello"}],
        "api_key": ""
    })
    assert response.status_code == 400
    assert "API key is required" in response.json()["detail"]


def test_analyze_highlights_empty_transcript():
    response = client.post("/analyze-highlights", json={
        "segments": [],
        "api_key": "valid_key"
    })
    assert response.status_code == 400
    assert "Transcript segments are required" in response.json()["detail"]


def test_analyze_highlights_invalid_timestamps():
    response = client.post("/analyze-highlights", json={
        "segments": [{"start_time": 5.0, "end_time": 0.0, "text": "Hello"}],
        "api_key": "valid_key"
    })
    assert response.status_code == 400
    assert "Invalid timestamps" in response.json()["detail"]


def test_analyze_highlights_valid_contract():
    class FakeResponse:
        def __init__(self):
            self.status_code = 200
            self.text = ""
        def json(self):
            import json
            return {
                "choices": [{
                    "message": {
                        "content": json.dumps({
                            "candidates": [{
                                "suggested_title": "Test Title",
                                "start_time": 10.0,
                                "end_time": 20.0,
                                "estimated_duration_seconds": 10.0,
                                "opening_words": "Start here",
                                "closing_words": "End here",
                                "core_moment": "The core",
                                "why_it_could_work": "Reason",
                                "hook_assessment": "Good",
                                "suggested_on_screen_hook": None,
                                "editing_notes": "Notes",
                                "context_or_risk_notes": "None",
                                "overall_score": 9.5,
                                "score_rationale": "Rationale",
                                "score_breakdown": {
                                    "hook_strength": 9,
                                    "retention_potential": 9,
                                    "emotional_impact_or_usefulness": 9,
                                    "standalone_clarity": 9,
                                    "shareability_or_discussion_potential": 9
                                }
                            }]
                        })
                    }
                }]
            }

    mock_client_instance = mock.MagicMock()
    mock_client_instance.post.return_value = FakeResponse()

    with mock.patch('main.httpx.Client') as MockClient:
        MockClient.return_value.__enter__.return_value = mock_client_instance

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "api_key": "valid_key"
        })

        assert response.status_code == 200
        data = response.json()
        assert "candidates" in data
        assert len(data["candidates"]) == 1

        candidate = data["candidates"][0]
        assert candidate["suggested_title"] == "Test Title"
        assert candidate["rank"] == 1
        assert candidate["clip_id"] == "C01"
        assert candidate["overall_score"] == 9.5


def test_analyze_highlights_requested_count():
    class FakeResponse:
        def __init__(self):
            self.status_code = 200
            self.text = ""
        def json(self):
            import json
            candidates = []
            for i in range(5):
                candidates.append({
                    "suggested_title": f"Title {i}",
                    "start_time": i * 10.0,
                    "end_time": (i * 10.0) + 5.0,
                    "estimated_duration_seconds": 5.0,
                    "opening_words": "Start",
                    "closing_words": "End",
                    "core_moment": "Core",
                    "why_it_could_work": "Reason",
                    "hook_assessment": "Good",
                    "suggested_on_screen_hook": None,
                    "editing_notes": "Notes",
                    "context_or_risk_notes": "None",
                    "overall_score": 9.0 - (i * 0.1),
                    "score_rationale": "Rationale",
                    "score_breakdown": {
                        "hook_strength": 9,
                        "retention_potential": 9,
                        "emotional_impact_or_usefulness": 9,
                        "standalone_clarity": 9,
                        "shareability_or_discussion_potential": 9
                    }
                })
            return {
                "choices": [{
                    "message": {
                        "content": json.dumps({"candidates": candidates})
                    }
                }]
            }

    mock_client_instance = mock.MagicMock()
    mock_client_instance.post.return_value = FakeResponse()

    with mock.patch('main.httpx.Client') as MockClient:
        MockClient.return_value.__enter__.return_value = mock_client_instance

        # Request only 2
        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "api_key": "valid_key",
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
            "api_key": "valid_key",
            "requested_count": 50
        })
        assert response_invalid.status_code == 422 # Pydantic validation error


def test_analyze_highlights_exclusion_and_dedup():
    class FakeResponse:
        def __init__(self):
            self.status_code = 200
            self.text = ""
        def json(self):
            import json
            return {
                "choices": [{
                    "message": {
                        "content": json.dumps({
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
                    }
                }]
            }

    mock_client_instance = mock.MagicMock()
    mock_client_instance.post.return_value = FakeResponse()

    with mock.patch('main.httpx.Client') as MockClient:
        MockClient.return_value.__enter__.return_value = mock_client_instance

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "api_key": "valid_key",
            "exclude_clips": [{"id": "OLD1", "start_time": 0, "end_time": 5, "topic": "Old"}]
        })

        assert response.status_code == 200
        data = response.json()
        assert len(data["candidates"]) == 1
        assert data["candidates"][0]["suggested_title"] == "T1"


def test_analyze_highlights_chunking():
    # Create a long transcript
    segments = []
    # 100 segments with 40 words each = 4000 words total. Should trigger chunking (3000 words).
    text_segment = "word " * 40
    for i in range(100):
        segments.append({
            "start_time": i * 1.0,
            "end_time": (i * 1.0) + 1.0,
            "text": text_segment.strip()
        })

    call_count = [0]
    class FakeResponse:
        def __init__(self):
            self.status_code = 200
            self.text = ""
        def json(self):
            import json
            call_count[0] += 1
            return {
                "choices": [{
                    "message": {
                        "content": json.dumps({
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
                    }
                }]
            }

    mock_client_instance = mock.MagicMock()
    mock_client_instance.post.return_value = FakeResponse()

    with mock.patch('main.httpx.Client') as MockClient:
        MockClient.return_value.__enter__.return_value = mock_client_instance

        response = client.post("/analyze-highlights", json={
            "segments": segments,
            "api_key": "valid_key"
        })

        assert response.status_code == 200
        data = response.json()
        assert call_count[0] > 1 # Proves chunking occurred
        assert "globally consolidated" in data["notice"]


def test_analyze_highlights_provider_failure():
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

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "api_key": "valid_key"
        })

        assert response.status_code == 502
        assert "Groq API returned an error: Internal Server Error" in response.json()["detail"]


def test_analyze_highlights_malformed_response():
    class FakeResponse:
        def __init__(self):
            self.status_code = 200
            self.text = ""
        def json(self):
            return {
                "choices": [{
                    "message": {
                        "content": "This is not JSON"
                    }
                }]
            }

    mock_client_instance = mock.MagicMock()
    mock_client_instance.post.return_value = FakeResponse()

    with mock.patch('main.httpx.Client') as MockClient:
        MockClient.return_value.__enter__.return_value = mock_client_instance

        response = client.post("/analyze-highlights", json={
            "segments": [{"start_time": 0.0, "end_time": 50.0, "text": "Test transcript"}],
            "api_key": "valid_key"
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
