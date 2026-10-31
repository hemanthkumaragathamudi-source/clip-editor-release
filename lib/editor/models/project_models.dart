class EditorProject {
  final String id;
  String name;
  final int formatVersion;
  final List<MediaAsset> mediaAssets;
  final List<TimelineTrack> tracks;
  ExportSettings? exportSettings;

  EditorProject({
    required this.id,
    required this.name,
    this.formatVersion = 1,
    required this.mediaAssets,
    required this.tracks,
    this.exportSettings,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'formatVersion': formatVersion,
        'mediaAssets': mediaAssets.map((e) => e.toJson()).toList(),
        'tracks': tracks.map((e) => e.toJson()).toList(),
        'exportSettings': exportSettings?.toJson(),
      };

  factory EditorProject.fromJson(Map<String, dynamic> json) {
    return EditorProject(
      id: json['id'] as String,
      name: json['name'] as String,
      formatVersion: json['formatVersion'] as int? ?? 1,
      mediaAssets: (json['mediaAssets'] as List<dynamic>?)
              ?.map((e) => MediaAsset.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      tracks: (json['tracks'] as List<dynamic>?)
              ?.map((e) => TimelineTrack.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      exportSettings: json['exportSettings'] != null
          ? ExportSettings.fromJson(json['exportSettings'] as Map<String, dynamic>)
          : null,
    );
  }
}

class MediaAsset {
  final String id;
  final String path;
  final String type; // e.g., 'video', 'audio', 'image'
  final double durationSeconds;
  bool isMissing;

  MediaAsset({
    required this.id,
    required this.path,
    required this.type,
    this.durationSeconds = 0.0,
    this.isMissing = false,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'path': path,
        'type': type,
        'durationSeconds': durationSeconds,
      };

  factory MediaAsset.fromJson(Map<String, dynamic> json) {
    return MediaAsset(
      id: json['id'] as String,
      path: json['path'] as String,
      type: json['type'] as String,
      durationSeconds: (json['durationSeconds'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class TimelineTrack {
  final String id;
  final String type; // 'video', 'audio', 'caption', 'text'
  final List<TimelineClip> clips;

  TimelineTrack({
    required this.id,
    required this.type,
    required this.clips,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'clips': clips.map((e) => e.toJson()).toList(),
      };

  factory TimelineTrack.fromJson(Map<String, dynamic> json) {
    return TimelineTrack(
      id: json['id'] as String,
      type: json['type'] as String,
      clips: (json['clips'] as List<dynamic>?)
              ?.map((e) => TimelineClip.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
    );
  }
}

class TimelineClip {
  final String id;
  final String mediaAssetId;
  final double sourceStartTime;
  final double sourceDuration;
  final double timelineStartTime;

  // Specific configurations depending on clip type
  final CaptionSegment? captionConfig;
  final TextOverlay? textConfig;
  final EffectConfig? effectConfig;

  TimelineClip({
    required this.id,
    required this.mediaAssetId,
    this.sourceStartTime = 0.0,
    required this.sourceDuration,
    required this.timelineStartTime,
    this.captionConfig,
    this.textConfig,
    this.effectConfig,
  });

  TimelineClip copyWith({
    String? id,
    String? mediaAssetId,
    double? sourceStartTime,
    double? sourceDuration,
    double? timelineStartTime,
    CaptionSegment? captionConfig,
    TextOverlay? textConfig,
    EffectConfig? effectConfig,
  }) {
    return TimelineClip(
      id: id ?? this.id,
      mediaAssetId: mediaAssetId ?? this.mediaAssetId,
      sourceStartTime: sourceStartTime ?? this.sourceStartTime,
      sourceDuration: sourceDuration ?? this.sourceDuration,
      timelineStartTime: timelineStartTime ?? this.timelineStartTime,
      captionConfig: captionConfig ?? this.captionConfig,
      textConfig: textConfig ?? this.textConfig,
      effectConfig: effectConfig ?? this.effectConfig,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'mediaAssetId': mediaAssetId,
        'sourceStartTime': sourceStartTime,
        'sourceDuration': sourceDuration,
        'timelineStartTime': timelineStartTime,
        'captionConfig': captionConfig?.toJson(),
        'textConfig': textConfig?.toJson(),
        'effectConfig': effectConfig?.toJson(),
      };

  factory TimelineClip.fromJson(Map<String, dynamic> json) {
    return TimelineClip(
      id: json['id'] as String,
      mediaAssetId: json['mediaAssetId'] as String,
      sourceStartTime: (json['sourceStartTime'] as num?)?.toDouble() ?? 0.0,
      sourceDuration: (json['sourceDuration'] as num?)?.toDouble() ?? 0.0,
      timelineStartTime: (json['timelineStartTime'] as num?)?.toDouble() ?? 0.0,
      captionConfig: json['captionConfig'] != null
          ? CaptionSegment.fromJson(json['captionConfig'] as Map<String, dynamic>)
          : null,
      textConfig: json['textConfig'] != null
          ? TextOverlay.fromJson(json['textConfig'] as Map<String, dynamic>)
          : null,
      effectConfig: json['effectConfig'] != null
          ? EffectConfig.fromJson(json['effectConfig'] as Map<String, dynamic>)
          : null,
    );
  }
}

class CaptionSegment {
  final String text;
  final double startOffset;
  final double duration;

  CaptionSegment({
    required this.text,
    required this.startOffset,
    required this.duration,
  });

  Map<String, dynamic> toJson() => {
        'text': text,
        'startOffset': startOffset,
        'duration': duration,
      };

  factory CaptionSegment.fromJson(Map<String, dynamic> json) {
    return CaptionSegment(
      text: json['text'] as String,
      startOffset: (json['startOffset'] as num?)?.toDouble() ?? 0.0,
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
    );
  }
}

class TextOverlay {
  final String text;
  final String fontFamily;
  final double fontSize;
  final String colorHex;
  final double xPos;
  final double yPos;

  TextOverlay({
    required this.text,
    this.fontFamily = 'Arial',
    this.fontSize = 24.0,
    this.colorHex = '#FFFFFF',
    this.xPos = 0.5, // Center default
    this.yPos = 0.5,
  });

  Map<String, dynamic> toJson() => {
        'text': text,
        'fontFamily': fontFamily,
        'fontSize': fontSize,
        'colorHex': colorHex,
        'xPos': xPos,
        'yPos': yPos,
      };

  factory TextOverlay.fromJson(Map<String, dynamic> json) {
    return TextOverlay(
      text: json['text'] as String,
      fontFamily: json['fontFamily'] as String? ?? 'Arial',
      fontSize: (json['fontSize'] as num?)?.toDouble() ?? 24.0,
      colorHex: json['colorHex'] as String? ?? '#FFFFFF',
      xPos: (json['xPos'] as num?)?.toDouble() ?? 0.5,
      yPos: (json['yPos'] as num?)?.toDouble() ?? 0.5,
    );
  }
}

class EffectConfig {
  final String type; // e.g., 'blur', 'grayscale'
  final Map<String, dynamic> parameters;

  EffectConfig({
    required this.type,
    this.parameters = const {},
  });

  Map<String, dynamic> toJson() => {
        'type': type,
        'parameters': parameters,
      };

  factory EffectConfig.fromJson(Map<String, dynamic> json) {
    return EffectConfig(
      type: json['type'] as String,
      parameters: json['parameters'] as Map<String, dynamic>? ?? {},
    );
  }
}

class ExportSettings {
  final String format; // e.g., 'mp4'
  final int resolutionWidth;
  final int resolutionHeight;
  final int fps;

  ExportSettings({
    this.format = 'mp4',
    this.resolutionWidth = 1920,
    this.resolutionHeight = 1080,
    this.fps = 30,
  });

  Map<String, dynamic> toJson() => {
        'format': format,
        'resolutionWidth': resolutionWidth,
        'resolutionHeight': resolutionHeight,
        'fps': fps,
      };

  factory ExportSettings.fromJson(Map<String, dynamic> json) {
    return ExportSettings(
      format: json['format'] as String? ?? 'mp4',
      resolutionWidth: json['resolutionWidth'] as int? ?? 1920,
      resolutionHeight: json['resolutionHeight'] as int? ?? 1080,
      fps: json['fps'] as int? ?? 30,
    );
  }
}
