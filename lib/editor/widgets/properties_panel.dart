import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../controllers/timeline_controller.dart';
import '../models/project_models.dart';
import '../theme/editor_theme.dart';

class PropertiesPanel extends StatefulWidget {
  final TimelineController controller;
  final VoidCallback? onRequestEditorFocus;

  const PropertiesPanel({
    super.key,
    required this.controller,
    this.onRequestEditorFocus,
  });

  @override
  State<PropertiesPanel> createState() => _PropertiesPanelState();
}

class _PropertiesPanelState extends State<PropertiesPanel> {
  // Local controllers for text editing to avoid focus/cursor jump issues
  TextEditingController? _textOverlayController;
  TextEditingController? _captionTextController;
  TextEditingController? _projectNameController;
  final FocusNode _textOverlayFocusNode = FocusNode(debugLabel: 'TextOverlayField');
  final FocusNode _captionFocusNode = FocusNode(debugLabel: 'CaptionTextField');
  final FocusNode _projectNameFocusNode = FocusNode(debugLabel: 'ProjectNameField');
  String? _lastTrackedClipId;
  String? _lastTrackedProjectId;

  @override
  void initState() {
    super.initState();
    _textOverlayFocusNode.addListener(_onTextOverlayFocusChanged);
    _captionFocusNode.addListener(_onCaptionFocusChanged);
    _projectNameFocusNode.addListener(_onProjectNameFocusChanged);
  }

  void _onTextOverlayFocusChanged() {
    if (!_textOverlayFocusNode.hasFocus) {
      widget.controller.commitPropertyEdit(sessionKey: 'text_content');
    }
  }

  void _onCaptionFocusChanged() {
    if (!_captionFocusNode.hasFocus) {
      widget.controller.commitPropertyEdit(sessionKey: 'caption_text');
    }
  }

  void _onProjectNameFocusChanged() {
    if (!_projectNameFocusNode.hasFocus) {
      _commitProjectName();
    }
  }

  void _commitProjectName() {
    final project = widget.controller.project;
    final controller = _projectNameController;
    if (project == null || controller == null) return;

    final trimmed = controller.text.trim();
    if (trimmed.isNotEmpty) {
      widget.controller.updateProjectName(trimmed);
    }
    if (controller.text != project.name) {
      controller.value = TextEditingValue(
        text: project.name,
        selection: TextSelection.collapsed(offset: project.name.length),
      );
    }
  }

  @override
  void dispose() {
    widget.controller.commitPropertyEdit(notify: false);
    _textOverlayFocusNode.removeListener(_onTextOverlayFocusChanged);
    _captionFocusNode.removeListener(_onCaptionFocusChanged);
    _projectNameFocusNode.removeListener(_onProjectNameFocusChanged);
    _textOverlayFocusNode.dispose();
    _captionFocusNode.dispose();
    _projectNameFocusNode.dispose();
    _textOverlayController?.dispose();
    _captionTextController?.dispose();
    _projectNameController?.dispose();
    super.dispose();
  }

  void _syncControllers(TimelineClip? selectedClip, EditorProject? project) {
    if (selectedClip != null && selectedClip.id != _lastTrackedClipId) {
      _lastTrackedClipId = selectedClip.id;
      _textOverlayController?.dispose();
      _textOverlayController = TextEditingController(
        text: selectedClip.textConfig?.text ?? '',
      );
      _captionTextController?.dispose();
      _captionTextController = TextEditingController(
        text: selectedClip.captionConfig?.text ?? '',
      );
    } else if (selectedClip != null) {
      final overlayText = selectedClip.textConfig?.text ?? '';
      if (_textOverlayController != null &&
          _textOverlayController!.text != overlayText &&
          !_textOverlayFocusNode.hasFocus) {
        _textOverlayController!.value = TextEditingValue(
          text: overlayText,
          selection: TextSelection.collapsed(offset: overlayText.length),
        );
      }

      final captionText = selectedClip.captionConfig?.text ?? '';
      if (_captionTextController != null &&
          _captionTextController!.text != captionText &&
          !_captionFocusNode.hasFocus) {
        _captionTextController!.value = TextEditingValue(
          text: captionText,
          selection: TextSelection.collapsed(offset: captionText.length),
        );
      }
    } else {
      _lastTrackedClipId = null;
    }

    if (project != null) {
      final bool projectChanged = _lastTrackedProjectId != project.id;
      if (_projectNameController == null) {
        _lastTrackedProjectId = project.id;
        _projectNameController = TextEditingController(text: project.name);
      } else if (projectChanged) {
        _lastTrackedProjectId = project.id;
        _projectNameController!.value = TextEditingValue(
          text: project.name,
          selection: TextSelection.collapsed(offset: project.name.length),
        );
      } else if (!_projectNameFocusNode.hasFocus &&
          _projectNameController!.text != project.name) {
        _projectNameController!.value = TextEditingValue(
          text: project.name,
          selection: TextSelection.collapsed(offset: project.name.length),
        );
      }
    } else {
      _lastTrackedProjectId = null;
    }
  }

  void _restoreEditorFocus({bool postFrame = false}) {
    final callback = widget.onRequestEditorFocus;
    if (callback == null) return;
    if (postFrame) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          callback();
        }
      });
    } else {
      callback();
    }
  }

  KeyEventResult _handlePanelEscapeKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      if (_projectNameFocusNode.hasFocus) {
        _commitProjectName();
        _projectNameFocusNode.unfocus();
      } else {
        widget.controller.commitPropertyEdit();
        FocusManager.instance.primaryFocus?.unfocus();
      }
      _restoreEditorFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handlePanelEscapeKey,
      child: ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final project = widget.controller.project;
        final selectedClip = widget.controller.getSelectedClip();
        final selectedTrack = widget.controller.getTrackForSelectedClip();

        _syncControllers(selectedClip, project);

        return Material(
          color: EditorTheme.panelSurface,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                color: EditorTheme.secondarySurface,
                child: Row(
                  children: [
                    const Icon(Icons.tune, size: 18, color: EditorTheme.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              selectedClip == null
                                  ? 'Project Settings'
                                  : 'Properties: ${selectedTrack?.type.toUpperCase() ?? "CLIP"}',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                                color: EditorTheme.textPrimary,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (widget.controller.selectedClipCount > 1) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: EditorTheme.accent.withAlpha(50),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: EditorTheme.accent.withAlpha(120),
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                '${widget.controller.selectedClipCount} clips selected',
                                style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: EditorTheme.accent,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: selectedClip == null
                      ? _buildProjectSettings(project)
                      : _buildClipInspector(selectedClip, selectedTrack!),
                ),
              ),
            ],
          ),
        );
      },
      ),
    );
  }

  Widget _buildProjectSettings(EditorProject? project) {
    if (project == null) {
      return const Center(child: Text('No project loaded'));
    }

    double totalDuration = 0.0;
    for (final track in project.tracks) {
      for (final clip in track.clips) {
        final end = clip.timelineEndTime;
        if (end > totalDuration) totalDuration = end;
      }
    }

    final videoTracks = project.tracks.where((t) => t.type == 'video').length;
    final audioTracks = project.tracks.where((t) => t.type == 'audio').length;
    final otherTracks = project.tracks.length - videoTracks - audioTracks;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('Project Overview'),
        TextField(
          controller: _projectNameController,
          focusNode: _projectNameFocusNode,
          decoration: const InputDecoration(
            labelText: 'Project Name',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          onChanged: (value) {
            final trimmed = value.trim();
            if (trimmed.isNotEmpty) {
              widget.controller.updateProjectName(trimmed);
            }
          },
          onSubmitted: (_) {
            _commitProjectName();
            _projectNameFocusNode.unfocus();
            _restoreEditorFocus();
          },
        ),
        const SizedBox(height: 12),
        _buildPropertyRow('Format Version', 'v${project.formatVersion}'),
        _buildPropertyRow(
          'Total Duration',
          '${totalDuration.toStringAsFixed(2)}s',
        ),
        _buildPropertyRow('Media Assets', '${project.mediaAssets.length}'),
        _buildPropertyRow(
          'Tracks',
          '${project.tracks.length} ($videoTracks video, $audioTracks audio, $otherTracks other)',
        ),
        const SizedBox(height: 16),
        _buildSectionHeader('Export Configuration'),
        _buildPropertyRow(
          'Resolution',
          '${project.exportSettings?.resolutionWidth ?? 1920} x ${project.exportSettings?.resolutionHeight ?? 1080}',
        ),
        _buildPropertyRow(
          'Framerate',
          '${project.exportSettings?.fps ?? 30} fps',
        ),
        _buildPropertyRow(
          'Format',
          project.exportSettings?.format.toUpperCase() ?? 'MP4',
        ),
      ],
    );
  }

  Widget _buildClipInspector(TimelineClip clip, TimelineTrack track) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (track.isLocked)
          Container(
            padding: const EdgeInsets.all(8),
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: Colors.amber[100],
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: Colors.amber),
            ),
            child: const Row(
              children: [
                Icon(Icons.lock, size: 16, color: Colors.orange),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Track is locked. Properties are read-only.',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.orange,
                    ),
                  ),
                ),
              ],
            ),
          ),

        if (track.type == 'video')
          ..._buildVideoClipFields(clip, track)
        else if (track.type == 'audio')
          ..._buildAudioClipFields(clip, track)
        else if (track.type == 'caption' || clip.captionConfig != null)
          ..._buildCaptionClipFields(clip, track)
        else if (track.type == 'text' || clip.textConfig != null)
          ..._buildTextClipFields(clip, track)
        else
          ..._buildGenericClipFields(clip, track),
      ],
    );
  }

  List<Widget> _buildVideoClipFields(TimelineClip clip, TimelineTrack track) {
    final startTime = clip.timelineStartTime;
    final timelineDuration = clip.timelineDuration;
    final endTime = clip.timelineEndTime;
    final sourceIn = clip.sourceStartTime;
    final sourceDuration = clip.sourceDuration;
    final sourceOut = sourceIn + sourceDuration;

    return [
      _buildSectionHeader('Timing & Bounds'),
      _buildPropertyRow('Start Time', '${startTime.toStringAsFixed(2)}s'),
      _buildPropertyRow('End Time', '${endTime.toStringAsFixed(2)}s'),
      _buildPropertyRow('Timeline Duration', '${timelineDuration.toStringAsFixed(2)}s'),
      _buildPropertyRow('Source Duration', '${sourceDuration.toStringAsFixed(2)}s'),
      _buildPropertyRow('Source In', '${sourceIn.toStringAsFixed(2)}s'),
      _buildPropertyRow('Source Out', '${sourceOut.toStringAsFixed(2)}s'),
      const SizedBox(height: 12),
      _buildSectionHeader('Transform'),
      _buildSliderRow(
        'Position X',
        clip.posX,
        -1.0,
        1.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(posX: val),
        defaultValue: 0.0,
      ),
      _buildSliderRow(
        'Position Y',
        clip.posY,
        -1.0,
        1.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(posY: val),
        defaultValue: 0.0,
      ),
      _buildSliderRow(
        'Scale',
        clip.scale,
        0.1,
        3.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(scale: val),
        defaultValue: 1.0,
      ),
      _buildSliderRow(
        'Rotation',
        clip.rotation,
        -180.0,
        180.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(rotation: val),
        defaultValue: 0.0,
      ),
      _buildSliderRow(
        'Opacity',
        clip.opacity,
        0.0,
        1.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(opacity: val),
        defaultValue: 1.0,
      ),
      const SizedBox(height: 12),
      _buildSectionHeader('Playback & Audio'),
      _buildSliderRow(
        'Speed',
        clip.playbackSpeed.clamp(0.25, 2.0),
        0.25,
        2.0,
        track.isLocked,
        clip,
        (val) {
          final latestClip = widget.controller.getSelectedClip() ?? clip;
          final latestTrack =
              widget.controller.getTrackForSelectedClip() ?? track;
          final clampedSpeed = widget.controller.clampClipSpeedForTrack(
            latestTrack,
            latestClip,
            val,
          );
          return latestClip.copyWith(playbackSpeed: clampedSpeed);
        },
        defaultValue: 1.0,
      ),
      _buildSliderRow(
        'Volume',
        clip.volume,
        0.0,
        1.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(volume: val),
        defaultValue: 1.0,
      ),
    ];
  }

  List<Widget> _buildAudioClipFields(TimelineClip clip, TimelineTrack track) {
    return [
      _buildSectionHeader('Audio Timing'),
      _buildPropertyRow(
        'Start Time',
        '${clip.timelineStartTime.toStringAsFixed(2)}s',
      ),
      _buildPropertyRow(
        'Duration',
        '${clip.timelineDuration.toStringAsFixed(2)}s',
      ),
      _buildPropertyRow(
        'Source In',
        '${clip.sourceStartTime.toStringAsFixed(2)}s',
      ),
      const SizedBox(height: 12),
      _buildSectionHeader('Audio Controls'),
      _buildSliderRow(
        'Volume',
        clip.volume,
        0.0,
        1.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(volume: val),
        defaultValue: 1.0,
      ),
      SwitchListTile(
        title: const Text('Mute', style: TextStyle(fontSize: 12)),
        value: clip.isMuted,
        dense: true,
        contentPadding: EdgeInsets.zero,
        onChanged: track.isLocked
            ? null
            : (val) {
                widget.controller.updateClipProperties(
                  clip.copyWith(isMuted: val),
                );
                _restoreEditorFocus();
              },
      ),
      _buildSliderRow(
        'Fade In',
        clip.fadeInSeconds,
        0.0,
        5.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(fadeInSeconds: val),
        defaultValue: 0.0,
      ),
      _buildSliderRow(
        'Fade Out',
        clip.fadeOutSeconds,
        0.0,
        5.0,
        track.isLocked,
        clip,
        (val) => clip.copyWith(fadeOutSeconds: val),
        defaultValue: 0.0,
      ),
    ];
  }

  List<Widget> _buildCaptionClipFields(TimelineClip clip, TimelineTrack track) {
    final captionConfig =
        clip.captionConfig ?? CaptionSegment(text: '', startOffset: 0.0, duration: clip.sourceDuration);
    final startTime = clip.timelineStartTime;
    final duration = clip.timelineDuration;
    final endTime = clip.timelineEndTime;

    return [
      _buildSectionHeader('Caption Content'),
      TextField(
        controller: _captionTextController,
        focusNode: _captionFocusNode,
        enabled: !track.isLocked,
        maxLines: 2,
        decoration: const InputDecoration(
          isDense: true,
          border: OutlineInputBorder(),
          hintText: 'Enter caption text',
        ),
        onChanged: (val) {
          final currentClip = widget.controller.getSelectedClip() ?? clip;
          final currentConfig = currentClip.captionConfig ?? captionConfig;
          widget.controller.previewClipProperties(
            currentClip.copyWith(
              captionConfig: CaptionSegment(
                text: val,
                startOffset: currentConfig.startOffset,
                duration: currentClip.timelineDuration,
              ),
            ),
            sessionKey: 'caption_text',
          );
        },
        onEditingComplete: () {
          widget.controller.commitPropertyEdit(sessionKey: 'caption_text');
        },
      ),
      const SizedBox(height: 12),
      _buildSectionHeader('Caption Timing'),
      _buildPropertyRow('Start Time', '${startTime.toStringAsFixed(2)}s'),
      _buildPropertyRow('End Time', '${endTime.toStringAsFixed(2)}s'),
      _buildPropertyRow('Duration', '${duration.toStringAsFixed(2)}s'),
      const SizedBox(height: 8),
      _buildSliderRow(
        'Start Time',
        startTime,
        0.0,
        (startTime + 60.0).clamp(60.0, double.infinity),
        track.isLocked,
        clip,
        (val) {
          final latestClip = widget.controller.getSelectedClip() ?? clip;
          final latestTrack =
              widget.controller.getTrackForSelectedClip() ?? track;
          final clampedStart = widget.controller.clampClipStartTimeForTrack(
            latestTrack,
            latestClip,
            val,
          );
          return latestClip.copyWith(timelineStartTime: clampedStart);
        },
      ),
      _buildSliderRow(
        'Duration',
        duration,
        math.min(0.2, duration),
        math.max(30.0, duration),
        track.isLocked,
        clip,
        (val) {
          final latestClip = widget.controller.getSelectedClip() ?? clip;
          final latestTrack =
              widget.controller.getTrackForSelectedClip() ?? track;
          final clampedDuration = widget.controller.clampClipDurationForTrack(
            latestTrack,
            latestClip,
            val,
          );
          final latestCaption = latestClip.captionConfig ?? captionConfig;
          return latestClip.copyWith(
            sourceDuration: clampedDuration,
            captionConfig: CaptionSegment(
              text: latestCaption.text,
              startOffset: latestCaption.startOffset,
              duration: clampedDuration,
            ),
          );
        },
      ),
    ];
  }

  List<Widget> _buildTextClipFields(TimelineClip clip, TimelineTrack track) {
    final textConfig = clip.textConfig ?? TextOverlay(text: 'Text');

    return [
      _buildSectionHeader('Text Content'),
      TextField(
        controller: _textOverlayController,
        focusNode: _textOverlayFocusNode,
        enabled: !track.isLocked,
        maxLines: 2,
        decoration: const InputDecoration(
          isDense: true,
          border: OutlineInputBorder(),
          hintText: 'Enter overlay text',
        ),
        onChanged: (val) {
          final currentClip = widget.controller.getSelectedClip() ?? clip;
          final currentConfig = currentClip.textConfig ?? textConfig;
          widget.controller.previewClipProperties(
            currentClip.copyWith(textConfig: currentConfig.copyWith(text: val)),
            sessionKey: 'text_content',
          );
        },
        onEditingComplete: () {
          widget.controller.commitPropertyEdit(sessionKey: 'text_content');
        },
      ),
      const SizedBox(height: 12),
      _buildSectionHeader('Typography & Style'),
      DropdownButtonFormField<String>(
        isExpanded: true,
        initialValue: textConfig.fontFamily,
        decoration: const InputDecoration(
          labelText: 'Font Family',
          isDense: true,
          border: OutlineInputBorder(),
        ),
        items: const [
          DropdownMenuItem(value: 'Arial', child: Text('Arial')),
          DropdownMenuItem(value: 'Roboto', child: Text('Roboto')),
          DropdownMenuItem(value: 'Courier', child: Text('Courier')),
          DropdownMenuItem(value: 'Helvetica', child: Text('Helvetica')),
          DropdownMenuItem(
            value: 'Times New Roman',
            child: Text('Times New Roman'),
          ),
        ],
        onChanged: track.isLocked
            ? null
            : (val) {
                if (val != null) {
                  final latestClip =
                      widget.controller.getSelectedClip() ?? clip;
                  final latestConfig = latestClip.textConfig ?? textConfig;
                  widget.controller.updateClipProperties(
                    latestClip.copyWith(
                      textConfig: latestConfig.copyWith(fontFamily: val),
                    ),
                  );
                  _restoreEditorFocus(postFrame: true);
                }
              },
      ),
      const SizedBox(height: 8),
      _buildSliderRow(
        'Font Size',
        textConfig.fontSize,
        12.0,
        72.0,
        track.isLocked,
        clip,
        (val) {
          final latestClip = widget.controller.getSelectedClip() ?? clip;
          final latestConfig = latestClip.textConfig ?? textConfig;
          return latestClip.copyWith(
            textConfig: latestConfig.copyWith(fontSize: val),
          );
        },
      ),
      const SizedBox(height: 8),
      _buildPropertyRow('Color Hex', textConfig.colorHex),
      const SizedBox(height: 8),
      DropdownButtonFormField<String>(
        isExpanded: true,
        initialValue: textConfig.alignment,
        decoration: const InputDecoration(
          labelText: 'Alignment',
          isDense: true,
          border: OutlineInputBorder(),
        ),
        items: const [
          DropdownMenuItem(value: 'left', child: Text('Left')),
          DropdownMenuItem(value: 'center', child: Text('Center')),
          DropdownMenuItem(value: 'right', child: Text('Right')),
        ],
        onChanged: track.isLocked
            ? null
            : (val) {
                if (val != null) {
                  final latestClip =
                      widget.controller.getSelectedClip() ?? clip;
                  final latestConfig = latestClip.textConfig ?? textConfig;
                  widget.controller.updateClipProperties(
                    latestClip.copyWith(
                      textConfig: latestConfig.copyWith(alignment: val),
                    ),
                  );
                  _restoreEditorFocus(postFrame: true);
                }
              },
      ),
      const SizedBox(height: 8),
      _buildSliderRow(
        'Position X',
        textConfig.xPos,
        0.0,
        1.0,
        track.isLocked,
        clip,
        (val) {
          final latestClip = widget.controller.getSelectedClip() ?? clip;
          final latestConfig = latestClip.textConfig ?? textConfig;
          return latestClip.copyWith(
            textConfig: latestConfig.copyWith(xPos: val),
          );
        },
        defaultValue: 0.5,
      ),
      _buildSliderRow(
        'Position Y',
        textConfig.yPos,
        0.0,
        1.0,
        track.isLocked,
        clip,
        (val) {
          final latestClip = widget.controller.getSelectedClip() ?? clip;
          final latestConfig = latestClip.textConfig ?? textConfig;
          return latestClip.copyWith(
            textConfig: latestConfig.copyWith(yPos: val),
          );
        },
        defaultValue: 0.5,
      ),
    ];
  }

  List<Widget> _buildGenericClipFields(
    TimelineClip clip,
    TimelineTrack track,
  ) {
    return [
      _buildSectionHeader('Clip Information'),
      _buildPropertyRow('Clip ID', clip.id),
      _buildPropertyRow('Track', track.type.toUpperCase()),
      _buildPropertyRow(
        'Timeline Start',
        '${clip.timelineStartTime.toStringAsFixed(2)}s',
      ),
      _buildPropertyRow(
        'Duration',
        '${clip.timelineDuration.toStringAsFixed(2)}s',
      ),
      _buildPropertyRow(
        'Source Start',
        '${clip.sourceStartTime.toStringAsFixed(2)}s',
      ),
    ];
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontWeight: FontWeight.bold,
              fontSize: 12,
              color: EditorTheme.textPrimary,
            ),
          ),
          const Divider(height: 4, color: EditorTheme.border),
        ],
      ),
    );
  }

  Widget _buildPropertyRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: const TextStyle(fontSize: 11, color: EditorTheme.textSecondary),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            flex: 3,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: EditorTheme.textPrimary,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSliderRow(
    String label,
    double value,
    double min,
    double max,
    bool isLocked,
    TimelineClip clip,
    TimelineClip Function(double) buildUpdatedClip, {
    double? defaultValue,
  }) {
    return _CoalescedSliderRow(
      controller: widget.controller,
      label: label,
      value: value,
      min: min,
      max: max,
      isLocked: isLocked,
      clip: clip,
      buildUpdatedClip: buildUpdatedClip,
      defaultValue: defaultValue,
      onRequestEditorFocus: widget.onRequestEditorFocus,
    );
  }
}

class _CoalescedSliderRow extends StatefulWidget {
  final TimelineController controller;
  final String label;
  final double value;
  final double min;
  final double max;
  final bool isLocked;
  final TimelineClip clip;
  final TimelineClip Function(double) buildUpdatedClip;
  final double? defaultValue;
  final VoidCallback? onRequestEditorFocus;

  const _CoalescedSliderRow({
    required this.controller,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.isLocked,
    required this.clip,
    required this.buildUpdatedClip,
    this.defaultValue,
    this.onRequestEditorFocus,
  });

  @override
  State<_CoalescedSliderRow> createState() => _CoalescedSliderRowState();
}

class _CoalescedSliderRowState extends State<_CoalescedSliderRow> {
  bool _hadPointerInteraction = false;

  String get _sessionKey => 'slider_${widget.label}';

  void _clearPointerFlagLater() {
    Future.microtask(() {
      if (mounted) {
        _hadPointerInteraction = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final clampedVal = widget.value.clamp(widget.min, widget.max);
    final bool canReset = widget.defaultValue != null &&
        !widget.isLocked &&
        (clampedVal - widget.defaultValue!.clamp(widget.min, widget.max)).abs() >
            1e-4;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                widget.label,
                style: const TextStyle(
                  fontSize: 11,
                  color: EditorTheme.textSecondary,
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    clampedVal.toStringAsFixed(2),
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: EditorTheme.textPrimary,
                    ),
                  ),
                  if (canReset) ...[
                    const SizedBox(width: 4),
                    Tooltip(
                      message: 'Reset ${widget.label}',
                      child: InkWell(
                        key: ValueKey('reset_property_${widget.label}'),
                        borderRadius: BorderRadius.circular(3),
                        onTap: () {
                          widget.controller.updateClipProperties(
                            widget.buildUpdatedClip(widget.defaultValue!),
                          );
                          widget.onRequestEditorFocus?.call();
                        },
                        child: const Padding(
                          padding: EdgeInsets.all(2.0),
                          child: Icon(
                            Icons.restart_alt,
                            size: 13,
                            color: EditorTheme.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Listener(
              onPointerDown: (_) {
                _hadPointerInteraction = true;
              },
              onPointerUp: (_) => _clearPointerFlagLater(),
              onPointerCancel: (_) => _clearPointerFlagLater(),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: (node, event) {
                  if (event is KeyDownEvent &&
                      (event.logicalKey == LogicalKeyboardKey.enter ||
                          event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
                    widget.controller.commitPropertyEdit(
                      sessionKey: _sessionKey,
                    );
                    FocusManager.instance.primaryFocus?.unfocus();
                    widget.onRequestEditorFocus?.call();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                onFocusChange: (hasFocus) {
                  if (!hasFocus) {
                    widget.controller.commitPropertyEdit(
                      sessionKey: _sessionKey,
                    );
                  }
                },
                child: Slider(
                  value: clampedVal,
                  min: widget.min,
                  max: widget.max,
                  onChangeStart: widget.isLocked
                      ? null
                      : (_) => widget.controller.beginPropertyEdit(
                            widget.clip,
                            sessionKey: _sessionKey,
                          ),
                  onChanged: widget.isLocked
                      ? null
                      : (val) => widget.controller.previewClipProperties(
                            widget.buildUpdatedClip(val),
                            sessionKey: _sessionKey,
                          ),
                  onChangeEnd: widget.isLocked
                      ? null
                      : (_) {
                          if (_hadPointerInteraction) {
                            _hadPointerInteraction = false;
                            widget.controller.commitPropertyEdit(
                              sessionKey: _sessionKey,
                            );
                            widget.onRequestEditorFocus?.call();
                          }
                        },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
