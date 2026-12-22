import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:poemath/core/services/math_worksheet_image_cropper.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';

class MathWorksheetCropDecision {
  const MathWorksheetCropDecision({
    required this.cropRect,
    this.cancelled = false,
  });

  const MathWorksheetCropDecision.cancelled()
    : cropRect = null,
      cancelled = true;

  final MathWorksheetCropRect? cropRect;
  final bool cancelled;
}

class MathWorksheetCropPage extends StatefulWidget {
  const MathWorksheetCropPage({super.key, required this.file});

  final File file;

  @override
  State<MathWorksheetCropPage> createState() => _MathWorksheetCropPageState();
}

class _MathWorksheetCropPageState extends State<MathWorksheetCropPage> {
  ui.Image? _image;
  Object? _loadError;
  Rect? _imageBounds;
  Offset? _dragStart;
  Offset? _dragEnd;
  _CropCorner? _activeResizeCorner;
  Offset? _resizeAnchor;
  Offset? _resizePoint;

  static const double _minimumCropExtent = 0.01;

  MathWorksheetCropRect? get _cropRect {
    final start = _dragStart;
    final end = _dragEnd;
    final bounds = _imageBounds;
    if (start == null || end == null || bounds == null) return null;
    final left = start.dx < end.dx ? start.dx : end.dx;
    final right = start.dx > end.dx ? start.dx : end.dx;
    final top = start.dy < end.dy ? start.dy : end.dy;
    final bottom = start.dy > end.dy ? start.dy : end.dy;
    final crop = MathWorksheetCropRect(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    );
    return crop.isValid ? crop : null;
  }

  @override
  void initState() {
    super.initState();
    _readImage();
  }

  Future<void> _loadImage() async {
    setState(() {
      _loadError = null;
      _image = null;
      _dragStart = null;
      _dragEnd = null;
    });
    await _readImage();
  }

  Future<void> _readImage() async {
    try {
      final size = await widget.file.length();
      if (size > MathWorksheetImageStore.maxImageBytes) {
        throw MathWorksheetImageLimitException(size);
      }
      final bytes = await widget.file.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        setState(() => _image = frame.image);
      } finally {
        codec.dispose();
      }
    } on Object catch (error) {
      if (mounted) setState(() => _loadError = error);
    }
  }

  Offset? _normalized(Offset localPosition) {
    final bounds = _imageBounds;
    if (bounds == null || !bounds.contains(localPosition)) return null;
    return Offset(
      ((localPosition.dx - bounds.left) / bounds.width).clamp(0, 1),
      ((localPosition.dy - bounds.top) / bounds.height).clamp(0, 1),
    );
  }

  void _startSelection(DragStartDetails details) {
    final point = _normalized(details.localPosition);
    if (point == null) return;
    setState(() {
      _activeResizeCorner = null;
      _dragStart = point;
      _dragEnd = point;
    });
  }

  void _updateSelection(DragUpdateDetails details) {
    if (_dragStart == null) return;
    final bounds = _imageBounds;
    if (bounds == null) return;
    final point = Offset(
      ((details.localPosition.dx - bounds.left) / bounds.width).clamp(0, 1),
      ((details.localPosition.dy - bounds.top) / bounds.height).clamp(0, 1),
    );
    setState(() => _dragEnd = point);
  }

  void _moveSelection(DragUpdateDetails details) {
    final current = _cropRect;
    final bounds = _imageBounds;
    if (current == null || bounds == null) return;
    final dx = details.delta.dx / bounds.width;
    final dy = details.delta.dy / bounds.height;
    final left = (current.left + dx).clamp(
      0.0,
      1.0 - current.right + current.left,
    );
    final top = (current.top + dy).clamp(
      0.0,
      1.0 - current.bottom + current.top,
    );
    setState(() {
      _dragStart = Offset(left, top);
      _dragEnd = Offset(
        left + current.right - current.left,
        top + current.bottom - current.top,
      );
    });
  }

  void _startResize(_CropCorner corner) {
    final current = _cropRect;
    if (current == null) return;
    final start = _pointForCorner(current, corner);
    setState(() {
      _activeResizeCorner = corner;
      _resizePoint = start;
      _resizeAnchor = _pointForCorner(current, corner.opposite);
    });
  }

  void _updateResize(DragUpdateDetails details) {
    final corner = _activeResizeCorner;
    final anchor = _resizeAnchor;
    final point = _resizePoint;
    final bounds = _imageBounds;
    if (corner == null || anchor == null || point == null || bounds == null) {
      return;
    }
    final nextPoint = Offset(
      (point.dx + details.delta.dx / bounds.width).clamp(0.0, 1.0),
      (point.dy + details.delta.dy / bounds.height).clamp(0.0, 1.0),
    );
    final nextRect = _rectFromCorner(anchor, nextPoint);
    final correctedPoint = _pointForCorner(nextRect, corner);
    setState(() {
      _resizePoint = correctedPoint;
      _dragStart = Offset(nextRect.left, nextRect.top);
      _dragEnd = Offset(nextRect.right, nextRect.bottom);
    });
  }

  void _finishResize() {
    if (_activeResizeCorner == null) return;
    setState(() {
      _activeResizeCorner = null;
      _resizeAnchor = null;
      _resizePoint = null;
    });
  }

  Offset _pointForCorner(MathWorksheetCropRect rect, _CropCorner corner) {
    return switch (corner) {
      _CropCorner.topLeft => Offset(rect.left, rect.top),
      _CropCorner.topRight => Offset(rect.right, rect.top),
      _CropCorner.bottomLeft => Offset(rect.left, rect.bottom),
      _CropCorner.bottomRight => Offset(rect.right, rect.bottom),
    };
  }

  MathWorksheetCropRect _rectFromCorner(Offset anchor, Offset point) {
    var left = anchor.dx < point.dx ? anchor.dx : point.dx;
    var right = anchor.dx > point.dx ? anchor.dx : point.dx;
    var top = anchor.dy < point.dy ? anchor.dy : point.dy;
    var bottom = anchor.dy > point.dy ? anchor.dy : point.dy;
    if (right - left < _minimumCropExtent) {
      if (point.dx <= anchor.dx) {
        left = (anchor.dx - _minimumCropExtent).clamp(0.0, 1.0);
        right = anchor.dx;
      } else {
        left = anchor.dx;
        right = (anchor.dx + _minimumCropExtent).clamp(0.0, 1.0);
      }
    }
    if (bottom - top < _minimumCropExtent) {
      if (point.dy <= anchor.dy) {
        top = (anchor.dy - _minimumCropExtent).clamp(0.0, 1.0);
        bottom = anchor.dy;
      } else {
        top = anchor.dy;
        bottom = (anchor.dy + _minimumCropExtent).clamp(0.0, 1.0);
      }
    }
    return MathWorksheetCropRect(
      left: left,
      top: top,
      right: right,
      bottom: bottom,
    );
  }

  void _finishSelection(DragEndDetails details) {
    if (_cropRect == null) {
      setState(() {
        _dragStart = null;
        _dragEnd = null;
      });
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final image = _image;
    return AppScaffold(
      appBar: AppBar(title: const Text('截取识别区域')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(SpacingTokens.md),
              child: Text(
                _cropRect == null
                    ? '在图片上拖动，框选要保留并识别的区域。'
                    : '拖动选区可移动，拖动四角可调整大小。',
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: _loadError != null
                  ? AppEmptyState(
                      icon: Icons.broken_image_outlined,
                      title: '图片无法读取',
                      description: '可以重试读取，或取消本次导入。',
                      actions: [
                        OutlinedButton.icon(
                          onPressed: _loadImage,
                          icon: const Icon(Icons.refresh),
                          label: const Text('重试'),
                        ),
                      ],
                    )
                  : image == null
                  ? const Center(child: CircularProgressIndicator())
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final viewport = Size(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        );
                        final fitted = applyBoxFit(
                          BoxFit.contain,
                          Size(image.width.toDouble(), image.height.toDouble()),
                          viewport,
                        );
                        _imageBounds = Alignment.center.inscribe(
                          fitted.destination,
                          Offset.zero & viewport,
                        );
                        final imageBounds = _imageBounds!;
                        final crop = _cropRect;
                        final selected = crop == null
                            ? null
                            : Rect.fromLTRB(
                                imageBounds.left +
                                    crop.left * imageBounds.width,
                                imageBounds.top + crop.top * imageBounds.height,
                                imageBounds.left +
                                    crop.right * imageBounds.width,
                                imageBounds.top +
                                    crop.bottom * imageBounds.height,
                              );
                        return SizedBox.expand(
                          child: Stack(
                            clipBehavior: Clip.hardEdge,
                            children: [
                              Positioned.fill(
                                child: GestureDetector(
                                  key: const ValueKey('worksheet-crop-canvas'),
                                  behavior: HitTestBehavior.opaque,
                                  onPanStart: _startSelection,
                                  onPanUpdate: _updateSelection,
                                  onPanEnd: _finishSelection,
                                  child: CustomPaint(
                                    painter: _MathWorksheetCropPainter(
                                      image: image,
                                      imageBounds: imageBounds,
                                      cropRect: crop,
                                      accent: theme.colorScheme.primary,
                                      scrim: theme.colorScheme.scrim,
                                    ),
                                  ),
                                ),
                              ),
                              if (selected != null) ...[
                                Positioned.fromRect(
                                  rect: selected,
                                  child: GestureDetector(
                                    key: const ValueKey(
                                      'worksheet-crop-selection',
                                    ),
                                    behavior: HitTestBehavior.opaque,
                                    onPanUpdate: _moveSelection,
                                    child: const SizedBox.expand(),
                                  ),
                                ),
                                for (final corner in _CropCorner.values)
                                  Positioned(
                                    left:
                                        _cornerPosition(selected, corner).dx -
                                        22,
                                    top:
                                        _cornerPosition(selected, corner).dy -
                                        22,
                                    width: 44,
                                    height: 44,
                                    child: GestureDetector(
                                      key: ValueKey(
                                        'worksheet-crop-handle-${corner.name}',
                                      ),
                                      behavior: HitTestBehavior.opaque,
                                      onPanStart: (_) => _startResize(corner),
                                      onPanUpdate: _updateResize,
                                      onPanEnd: (_) => _finishResize(),
                                      onPanCancel: _finishResize,
                                      child: Center(
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            color: theme.colorScheme.surface,
                                            border: Border.all(
                                              color: theme.colorScheme.primary,
                                              width: 2,
                                            ),
                                            shape: BoxShape.circle,
                                          ),
                                          child: const SizedBox(
                                            width: 12,
                                            height: 12,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(SpacingTokens.md),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_cropRect != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton.icon(
                        onPressed: () => setState(() {
                          _dragStart = null;
                          _dragEnd = null;
                        }),
                        icon: const Icon(Icons.restart_alt),
                        label: const Text('重选区域'),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed: () => Navigator.of(context)
                              .pop(const MathWorksheetCropDecision.cancelled()),
                          child: const Text('取消导入'),
                        ),
                      ),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: image == null
                              ? null
                              : () => Navigator.of(context).pop(
                                  const MathWorksheetCropDecision(
                                    cropRect: null,
                                  ),
                                ),
                          child: const Text('使用整张图片'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: SpacingTokens.xs),
                  FilledButton.icon(
                    onPressed: _cropRect == null
                        ? null
                        : () => Navigator.of(
                            context,
                          ).pop(MathWorksheetCropDecision(cropRect: _cropRect)),
                    icon: const Icon(Icons.crop),
                    label: const Text('使用裁剪区域'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _CropCorner { topLeft, topRight, bottomLeft, bottomRight }

extension on _CropCorner {
  _CropCorner get opposite => switch (this) {
    _CropCorner.topLeft => _CropCorner.bottomRight,
    _CropCorner.topRight => _CropCorner.bottomLeft,
    _CropCorner.bottomLeft => _CropCorner.topRight,
    _CropCorner.bottomRight => _CropCorner.topLeft,
  };
}

Offset _cornerPosition(Rect rect, _CropCorner corner) => switch (corner) {
  _CropCorner.topLeft => rect.topLeft,
  _CropCorner.topRight => rect.topRight,
  _CropCorner.bottomLeft => rect.bottomLeft,
  _CropCorner.bottomRight => rect.bottomRight,
};

class _MathWorksheetCropPainter extends CustomPainter {
  const _MathWorksheetCropPainter({
    required this.image,
    required this.imageBounds,
    required this.cropRect,
    required this.accent,
    required this.scrim,
  });

  final ui.Image image;
  final Rect imageBounds;
  final MathWorksheetCropRect? cropRect;
  final Color accent;
  final Color scrim;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      imageBounds,
      Paint()..filterQuality = FilterQuality.medium,
    );
    final crop = cropRect;
    if (crop == null) return;
    final selected = Rect.fromLTRB(
      imageBounds.left + crop.left * imageBounds.width,
      imageBounds.top + crop.top * imageBounds.height,
      imageBounds.left + crop.right * imageBounds.width,
      imageBounds.top + crop.bottom * imageBounds.height,
    );
    final mask = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(selected);
    canvas.drawPath(mask, Paint()..color = scrim.withValues(alpha: 0.55));
    canvas.drawRect(
      selected,
      Paint()
        ..color = accent
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _MathWorksheetCropPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.imageBounds != imageBounds ||
      oldDelegate.cropRect != cropRect ||
      oldDelegate.accent != accent ||
      oldDelegate.scrim != scrim;
}
