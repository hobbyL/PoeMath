import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/application/math_scratchpad_eraser.dart';

enum ScratchTool { pen, eraser, pan }

/// Vector canvas: one pointer draws, two pointers pan/zoom the camera.
class InfiniteScratchCanvas extends StatefulWidget {
  const InfiniteScratchCanvas({
    super.key,
    required this.document,
    required this.onChanged,
    this.readOnly = false,
    this.tool = ScratchTool.pen,
  });

  final MathScratchpadDocument document;
  final ValueChanged<MathScratchpadDocument> onChanged;
  final bool readOnly;
  final ScratchTool tool;

  @override
  State<InfiniteScratchCanvas> createState() => InfiniteScratchCanvasState();
}

class InfiniteScratchCanvasState extends State<InfiniteScratchCanvas> {
  MathScratchpadDocument _document = const MathScratchpadDocument.empty();
  final Map<int, Offset> _pointers = {};
  final List<MathScratchpadDocument> _undo = [];
  final List<MathScratchpadDocument> _redo = [];
  List<MathScratchpadPoint>? _activePoints;
  MathScratchpadDocument? _erasePreview;
  MathScratchpadPoint? _lastErasePoint;
  Offset? _eraserPosition;
  int _activeRevision = 0;
  int? _drawingPointer;
  int? _panPointer;
  double? _lastPinchDistance;
  Offset? _lastPinchCenter;
  double? _trackpadScale;
  Offset? _trackpadCenter;
  bool _cameraDirty = false;
  bool _limitReached = false;
  int _strokeSequence = 0;

  @override
  void initState() {
    super.initState();
    _document = widget.document;
  }

  @override
  void didUpdateWidget(covariant InfiniteScratchCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.document, oldWidget.document) &&
        !identical(widget.document, _document)) {
      _document = widget.document;
      _undo.clear();
      _redo.clear();
      _cancelDrawing();
      _pointers.clear();
      _panPointer = null;
    }
    if (widget.tool != oldWidget.tool ||
        widget.readOnly != oldWidget.readOnly) {
      _cancelDrawing();
    }
  }

  void _cancelDrawing() {
    _activePoints = null;
    _activeRevision++;
    _erasePreview = null;
    _lastErasePoint = null;
    _eraserPosition = null;
    _drawingPointer = null;
  }

  void _pointerDown(PointerDownEvent event) {
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length >= 2) {
      // 两指操作接管当前手势；第一根手指先移动也不能留下误画。
      _cancelDrawing();
      _panPointer = null;
      _lastPinchDistance = _pointerDistance();
      _lastPinchCenter = _pointerCenter();
      setState(() {});
      return;
    }
    if (widget.readOnly ||
        widget.tool == ScratchTool.pan ||
        event.buttons == kMiddleMouseButton) {
      _panPointer = event.pointer;
      return;
    }
    _drawingPointer = event.pointer;
    final point = _worldPoint(event.localPosition);
    if (widget.tool == ScratchTool.eraser) {
      _erasePreview = _document;
      _lastErasePoint = point;
      _eraserPosition = event.localPosition;
      _eraseSegment(point, point);
    } else {
      _activePoints = [point];
      _activeRevision++;
    }
    setState(() {});
  }

  void _pointerMove(PointerMoveEvent event) {
    final previousPosition = _pointers[event.pointer];
    if (previousPosition == null) return;
    _pointers[event.pointer] = event.localPosition;
    if (_pointers.length >= 2) {
      _moveCamera();
      return;
    }
    if (_panPointer == event.pointer) {
      _transformCamera(previousPosition, event.localPosition, 1);
      return;
    }
    if (_drawingPointer != event.pointer) return;
    final point = _worldPoint(event.localPosition);
    if (_lastErasePoint case final previous?) {
      _eraseSegment(previous, point);
      _lastErasePoint = point;
      _eraserPosition = event.localPosition;
      setState(() {});
      return;
    }
    if (_activePoints == null) return;
    final last = _activePoints!.last;
    if ((point.x - last.x).abs() + (point.y - last.y).abs() >= 0.4) {
      if (_document.pointCount + _activePoints!.length >=
          MathScratchpadDocument.maxPoints) {
        _limitReached = true;
        setState(() {});
        return;
      }
      _activePoints!.add(point);
      _activeRevision++;
      setState(() {});
    }
  }

  void _pointerUp(PointerEvent event, {bool cancelled = false}) {
    final wasDrawing = _drawingPointer == event.pointer;
    _pointers.remove(event.pointer);
    if (wasDrawing && !cancelled) _finishDrawing();
    if (_pointers.length < 2) _publishCamera();
    _cancelDrawing();
    _panPointer = null;
    _lastPinchDistance = _pointers.length >= 2 ? _pointerDistance() : null;
    _lastPinchCenter = _pointers.length >= 2 ? _pointerCenter() : null;
    if (mounted) setState(() {});
  }

  void _finishDrawing() {
    if (widget.readOnly) return;
    if (_erasePreview case final preview?) {
      if (!identical(preview, _document)) _commit(preview);
      return;
    }
    if (_activePoints case final points? when !widget.readOnly) {
      if (widget.tool == ScratchTool.pen && points.isNotEmpty) {
        if (_document.strokes.length >= MathScratchpadDocument.maxStrokes ||
            _document.pointCount + points.length >
                MathScratchpadDocument.maxPoints) {
          _limitReached = true;
        } else {
          _commit(
            _document.copyWith(
              strokes: [
                ..._document.strokes,
                MathScratchpadStroke(id: _nextStrokeId(), points: points),
              ],
            ),
          );
        }
      }
    }
  }

  void _moveCamera() {
    final distance = _pointerDistance();
    final center = _pointerCenter();
    final previousDistance = _lastPinchDistance;
    final previousCenter = _lastPinchCenter;
    if (previousDistance == null ||
        previousDistance == 0 ||
        previousCenter == null ||
        distance == 0) {
      _lastPinchDistance = distance;
      _lastPinchCenter = center;
      return;
    }
    _transformCamera(previousCenter, center, distance / previousDistance);
    _lastPinchDistance = distance;
    _lastPinchCenter = center;
  }

  void _transformCamera(Offset previousCenter, Offset center, double factor) {
    if (!factor.isFinite || factor <= 0) return;
    final nextScale = (_document.scale * factor)
        .clamp(MathScratchpadDocument.minScale, MathScratchpadDocument.maxScale)
        .toDouble();
    final ratio = nextScale / _document.scale;
    final translation = Offset(_document.translateX, _document.translateY);
    final nextTranslation = center - (previousCenter - translation) * ratio;
    _document = _document.copyWith(
      scale: nextScale,
      translateX: nextTranslation.dx
          .clamp(
            -MathScratchpadDocument.maxCoordinate,
            MathScratchpadDocument.maxCoordinate,
          )
          .toDouble(),
      translateY: nextTranslation.dy
          .clamp(
            -MathScratchpadDocument.maxCoordinate,
            MathScratchpadDocument.maxCoordinate,
          )
          .toDouble(),
    );
    _cameraDirty = true;
    setState(() {});
  }

  void _publishCamera() {
    if (!_cameraDirty) return;
    _cameraDirty = false;
    if (!widget.readOnly) widget.onChanged(_document);
  }

  /// 按钮以视口中心缩放，鼠标滚轮以光标所在位置缩放。
  void zoomBy(double factor, {Offset? focalPoint}) {
    if (_pointers.isNotEmpty || _trackpadScale != null) return;
    final center = focalPoint ?? context.size!.center(Offset.zero);
    _transformCamera(center, center, factor);
    _publishCamera();
  }

  void _pointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      zoomBy(
        math.exp(-event.scrollDelta.dy / 200),
        focalPoint: event.localPosition,
      );
    });
  }

  void _panZoomStart(PointerPanZoomStartEvent event) {
    _cancelDrawing();
    _panPointer = null;
    _trackpadScale = 1;
    _trackpadCenter = event.localPosition;
    setState(() {});
  }

  void _panZoomUpdate(PointerPanZoomUpdateEvent event) {
    final previousScale = _trackpadScale;
    final previousCenter = _trackpadCenter;
    if (previousScale == null || previousScale <= 0 || previousCenter == null) {
      return;
    }
    final center = previousCenter + event.localPanDelta;
    _transformCamera(previousCenter, center, event.scale / previousScale);
    _trackpadScale = event.scale;
    _trackpadCenter = center;
  }

  void _panZoomEnd(PointerPanZoomEndEvent event) {
    _trackpadScale = null;
    _trackpadCenter = null;
    _publishCamera();
  }

  double _pointerDistance() {
    final points = _pointers.values.toList();
    return (points[0] - points[1]).distance;
  }

  Offset _pointerCenter() {
    final points = _pointers.values.toList();
    return (points[0] + points[1]) / 2;
  }

  MathScratchpadPoint _worldPoint(Offset local) => MathScratchpadPoint(
    (local.dx - _document.translateX) / _document.scale,
    (local.dy - _document.translateY) / _document.scale,
  );

  String _nextStrokeId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${_strokeSequence++}';

  void _eraseSegment(MathScratchpadPoint from, MathScratchpadPoint to) {
    final next = MathScratchpadEraser.erase(
      document: _erasePreview!,
      from: from,
      to: to,
      nextStrokeId: _nextStrokeId,
    );
    // Cutting can add fragments. Never publish a document that cannot be saved.
    if (next.strokes.length > MathScratchpadDocument.maxStrokes ||
        next.pointCount > MathScratchpadDocument.maxPoints) {
      _limitReached = true;
      return;
    }
    _erasePreview = next;
  }

  void _hoverEraser(PointerHoverEvent event) {
    if (widget.readOnly || widget.tool != ScratchTool.eraser) return;
    setState(() => _eraserPosition = event.localPosition);
  }

  void _commit(MathScratchpadDocument next) {
    // Validate encoded size once per gesture, not on every pointer move.
    try {
      next.toJson();
    } on FormatException {
      _limitReached = true;
      return;
    }
    _limitReached = false;
    _undo.add(_document);
    _redo.clear();
    _document = next;
    widget.onChanged(next);
  }

  void undo() {
    if (widget.readOnly || _undo.isEmpty) return;
    _cancelDrawing();
    _redo.add(_document);
    _document = _undo.removeLast().copyWith(
      scale: _document.scale,
      translateX: _document.translateX,
      translateY: _document.translateY,
    );
    widget.onChanged(_document);
    setState(() {});
  }

  void redo() {
    if (widget.readOnly || _redo.isEmpty) return;
    _cancelDrawing();
    _undo.add(_document);
    _document = _redo.removeLast().copyWith(
      scale: _document.scale,
      translateX: _document.translateX,
      translateY: _document.translateY,
    );
    widget.onChanged(_document);
    setState(() {});
  }

  void clear() {
    if (widget.readOnly || _document.isEmpty) return;
    _cancelDrawing();
    _commit(_document.copyWith(strokes: const []));
    setState(() {});
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RepaintBoundary(
      child: ClipRect(
        child: Stack(
          children: [
            Positioned.fill(
              child: MouseRegion(
                onHover: _hoverEraser,
                onExit: (_) {
                  if (_drawingPointer == null && _eraserPosition != null) {
                    setState(() => _eraserPosition = null);
                  }
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _pointerDown,
                  onPointerMove: _pointerMove,
                  onPointerUp: _pointerUp,
                  onPointerCancel: (event) =>
                      _pointerUp(event, cancelled: true),
                  onPointerSignal: _pointerSignal,
                  onPointerPanZoomStart: _panZoomStart,
                  onPointerPanZoomUpdate: _panZoomUpdate,
                  onPointerPanZoomEnd: _panZoomEnd,
                  child: CustomPaint(
                    painter: _ScratchPainter(
                      document: _erasePreview ?? _document,
                      activePoints: _activePoints,
                      activeRevision: _activeRevision,
                      color: theme.colorScheme.onSurface,
                      eraserPosition: _eraserPosition,
                      eraserColor: theme.colorScheme.primary,
                      surfaceColor: theme.colorScheme.surface,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
            if (_limitReached)
              PositionedDirectional(
                start: SpacingTokens.xs,
                end: SpacingTokens.xs,
                bottom: SpacingTokens.xs,
                child: IgnorePointer(
                  child: ColoredCard(
                    color: theme.colorScheme.error,
                    padding: const EdgeInsets.all(SpacingTokens.xs),
                    child: Text(
                      '草稿容量已达上限，请清理后继续书写。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurface,
                      ),
                      textAlign: TextAlign.center,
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

class _ScratchPainter extends CustomPainter {
  const _ScratchPainter({
    required this.document,
    required this.activePoints,
    required this.activeRevision,
    required this.color,
    required this.eraserPosition,
    required this.eraserColor,
    required this.surfaceColor,
  });

  final MathScratchpadDocument document;
  final List<MathScratchpadPoint>? activePoints;
  final int activeRevision;
  final Color color;
  final Offset? eraserPosition;
  final Color eraserColor;
  final Color surfaceColor;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(document.translateX, document.translateY);
    canvas.scale(document.scale);
    for (final stroke in document.strokes) {
      _drawStroke(canvas, stroke.points, stroke.width);
    }
    if (activePoints != null && activePoints!.isNotEmpty) {
      _drawStroke(canvas, activePoints!, 3);
    }
    canvas.restore();
    if (eraserPosition case final position?) {
      // Screen-space outline keeps the physical eraser size stable at any zoom.
      final outline = Paint()
        ..style = PaintingStyle.stroke
        ..color = surfaceColor
        ..strokeWidth = 3;
      canvas.drawCircle(position, MathScratchpadEraser.screenRadius, outline);
      canvas.drawCircle(
        position,
        MathScratchpadEraser.screenRadius,
        outline
          ..color = eraserColor
          ..strokeWidth = 1.5,
      );
    }
  }

  void _drawStroke(
    Canvas canvas,
    List<MathScratchpadPoint> points,
    double width,
  ) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    if (points.length == 1) {
      canvas.drawCircle(
        Offset(points.single.x, points.single.y),
        width / 2,
        paint..style = PaintingStyle.fill,
      );
      return;
    }
    final path = Path()..moveTo(points.first.x, points.first.y);
    for (var index = 1; index < points.length; index++) {
      path.lineTo(points[index].x, points[index].y);
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ScratchPainter oldDelegate) =>
      !identical(document, oldDelegate.document) ||
      !identical(activePoints, oldDelegate.activePoints) ||
      activeRevision != oldDelegate.activeRevision ||
      color != oldDelegate.color ||
      eraserPosition != oldDelegate.eraserPosition ||
      eraserColor != oldDelegate.eraserColor ||
      surfaceColor != oldDelegate.surfaceColor;
}
