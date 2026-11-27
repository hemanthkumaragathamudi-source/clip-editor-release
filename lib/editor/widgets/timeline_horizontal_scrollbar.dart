import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../controllers/timeline_controller.dart';
import '../theme/editor_theme.dart';

/// Dedicated horizontal scrollbar for desktop timeline navigation.
///
/// Features:
/// - Single source of truth: drives and reflects [TimelineController.scrollOffset].
/// - Proportional thumb width reflecting the ratio of visible viewport to total content.
/// - Minimum thumb width of 24.0px for comfortable desktop interaction.
/// - Draggable thumb for continuous scrolling.
/// - Clickable trackbar for page-up / page-down jumps by one viewport width.
/// - 130.0px left header spacer matching [TimelineTheme.trackHeaderWidth] for exact 1:1 track alignment.
class TimelineHorizontalScrollbar extends StatefulWidget {
  final TimelineController controller;
  final double pixelsPerSecond;
  final ValueChanged<bool>? onDragStateChanged;
  final VoidCallback? onInteraction;

  const TimelineHorizontalScrollbar({
    super.key,
    required this.controller,
    this.pixelsPerSecond = 100.0,
    this.onDragStateChanged,
    this.onInteraction,
  });

  @override
  State<TimelineHorizontalScrollbar> createState() =>
      _TimelineHorizontalScrollbarState();
}

class _TimelineHorizontalScrollbarState
    extends State<TimelineHorizontalScrollbar> {
  bool _isHovering = false;
  bool _isDragging = false;

  @override
  void dispose() {
    if (_isDragging) {
      widget.onDragStateChanged?.call(false);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        return Container(
          height: TimelineTheme.scrollbarHeight,
          color: const Color(0xFF181818),
          child: Row(
            children: [
              // Track header offset spacer matching track headers column
              Container(
                width: TimelineTheme.trackHeaderWidth,
                color: const Color(0xFF141414),
                alignment: Alignment.center,
                child: Container(
                  height: 1,
                  color: Colors.white10,
                ),
              ),

              // Scrollbar track and thumb area
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final double viewportWidth = constraints.maxWidth;
                    if (viewportWidth <= 0) return const SizedBox.shrink();

                    final double totalDuration =
                        widget.controller.totalTimelineDuration;
                    final double contentWidth = math.max(
                      totalDuration *
                          widget.pixelsPerSecond *
                          widget.controller.zoomLevel,
                      viewportWidth,
                    );

                    final double maxScrollOffset = math.max(
                      0.0,
                      contentWidth - viewportWidth,
                    );

                    // Compute thumb width
                    double thumbWidth;
                    if (contentWidth <= viewportWidth) {
                      thumbWidth = viewportWidth;
                    } else {
                      thumbWidth =
                          (viewportWidth / contentWidth) * viewportWidth;
                      thumbWidth = thumbWidth.clamp(24.0, viewportWidth);
                    }

                    // Compute thumb left position
                    double thumbLeft = 0.0;
                    if (maxScrollOffset > 0.0 && thumbWidth < viewportWidth) {
                      final double scrollFraction = (widget
                                  .controller.scrollOffset /
                              maxScrollOffset)
                          .clamp(0.0, 1.0);
                      thumbLeft =
                          scrollFraction * (viewportWidth - thumbWidth);
                    }

                    final Color thumbColor = _isDragging
                        ? Colors.white54
                        : (_isHovering ? Colors.white38 : Colors.white24);

                    return MouseRegion(
                      onEnter: (_) => setState(() => _isHovering = true),
                      onExit: (_) => setState(() => _isHovering = false),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (details) {
                          widget.onInteraction?.call();
                          if (maxScrollOffset <= 0.0) return;
                          final double tapX = details.localPosition.dx;
                          if (tapX < thumbLeft) {
                            // Page left by one viewport width
                            final double newOffset = (widget.controller.scrollOffset - viewportWidth)
                                .clamp(0.0, maxScrollOffset);
                            widget.controller.setScrollOffset(newOffset);
                          } else if (tapX > thumbLeft + thumbWidth) {
                            // Page right by one viewport width
                            final double newOffset = (widget.controller.scrollOffset + viewportWidth)
                                .clamp(0.0, maxScrollOffset);
                            widget.controller.setScrollOffset(newOffset);
                          }
                        },
                        child: Container(
                          color: const Color(0xFF1E1E1E),
                          child: Stack(
                            children: [
                              Positioned(
                                left: thumbLeft,
                                top: 2,
                                bottom: 2,
                                width: thumbWidth,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onHorizontalDragStart: (_) {
                                    setState(() => _isDragging = true);
                                    widget.onDragStateChanged?.call(true);
                                    widget.onInteraction?.call();
                                  },
                                  onHorizontalDragUpdate: (details) {
                                    widget.onInteraction?.call();
                                    if (maxScrollOffset <= 0.0 ||
                                        thumbWidth >= viewportWidth) {
                                      return;
                                    }
                                    final double trackAvailable =
                                        viewportWidth - thumbWidth;
                                    final double deltaRatio =
                                        details.delta.dx / trackAvailable;
                                    final double newOffset =
                                        (widget.controller.scrollOffset +
                                                (deltaRatio * maxScrollOffset))
                                            .clamp(0.0, maxScrollOffset);
                                    widget.controller
                                        .setScrollOffset(newOffset);
                                  },
                                  onHorizontalDragEnd: (_) {
                                    setState(() => _isDragging = false);
                                    widget.onDragStateChanged?.call(false);
                                    widget.onInteraction?.call();
                                  },
                                  onHorizontalDragCancel: () {
                                    setState(() => _isDragging = false);
                                    widget.onDragStateChanged?.call(false);
                                    widget.onInteraction?.call();
                                  },
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: thumbColor,
                                      borderRadius: BorderRadius.circular(5.0),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
