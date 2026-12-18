# Contributing to Clip Editor

Thank you for your interest in contributing to Clip Editor!

## Code Organization

```text
clip-editor-release/
├── lib/
│   ├── main.dart                     # Application entry point
│   ├── screens/                      # Home shell & AI Clip Studio
│   ├── widgets/                      # AI Clip Studio UI components
│   ├── models/                       # Transcript & highlight analysis models
│   ├── services/                     # BackendService, WindowsProcessGuardian, MediaToolResolver, SecureStorage
│   └── editor/                       # Multi-track Video Editor (controllers, models, services, widgets)
├── backend/
│   ├── main.py                       # FastAPI server, auth/Host middleware, AI & export routes
│   ├── timeline_renderer.py          # FFmpeg filtergraph builder, render job manager, color/path validators
│   ├── requirements.txt              # Runtime Python dependencies
│   ├── requirements-dev.txt          # Dev/test/security Python dependencies
│   └── test_*.py / conftest.py       # Pytest suites
├── scripts/
│   └── package_windows_release.ps1   # Windows standalone portable packager
├── test/                             # Flutter unit & widget tests
├── docs/screenshots/                 # Genuine application screenshots
├── THIRD_PARTY_NOTICES.md            # Third-party dependency & binary license notices
└── .github/workflows/                # Backend Tests, Flutter Tests (windows-latest), Security Checks
```

## Development Setup

1. Ensure Flutter (`3.47.4` or compatible with Windows desktop enabled), Python `3.14`, and FFmpeg (`ffmpeg` + `ffprobe`) are installed.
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
bandit -r backend -x backend\venv,backend\test_main.py,backend\test_timeline_renderer.py,backend\conftest.py -ll
pip-audit -r backend\requirements.txt
```

Security & code quality guidelines:
- Never embed secrets, credentials, or personal local paths in code, tests, screenshots, or scripts.
- Validate all external inputs (such as `.clipproj` JSON fields, filenames, hex colors, and paths) at API and model boundaries.
- Always invoke external binaries (`ffmpeg`, `ffprobe`, `explorer.exe`) with explicit argument arrays (`shell=False`) and bounded timeouts.
- Preserve existing tests and add regression tests for bug fixes or new behavior.
- Respect third-party license terms documented in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Security Reporting

Do not open public GitHub issues for undisclosed security vulnerabilities. Report vulnerabilities privately via GitHub Security Advisories or by contacting the maintainer directly.
