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
$ExcludeSiteDirs = @("__pycache__", "pytest", "_pytest", "pluggy", "iniconfig", "pip")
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

$ReadmeText = @"
Clip Editor — Windows Standalone Deployment Layout
===================================================

Required structure:
  clip_editor.exe
  flutter_windows.dll + plugin DLLs (libmpv-2.dll, ANGLE, etc.)
  data\
  backend\
    main.py
    timeline_renderer.py
    requirements.txt
    runtime\
      python.exe + isolated stdlib/site-packages ($PyTag._pth)
  tools\ffmpeg\bin\  (optional sidecar for ffmpeg.exe + ffprobe.exe)

FFmpeg / ffprobe requirement:
  Clip Editor searches for ffmpeg and ffprobe in this order:
    1. CLIP_EDITOR_FFMPEG_PATH / CLIP_EDITOR_FFPROBE_PATH environment overrides
    2. <AppDir>\tools\ffmpeg\bin\ffmpeg.exe (and ffprobe.exe)
    3. System PATH (e.g. winget install Gyan.FFmpeg)
  Note: Prebuilt full Gyan.FFmpeg binaries are GPLv3; external installation on PATH
  is used by default unless packaged with -BundleFfmpeg alongside its LICENSE file.
"@
[System.IO.File]::WriteAllText((Join-Path $TargetDir "DEPLOYMENT_README.txt"), $ReadmeText, [System.Text.UTF8Encoding]::new($false))

Write-Host "[5/5] Verifying standalone packaged Python runtime imports and CLI..."
$PackagedPython = Join-Path $RuntimeDst "python.exe"
$PackagedMain = Join-Path $BackendDst "main.py"
$HelpOutput = & $PackagedPython $PackagedMain --help
if ($LASTEXITCODE -ne 0) {
    throw "Standalone packaged backend CLI verification failed."
}
$VerifyOutput = & $PackagedPython -c "import sys; print('PACKAGED_RUNTIME_OK', sys.prefix)"
if ($LASTEXITCODE -ne 0) {
    throw "Standalone packaged Python runtime verification failed."
}
Write-Host $VerifyOutput
Write-Host "Successfully packaged Clip Editor Windows Release at: $TargetDir"
