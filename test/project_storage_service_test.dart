import 'package:flutter_test/flutter_test.dart';
import 'package:clip_editor/editor/models/project_models.dart';
import 'package:clip_editor/editor/services/project_storage_service.dart';
import 'dart:io';
import 'package:path/path.dart' as p;

void main() {
  group('ProjectStorageService Tests', () {
    late Directory tempDir;
    late ProjectStorageService storageService;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('clip_editor_test_');
      storageService = ProjectStorageService();
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('saveProject and loadProject work correctly', () async {
      final project = EditorProject(
        id: 'test-proj',
        name: 'Test Project',
        mediaAssets: [],
        tracks: [],
      );

      await storageService.saveProject(project, tempDir.path);

      final loadedProject = await storageService.loadProject(tempDir.path);

      expect(loadedProject, isNotNull);
      expect(loadedProject!.id, 'test-proj');
      expect(loadedProject.name, 'Test Project');
    });

    test('loadProject throws when file missing', () async {
      expect(() => storageService.loadProject(tempDir.path), throwsException);
    });

    test('loadProject flags missing media assets', () async {
      final existingFile = File(p.join(tempDir.path, 'existing.mp4'));
      await existingFile.create();

      final project = EditorProject(
        id: 'test-missing',
        name: 'Test Project',
        mediaAssets: [
          MediaAsset(id: 'a1', path: existingFile.path, type: 'video'),
          MediaAsset(
            id: 'a2',
            path: p.join(tempDir.path, 'missing.mp4'),
            type: 'video',
          ),
        ],
        tracks: [],
      );

      await storageService.saveProject(project, tempDir.path);

      final loadedProject = await storageService.loadProject(tempDir.path);

      expect(loadedProject!.mediaAssets[0].isMissing, false);
      expect(loadedProject.mediaAssets[1].isMissing, true);
    });
  });
}
