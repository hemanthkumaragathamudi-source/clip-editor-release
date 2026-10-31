import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../models/project_models.dart';

class ProjectStorageService {
  Future<void> saveProject(EditorProject project, String folderPath) async {
    final dir = Directory(folderPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final file = File(p.join(folderPath, 'project.json'));
    final jsonStr = jsonEncode(project.toJson());
    await file.writeAsString(jsonStr);
  }

  Future<EditorProject?> loadProject(String folderPath) async {
    final file = File(p.join(folderPath, 'project.json'));
    if (!await file.exists()) {
      throw const FileSystemException('Project file not found.');
    }

    final jsonStr = await file.readAsString();
    final jsonObj = jsonDecode(jsonStr);
    final project = EditorProject.fromJson(jsonObj);

    // Check for missing media files
    for (var asset in project.mediaAssets) {
      final mediaFile = File(asset.path);
      if (!await mediaFile.exists()) {
         asset.isMissing = true;
      }
    }

    return project;
  }
}
