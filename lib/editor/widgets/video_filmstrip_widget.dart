import 'dart:io';
import 'package:flutter/material.dart';
import '../services/video_thumbnail_service.dart';

/// Metadata for an individual thumbnail tile in the filmstrip.
class FilmstripTileData {
  final int index;
  final double sourceTimeSeconds;
  final int quantizedMs;

  const FilmstripTileData({
    required this.index,
    required this.sourceTimeSeconds,
    required this.quantizedMs,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FilmstripTileData &&
          runtimeType == other.runtimeType &&
          index == other.index &&
          quantizedMs == other.quantizedMs;

  @override
  int get hashCode => Object.hash(index, quantizedMs);
}

/// Standalone video filmstrip widget that displays a horizontal sequence of
/// representative video frames inside a timeline clip.
///
/// Features:
/// - Adapts tile count and positions dynamically to clip duration, zoom, and width.
/// - Calculates source timestamps accurately for trimmed clips and playback speeds.
/// - Uses [VideoThumbnailService] for asynchronous, non-blocking thumbnail extraction and caching.
/// - Renders lightweight placeholders while thumbnails are loading or unavailable.
/// - Protects against widget disposal and input changes with load generation counters.
/// - Strictly clips tiles to its bounding box.
class VideoFilmstripWidget extends StatefulWidget {
  final String filePath;
  final String mediaAssetId;
  final double sourceStartTime;
  final double sourceDuration;
  final double timelineDuration;
  final double pixelsPerSecond;
  final double zoomLevel;
  final double playbackSpeed;
  final double thumbnailHeight;
  final double targetTileWidth;
  final int quantizationIntervalMs;
  final BorderRadius? borderRadius;
  final Color? placeholderColor;
  final Color? overlayColor;
  final VideoThumbnailService? thumbnailService;
  @visibleForTesting
  final String Function(File)? signatureProvider;

  const VideoFilmstripWidget({
    super.key,
    required this.filePath,
    required this.mediaAssetId,
    this.sourceStartTime = 0.0,
    required this.sourceDuration,
    required this.timelineDuration,
    required this.pixelsPerSecond,
    required this.zoomLevel,
    this.playbackSpeed = 1.0,
    this.thumbnailHeight = 52.0,
    this.targetTileWidth = 80.0,
    this.quantizationIntervalMs = 500,
    this.borderRadius,
    this.placeholderColor,
    this.overlayColor,
    this.thumbnailService,
    this.signatureProvider,
  });

  /// Pure helper to compute tile positions and source timestamps from clip geometry.
  static List<FilmstripTileData> calculateTileData({
    required double clipWidth,
    required double sourceStartTime,
    required double sourceDuration,
    required double timelineDuration,
    required double effectivePixelsPerSecond,
    double playbackSpeed = 1.0,
    double targetTileWidth = 80.0,
    int quantizationIntervalMs = 500,
  }) {
    if (clipWidth <= 0 || timelineDuration <= 0 || effectivePixelsPerSecond <= 0) {
      return const [];
    }

    final double speed = playbackSpeed > 0 ? playbackSpeed : 1.0;
    final int tileCount = (clipWidth / targetTileWidth).ceil().clamp(1, 200);
    final List<FilmstripTileData> tiles = [];

    for (int i = 0; i < tileCount; i++) {
      final double tileCenterX = (i + 0.5) * targetTileWidth;
      final double timelineOffset =
          (tileCenterX / effectivePixelsPerSecond).clamp(0.0, timelineDuration);
      final double sourceOffset =
          (timelineOffset * speed).clamp(0.0, sourceDuration);
      final double sourceTime = sourceStartTime + sourceOffset;

      final int quantizedMs = VideoThumbnailService.quantizeTimestampMs(
        sourceTime,
        intervalMs: quantizationIntervalMs,
      );

      tiles.add(FilmstripTileData(
        index: i,
        sourceTimeSeconds: sourceTime,
        quantizedMs: quantizedMs,
      ));
    }

    return tiles;
  }

  @override
  State<VideoFilmstripWidget> createState() => _VideoFilmstripWidgetState();
}

class _VideoFilmstripWidgetState extends State<VideoFilmstripWidget> {
  late VideoThumbnailService _service;
  int _loadGeneration = 0;
  List<FilmstripTileData> _tiles = const [];
  final Map<int, String> _tilePaths = {};

  @override
  void initState() {
    super.initState();
    _service = widget.thumbnailService ?? VideoThumbnailService();
    _updateTilesAndFetch();
  }

  @override
  void didUpdateWidget(VideoFilmstripWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.thumbnailService != null) {
      _service = widget.thumbnailService!;
    }

    final bool geometryChanged =
        oldWidget.filePath != widget.filePath ||
        oldWidget.mediaAssetId != widget.mediaAssetId ||
        oldWidget.sourceStartTime != widget.sourceStartTime ||
        oldWidget.sourceDuration != widget.sourceDuration ||
        oldWidget.timelineDuration != widget.timelineDuration ||
        oldWidget.pixelsPerSecond != widget.pixelsPerSecond ||
        oldWidget.zoomLevel != widget.zoomLevel ||
        oldWidget.playbackSpeed != widget.playbackSpeed ||
        oldWidget.thumbnailHeight != widget.thumbnailHeight ||
        oldWidget.targetTileWidth != widget.targetTileWidth ||
        oldWidget.quantizationIntervalMs != widget.quantizationIntervalMs;

    if (geometryChanged) {
      _loadGeneration++;
      _updateTilesAndFetch();
    }
  }

  @override
  void dispose() {
    _loadGeneration++;
    super.dispose();
  }

  void _updateTilesAndFetch() {
    final double effectivePixels = widget.pixelsPerSecond * widget.zoomLevel;
    final double clipWidth =
        (widget.timelineDuration * effectivePixels).clamp(0.0, double.infinity);

    _tiles = VideoFilmstripWidget.calculateTileData(
      clipWidth: clipWidth,
      sourceStartTime: widget.sourceStartTime,
      sourceDuration: widget.sourceDuration,
      timelineDuration: widget.timelineDuration,
      effectivePixelsPerSecond: effectivePixels,
      playbackSpeed: widget.playbackSpeed,
      targetTileWidth: widget.targetTileWidth,
      quantizationIntervalMs: widget.quantizationIntervalMs,
    );

    _fetchThumbnailsForCurrentTiles();
  }

  void _fetchThumbnailsForCurrentTiles() {
    final int currentGen = _loadGeneration;

    // Prune paths no longer referenced to keep memory clean
    final validQuantizedMs = _tiles.map((t) => t.quantizedMs).toSet();
    _tilePaths.removeWhere((ms, _) => !validQuantizedMs.contains(ms));

    if (_tiles.isEmpty) return;

    // Validate source existence and compute signature once per fetch rather than per tile
    final file = File(widget.filePath);
    if (!file.existsSync()) {
      return;
    }
    final signature =
        (widget.signatureProvider ?? VideoThumbnailService.getSourceSignature)(file);
    final thumbHeight = widget.thumbnailHeight.round();

    for (final tile in _tiles) {
      if (_tilePaths.containsKey(tile.quantizedMs)) {
        continue;
      }

      // Check for an immediate in-memory cache hit first
      final cacheKey = VideoThumbnailService.buildCacheKey(
        assetId: widget.mediaAssetId,
        sourceSignature: signature,
        quantizedMs: tile.quantizedMs,
        thumbnailHeight: thumbHeight,
      );

      final memPath = _service.getCachedThumbnailPath(cacheKey);
      if (memPath != null) {
        _tilePaths[tile.quantizedMs] = memPath;
        continue;
      }

      // Asynchronously request from thumbnail service using precomputed signature
      _service
          .getThumbnail(
            filePath: widget.filePath,
            assetId: widget.mediaAssetId,
            sourceTimeSeconds: tile.sourceTimeSeconds,
            quantizationIntervalMs: widget.quantizationIntervalMs,
            thumbnailHeight: thumbHeight,
            explicitSignature: signature,
          )
          .then((path) {
            if (!mounted || currentGen != _loadGeneration) return;
            if (path != null && File(path).existsSync()) {
              setState(() {
                _tilePaths[tile.quantizedMs] = path;
              });
            }
          })
          .catchError((_) {
            // Service handles errors gracefully without throwing, but safeguard nonetheless
          });
    }
  }

  Widget _buildPlaceholder(int index) {
    return Container(
      key: ValueKey('filmstrip_placeholder_$index'),
      width: widget.targetTileWidth,
      height: widget.thumbnailHeight,
      color: widget.placeholderColor ?? const Color(0xFF1E2235),
      child: const Center(
        child: Icon(
          Icons.movie_creation_outlined,
          size: 16,
          color: Color.fromRGBO(255, 255, 255, 0.25),
        ),
      ),
    );
  }

  Widget _buildTile(FilmstripTileData tile) {
    final path = _tilePaths[tile.quantizedMs];

    if (path == null || !File(path).existsSync()) {
      return _buildPlaceholder(tile.index);
    }

    return SizedBox(
      key: ValueKey('filmstrip_tile_${tile.index}'),
      width: widget.targetTileWidth,
      height: widget.thumbnailHeight,
      child: Image.file(
        File(path),
        fit: BoxFit.cover,
        cacheHeight: (widget.thumbnailHeight * 2).round(),
        filterQuality: FilterQuality.low,
        errorBuilder: (context, error, stackTrace) =>
            _buildPlaceholder(tile.index),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = widget.pixelsPerSecond * widget.zoomLevel;
    final double clipWidth =
        (widget.timelineDuration * effectivePixels).clamp(0.0, double.infinity);

    if (clipWidth <= 0 ||
        widget.sourceDuration <= 0 ||
        widget.timelineDuration <= 0) {
      return const SizedBox.shrink();
    }

    return ClipRRect(
      borderRadius: widget.borderRadius ?? BorderRadius.circular(3),
      child: SizedBox(
        width: clipWidth,
        height: widget.thumbnailHeight,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          fit: StackFit.expand,
          children: [
            // Positioned thumbnail tiles
            for (final tile in _tiles)
              Positioned(
                left: tile.index * widget.targetTileWidth,
                top: 0,
                bottom: 0,
                width: widget.targetTileWidth,
                child: _buildTile(tile),
              ),
            // Semi-transparent overlay to ensure clip text and badges remain legible
            Container(
              color: widget.overlayColor ??
                  const Color.fromRGBO(0, 0, 0, 0.18),
            ),
          ],
        ),
      ),
    );
  }
}
