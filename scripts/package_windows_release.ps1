<#
.SYNOPSIS
    Stages a self-contained Windows Release bundle for Clip Editor.

.DESCRIPTION
    Builds (unless -SkipFlutterBuild is passed) the Flutter Windows release target,
    packages the FastAPI backend scripts with an isolated Python runtime derived
    from the configured backend virtual environment, optionally stages FFmpeg
    sidecar tools when -BundleFfmpeg is explicitly requested, and validates that
    the standalone backend runtime imports all required dependencies.

.PARAMETER OutputDir
    Target deployment directory. Defaults to build\windows\x64\runner\Release.

.PARAMETER SkipFlutterBuild
    Skip invoking `flutter build windows --release --no-pub` and use the existing
    release runner output under build\windows\x64\runner\Release.

.PARAMETER BundleFfmpeg
    Opt-in flag to copy external ffmpeg.exe, ffprobe.exe, shared DLLs, and
    upstream LICENSE/README files into <OutputDir>\tools\ffmpeg\bin.
    NOTE: Gyan.FFmpeg full/shared builds are licensed under GNU GPL v3. Review
    and redistribute the bundled LICENSE notice in accordance with GPLv3 terms,
    or leave unset to rely on external user-installed FFmpeg on PATH.

.PARAMETER FfmpegBinDir
    Optional directory containing ffmpeg.exe and ffprobe.exe when -BundleFfmpeg is set.
#>
[CmdletBinding()]
param(
    [string]$OutputDir = "",
    [switch]$SkipFlutterBuild,
    [switch]$BundleFfmpeg,
    [string]$FfmpegBinDir = ""
)

$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$FlutterReleaseDir = Join-Path $RepoRoot "build\windows\x64\runner\Release"

if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $TargetDir = $FlutterReleaseDir
} else {
    $TargetDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDir)
}

if (-not $SkipFlutterBuild) {
    Write-Host "[1/5] Building Flutter Windows Release..."
    Push-Location $RepoRoot
    try {
        & flutter build windows --release --no-pub
        if ($LASTEXITCODE -ne 0) {
            throw "flutter build windows failed with exit code $LASTEXITCODE."
        }
    } finally {
        Pop-Location
    }
}

$BuiltExe = Join-Path $FlutterReleaseDir "clip_editor.exe"
if (-not (Test-Path $BuiltExe)) {
    throw "Release executable not found at $BuiltExe."
}

New-Item -ItemType Directory -Force -Path $TargetDir | Out-Null

if ($TargetDir -ne $FlutterReleaseDir) {
    Write-Host "[2/5] Copying Flutter Windows Release runner files to $TargetDir..."
    Get-ChildItem -Path $FlutterReleaseDir -File | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $TargetDir $_.Name) -Force
    }
    $DataSrc = Join-Path $FlutterReleaseDir "data"
    $DataDst = Join-Path $TargetDir "data"
    if (Test-Path $DataDst) {
        Remove-Item -Path $DataDst -Recurse -Force
    }
    Copy-Item -Path $DataSrc -Destination $DataDst -Recurse -Force
} else {
    Write-Host "[2/5] Staging directly inside $TargetDir..."
}

$VenvPython = Join-Path $RepoRoot "backend\venv\Scripts\python.exe"
if (-not (Test-Path $VenvPython)) {
    throw "Backend virtual environment Python not found at $VenvPython."
}

$PyMetaRaw = & $VenvPython -c "import sys, json; print(json.dumps({'base_prefix': sys.base_prefix, 'major': sys.version_info.major, 'minor': sys.version_info.minor}))"
if ($LASTEXITCODE -ne 0) {
    throw "Failed to inspect Python runtime metadata from $VenvPython."
}
$PyMeta = $PyMetaRaw | ConvertFrom-Json
$BasePrefix = $PyMeta.base_prefix
$PyTag = "python$($PyMeta.major)$($PyMeta.minor)"
$PyDllName = "$PyTag.dll"

$BackendDst = Join-Path $TargetDir "backend"
$RuntimeDst = Join-Path $BackendDst "runtime"
if (Test-Path $BackendDst) {
    Remove-Item -Path $BackendDst -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $RuntimeDst | Out-Null

Write-Host "[3/5] Staging backend scripts and isolated Python runtime ($PyTag)..."
foreach ($ScriptName in @("main.py", "timeline_renderer.py", "requirements.txt")) {
    $SrcFile = Join-Path $RepoRoot "backend\$ScriptName"
    if (-not (Test-Path $SrcFile)) {
        throw "Required backend file missing: $SrcFile"
    }
    Copy-Item -Path $SrcFile -Destination (Join-Path $BackendDst $ScriptName) -Force
}

foreach ($RootFile in @("python.exe", "python3.dll", $PyDllName, "vcruntime140.dll", "vcruntime140_1.dll", "LICENSE.txt")) {
    $Candidate = Join-Path $BasePrefix $RootFile
    if (Test-Path $Candidate) {
        Copy-Item -Path $Candidate -Destination (Join-Path $RuntimeDst $RootFile) -Force
    } elseif ($RootFile -in @("python.exe", $PyDllName)) {
        throw "Required Python binary missing from ${BasePrefix}: $RootFile"
    }
}

$DllsSrc = Join-Path $BasePrefix "DLLs"
$DllsDst = Join-Path $RuntimeDst "DLLs"
New-Item -ItemType Directory -Force -Path $DllsDst | Out-Null
Get-ChildItem -Path $DllsSrc -File | Where-Object {
    $_.Name -notmatch '^(_tkinter|tcl|tk).*'
} | ForEach-Object {
    Copy-Item -Path $_.FullName -Destination (Join-Path $DllsDst $_.Name) -Force
}

$LibSrc = Join-Path $BasePrefix "Lib"
$LibDst = Join-Path $RuntimeDst "Lib"
$ExcludeLibDirs = @("__pycache__", "test", "tkinter", "idlelib", "ensurepip", "venv", "turtledemo", "pydoc_data", "site-packages")
$RobocopyArgs = @($LibSrc, $LibDst, "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/XD") + $ExcludeLibDirs
& robocopy @RobocopyArgs | Out-Null
if ($LASTEXITCODE -ge 8) {
    throw "robocopy failed staging Python stdlib (exit code $LASTEXITCODE)."
}

$SiteSrc = Join-Path $RepoRoot "backend\venv\Lib\site-packages"
$SiteDst = Join-Path $RuntimeDst "site-packages"
$ExcludeSiteDirs = @("__pycache__", "pytest", "_pytest", "pluggy", "iniconfig", "pip", "pygments", "bandit", "pip_audit")
$ExcludeSiteFiles = @("distutils-precedence.pth")
$RobocopySiteArgs = @($SiteSrc, $SiteDst, "/E", "/NFL", "/NDL", "/NJH", "/NJS", "/NP", "/XD") + $ExcludeSiteDirs + @("/XF") + $ExcludeSiteFiles
& robocopy @RobocopySiteArgs | Out-Null
if ($LASTEXITCODE -ge 8) {
    throw "robocopy failed staging site-packages (exit code $LASTEXITCODE)."
}
Get-ChildItem -Path $SiteDst -Directory -Filter "pytest*" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem -Path $SiteDst -Directory -Filter "pip*" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem -Path $SiteDst -Directory -Filter "pluggy*" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem -Path $SiteDst -Directory -Filter "iniconfig*" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem -Path $SiteDst -Directory -Filter "pygments*" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem -Path $SiteDst -Directory -Filter "bandit*" | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

$PthPath = Join-Path $RuntimeDst "$PyTag._pth"
$PthLines = @(
    "..",
    "Lib",
    "DLLs",
    "site-packages",
    ".",
    "import site"
)
[System.IO.File]::WriteAllLines($PthPath, $PthLines, [System.Text.UTF8Encoding]::new($false))

if ($BundleFfmpeg) {
    Write-Host "[4/5] Staging bundled FFmpeg/ffprobe tools (-BundleFfmpeg enabled)..."
    if ([string]::IsNullOrWhiteSpace($FfmpegBinDir)) {
        $DetectedFfmpeg = (Get-Command ffmpeg -ErrorAction Stop).Source
        $FfmpegBinDir = Split-Path -Parent $DetectedFfmpeg
    }
    $FfmpegExe = Join-Path $FfmpegBinDir "ffmpeg.exe"
    $FfprobeExe = Join-Path $FfmpegBinDir "ffprobe.exe"
    if (-not (Test-Path $FfmpegExe) -or -not (Test-Path $FfprobeExe)) {
        throw "ffmpeg.exe and ffprobe.exe must both exist in $FfmpegBinDir"
    }

    $ToolsFfmpegDir = Join-Path $TargetDir "tools\ffmpeg"
    $ToolsBinDir = Join-Path $ToolsFfmpegDir "bin"
    New-Item -ItemType Directory -Force -Path $ToolsBinDir | Out-Null

    Copy-Item -Path $FfmpegExe -Destination (Join-Path $ToolsBinDir "ffmpeg.exe") -Force
    Copy-Item -Path $FfprobeExe -Destination (Join-Path $ToolsBinDir "ffprobe.exe") -Force
    Get-ChildItem -Path $FfmpegBinDir -Filter "*.dll" -File | ForEach-Object {
        Copy-Item -Path $_.FullName -Destination (Join-Path $ToolsBinDir $_.Name) -Force
    }

    $FfmpegParentDir = Split-Path -Parent $FfmpegBinDir
    foreach ($NoticeName in @("LICENSE", "README.txt")) {
        $NoticeSrc = Join-Path $FfmpegParentDir $NoticeName
        if (Test-Path $NoticeSrc) {
            Copy-Item -Path $NoticeSrc -Destination (Join-Path $ToolsFfmpegDir $NoticeName) -Force
        }
    }
} else {
    Write-Host "[4/5] Skipping GPLv3 FFmpeg bundling (pass -BundleFfmpeg to stage sidecar binaries into tools\ffmpeg\bin)."
}

foreach ($RootDoc in @("LICENSE", "THIRD_PARTY_NOTICES.md")) {
    $DocSrc = Join-Path $RepoRoot $RootDoc
    if (Test-Path $DocSrc) {
        Copy-Item -Path $DocSrc -Destination (Join-Path $TargetDir $RootDoc) -Force
    }
}

$ReadmeText = @"
Clip Editor — Windows Portable Release Quick Start
==================================================

This is a self-contained portable application folder (not a traditional MSI/EXE installer).
Extract or keep all files together in one folder and launch `clip_editor.exe`.

Directory structure:
  clip_editor.exe          Desktop application executable
  flutter_windows.dll      Flutter engine & plugin DLLs (libmpv-2.dll, ANGLE, etc.)
  data\                    Flutter assets
  LICENSE                  MIT License (Clip Editor source code)
  THIRD_PARTY_NOTICES.md   Third-party dependency & native library notices
  backend\
    main.py
    timeline_renderer.py
    requirements.txt
    runtime\               Isolated Python runtime + site-packages ($PyTag._pth)
  tools\ffmpeg\bin\        (Optional sidecar when packaged with -BundleFfmpeg)

Quick Start:
  1. Ensure FFmpeg (`ffmpeg.exe` and `ffprobe.exe`) is available on PATH
     (for example: `winget install Gyan.FFmpeg`), placed under `tools\ffmpeg\bin\`,
     or configured via `CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`.
  2. Double-click `clip_editor.exe` to launch.
  3. (Optional) In AI Clip Studio -> Settings, enter your Groq API key (for
     cloud Whisper speech-to-text) and/or Google Gemini API key (for AI
     highlight suggestions). Keys are stored locally in Windows Credential
     Manager and are never bundled with this package.
  4. Clip exports save to `ClipEditorExports\` beside the source video; full
     timeline exports default to your Windows `Videos` (or `Documents`) folder.

Licensing Note:
  Prebuilt Gyan.FFmpeg binaries are licensed under GNU GPL v3 and are NOT bundled
  by default unless `-BundleFfmpeg` was passed when creating this package.
  See LICENSE and THIRD_PARTY_NOTICES.md for full attribution and obligations.
"@
[System.IO.File]::WriteAllText((Join-Path $TargetDir "DEPLOYMENT_README.txt"), $ReadmeText, [System.Text.UTF8Encoding]::new($false))

Write-Host "[5/5] Verifying standalone packaged Python runtime imports and CLI..."
$PackagedPython = Join-Path $RuntimeDst "python.exe"
$PackagedMain = Join-Path $BackendDst "main.py"
$HelpOutput = & $PackagedPython $PackagedMain --help
if ($LASTEXITCODE -ne 0) {
    throw "Standalone packaged backend CLI verification failed."
}
$VerifyOutput = & $PackagedPython -c "import sys, fastapi, uvicorn, httpx, pydantic; from google import genai; print('PACKAGED_RUNTIME_OK', sys.prefix)"
if ($LASTEXITCODE -ne 0) {
    throw "Standalone packaged Python runtime verification failed."
}
Write-Host $VerifyOutput
Write-Host "Successfully packaged Clip Editor Windows Release at: $TargetDir"
