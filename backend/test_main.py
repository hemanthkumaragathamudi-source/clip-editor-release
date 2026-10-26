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

def test_transcribe_valid_file():
    with mock.patch('shutil.which', return_value="/usr/bin/ffmpeg"):
        with tempfile.NamedTemporaryFile(suffix=".mp4") as temp_file:
            response = client.post("/transcribe", json={"file_path": temp_file.name})
            assert response.status_code == 200
            data = response.json()
            assert "segments" in data
            assert len(data["segments"]) == 2
            assert data["segments"][0]["id"] == "seg_1"
