import 'dart:io';
import 'package:flutter/material.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:path/path.dart' as p;

import '../models/project_models.dart';
import '../services/media_probe_service.dart';
import '../theme/editor_theme.dart';

enum MediaSortOption { name, duration, dateAdded }

enum MediaCategory {
  media,
  audio,
  text,
  effects,
  transitions,
  captions,
  filters,
  adjustments,
}

/// CapCut-inspired dark Media Library panel with horizontal category navigation,
/// asset browsing, searching, filtering, sorting, and multi-file drag-and-drop.
class MediaLibraryPanel extends StatefulWidget {
  final EditorProject? project;
  final VoidCallback onImportMedia;
  final Future<void> Function(List<String> paths) onImportFiles;
  final ValueChanged<MediaAsset> onAddAssetToTimeline;
  final VoidCallback onAddText;
  final ValueChanged<String> onCaptionAction;
  final String? selectedAssetId;
  final ValueChanged<String>? onSelectAsset;

  const MediaLibraryPanel({
    super.key,
    required this.project,
    required this.onImportMedia,
    required this.onImportFiles,
    required this.onAddAssetToTimeline,
    required this.onAddText,
    required this.onCaptionAction,
    this.selectedAssetId,
    this.onSelectAsset,
  });

  @override
  State<MediaLibraryPanel> createState() => _MediaLibraryPanelState();
}

class _MediaLibraryPanelState extends State<MediaLibraryPanel> {
  MediaCategory _activeCategory = MediaCategory.media;
  String _searchQuery = '';
  String _selectedTypeFilter = 'all'; // 'all', 'video', 'audio', 'image'
  MediaSortOption _sortOption = MediaSortOption.name;
  bool _isDraggingOver = false;

  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<MediaAsset> _getFilteredAssets() {
    final assets = widget.project?.mediaAssets ?? [];

    return assets.where((asset) {
      // Category filter: Audio category shows only audio assets
      if (_activeCategory == MediaCategory.audio && asset.type != 'audio') {
        return false;
      }

      // Type pill filter
      if (_selectedTypeFilter != 'all' && asset.type != _selectedTypeFilter) {
        return false;
      }

      // Search query filter
      if (_searchQuery.isNotEmpty) {
        final filename = p.basename(asset.path).toLowerCase();
        if (!filename.contains(_searchQuery.toLowerCase())) {
          return false;
        }
      }

      return true;
    }).toList()
      ..sort((a, b) {
        switch (_sortOption) {
          case MediaSortOption.name:
            return p
                .basename(a.path)
                .toLowerCase()
                .compareTo(p.basename(b.path).toLowerCase());
          case MediaSortOption.duration:
            return b.durationSeconds.compareTo(a.durationSeconds);
          case MediaSortOption.dateAdded:
            return b.dateAdded.compareTo(a.dateAdded);
        }
      });
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: EditorTheme.panelSurface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Horizontal Category Navigation Tabs
          _buildCategoryTabs(),
          const Divider(height: 1, color: EditorTheme.border),

          // 2. Active Category Content
          Expanded(child: _buildCategoryContent()),
        ],
      ),
    );
  }

  Widget _buildCategoryTabs() {
    final categories = [
      (MediaCategory.media, 'Media', Icons.perm_media_outlined),
      (MediaCategory.audio, 'Audio', Icons.music_note_outlined),
      (MediaCategory.text, 'Text', Icons.title_outlined),
      (MediaCategory.effects, 'Effects', Icons.auto_awesome_outlined),
      (MediaCategory.transitions, 'Transitions', Icons.transform_outlined),
      (MediaCategory.captions, 'Captions', Icons.subtitles_outlined),
      (MediaCategory.filters, 'Filters', Icons.filter_vintage_outlined),
      (MediaCategory.adjustments, 'Adjustments', Icons.tune_outlined),
    ];

    return Container(
      height: 48,
      color: EditorTheme.panelSurface,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: categories.map((cat) {
            final isSelected = _activeCategory == cat.$1;
            return InkWell(
              onTap: () {
                setState(() {
                  _activeCategory = cat.$1;
                });
              },
              borderRadius: BorderRadius.circular(4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: isSelected ? EditorTheme.accent : Colors.transparent,
                      width: 2.5,
                    ),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      cat.$3,
                      size: 15,
                      color: isSelected
                          ? EditorTheme.accent
                          : EditorTheme.textSecondary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      cat.$2,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            isSelected ? FontWeight.bold : FontWeight.normal,
                        color: isSelected
                            ? EditorTheme.textPrimary
                            : EditorTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildCategoryContent() {
    switch (_activeCategory) {
      case MediaCategory.media:
      case MediaCategory.audio:
        return _buildMediaLibrarySection();
      case MediaCategory.text:
        return _buildTextSection();
      case MediaCategory.captions:
        return _buildCaptionsSection();
      case MediaCategory.effects:
      case MediaCategory.transitions:
      case MediaCategory.filters:
      case MediaCategory.adjustments:
        return _buildPlaceholderSection(_activeCategory);
    }
  }

  Widget _buildMediaLibrarySection() {
    final filteredAssets = _getFilteredAssets();
    final allAssets = widget.project?.mediaAssets ?? [];

    return DropTarget(
      onDragEntered: (_) => setState(() => _isDraggingOver = true),
      onDragExited: (_) => setState(() => _isDraggingOver = false),
      onDragDone: (details) async {
        setState(() => _isDraggingOver = false);
        final paths = details.files.map((f) => f.path).toList();
        if (paths.isNotEmpty) {
          await widget.onImportFiles(paths);
        }
      },
      child: Container(
        decoration: BoxDecoration(
          border: _isDraggingOver
              ? Border.all(color: EditorTheme.accent, width: 2)
              : null,
          color: _isDraggingOver
              ? EditorTheme.accentSubtle
              : EditorTheme.panelSurface,
        ),
        child: Column(
          children: [
            // Top Controls: Import button & Total count
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Media Library (${allAssets.length})',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                        color: EditorTheme.textPrimary,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add, size: 18),
                    tooltip: 'Import Asset',
                    color: EditorTheme.accent,
                    onPressed: widget.onImportMedia,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 6),
              child: Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: widget.onImportMedia,
                      icon: const Icon(Icons.add, size: 16),
                      label: Text(
                        _activeCategory == MediaCategory.audio
                            ? 'Import Audio'
                            : 'Import Files',
                        style: const TextStyle(fontSize: 12),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: EditorTheme.secondarySurface,
                        foregroundColor: EditorTheme.textPrimary,
                        elevation: 0,
                        side: const BorderSide(color: EditorTheme.border),
                        padding: const EdgeInsets.symmetric(vertical: 8),
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Search Bar & Sort Dropdown
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 32,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (val) => setState(() => _searchQuery = val),
                        style: const TextStyle(
                          fontSize: 12,
                          color: EditorTheme.textPrimary,
                        ),
                        decoration: InputDecoration(
                          hintText: 'Search assets...',
                          hintStyle: const TextStyle(
                            fontSize: 11,
                            color: EditorTheme.textMuted,
                          ),
                          prefixIcon: const Icon(
                            Icons.search,
                            size: 14,
                            color: EditorTheme.textMuted,
                          ),
                          suffixIcon: _searchQuery.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(Icons.clear, size: 14),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _searchQuery = '');
                                  },
                                  padding: EdgeInsets.zero,
                                )
                              : null,
                          filled: true,
                          fillColor: EditorTheme.secondarySurface,
                          contentPadding: const EdgeInsets.symmetric(vertical: 6),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(4),
                            borderSide:
                                const BorderSide(color: EditorTheme.border),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(4),
                            borderSide:
                                const BorderSide(color: EditorTheme.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(4),
                            borderSide:
                                const BorderSide(color: EditorTheme.accent),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<MediaSortOption>(
                    tooltip: 'Sort By',
                    initialValue: _sortOption,
                    onSelected: (opt) => setState(() => _sortOption = opt),
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: MediaSortOption.name,
                        child: Text('Name (A-Z)', style: TextStyle(fontSize: 12)),
                      ),
                      const PopupMenuItem(
                        value: MediaSortOption.duration,
                        child: Text('Duration', style: TextStyle(fontSize: 12)),
                      ),
                      const PopupMenuItem(
                        value: MediaSortOption.dateAdded,
                        child: Text('Date Added', style: TextStyle(fontSize: 12)),
                      ),
                    ],
                    child: Container(
                      height: 32,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      decoration: BoxDecoration(
                        color: EditorTheme.secondarySurface,
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: EditorTheme.border),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.sort, size: 14, color: EditorTheme.textSecondary),
                          SizedBox(width: 4),
                          Icon(Icons.arrow_drop_down, size: 14, color: EditorTheme.textSecondary),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Type Filter Pills (only show in 'Media' category)
            if (_activeCategory == MediaCategory.media)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _buildFilterPill('all', 'All (${allAssets.length})'),
                      const SizedBox(width: 6),
                      _buildFilterPill(
                        'video',
                        'Video (${allAssets.where((a) => a.type == 'video').length})',
                      ),
                      const SizedBox(width: 6),
                      _buildFilterPill(
                        'audio',
                        'Audio (${allAssets.where((a) => a.type == 'audio').length})',
                      ),
                      const SizedBox(width: 6),
                      _buildFilterPill(
                        'image',
                        'Image (${allAssets.where((a) => a.type == 'image').length})',
                      ),
                    ],
                  ),
                ),
              ),

            const Divider(height: 1, color: EditorTheme.border),

            // Asset Grid / List
            Expanded(
              child: filteredAssets.isEmpty
                  ? _buildEmptyState(allAssets.isEmpty)
                  : ListView.builder(
                      padding: const EdgeInsets.all(8),
                      itemCount: filteredAssets.length,
                      itemBuilder: (context, index) {
                        final asset = filteredAssets[index];
                        return _buildAssetCard(asset);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFilterPill(String typeKey, String label) {
    final isSelected = _selectedTypeFilter == typeKey;
    return InkWell(
      onTap: () => setState(() => _selectedTypeFilter = typeKey),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: isSelected ? EditorTheme.accent : EditorTheme.secondarySurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: isSelected ? EditorTheme.accent : EditorTheme.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            color: isSelected ? const Color(0xFF121417) : EditorTheme.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(bool noAssetsAtAll) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(12.0),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(
              color: EditorTheme.borderLight,
              style: BorderStyle.solid,
            ),
            borderRadius: BorderRadius.circular(8),
            color: EditorTheme.secondarySurface.withAlpha(80),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _isDraggingOver
                    ? Icons.file_download
                    : Icons.cloud_upload_outlined,
                size: 28,
                color: _isDraggingOver
                    ? EditorTheme.accent
                    : EditorTheme.textMuted,
              ),
              const SizedBox(height: 6),
              Text(
                _isDraggingOver
                    ? 'Drop files to import'
                    : (noAssetsAtAll
                        ? 'No media imported.\nClick "Import Media" to add video, audio, or images.'
                        : 'No matching media assets found'),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: EditorTheme.textSecondary,
                  fontSize: 11,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Supports MP4, MOV, MKV, MP3, WAV, PNG, JPG',
                textAlign: TextAlign.center,
                style: TextStyle(color: EditorTheme.textMuted, fontSize: 9),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAssetCard(MediaAsset asset) {
    final filename = p.basename(asset.path);
    final isSelected = widget.selectedAssetId == asset.id;
    final isMissing = asset.isMissing || !File(asset.path).existsSync();

    IconData typeIcon = Icons.movie_outlined;
    Color typeColor = Colors.blueAccent;
    if (asset.type == 'audio') {
      typeIcon = Icons.audiotrack_outlined;
      typeColor = Colors.orangeAccent;
    } else if (asset.type == 'image') {
      typeIcon = Icons.image_outlined;
      typeColor = Colors.greenAccent;
    }

    final cardContent = Container(
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: isSelected ? EditorTheme.surfaceActive : EditorTheme.secondarySurface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: isSelected
              ? EditorTheme.accent
              : (isMissing ? EditorTheme.danger : EditorTheme.border),
          width: isSelected ? 1.5 : 1.0,
        ),
      ),
      child: InkWell(
        onTap: () {
          widget.onSelectAsset?.call(asset.id);
        },
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.all(6.0),
          child: Row(
            children: [
              // Thumbnail / Icon
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: const Color(0xFF1E2025),
                  borderRadius: BorderRadius.circular(4),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (asset.type == 'image' && !isMissing)
                      Image.file(
                        File(asset.path),
                        fit: BoxFit.cover,
                        width: 44,
                        height: 44,
                        errorBuilder: (context, error, stackTrace) =>
                            Icon(typeIcon, color: typeColor, size: 20),
                      )
                    else
                      Icon(typeIcon, color: typeColor, size: 22),
                    if (isMissing)
                      Container(
                        color: Colors.black54,
                        child: const Icon(
                          Icons.warning_amber_rounded,
                          color: EditorTheme.danger,
                          size: 20,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Title, Duration, and Type badge
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message: filename,
                      child: Text(
                        filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: isMissing
                              ? EditorTheme.danger
                              : EditorTheme.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      runSpacing: 2,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: typeColor.withAlpha(40),
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            asset.type.toUpperCase(),
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                              color: typeColor,
                            ),
                          ),
                        ),
                        Text(
                          asset.type == 'image'
                              ? 'Image'
                              : MediaProbeService.formatDuration(
                                  asset.durationSeconds,
                                ),
                          style: const TextStyle(
                            fontSize: 10,
                            color: EditorTheme.textSecondary,
                          ),
                        ),
                        if (isMissing)
                          const Text(
                            '[Missing]',
                            style: TextStyle(
                              fontSize: 10,
                              color: EditorTheme.danger,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              // Quick Add to Timeline Button
              IconButton(
                icon: const Icon(Icons.add_circle_outline, size: 18),
                tooltip: 'Add to timeline at playhead',
                color: EditorTheme.accent,
                onPressed: () => widget.onAddAssetToTimeline(asset),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              ),
            ],
          ),
        ),
      ),
    );

    return Draggable<MediaAsset>(
      data: asset,
      feedback: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(6),
        color: EditorTheme.panelSurface,
        child: Container(
          width: 180,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: EditorTheme.secondarySurface,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: EditorTheme.accent, width: 1.5),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(typeIcon, color: EditorTheme.accent, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: EditorTheme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.35, child: cardContent),
      child: cardContent,
    );
  }

  Widget _buildTextSection() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: EditorTheme.secondarySurface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: EditorTheme.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.title, color: EditorTheme.accent, size: 18),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Default Text Overlay',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: EditorTheme.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                const Text(
                  'Add a customizable text clip to the text track at the current playhead position.',
                  style: TextStyle(fontSize: 11, color: EditorTheme.textSecondary),
                ),
                const SizedBox(height: 10),
                ElevatedButton.icon(
                  onPressed: widget.onAddText,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Add Text Clip', style: TextStyle(fontSize: 12)),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: EditorTheme.accent,
                    foregroundColor: const Color(0xFF121417),
                    elevation: 0,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCaptionsSection() {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildActionCard(
            title: 'Import SRT Subtitles',
            subtitle: 'Import existing .srt subtitle files to the caption track',
            icon: Icons.subtitles_outlined,
            buttonLabel: 'Import SRT...',
            onPressed: () => widget.onCaptionAction('import_srt'),
          ),
          const SizedBox(height: 10),
          _buildActionCard(
            title: 'Import from AI Clip Studio',
            subtitle: 'Import transcripts generated in AI Clip Studio',
            icon: Icons.auto_awesome_outlined,
            buttonLabel: 'Import AI Transcripts',
            onPressed: () => widget.onCaptionAction('import_ai'),
          ),
          const SizedBox(height: 10),
          _buildActionCard(
            title: 'Import Whisper JSON',
            subtitle: 'Import timestamps from OpenAI Whisper JSON output',
            icon: Icons.description_outlined,
            buttonLabel: 'Import Whisper...',
            onPressed: () => widget.onCaptionAction('import_whisper'),
          ),
        ],
      ),
    );
  }

  Widget _buildActionCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required String buttonLabel,
    required VoidCallback onPressed,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: EditorTheme.secondarySurface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: EditorTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: EditorTheme.accent, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: EditorTheme.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(fontSize: 10, color: EditorTheme.textSecondary),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: onPressed,
            icon: const Icon(Icons.file_upload_outlined, size: 14),
            label: Text(buttonLabel, style: const TextStyle(fontSize: 11)),
            style: OutlinedButton.styleFrom(
              foregroundColor: EditorTheme.textPrimary,
              side: const BorderSide(color: EditorTheme.borderLight),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPlaceholderSection(MediaCategory category) {
    String title = 'Effects';
    String desc =
        'Video and audio effects engine is planned for a future milestone.';
    IconData icon = Icons.auto_awesome_outlined;

    switch (category) {
      case MediaCategory.effects:
        title = 'Effects';
        desc =
            'Video and audio effects engine is scheduled for an upcoming milestone.';
        icon = Icons.auto_awesome_outlined;
        break;
      case MediaCategory.transitions:
        title = 'Transitions';
        desc =
            'Crossfade, wipe, and visual transitions are scheduled for an upcoming milestone.';
        icon = Icons.transform_outlined;
        break;
      case MediaCategory.filters:
        title = 'Filters & LUTs';
        desc =
            'Color grading presets and LUT filters are scheduled for an upcoming milestone.';
        icon = Icons.filter_vintage_outlined;
        break;
      case MediaCategory.adjustments:
        title = 'Adjustments';
        desc =
            'Color correction, exposure, and saturation adjustment layers are scheduled for an upcoming milestone.';
        icon = Icons.tune_outlined;
        break;
      default:
        break;
    }

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24.0),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: EditorTheme.secondarySurface,
                shape: BoxShape.circle,
                border: Border.all(color: EditorTheme.border),
              ),
              child: Icon(icon, size: 32, color: EditorTheme.textSecondary),
            ),
            const SizedBox(height: 14),
            Text(
              title,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.bold,
                color: EditorTheme.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              desc,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 11,
                color: EditorTheme.textMuted,
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: EditorTheme.secondarySurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: EditorTheme.border),
              ),
              child: const Text(
                'Coming in future milestone',
                style: TextStyle(
                  fontSize: 10,
                  color: EditorTheme.accent,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
