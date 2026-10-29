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


def test_analyze_highlights_valid():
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
                                "start_time": 10.0,
                                "end_time": 20.0,
                                "topic": "Test Topic",
                                "summary": "Test Summary",
                                "key_points": ["Point 1", "Point 2"],
                                "reason": "Test Reason"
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
        assert data["candidates"][0]["topic"] == "Test Topic"
        assert data["candidates"][0]["start_time"] == 10.0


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

        assert response.status_code == 502
        assert "Received malformed response" in response.json()["detail"]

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
