import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../controllers/timeline_controller.dart';
import '../controllers/timeline_playback_controller.dart';
import '../theme/editor_theme.dart';
import 'timeline_ruler.dart';
import 'timeline_track_widget.dart';
import 'timeline_playhead.dart';
import 'timeline_playback_indicator.dart';
import 'timeline_horizontal_scrollbar.dart';
import '../services/video_thumbnail_service.dart';

enum _PanZoomGestureMode {
  undetermined,
  zooming,
  horizontalPanning,
  verticalPanning,
}

/// Custom [ScrollPhysics] for desktop timeline vertical scrolling.
///
/// Prevents the vertical [SingleChildScrollView] from consuming mouse wheel events
/// or touchpad gestures when horizontal panning, pinch-to-zoom, Ctrl, or Shift is active.
class DesktopTimelineScrollPhysics extends ClampingScrollPhysics {
  final ValueGetter<bool>? isLocked;

  const DesktopTimelineScrollPhysics({this.isLocked, super.parent});

  @override
  DesktopTimelineScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return DesktopTimelineScrollPhysics(
      isLocked: isLocked,
      parent: buildParent(ancestor),
    );
  }

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (isLocked != null && isLocked!()) {
      return false;
    }
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isShiftPressed) {
      return false;
    }
    return super.shouldAcceptUserOffset(position);
  }
}

class InteractiveTimeline extends StatefulWidget {
  final TimelineController controller;
  final TimelinePlaybackController? playbackController;
  final VoidCallback? onInteraction;
  final VideoThumbnailService? thumbnailService;

  const InteractiveTimeline({
    super.key,
    required this.controller,
    this.playbackController,
    this.onInteraction,
    this.thumbnailService,
  });

  @override
  State<InteractiveTimeline> createState() => _InteractiveTimelineState();
}

class _InteractiveTimelineState extends State<InteractiveTimeline> {
  double _panZoomStartZoom = 1.0;
  _PanZoomGestureMode _panZoomMode = _PanZoomGestureMode.undetermined;
  bool _isVerticalScrollLocked = false;
  double? _panZoomAnchorTime;
  double _viewportWidth = 0.0;
  DateTime _lastManualInteractionTime = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isScrollbarDragging = false;
  bool _didManualNavigate = false;
  bool _isPlayheadDragging = false;
  bool _isClipOrTrimDragging = false;
  bool _isRulerScrubbing = false;
  Timer? _edgeScrollTimer;
  double _edgeScrollVelocity = 0.0;

  @visibleForTesting
  bool get isPlayheadDragging => _isPlayheadDragging;

  @visibleForTesting
  bool get isClipOrTrimDragging => _isClipOrTrimDragging;

  @visibleForTesting
  bool get isEdgeScrolling =>
      _edgeScrollTimer != null && _edgeScrollTimer!.isActive;

  @override
  void initState() {
    super.initState();
    widget.playbackController?.playbackPositionNotifier
        .addListener(_onPlaybackPositionChanged);
  }

  @override
  void didUpdateWidget(covariant InteractiveTimeline oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller && _viewportWidth > 0.0) {
      widget.controller.updateViewportWidth(_viewportWidth);
    }
    if (oldWidget.playbackController != widget.playbackController) {
      oldWidget.playbackController?.playbackPositionNotifier
          .removeListener(_onPlaybackPositionChanged);
      widget.playbackController?.playbackPositionNotifier
          .addListener(_onPlaybackPositionChanged);
    }
  }

  @override
  void dispose() {
    _stopEdgeScroll();
    _isScrollbarDragging = false;
    _isPlayheadDragging = false;
    widget.playbackController?.playbackPositionNotifier
        .removeListener(_onPlaybackPositionChanged);
    super.dispose();
  }

  void _onPlaybackPositionChanged() {
    if (!mounted) return;
    final playbackCtrl = widget.playbackController;
    if (playbackCtrl == null || !playbackCtrl.isPlaying) return;

    _handlePlaybackAutoScroll(playbackCtrl.playbackPosition);
  }

  void _handlePlaybackAutoScroll(double playbackPos) {
    if (!mounted) return;
    // 1. Gesture arbitration: do not auto-scroll while user is actively panning, zooming, dragging scrollbar, or dragging playhead
    if (_panZoomMode != _PanZoomGestureMode.undetermined ||
        _isScrollbarDragging ||
        _isPlayheadDragging) {
      _lastManualInteractionTime = DateTime.now();
      return;
    }

    // 2. Manual navigation priority grace period (500ms):
    // If the user recently panned or scrolled manually, wait before auto-scroll re-engages
    if (DateTime.now().difference(_lastManualInteractionTime).inMilliseconds <
        500) {
      return;
    }

    if (_viewportWidth <= 0) return;

    final double effectivePixels =
        TimelineTheme.defaultPixelsPerSecond * widget.controller.zoomLevel;
    final double indicatorPixelInContent = playbackPos * effectivePixels;
    final double currentScrollOffset = widget.controller.scrollOffset;
    final double indicatorPixelOnScreen =
        indicatorPixelInContent - currentScrollOffset;

    // 3. 85% threshold of visible tracks viewport width
    final double autoScrollThreshold = _viewportWidth * 0.85;

    if (indicatorPixelOnScreen > autoScrollThreshold) {
      final double targetOffset =
          indicatorPixelInContent - autoScrollThreshold;
      final double maxScroll =
          _calculateMaxScrollOffset(widget.controller.zoomLevel);
      final double clampedTarget = targetOffset.clamp(0.0, maxScroll);
      final double diff = clampedTarget - currentScrollOffset;

      if (diff > 0.0) {
        final double nextOffset;
        if (_didManualNavigate && diff > 15.0) {
          // Bounded progressive slew when catching up after manual backward navigation
          final double step = math.min(diff, math.max(diff * 0.20, 20.0));
          nextOffset = (currentScrollOffset + step).clamp(0.0, maxScroll);
          if ((clampedTarget - nextOffset).abs() <= 15.0) {
            _didManualNavigate = false;
          }
        } else {
          _didManualNavigate = false;
          nextOffset = clampedTarget;
        }

        if (nextOffset != currentScrollOffset) {
          widget.controller.setScrollOffset(nextOffset);
        }
      }
    } else {
      _didManualNavigate = false;
    }
  }

  /// Damps raw Windows Precision Touchpad scale to provide smooth, controllable pinch-to-zoom.
  ///
  /// Windows trackpads report 2D finger span ratios (e.g. 1.7x to 2.2x over small finger movements).
  /// Taking the square root maps 2D area expansion smoothly to 1D linear timeline zoom, preventing
  /// instant pegging against min/max limits.
  static double dampTrackpadScale(double rawScale) {
    if (rawScale <= 0.0) return 0.01;
    return math.sqrt(rawScale);
  }

  /// Calculates the maximum horizontal scroll offset based on total timeline duration,
  /// current pixels per second, zoom level, and the visible tracks viewport width.
  double _calculateMaxScrollOffset(double zoom) {
    if (widget.controller.project == null) return 0.0;
    final double totalDuration = widget.controller.totalTimelineDuration;
    final double contentWidth =
        totalDuration * TimelineTheme.defaultPixelsPerSecond * zoom;
    return math.max(0.0, contentWidth - _viewportWidth);
  }

  void _handlePlayheadDragStart() {
    widget.onInteraction?.call();
    if (widget.playbackController?.isPlaying == true) {
      widget.playbackController?.pause();
    }
    _isPlayheadDragging = true;
    _didManualNavigate = true;
    _lastManualInteractionTime = DateTime.now();
  }

  void _handleRulerScrubStart() {
    if (_isPlayheadDragging) return;
    _isRulerScrubbing = true;
    _handlePlayheadDragStart();
  }

  void _handleRulerScrubEnd() {
    if (_isRulerScrubbing) {
      _isRulerScrubbing = false;
      _handlePlayheadDragEnd();
    }
  }

  void _handlePlayheadDragUpdate(double rawPosition, double pixelsPerSecond) {
    _lastManualInteractionTime = DateTime.now();
    _didManualNavigate = true;
    final maxDuration = widget.controller.totalTimelineDuration;
    final clampedRaw = maxDuration > 0
        ? rawPosition.clamp(0.0, maxDuration)
        : (rawPosition < 0 ? 0.0 : rawPosition);

    final double targetTime;
    if (widget.controller.isSnappingEnabled) {
      targetTime = widget.controller.snapPlayhead(
        clampedRaw,
        pixelsPerSecond: pixelsPerSecond,
      );
    } else {
      targetTime = clampedRaw;
    }

    final clampedTime = maxDuration > 0
        ? targetTime.clamp(0.0, maxDuration)
        : (targetTime < 0 ? 0.0 : targetTime);

    widget.controller.setPlayheadPosition(clampedTime);

    // Edge panning calculation
    final double effectivePixels = pixelsPerSecond * widget.controller.zoomLevel;
    final double screenX =
        (clampedTime * effectivePixels) - widget.controller.scrollOffset;
    _checkEdgeScroll(screenX, pixelsPerSecond);
  }

  void _handlePlayheadDragEnd() {
    _isPlayheadDragging = false;
    _didManualNavigate = true;
    _lastManualInteractionTime = DateTime.now();
    _stopEdgeScroll();
    widget.controller.clearSnapGuide();
    widget.playbackController?.flushPendingScrubSeek();
  }

  void _checkEdgeScrollForClip(double screenX, double pixelsPerSecond) {
    _isClipOrTrimDragging = true;
    _didManualNavigate = true;
    _lastManualInteractionTime = DateTime.now();
    _checkEdgeScroll(screenX, pixelsPerSecond);
  }

  void _checkEdgeScroll(double screenX, double pixelsPerSecond) {
    if (_viewportWidth <= 0) return;

    const double kEdgeZone = 40.0;
    const double kMinSpeed = 80.0; // px/sec
    const double kMaxSpeed = 500.0; // px/sec

    final double maxScroll =
        _calculateMaxScrollOffset(widget.controller.zoomLevel);

    if (screenX < kEdgeZone && widget.controller.scrollOffset > 0) {
      final double intensity =
          ((kEdgeZone - screenX) / kEdgeZone).clamp(0.0, 1.0);
      _edgeScrollVelocity =
          -(kMinSpeed + (kMaxSpeed - kMinSpeed) * intensity);
      _startEdgeScrollIfNeeded(pixelsPerSecond);
    } else if (screenX > _viewportWidth - kEdgeZone &&
        widget.controller.scrollOffset < maxScroll) {
      final double intensity =
          ((screenX - (_viewportWidth - kEdgeZone)) / kEdgeZone)
              .clamp(0.0, 1.0);
      _edgeScrollVelocity =
          kMinSpeed + (kMaxSpeed - kMinSpeed) * intensity;
      _startEdgeScrollIfNeeded(pixelsPerSecond);
    } else {
      _stopEdgeScroll();
    }
  }

  void _startEdgeScrollIfNeeded(double pixelsPerSecond) {
    if (_edgeScrollTimer != null && _edgeScrollTimer!.isActive) return;

    _edgeScrollTimer =
        Timer.periodic(const Duration(milliseconds: 16), (timer) {
      final bool isDragging = _isPlayheadDragging || _isClipOrTrimDragging;
      if (!mounted || !isDragging || _edgeScrollVelocity == 0.0) {
        _stopEdgeScroll();
        return;
      }
      final double maxScroll =
          _calculateMaxScrollOffset(widget.controller.zoomLevel);
      final double step = _edgeScrollVelocity * 0.016;
      final double targetOffset =
          (widget.controller.scrollOffset + step).clamp(0.0, maxScroll);

      if (targetOffset != widget.controller.scrollOffset) {
        widget.controller.setScrollOffset(targetOffset);

        if (_isPlayheadDragging) {
          final double effectivePixels =
              pixelsPerSecond * widget.controller.zoomLevel;
          if (effectivePixels > 0) {
            final double playheadDelta = step / effectivePixels;
            final double maxDuration =
                widget.controller.totalTimelineDuration;
            final double currentPos = widget.controller.playheadPosition;
            final double newPlayhead = maxDuration > 0
                ? (currentPos + playheadDelta).clamp(0.0, maxDuration)
                : (currentPos + playheadDelta).clamp(0.0, double.infinity);
            widget.controller.setPlayheadPosition(newPlayhead);
          }
        }
      } else {
        _stopEdgeScroll();
      }
    });
  }

  void _stopEdgeScroll() {
    _edgeScrollTimer?.cancel();
    _edgeScrollTimer = null;
    _edgeScrollVelocity = 0.0;
    _isClipOrTrimDragging = false;
  }

  void _handlePointerPanZoomStart(PointerPanZoomStartEvent event) {
    _lastManualInteractionTime = DateTime.now();
    _didManualNavigate = true;
    _panZoomStartZoom = widget.controller.zoomLevel;
    _panZoomMode = _PanZoomGestureMode.undetermined;

    // Capture initial anchor timestamp directly at touchdown coordinates
    final double contentPointerX =
        (event.localPosition.dx - TimelineTheme.trackHeaderWidth).clamp(
      0.0,
      double.infinity,
    );
    const double pixelsPerSecond = TimelineTheme.defaultPixelsPerSecond;
    _panZoomAnchorTime = (contentPointerX + widget.controller.scrollOffset) /
        (pixelsPerSecond * _panZoomStartZoom);

    // Lock vertical scrolling while undetermined within the deadzone to prevent jitter
    _isVerticalScrollLocked = true;
  }

  void _handlePointerPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    _lastManualInteractionTime = DateTime.now();
    _didManualNavigate = true;
    // Disambiguate mode with deadzone thresholds:
    // - Scale deviation > 3% implies zoom
    // - Pan distance > 8px implies pan (resolved to horizontal or vertical)
    if (_panZoomMode == _PanZoomGestureMode.undetermined) {
      final double scaleDeviation = (event.scale - 1.0).abs();
      final double panDistance = event.pan.distance;

      if (scaleDeviation > 0.03) {
        _panZoomMode = _PanZoomGestureMode.zooming;
        _isVerticalScrollLocked = true;
      } else if (panDistance > 8.0) {
        if (event.pan.dx.abs() >= event.pan.dy.abs()) {
          _panZoomMode = _PanZoomGestureMode.horizontalPanning;
          _isVerticalScrollLocked = true;
        } else {
          _panZoomMode = _PanZoomGestureMode.verticalPanning;
          _isVerticalScrollLocked = false;
        }
      } else {
        return; // Still within deadzone
      }
    }

    if (_panZoomMode == _PanZoomGestureMode.zooming) {
      _isVerticalScrollLocked = true;

      final double contentPointerX =
          (event.localPosition.dx - TimelineTheme.trackHeaderWidth).clamp(
        0.0,
        double.infinity,
      );
      const double pixelsPerSecond = TimelineTheme.defaultPixelsPerSecond;

      // Apply damped scale relative to the gesture-start baseline
      final double dampedScale = dampTrackpadScale(event.scale);
      final double targetZoom = (_panZoomStartZoom * dampedScale).clamp(
        TimelineController.minZoom,
        TimelineController.maxZoom,
      );

      // Maintain media timestamp beneath the pointer midpoint while respecting scroll bounds
      final double newScrollOffset =
          (_panZoomAnchorTime! * pixelsPerSecond * targetZoom) - contentPointerX;
      final double maxScroll = _calculateMaxScrollOffset(targetZoom);

      widget.controller.setZoomAndScrollOffset(
        targetZoom,
        newScrollOffset.clamp(0.0, maxScroll),
      );
    } else if (_panZoomMode == _PanZoomGestureMode.horizontalPanning) {
      _isVerticalScrollLocked = true;
      final double maxScroll =
          _calculateMaxScrollOffset(widget.controller.zoomLevel);
      final double newOffset =
          (widget.controller.scrollOffset - event.panDelta.dx)
              .clamp(0.0, maxScroll);
      widget.controller.setScrollOffset(newOffset);
    } else if (_panZoomMode == _PanZoomGestureMode.verticalPanning) {
      // Direction locked to vertical: allow SingleChildScrollView to handle vertical track scrolling
      _isVerticalScrollLocked = false;
    }
  }

  void _handlePointerPanZoomEnd(PointerPanZoomEndEvent event) {
    _lastManualInteractionTime = DateTime.now();
    _panZoomMode = _PanZoomGestureMode.undetermined;
    _isVerticalScrollLocked = false;
    _panZoomAnchorTime = null;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    _lastManualInteractionTime = DateTime.now();
    _didManualNavigate = true;
    if (event is PointerScrollEvent) {
      final bool isCtrlPressed = HardwareKeyboard.instance.isControlPressed;
      final bool isShiftPressed = HardwareKeyboard.instance.isShiftPressed;

      if (isCtrlPressed) {
        // Proportional exponential scaling for cursor-centred zoom.
        // Normalizes a 100px wheel tick to a 1.15 multiplier while smoothly scaling
        // high-frequency touchpad micro-deltas without explosive acceleration.
        final double contentPointerX =
            (event.localPosition.dx - TimelineTheme.trackHeaderWidth).clamp(
          0.0,
          double.infinity,
        );

        final double delta = event.scrollDelta.dy;
        final double zoomMultiplier =
            math.pow(1.15, -delta / 100.0).toDouble();
        final double currentZoom = widget.controller.zoomLevel;
        final double targetZoom = (currentZoom * zoomMultiplier).clamp(
          TimelineController.minZoom,
          TimelineController.maxZoom,
        );

        if (targetZoom != currentZoom) {
          const double pixelsPerSecond = TimelineTheme.defaultPixelsPerSecond;
          final double timeUnderCursor =
              (contentPointerX + widget.controller.scrollOffset) /
                  (pixelsPerSecond * currentZoom);
          final double newScrollOffset =
              (timeUnderCursor * pixelsPerSecond * targetZoom) - contentPointerX;
          final double maxScroll = _calculateMaxScrollOffset(targetZoom);

          widget.controller.setZoomAndScrollOffset(
            targetZoom,
            newScrollOffset.clamp(0.0, maxScroll),
          );
        }
      } else if (isShiftPressed ||
          event.scrollDelta.dx.abs() > event.scrollDelta.dy.abs() * 1.25) {
        // Horizontal timeline pan via Shift+Wheel or horizontal-dominant scroll.
        // Register with pointerSignalResolver so SingleChildScrollView's vertical
        // handler is dropped, preventing unwanted vertical/diagonal jitter.
        GestureBinding.instance.pointerSignalResolver.register(event,
            (resolvedEvent) {
          final double delta = resolvedEvent is PointerScrollEvent
              ? (resolvedEvent.scrollDelta.dx != 0.0
                  ? resolvedEvent.scrollDelta.dx
                  : resolvedEvent.scrollDelta.dy)
              : 0.0;
          final double maxScroll =
              _calculateMaxScrollOffset(widget.controller.zoomLevel);
          widget.controller.setScrollOffset(
            (widget.controller.scrollOffset + delta).clamp(0.0, maxScroll),
          );
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double availableWidth =
            constraints.maxWidth.isFinite ? constraints.maxWidth : 1000.0;
        _viewportWidth =
            math.max(0.0, availableWidth - TimelineTheme.trackHeaderWidth);
        widget.controller.updateViewportWidth(_viewportWidth);
        final bool isValidViewport = _viewportWidth > 0.0;
        if (widget.controller.hasValidViewportNotifier.value !=
            isValidViewport) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              widget.controller.syncViewportValidityNotification();
            }
          });
        }

        return ListenableBuilder(
          listenable: widget.controller,
          builder: (context, _) {
            if (widget.controller.project == null) {
              return const Center(
                child: Text(
                  'No project loaded',
                  style: TextStyle(color: Colors.white),
                ),
              );
            }

            // Invalidate/clamp scroll offset if viewport width or content duration changed
            final double maxScroll =
                _calculateMaxScrollOffset(widget.controller.zoomLevel);
            if (widget.controller.scrollOffset > maxScroll && maxScroll >= 0.0) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && widget.controller.scrollOffset > maxScroll) {
                  widget.controller.setScrollOffset(maxScroll);
                }
              });
            }

            const double pixelsPerSecond = TimelineTheme.defaultPixelsPerSecond;

            return Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => widget.onInteraction?.call(),
              child: Container(
                color: EditorTheme.background,
                child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Ruler with trackHeaderWidth corner for exact 1:1 coordinate alignment with tracks and playhead
                      Row(
                        children: [
                          Container(
                            width: TimelineTheme.trackHeaderWidth,
                            height: TimelineTheme.rulerHeight,
                            decoration: const BoxDecoration(
                              color: EditorTheme.panelSurface,
                              border: Border(
                                right: BorderSide(
                                  color: EditorTheme.border,
                                  width: 1.0,
                                ),
                                bottom: BorderSide(
                                  color: EditorTheme.border,
                                  width: 1.0,
                                ),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.access_time_rounded,
                                  size: 12,
                                  color: EditorTheme.textMuted,
                                ),
                                SizedBox(width: 4),
                                Text(
                                  'TRACKS',
                                  style: TextStyle(
                                    color: EditorTheme.textSecondary,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: RepaintBoundary(
                              child: TimelineRuler(
                                zoomLevel: widget.controller.zoomLevel,
                                scrollOffset: widget.controller.scrollOffset,
                                pixelsPerSecond: pixelsPerSecond,
                                onSeek: (time) {
                                  if (_isPlayheadDragging) return;
                                  _handlePlayheadDragStart();
                                  _handlePlayheadDragUpdate(time, pixelsPerSecond);
                                  _handlePlayheadDragEnd();
                                },
                                onScrubStart: _handleRulerScrubStart,
                                onScrub: (time) {
                                  _handlePlayheadDragUpdate(time, pixelsPerSecond);
                                },
                                onScrubEnd: _handleRulerScrubEnd,
                              ),
                            ),
                          ),
                        ],
                      ),

                      // Tracks area wrapped in pointer listener for desktop mouse wheel, touchpad pan & pinch zoom
                      Expanded(
                        child: Listener(
                          behavior: HitTestBehavior.translucent,
                          onPointerSignal: _handlePointerSignal,
                          onPointerPanZoomStart: _handlePointerPanZoomStart,
                          onPointerPanZoomUpdate: _handlePointerPanZoomUpdate,
                          onPointerPanZoomEnd: _handlePointerPanZoomEnd,
                      child: RepaintBoundary(
                        child: SingleChildScrollView(
                            scrollDirection: Axis.vertical,
                            physics: DesktopTimelineScrollPhysics(
                              isLocked: () => _isVerticalScrollLocked,
                            ),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ...widget.controller.project!.tracks
                                      .asMap()
                                      .entries
                                      .map((entry) {
                                    final index = entry.key;
                                    final track = entry.value;
                                    final tracksCount = widget
                                        .controller.project!.tracks.length;
                                    final Color trackAccent =
                                        TimelineTheme.trackColor(track.type);
                                    return Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        // 2-row Track Header matching exact trackHeight for 1:1 lane alignment
                                        Container(
                                          key: ValueKey('track_header_${track.id}'),
                                          width: TimelineTheme.trackHeaderWidth,
                                          height: TimelineTheme.trackHeight,
                                          decoration: BoxDecoration(
                                            color: track.isLocked
                                                ? EditorTheme.secondarySurface
                                                : EditorTheme.panelSurface,
                                            border: Border(
                                              left: BorderSide(
                                                color: track.isLocked
                                                    ? Colors.orangeAccent
                                                    : trackAccent,
                                                width: 3.0,
                                              ),
                                              right: BorderSide(
                                                color: track.isLocked
                                                    ? Colors.orangeAccent
                                                        .withAlpha(110)
                                                    : EditorTheme.border,
                                                width: 1.0,
                                              ),
                                              bottom: const BorderSide(
                                                color: EditorTheme.border,
                                                width: 1.0,
                                              ),
                                            ),
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6.0,
                                            vertical: 3.0,
                                          ),
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              // Row 1: Label, lock indicator, reorder up/down, delete
                                              Row(
                                                children: [
                                                  Expanded(
                                                    child: Row(
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        if (track.isLocked) ...[
                                                          const Icon(
                                                            Icons.lock,
                                                            size: 11,
                                                            color: Colors
                                                                .orangeAccent,
                                                          ),
                                                          const SizedBox(
                                                              width: 3),
                                                        ],
                                                        Flexible(
                                                          child: Text(
                                                            track.type
                                                                .toUpperCase(),
                                                            style: TextStyle(
                                                              color: track
                                                                      .isLocked
                                                                  ? Colors
                                                                      .orangeAccent
                                                                  : Colors
                                                                      .white,
                                                              fontWeight:
                                                                  FontWeight
                                                                      .bold,
                                                              fontSize: 10,
                                                              letterSpacing:
                                                                  0.3,
                                                            ),
                                                            overflow:
                                                                TextOverflow
                                                                    .ellipsis,
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                  // Reorder up
                                                  if (index > 0)
                                                    SizedBox(
                                                      width: 20,
                                                      height: 20,
                                                      child: InkWell(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(3),
                                                        onTap: () => widget
                                                            .controller
                                                            .reorderTrack(
                                                                index,
                                                                index - 1),
                                                        child: const Icon(
                                                          Icons.arrow_drop_up,
                                                          size: 16,
                                                          color: Colors.white54,
                                                        ),
                                                      ),
                                                    ),
                                                  // Reorder down
                                                  if (index < tracksCount - 1)
                                                    SizedBox(
                                                      width: 20,
                                                      height: 20,
                                                      child: InkWell(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(3),
                                                        onTap: () => widget
                                                            .controller
                                                            .reorderTrack(
                                                                index,
                                                                index + 1),
                                                        child: const Icon(
                                                          Icons.arrow_drop_down,
                                                          size: 16,
                                                          color: Colors.white54,
                                                        ),
                                                      ),
                                                    ),
                                                  // Delete track
                                                  SizedBox(
                                                    width: 20,
                                                    height: 20,
                                                    child: InkWell(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              3),
                                                      onTap: () => widget
                                                          .controller
                                                          .deleteTrack(track),
                                                      child: const Icon(
                                                        Icons.close,
                                                        size: 13,
                                                        color: Colors.white38,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                              const SizedBox(height: 3),
                                              // Row 2: 24px clickable controls (Lock, Visibility, Mute)
                                              Row(
                                                children: [
                                                  // Lock / Unlock button
                                                  Tooltip(
                                                    message: track.isLocked
                                                        ? 'Unlock Track'
                                                        : 'Lock Track',
                                                    child: SizedBox(
                                                      width: 24,
                                                      height: 24,
                                                      child: InkWell(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(4),
                                                        onTap: () => widget
                                                            .controller
                                                            .toggleTrackLock(
                                                                track),
                                                        child: Icon(
                                                          track.isLocked
                                                              ? Icons.lock
                                                              : Icons.lock_open,
                                                          size: 14,
                                                          color: track.isLocked
                                                              ? Colors
                                                                  .orangeAccent
                                                                : Colors
                                                                  .white38,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 4),
                                                  // Hide / Show button
                                                  Tooltip(
                                                    message: track.isHidden
                                                        ? 'Show Track'
                                                        : 'Hide Track',
                                                    child: SizedBox(
                                                      width: 24,
                                                      height: 24,
                                                      child: InkWell(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(4),
                                                        onTap: () => widget
                                                            .controller
                                                            .toggleTrackVisibility(
                                                                track),
                                                        child: Icon(
                                                          track.isHidden
                                                              ? Icons
                                                                  .visibility_off
                                                              : Icons
                                                                  .visibility,
                                                          size: 14,
                                                          color: track.isHidden
                                                              ? Colors.redAccent
                                                              : Colors.white38,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  // Mute button (audio/video)
                                                  if (track.type == 'audio' ||
                                                      track.type == 'video') ...[
                                                    const SizedBox(width: 4),
                                                    Tooltip(
                                                      message: track.isMuted
                                                          ? 'Unmute Track'
                                                          : 'Mute Track',
                                                      child: SizedBox(
                                                        width: 24,
                                                        height: 24,
                                                        child: InkWell(
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(4),
                                                          onTap: () => widget
                                                              .controller
                                                              .toggleTrackMute(
                                                                  track),
                                                          child: Icon(
                                                            track.isMuted
                                                                ? Icons
                                                                    .volume_off
                                                                : Icons
                                                                    .volume_up,
                                                            size: 14,
                                                            color: track.isMuted
                                                                ? Colors
                                                                    .redAccent
                                                                : Colors
                                                                    .white38,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        // Track Content
                                        Expanded(
                                          child: TimelineTrackWidget(
                                            track: track,
                                            controller: widget.controller,
                                            playbackController: widget.playbackController,
                                            pixelsPerSecond: pixelsPerSecond,
                                            onEdgeScrollCheck: (screenX) => _checkEdgeScrollForClip(screenX, pixelsPerSecond),
                                            onEdgeScrollStop: _stopEdgeScroll,
                                            thumbnailService: widget.thumbnailService,
                                          ),
                                        ),
                                      ],
                                    );
                                  }),
                                  // Add Track Action Bar
                                  Container(
                                    width: TimelineTheme.trackHeaderWidth,
                                    height: 26,
                                    margin: const EdgeInsets.symmetric(
                                        vertical: 2.0),
                                    child: PopupMenuButton<String>(
                                      tooltip: 'Add Track',
                                      onSelected: (type) =>
                                          widget.controller.addTrack(type),
                                      color: Colors.grey[900],
                                      itemBuilder: (context) => const [
                                        PopupMenuItem(
                                          value: 'video',
                                          child: Text(
                                            '+ Video Track',
                                            style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12),
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: 'audio',
                                          child: Text(
                                            '+ Audio Track',
                                            style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12),
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: 'caption',
                                          child: Text(
                                            '+ Caption Track',
                                            style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12),
                                          ),
                                        ),
                                        PopupMenuItem(
                                          value: 'text',
                                          child: Text(
                                            '+ Text Track',
                                            style: TextStyle(
                                                color: Colors.white,
                                                fontSize: 12),
                                          ),
                                        ),
                                      ],
                                      child: Container(
                                        decoration: BoxDecoration(
                                          color: Colors.black54,
                                          borderRadius:
                                              BorderRadius.circular(4),
                                          border:
                                              Border.all(color: Colors.white24),
                                        ),
                                        alignment: Alignment.center,
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.add,
                                                size: 12, color: Colors.white70),
                                            SizedBox(width: 3),
                                            Text(
                                              'Track',
                                              style: TextStyle(
                                                color: Colors.white70,
                                                fontSize: 10,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                  // Dedicated horizontal scrollbar below tracks with matching header width spacer
                  TimelineHorizontalScrollbar(
                    controller: widget.controller,
                    pixelsPerSecond: pixelsPerSecond,
                    onDragStateChanged: (isDragging) {
                      if (mounted) {
                        _isScrollbarDragging = isDragging;
                        _didManualNavigate = true;
                        _lastManualInteractionTime = DateTime.now();
                      }
                    },
                    onInteraction: () {
                      if (mounted) {
                        _didManualNavigate = true;
                        _lastManualInteractionTime = DateTime.now();
                      }
                    },
                  ),
                ],
              ),

              // Indicators aligned to tracks content area (left: TimelineTheme.trackHeaderWidth)
              Positioned.fill(
                left: TimelineTheme.trackHeaderWidth,
                child: ClipRect(
                  child: RepaintBoundary(
                    child: Stack(
                      children: [
                        // 0. Magnetic snap guide overlay (high-visibility electric cyan vertical line)
                        ValueListenableBuilder<double?>(
                          valueListenable: widget.controller.snapGuideNotifier,
                          builder: (context, snapTime, _) {
                            if (snapTime == null || !widget.controller.isSnappingEnabled) {
                              return const SizedBox.shrink();
                            }
                            final effectivePixels = pixelsPerSecond * widget.controller.zoomLevel;
                            final double left = (snapTime * effectivePixels) - widget.controller.scrollOffset;
                            if (left < 0 || left > _viewportWidth) {
                              return const SizedBox.shrink();
                            }

                            return Positioned(
                              key: const ValueKey('timeline_snap_guide'),
                              left: left - 1.0,
                              top: 0,
                              bottom: 0,
                              width: 2.0,
                              child: IgnorePointer(
                                child: Container(
                                  decoration: const BoxDecoration(
                                    color: Color(0xFF00E5FF),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Color(0x9900E5FF),
                                        blurRadius: 4,
                                        spreadRadius: 1,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),

                        // 1. User's editing playhead (amber handle + vertical line)
                        ValueListenableBuilder<double>(
                          valueListenable: widget.controller.playheadNotifier,
                          builder: (context, playheadPos, _) {
                            return TimelinePlayhead(
                              positionInSeconds: playheadPos,
                              pixelsPerSecond: pixelsPerSecond,
                              zoomLevel: widget.controller.zoomLevel,
                              scrollOffset: widget.controller.scrollOffset,
                              enableHandleGestures: false,
                              isDragging: _isPlayheadDragging,
                              onDragStart: _handlePlayheadDragStart,
                              onDragUpdate: (newPosition) {
                                _handlePlayheadDragUpdate(
                                  newPosition,
                                  pixelsPerSecond,
                                );
                              },
                              onDragEnd: _handlePlayheadDragEnd,
                              onDragCancel: _handlePlayheadDragEnd,
                            );
                          },
                        ),

                        // 2. Real-time playback indicator (luminous cyan line)
                        if (widget.playbackController != null)
                          ListenableBuilder(
                            listenable: widget.playbackController!,
                            builder: (context, _) {
                              return ValueListenableBuilder<double>(
                                valueListenable: widget.playbackController!
                                    .playbackPositionListenable,
                                builder: (context, playbackPos, _) {
                                  final bool isPlaying =
                                      widget.playbackController!.isPlaying;
                                  final double editPos =
                                      widget.controller.playheadPosition;
                                  final bool differs =
                                      (playbackPos - editPos).abs() > 0.001;

                                  // Display while playing, or when paused if positions differ.
                                  // When both positions coincide while paused, omit to avoid obscuring edit playhead.
                                  if (!isPlaying && !differs) {
                                    return const SizedBox.shrink();
                                  }

                                  return TimelinePlaybackIndicator(
                                    positionInSeconds: playbackPos,
                                    pixelsPerSecond: pixelsPerSecond,
                                    zoomLevel: widget.controller.zoomLevel,
                                    scrollOffset:
                                        widget.controller.scrollOffset,
                                  );
                                },
                              );
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        );
      },
    );
  },
);
  }
}
