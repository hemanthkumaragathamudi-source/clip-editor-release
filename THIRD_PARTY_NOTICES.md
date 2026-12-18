# Third-Party Notices

Clip Editor's original source code is licensed under the [MIT License](LICENSE).

This application uses third-party open-source packages, native runtime libraries, external media tools, and optional cloud AI services. Each third-party component remains governed by its own license terms.

---

## 1. External & Optional Media Tools (FFmpeg / ffprobe)

- **FFmpeg & ffprobe** (external prerequisite by default; optional sidecar via `package_windows_release.ps1 -BundleFfmpeg`)
  - Website: https://ffmpeg.org/
  - Upstream Windows builds referenced in documentation: Gyan.FFmpeg (`full_build-shared`), licensed under the **GNU General Public License v3.0 (GPLv3)**.
  - **Redistribution note:** By default, Clip Editor relies on a user-installed external `ffmpeg`/`ffprobe` binary (via `PATH` or `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`) and does **not** redistribute FFmpeg binaries. If you package or redistribute a build with `-BundleFfmpeg` enabled, you must preserve the bundled `LICENSE` and `README.txt` notices under `tools\ffmpeg\` and satisfy all applicable **GPLv3** obligations (including providing corresponding source code where required).

---

## 2. Native Windows Libraries Bundled by Flutter Plugins

The Windows desktop build bundles shared libraries extracted by `media_kit_libs_windows_video`:

- **libmpv (`libmpv-2.dll`)**
  - Upstream package source: `media_kit/libmpv-win32-video-build` (`mpv-dev-x86_64`)
  - Upstream project: https://mpv.io/
  - License: **LGPLv2.1+ / GPLv2+** depending on upstream FFmpeg/mpv build configuration. Any redistribution of compiled Windows binaries containing `libmpv-2.dll` must respect upstream `mpv` / `libmpv` license obligations (LGPL/GPL notices and source-availability terms where applicable).
- **ANGLE (`libEGL.dll`, `libGLESv2.dll`, `d3dcompiler_47.dll`) & SwiftShader (`vk_swiftshader.dll`)**
  - Upstream licenses: **BSD-3-Clause** (ANGLE), **Apache-2.0** (SwiftShader), **Apache-2.0** (Vulkan-Loader `vulkan-1.dll`), **Zlib** (`zlib.dll`).

---

## 3. Flutter & Dart Packages (`pubspec.yaml` / `pubspec.lock`)

Direct dependencies and their upstream licenses:

| Package | License |
|---|---|
| `flutter` SDK | BSD-3-Clause |
| `cupertino_icons` | MIT |
| `file_picker` (and platform plugins) | MIT |
| `desktop_drop` | Apache-2.0 |
| `media_kit`, `media_kit_video`, `media_kit_libs_*` | MIT (Dart wrappers) |
| `path` | BSD-3-Clause |
| `http`, `http_parser` | BSD-3-Clause |
| `flutter_secure_storage` (and platform plugins) | BSD-3-Clause |
| `uuid` | MIT |
| `flutter_lints` *(dev dependency)* | BSD-3-Clause |

---

## 4. Python Runtime & Backend Packages (`backend/requirements.txt`)

When packaged for standalone Windows deployment (`scripts/package_windows_release.ps1`), the bundle stages an isolated CPython runtime (`PSF-2.0`) and runtime Python packages (development/test packages such as `pytest`, `pluggy`, `iniconfig`, `pygments`, and `pip` are excluded):

| Package | Version Constraint / Role | License |
|---|---|---|
| Python Runtime (`CPython`) | Python 3.14 interpreter & standard library | PSF-2.0 |
| `fastapi` | Web API framework (`>=0.162.0,<0.169.0`) | MIT |
| `starlette` | ASGI toolkit (transitive) | BSD-3-Clause |
| `uvicorn` | ASGI server (`>=0.54.0,<0.59.0`) | BSD-3-Clause |
| `pydantic` / `pydantic_core` | Schema validation (`>=2.14.2,<2.15.0`) | MIT |
| `httpx` / `httpx2` / `httpcore` / `h11` | HTTP client & transport | BSD-3-Clause / MIT |
| `google-genai` / `google-auth` / `requests` | Google Gemini SDK (`==2.34.0`) | Apache-2.0 |
| `cryptography` | TLS / cryptographic support | Apache-2.0 OR BSD-3-Clause |
| `certifi` | Mozilla CA bundle | MPL-2.0 |
| `anyio` / `sniffio` / `click` / `tenacity` / `urllib3` / `idna` / `charset-normalizer` | Core runtime utilities | MIT / BSD-3-Clause / Apache-2.0 |

Development-only packages in `backend/requirements-dev.txt` (`pytest`, `bandit`, `pip-audit`) are used exclusively for testing and static/dependency auditing and are not shipped in runtime distributions.

---

## 5. Optional Cloud AI Services & Whisper Models

- **Groq Whisper API (`whisper-large-v3`):** Transcription is performed remotely via Groq's OpenAI-compatible transcription API (`https://api.groq.com/openai/v1/audio/transcriptions`) using a user-supplied API key. No local Whisper model weights are bundled in the repository or Windows release package.
- **Google Gemini API (`google-genai`):** Highlight analysis uses Google's Gemini API (`gemini-3.5-flash-lite` by default, configurable via `GEMINI_MODEL`) with a user-supplied API key.

Use of Groq or Google Gemini APIs is subject to each provider's respective terms of service and rate limits.
