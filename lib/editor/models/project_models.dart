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
      mediaAssets:
          (json['mediaAssets'] as List<dynamic>?)
              ?.map((e) => MediaAsset.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      tracks:
          (json['tracks'] as List<dynamic>?)
              ?.map((e) => TimelineTrack.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      exportSettings: json['exportSettings'] != null
          ? ExportSettings.fromJson(
              json['exportSettings'] as Map<String, dynamic>,
            )
          : null,
    );
  }
}

class MediaAsset {
  final String id;
  String path;
  final String type; // e.g., 'video', 'audio', 'image'
  final double durationSeconds;
  bool isMissing;
  List<double>? waveformPeaks;
  final DateTime dateAdded;

  MediaAsset({
    required this.id,
    required this.path,
    required this.type,
    this.durationSeconds = 0.0,
    this.isMissing = false,
    this.waveformPeaks,
    DateTime? dateAdded,
  }) : dateAdded = dateAdded ?? DateTime.now();

  MediaAsset copyWith({
    String? id,
    String? path,
    String? type,
    double? durationSeconds,
    bool? isMissing,
    List<double>? waveformPeaks,
    DateTime? dateAdded,
  }) {
    return MediaAsset(
      id: id ?? this.id,
      path: path ?? this.path,
      type: type ?? this.type,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      isMissing: isMissing ?? this.isMissing,
      waveformPeaks: waveformPeaks ?? this.waveformPeaks,
      dateAdded: dateAdded ?? this.dateAdded,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'type': type,
    'durationSeconds': durationSeconds,
    if (waveformPeaks != null) 'waveformPeaks': waveformPeaks,
    'dateAdded': dateAdded.toIso8601String(),
  };

  factory MediaAsset.fromJson(Map<String, dynamic> json) {
    return MediaAsset(
      id: json['id'] as String,
      path: json['path'] as String,
      type: json['type'] as String,
      durationSeconds: (json['durationSeconds'] as num?)?.toDouble() ?? 0.0,
      waveformPeaks: (json['waveformPeaks'] as List<dynamic>?)
          ?.map((e) => (e as num).toDouble())
          .toList(),
      dateAdded: json['dateAdded'] != null
          ? DateTime.tryParse(json['dateAdded'] as String)
          : null,
    );
  }
}

class TimelineTrack {
  final String id;
  final String type; // 'video', 'audio', 'caption', 'text'
  final List<TimelineClip> clips;
  bool isMuted;
  bool isLocked;
  bool isHidden;
  double volume;

  TimelineTrack({
    required this.id,
    required this.type,
    required this.clips,
    this.isMuted = false,
    this.isLocked = false,
    this.isHidden = false,
    this.volume = 1.0,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'clips': clips.map((e) => e.toJson()).toList(),
    'isMuted': isMuted,
    'isLocked': isLocked,
    'isHidden': isHidden,
    'volume': volume,
  };

  factory TimelineTrack.fromJson(Map<String, dynamic> json) {
    return TimelineTrack(
      id: json['id'] as String,
      type: json['type'] as String,
      clips:
          (json['clips'] as List<dynamic>?)
              ?.map((e) => TimelineClip.fromJson(e as Map<String, dynamic>))
              .toList() ??
          [],
      isMuted: json['isMuted'] as bool? ?? false,
      isLocked: json['isLocked'] as bool? ?? false,
      isHidden: json['isHidden'] as bool? ?? false,
      volume: (json['volume'] as num?)?.toDouble() ?? 1.0,
    );
  }
}

class TimelineClip {
  final String id;
  final String mediaAssetId;
  final double sourceStartTime;
  final double sourceDuration;
  final double timelineStartTime;

  // Video / Visual Transform Properties
  final double posX;
  final double posY;
  final double scale;
  final double rotation;
  final double opacity;
  final double playbackSpeed;

  // Audio Properties
  final double volume;
  final bool isMuted;
  final double fadeInSeconds;
  final double fadeOutSeconds;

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
    this.posX = 0.0,
    this.posY = 0.0,
    this.scale = 1.0,
    this.rotation = 0.0,
    this.opacity = 1.0,
    this.playbackSpeed = 1.0,
    this.volume = 1.0,
    this.isMuted = false,
    this.fadeInSeconds = 0.0,
    this.fadeOutSeconds = 0.0,
    this.captionConfig,
    this.textConfig,
    this.effectConfig,
  });

  /// The effective duration of this clip on the timeline, taking into account [playbackSpeed].
  ///
  /// Mathematical definition: `timelineDuration = sourceDuration / playbackSpeed`.
  /// When [playbackSpeed] <= 0, falls back safely to [sourceDuration].
  double get timelineDuration {
    final speed = playbackSpeed > 0 ? playbackSpeed : 1.0;
    return sourceDuration / speed;
  }

  /// The end timestamp of this clip on the timeline.
  double get timelineEndTime => timelineStartTime + timelineDuration;

  TimelineClip copyWith({
    String? id,
    String? mediaAssetId,
    double? sourceStartTime,
    double? sourceDuration,
    double? timelineStartTime,
    double? posX,
    double? posY,
    double? scale,
    double? rotation,
    double? opacity,
    double? playbackSpeed,
    double? volume,
    bool? isMuted,
    double? fadeInSeconds,
    double? fadeOutSeconds,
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
      posX: posX ?? this.posX,
      posY: posY ?? this.posY,
      scale: scale ?? this.scale,
      rotation: rotation ?? this.rotation,
      opacity: opacity ?? this.opacity,
      playbackSpeed: playbackSpeed ?? this.playbackSpeed,
      volume: volume ?? this.volume,
      isMuted: isMuted ?? this.isMuted,
      fadeInSeconds: fadeInSeconds ?? this.fadeInSeconds,
      fadeOutSeconds: fadeOutSeconds ?? this.fadeOutSeconds,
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
    'posX': posX,
    'posY': posY,
    'scale': scale,
    'rotation': rotation,
    'opacity': opacity,
    'playbackSpeed': playbackSpeed,
    'volume': volume,
    'isMuted': isMuted,
    'fadeInSeconds': fadeInSeconds,
    'fadeOutSeconds': fadeOutSeconds,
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
      posX: (json['posX'] as num?)?.toDouble() ?? 0.0,
      posY: (json['posY'] as num?)?.toDouble() ?? 0.0,
      scale: (json['scale'] as num?)?.toDouble() ?? 1.0,
      rotation: (json['rotation'] as num?)?.toDouble() ?? 0.0,
      opacity: (json['opacity'] as num?)?.toDouble() ?? 1.0,
      playbackSpeed: (json['playbackSpeed'] as num?)?.toDouble() ?? 1.0,
      volume: (json['volume'] as num?)?.toDouble() ?? 1.0,
      isMuted: json['isMuted'] as bool? ?? false,
      fadeInSeconds: (json['fadeInSeconds'] as num?)?.toDouble() ?? 0.0,
      fadeOutSeconds: (json['fadeOutSeconds'] as num?)?.toDouble() ?? 0.0,
      captionConfig: json['captionConfig'] != null
          ? CaptionSegment.fromJson(
              json['captionConfig'] as Map<String, dynamic>,
            )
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
  final String alignment; // 'left', 'center', 'right'

  TextOverlay({
    required this.text,
    this.fontFamily = 'Arial',
    this.fontSize = 24.0,
    this.colorHex = '#FFFFFF',
    this.xPos = 0.5, // Center default
    this.yPos = 0.5,
    this.alignment = 'center',
  });

  TextOverlay copyWith({
    String? text,
    String? fontFamily,
    double? fontSize,
    String? colorHex,
    double? xPos,
    double? yPos,
    String? alignment,
  }) {
    return TextOverlay(
      text: text ?? this.text,
      fontFamily: fontFamily ?? this.fontFamily,
      fontSize: fontSize ?? this.fontSize,
      colorHex: colorHex ?? this.colorHex,
      xPos: xPos ?? this.xPos,
      yPos: yPos ?? this.yPos,
      alignment: alignment ?? this.alignment,
    );
  }

  Map<String, dynamic> toJson() => {
    'text': text,
    'fontFamily': fontFamily,
    'fontSize': fontSize,
    'colorHex': colorHex,
    'xPos': xPos,
    'yPos': yPos,
    'alignment': alignment,
  };

  factory TextOverlay.fromJson(Map<String, dynamic> json) {
    return TextOverlay(
      text: json['text'] as String,
      fontFamily: json['fontFamily'] as String? ?? 'Arial',
      fontSize: (json['fontSize'] as num?)?.toDouble() ?? 24.0,
      colorHex: json['colorHex'] as String? ?? '#FFFFFF',
      xPos: (json['xPos'] as num?)?.toDouble() ?? 0.5,
      yPos: (json['yPos'] as num?)?.toDouble() ?? 0.5,
      alignment: json['alignment'] as String? ?? 'center',
    );
  }
}

class EffectConfig {
  final String type; // e.g., 'blur', 'grayscale'
  final Map<String, dynamic> parameters;

  EffectConfig({required this.type, this.parameters = const {}});

  Map<String, dynamic> toJson() => {'type': type, 'parameters': parameters};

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
