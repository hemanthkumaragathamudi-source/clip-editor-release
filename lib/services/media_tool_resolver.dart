import 'dart:io';
import 'package:path/path.dart' as p;

/// Resolves FFmpeg and ffprobe executables consistently across Dart services
/// and the managed Python backend.
///
/// Lookup order:
/// 1. Explicit environment override (`CLIP_EDITOR_FFMPEG_PATH` / `CLIP_EDITOR_FFPROBE_PATH`)
/// 2. Bundled sidecar directories relative to the running executable
/// 3. Bare executable name (resolved via system `PATH`)
class MediaToolResolver {
  MediaToolResolver._();

  /// Resolves [toolName] (`'ffmpeg'` or `'ffprobe'`) to a runnable path or bare name.
  static String resolve(
    String toolName, {
    String? executablePath,
    Map<String, String>? environment,
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    final env = environment ?? Platform.environment;
    final envKey = 'CLIP_EDITOR_${toolName.toUpperCase()}_PATH';
    final envOverride = env[envKey]?.trim();
    if (envOverride != null &&
        envOverride.isNotEmpty &&
        File(envOverride).existsSync()) {
      return envOverride;
    }

    final binaryName = windows ? '$toolName.exe' : toolName;
    final exeDir = context.dirname(executablePath ?? Platform.resolvedExecutable);

    for (final candidate in bundledCandidates(
      toolName,
      executableDirectory: exeDir,
      isWindows: windows,
    )) {
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }

    return windows ? toolName : binaryName;
  }

  /// Returns candidate bundled tool locations inside [executableDirectory].
  static List<String> bundledCandidates(
    String toolName, {
    required String executableDirectory,
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final context = windows ? p.windows : p.posix;
    final binaryName = windows ? '$toolName.exe' : toolName;
    return [
      context.join(executableDirectory, 'tools', 'ffmpeg', 'bin', binaryName),
      context.join(executableDirectory, 'tools', 'ffmpeg', binaryName),
      context.join(executableDirectory, binaryName),
    ];
  }

  /// Builds environment overrides for child backend processes so bundled
  /// FFmpeg/ffprobe binaries are always discoverable by Python subprocesses.
  static Map<String, String>? buildBackendEnvironment({
    String? executablePath,
    Map<String, String>? baseEnvironment,
    bool? isWindows,
  }) {
    final windows = isWindows ?? Platform.isWindows;
    final env = baseEnvironment ?? Platform.environment;
    final context = windows ? p.windows : p.posix;

    final ffmpegPath = resolve(
      'ffmpeg',
      executablePath: executablePath,
      environment: env,
      isWindows: windows,
    );
    final ffprobePath = resolve(
      'ffprobe',
      executablePath: executablePath,
      environment: env,
      isWindows: windows,
    );

    final overrides = <String, String>{};
    final pathAdditions = <String>[];

    if (ffmpegPath != 'ffmpeg' && File(ffmpegPath).existsSync()) {
      overrides['CLIP_EDITOR_FFMPEG_PATH'] = ffmpegPath;
      pathAdditions.add(context.dirname(ffmpegPath));
    }
    if (ffprobePath != 'ffprobe' && File(ffprobePath).existsSync()) {
      overrides['CLIP_EDITOR_FFPROBE_PATH'] = ffprobePath;
      final probeDir = context.dirname(ffprobePath);
      if (!pathAdditions.contains(probeDir)) {
        pathAdditions.add(probeDir);
      }
    }

    if (overrides.isEmpty) {
      return null;
    }

    final separator = windows ? ';' : ':';
    final pathKey = env.containsKey('PATH')
        ? 'PATH'
        : (env.containsKey('Path') ? 'Path' : 'PATH');
    final existingPath = env[pathKey] ?? '';
    final mergedPath = existingPath.isNotEmpty
        ? '${pathAdditions.join(separator)}$separator$existingPath'
        : pathAdditions.join(separator);

    return {
      ...overrides,
      pathKey: mergedPath,
    };
  }
}
