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
        padding: const EdgeInsets.only(top: 1),
        child: DecoratedBox(
          decoration: BoxDecoration(
            boxShadow: [
              BoxShadow(
                color: const Color(0xFFFF4D4F).withAlpha(
                  effectiveDragging || _isHovered ? 185 : 95,
                ),
                blurRadius: effectiveDragging || _isHovered ? 6.0 : 2.5,
                spreadRadius: effectiveDragging || _isHovered ? 1.0 : 0.0,
              ),
            ],
          ),
          child: CustomPaint(
            key: const ValueKey('timeline_playhead_cap'),
            size: const Size(14, 16),
            painter: _PlayheadCapPainter(
              fillColor: effectiveDragging || _isHovered
                  ? const Color(0xFFFF6B6D)
                  : const Color(0xFFFF4D4F),
              strokeColor: const Color(0xFF121417),
            ),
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
                      decoration: const BoxDecoration(
                        color: Color(0xFFFF4D4F),
                        boxShadow: [
                          BoxShadow(
                            color: Color(0xB3121417),
                            blurRadius: 2.0,
                          ),
                        ],
                      ),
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

class _PlayheadCapPainter extends CustomPainter {
  final Color fillColor;
  final Color strokeColor;

  const _PlayheadCapPainter({
    required this.fillColor,
    required this.strokeColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(1.5, 1.0)
      ..lineTo(size.width - 1.5, 1.0)
      ..lineTo(size.width - 1.5, size.height * 0.56)
      ..lineTo(size.width / 2, size.height - 1.0)
      ..lineTo(1.5, size.height * 0.56)
      ..close();

    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;
    final strokePaint = Paint()
      ..color = strokeColor
      ..strokeWidth = 1.25
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(path, fillPaint);
    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _PlayheadCapPainter oldDelegate) {
    return oldDelegate.fillColor != fillColor ||
        oldDelegate.strokeColor != strokeColor;
  }
}
