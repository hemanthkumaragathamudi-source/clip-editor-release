# Contributing to Clip Editor

Thank you for your interest in contributing to Clip Editor!

## Development Setup

1. Ensure Flutter (Windows desktop enabled), Python 3.14, and FFmpeg (`ffmpeg` + `ffprobe`) are installed.
2. Fetch Dart/Flutter packages:
   ```cmd
   flutter pub get
   ```
3. Create the backend virtual environment and install dev dependencies:
   ```cmd
   cd backend
   python -m venv venv
   venv\Scripts\activate
   pip install -r requirements-dev.txt
   ```
4. Copy `.env.example` only if you need optional local overrides; never commit `.env` files or API keys.

## Branching & Pull Requests

1. Branch from `main` using a descriptive branch name (`feat/...`, `fix/...`, `docs/...`).
2. Keep pull requests focused and scoped cleanly.
3. Never commit personal paths, `.env` files, API keys, test media recordings, or generated build outputs.

## Required Checks Before Opening a PR

Run all checks locally before submitting:

```cmd
flutter analyze --no-pub
flutter test --no-pub
backend\venv\Scripts\python.exe -m pytest backend -q
```

Security & code quality guidelines:
- Never embed secrets, credentials, or personal local paths in code, tests, or scripts.
- Validate all external inputs (such as `.clipproj` JSON fields, filenames, and paths) at API and model boundaries.
- Always invoke external binaries (`ffmpeg`, `ffprobe`, `explorer.exe`) with explicit argument arrays (`shell=False`) and bounded timeouts.
- Preserve existing tests and add regression tests for bug fixes or new behavior.
