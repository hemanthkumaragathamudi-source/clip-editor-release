import 'package:flutter/material.dart';

class TimelinePlayhead extends StatefulWidget {
  final double positionInSeconds;
  final double pixelsPerSecond;
  final double zoomLevel;
  final double scrollOffset;
  final bool enableHandleGestures;
  final bool? isDragging;
  final VoidCallback? onDragStart;
  final ValueChanged<double> onDragUpdate;
  final VoidCallback? onDragEnd;
  final VoidCallback? onDragCancel;

  const TimelinePlayhead({
    super.key,
    required this.positionInSeconds,
    required this.pixelsPerSecond,
    required this.zoomLevel,
    required this.scrollOffset,
    this.enableHandleGestures = true,
    this.isDragging,
    this.onDragStart,
    required this.onDragUpdate,
    this.onDragEnd,
    this.onDragCancel,
  });

  @override
  State<TimelinePlayhead> createState() => _TimelinePlayheadState();
}

class _TimelinePlayheadState extends State<TimelinePlayhead> {
  bool _isHovered = false;
  bool _isDragging = false;

  void _handlePanDown(DragDownDetails details) {
    widget.onDragStart?.call();
  }

  void _handlePanStart(DragStartDetails details) {
    setState(() {
      _isDragging = true;
    });
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    final double effectivePixels = widget.pixelsPerSecond * widget.zoomLevel;
    if (effectivePixels > 0) {
      final double deltaSeconds = details.delta.dx / effectivePixels;
      widget.onDragUpdate(widget.positionInSeconds + deltaSeconds);
    }
  }

  void _handlePanEnd(DragEndDetails details) {
    setState(() {
      _isDragging = false;
    });
    widget.onDragEnd?.call();
  }

  void _handlePanCancel() {
    setState(() {
      _isDragging = false;
    });
    widget.onDragCancel?.call();
  }

  @override
  Widget build(BuildContext context) {
    final double effectivePixels = widget.pixelsPerSecond * widget.zoomLevel;
    final double leftPosition =
        (widget.positionInSeconds * effectivePixels) - widget.scrollOffset;

    final bool effectiveDragging = widget.isDragging ?? _isDragging;

    final cursor = effectiveDragging
        ? SystemMouseCursors.grabbing
        : (_isHovered
            ? SystemMouseCursors.resizeLeftRight
            : SystemMouseCursors.basic);

    Widget handleWidget = Container(
      width: 28,
      height: 30,
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(
            color: Colors.red,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Colors.red.withAlpha(
                  effectiveDragging || _isHovered ? 180 : 100,
                ),
                blurRadius: effectiveDragging || _isHovered ? 6.0 : 2.0,
                spreadRadius: effectiveDragging || _isHovered ? 1.0 : 0.0,
              ),
            ],
          ),
        ),
      ),
    );

    if (widget.enableHandleGestures) {
      handleWidget = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanDown: _handlePanDown,
        onPanStart: _handlePanStart,
        onPanUpdate: _handlePanUpdate,
        onPanEnd: _handlePanEnd,
        onPanCancel: _handlePanCancel,
        child: handleWidget,
      );
    }

    // Bounded 28px column centered on the playhead needle:
    // 1. Top Handle Area (Ruler zone): 28px wide hit-target, 30px high
    // 2. Track Needle Area: Narrower 8px hit-target centered on 2px red line
    // With opaque: false on MouseRegion, clicks outside the 8px needle in the track area pass through.
    return Positioned(
      left: leftPosition - 14,
      top: 0,
      bottom: 0,
      width: 28,
      child: MouseRegion(
        key: const ValueKey('timeline_playhead_handle_mouse_region'),
        opaque: false,
        cursor: cursor,
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: Column(
          children: [
            handleWidget,
            // Track Needle Area (Narrower 8px hit area along tracks)
            Expanded(
              child: Center(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanDown: _handlePanDown,
                  onPanStart: _handlePanStart,
                  onPanUpdate: _handlePanUpdate,
                  onPanEnd: _handlePanEnd,
                  onPanCancel: _handlePanCancel,
                  child: Container(
                    width: 8,
                    alignment: Alignment.center,
                    child: Container(
                      width: 2,
                      color: Colors.red,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
