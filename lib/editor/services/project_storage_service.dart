import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../models/project_models.dart';

class ProjectStorageService {
  /// Saves the [project] to [targetPath].
  ///
  /// [targetPath] may be either a folder path or a direct file path ending in `.json` or `.clipproj`.
  /// If a folder path is provided, the project is saved to `project.json` inside that folder.
  Future<void> saveProject(EditorProject project, String targetPath) async {
    String folderPath;
    String filePath;

    final ext = p.extension(targetPath).toLowerCase();
    if (ext == '.json' || ext == '.clipproj') {
      folderPath = p.dirname(targetPath);
      filePath = targetPath;
    } else {
      folderPath = targetPath;
      filePath = p.join(folderPath, 'project.json');
    }

    final dir = Directory(folderPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final file = File(filePath);
    final jsonStr = jsonEncode(project.toJson());
    await file.writeAsString(jsonStr);
  }

  /// Loads an [EditorProject] from [pathOrDirectory].
  ///
  /// [pathOrDirectory] can be:
  /// 1. A direct path to a project file (e.g. `project.json` or `*.clipproj`).
  /// 2. A directory containing `project.json` or a `*.clipproj` file.
  ///
  /// Validates the JSON schema and formatVersion before returning.
  /// Resolves media assets: if an asset's absolute path is missing, attempts
  /// safe relative recovery inside the project directory using its stored filename.
  Future<EditorProject?> loadProject(String pathOrDirectory) async {
    String projectDir;
    File projectFile;

    final isDir = await FileSystemEntity.isDirectory(pathOrDirectory);
    if (isDir) {
      projectDir = pathOrDirectory;
      final jsonFile = File(p.join(projectDir, 'project.json'));
      if (await jsonFile.exists()) {
        projectFile = jsonFile;
      } else {
        final clipprojFile = File(p.join(projectDir, 'project.clipproj'));
        if (await clipprojFile.exists()) {
          projectFile = clipprojFile;
        } else {
          final dir = Directory(projectDir);
          File? foundClipproj;
          try {
            await for (final entity in dir.list()) {
              if (entity is File &&
                  p.extension(entity.path).toLowerCase() == '.clipproj') {
                foundClipproj = entity;
                break;
              }
            }
          } catch (_) {}

          if (foundClipproj != null) {
            projectFile = foundClipproj;
          } else {
            throw FileSystemException(
              'Project file not found in directory: $pathOrDirectory',
            );
          }
        }
      }
    } else {
      projectFile = File(pathOrDirectory);
      if (!await projectFile.exists()) {
        throw FileSystemException('Project file not found: $pathOrDirectory');
      }
      projectDir = p.dirname(pathOrDirectory);
    }

    final jsonStr = await projectFile.readAsString();
    dynamic jsonObj;
    try {
      jsonObj = jsonDecode(jsonStr);
    } catch (e) {
      throw FormatException(
        'Invalid JSON syntax in project file: ${projectFile.path}',
      );
    }

    if (jsonObj is! Map<String, dynamic>) {
      throw const FormatException(
        'Invalid project format: root must be a JSON object.',
      );
    }

    // Schema validation
    if (!jsonObj.containsKey('id') || jsonObj['id'] is! String) {
      throw const FormatException(
        "Invalid project schema: missing or invalid 'id'.",
      );
    }
    if (!jsonObj.containsKey('name') || jsonObj['name'] is! String) {
      throw const FormatException(
        "Invalid project schema: missing or invalid 'name'.",
      );
    }
    if (jsonObj.containsKey('formatVersion')) {
      final version = jsonObj['formatVersion'];
      if (version is! int || version > 1) {
        throw FormatException(
          'Unsupported project format version: $version (maximum supported: 1).',
        );
      }
    }

    final project = EditorProject.fromJson(jsonObj);

    // Relative media path recovery
    for (var asset in project.mediaAssets) {
      final origPath = asset.path;
      if (origPath.isNotEmpty && await File(origPath).exists()) {
        asset.isMissing = false;
      } else {
        // Fallback: check for media file inside the project directory using stored filename
        final filename = p.basename(origPath);
        final candidatePath = p.join(projectDir, filename);
        if (filename.isNotEmpty && await File(candidatePath).exists()) {
          asset.path = candidatePath;
          asset.isMissing = false;
        } else {
          asset.isMissing = true;
        }
      }
    }

    return project;
  }
}
