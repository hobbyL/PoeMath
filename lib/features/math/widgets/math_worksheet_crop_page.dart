import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:poemath/core/services/math_worksheet_image_cropper.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';

class MathWorksheetCropDecision {
  const MathWorksheetCropDecision({
    required this.cropRect,
    this.imageTransforms = const [],
    this.cancelled = false,
  });

  const MathWorksheetCropDecision.cancelled()
    : cropRect = null,
      imageTransforms = const [],
      cancelled = true;

  final MathWorksheetCropRect? cropRect;
  final List<MathWorksheetImageTransform> imageTransforms;
  final bool cancelled;
}

class MathWorksheetCropPage extends StatefulWidget {
  const MathWorksheetCropPage({super.key, required this.file});

  final File file;

  @override
  State<MathWorksheetCropPage> createState() => _MathWorksheetCropPageState();
}

class _MathWorksheetCropPageState extends State<MathWorksheetCropPage> {
  ui.Image? _sourceImage;
  ui.Image? _image;
  Object? _loadError;
  Rect? _imageBounds;
  Offset? _dragStart;
  Offset? _dragEnd;
  Offset? _selectionAnchor;
  _CropCorner? _activeResizeCorner;
  Offset? _resizeAnchor;
  Offset? _resizePoint;
  List<MathWorksheetImageTransform> _imageTransforms = const [];
  _CropAspectRatioPreset _aspectRatioPreset = _CropAspectRatioPreset.free;
  double? _aspectRatio;
  final List<_CropEditorSnapshot> _undoStack = [];
  final List<_CropEditorSnapshot> _redoStack = [];
  bool _isTransforming = false;

  static const double _minimumCropExtent = 0.01;

  MathWorksheetCropRect? get _cropRect {
    final start = _dragStart;
    final end = _dragEnd;
    if (start == null || end == null) return null;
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
    final previousSource = _sourceImage;
    final previousImage = _image;
    if (previousImage != null && previousImage != previousSource) {
      previousImage.dispose();
    }
    previousSource?.dispose();
    setState(() {
      _loadError = null;
      _sourceImage = null;
      _image = null;
      _dragStart = null;
      _dragEnd = null;
      _selectionAnchor = null;
      _imageTransforms = const [];
      _aspectRatioPreset = _CropAspectRatioPreset.free;
      _aspectRatio = null;
      _undoStack.clear();
      _redoStack.clear();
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
        setState(() {
          _sourceImage = frame.image;
          _image = frame.image;
          _dragStart = Offset.zero;
          _dragEnd = const Offset(1, 1);
          _imageTransforms = const [];
          _aspectRatioPreset = _CropAspectRatioPreset.free;
          _aspectRatio = null;
          _undoStack.clear();
          _redoStack.clear();
        });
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
    _beginUndoableEdit();
    setState(() {
      _activeResizeCorner = null;
      _selectionAnchor = point;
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
    final anchor = _selectionAnchor ?? _dragStart;
    if (anchor == null) return;
    final selected = _rectFromAnchorAndPoint(anchor, point, _aspectRatio);
    setState(() {
      _dragStart = Offset(selected.left, selected.top);
      _dragEnd = Offset(selected.right, selected.bottom);
    });
  }

  void _startMoveSelection(DragStartDetails details) {
    _beginUndoableEdit();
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
    _beginUndoableEdit();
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
    final nextRect = _rectFromAnchorAndPoint(anchor, nextPoint, _aspectRatio);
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

  MathWorksheetCropRect _rectFromAnchorAndPoint(
    Offset anchor,
    Offset point,
    double? aspectRatio,
  ) {
    if (aspectRatio == null || aspectRatio <= 0) {
      return _rectFromCorner(anchor, point);
    }
    final image = _image;
    if (image == null) return _rectFromCorner(anchor, point);

    final normalizedRatio = aspectRatio * image.height / image.width;
    final dx = point.dx - anchor.dx;
    final dy = point.dy - anchor.dy;
    final directionX = dx < 0 ? -1.0 : 1.0;
    final directionY = dy < 0 ? -1.0 : 1.0;
    final maxWidth = directionX < 0 ? anchor.dx : 1 - anchor.dx;
    final maxHeight = directionY < 0 ? anchor.dy : 1 - anchor.dy;
    var width = dx.abs();
    var height = dy.abs();

    if (width == 0 && height == 0) {
      width = _minimumCropExtent;
      height = width / normalizedRatio;
    } else if (width == 0) {
      width = height * normalizedRatio;
    } else if (height == 0) {
      height = width / normalizedRatio;
    } else if (width / height > normalizedRatio) {
      width = height * normalizedRatio;
    } else {
      height = width / normalizedRatio;
    }

    final scale = math.min(1.0, math.min(maxWidth / width, maxHeight / height));
    width *= scale;
    height *= scale;
    final left = directionX < 0 ? anchor.dx - width : anchor.dx;
    final top = directionY < 0 ? anchor.dy - height : anchor.dy;
    return MathWorksheetCropRect(
      left: left,
      top: top,
      right: left + width,
      bottom: top + height,
    );
  }

  MathWorksheetCropRect _fitRectToAspectRatio(
    MathWorksheetCropRect crop,
    double aspectRatio, {
    int? imageWidth,
    int? imageHeight,
  }) {
    final image = _image;
    final widthInPixels = imageWidth ?? image?.width;
    final heightInPixels = imageHeight ?? image?.height;
    if (widthInPixels == null || heightInPixels == null || aspectRatio <= 0) {
      return crop;
    }
    final normalizedRatio = aspectRatio * heightInPixels / widthInPixels;
    var width = crop.right - crop.left;
    var height = crop.bottom - crop.top;
    if (width / height > normalizedRatio) {
      width = height * normalizedRatio;
    } else {
      height = width / normalizedRatio;
    }
    final centerX = (crop.left + crop.right) / 2;
    final centerY = (crop.top + crop.bottom) / 2;
    final left = (centerX - width / 2).clamp(0.0, 1.0 - width);
    final top = (centerY - height / 2).clamp(0.0, 1.0 - height);
    return MathWorksheetCropRect(
      left: left,
      top: top,
      right: left + width,
      bottom: top + height,
    );
  }

  void _finishSelection(DragEndDetails details) {
    _selectionAnchor = null;
    if (_cropRect == null) {
      setState(() {
        _dragStart = null;
        _dragEnd = null;
        _selectionAnchor = null;
      });
    }
  }

  _CropEditorSnapshot _captureSnapshot() => _CropEditorSnapshot(
    cropRect: _cropRect,
    imageTransforms: _imageTransforms,
    aspectRatioPreset: _aspectRatioPreset,
    aspectRatio: _aspectRatio,
  );

  void _recordUndoSnapshot(_CropEditorSnapshot snapshot) {
    _undoStack.add(snapshot);
    if (_undoStack.length > 40) _undoStack.removeAt(0);
    _redoStack.clear();
  }

  void _beginUndoableEdit() => _recordUndoSnapshot(_captureSnapshot());

  Future<ui.Image> _renderImageWithTransforms(
    List<MathWorksheetImageTransform> transforms,
  ) async {
    final source = _sourceImage;
    if (source == null) throw StateError('原始图片尚未读取');
    var current = source;
    ui.Image? generated;
    try {
      for (final transform in transforms) {
        final next = await const MathWorksheetImageCropper().transformImage(
          current,
          transform,
        );
        generated?.dispose();
        generated = next;
        current = next;
      }
      return current;
    } on Object {
      generated?.dispose();
      rethrow;
    }
  }

  List<MathWorksheetImageTransform> _composeImageTransforms(
    MathWorksheetImageTransform next,
  ) {
    var quarterTurns = 0;
    var mirrored = false;
    for (final transform in [..._imageTransforms, next]) {
      switch (transform) {
        case MathWorksheetImageTransform.rotateClockwise:
          quarterTurns = (quarterTurns + 1) % 4;
          break;
        case MathWorksheetImageTransform.flipHorizontally:
          quarterTurns = (4 - quarterTurns) % 4;
          mirrored = !mirrored;
          break;
        case MathWorksheetImageTransform.flipVertically:
          quarterTurns = (2 - quarterTurns + 4) % 4;
          mirrored = !mirrored;
          break;
      }
    }
    return List.unmodifiable([
      if (mirrored) MathWorksheetImageTransform.flipHorizontally,
      for (var turn = 0; turn < quarterTurns; turn++)
        MathWorksheetImageTransform.rotateClockwise,
    ]);
  }

  Future<void> _applyImageTransform(
    MathWorksheetImageTransform transform,
  ) async {
    if (_image == null || _isTransforming) return;
    final previousSnapshot = _captureSnapshot();
    final transforms = _composeImageTransforms(transform);
    setState(() => _isTransforming = true);
    ui.Image? nextImage;
    try {
      nextImage = await _renderImageWithTransforms(transforms);
      if (!mounted) return;
      final previousImage = _image;
      var crop = _cropRect;
      var nextAspectRatio = _aspectRatio;
      if (transform == MathWorksheetImageTransform.rotateClockwise) {
        if (_aspectRatioPreset == _CropAspectRatioPreset.original &&
            nextAspectRatio != null) {
          nextAspectRatio = 1 / nextAspectRatio;
        }
        if (crop != null) {
          crop = MathWorksheetCropRect(
            left: 1 - crop.bottom,
            top: crop.left,
            right: 1 - crop.top,
            bottom: crop.right,
          );
        }
      }
      if (crop != null && nextAspectRatio != null) {
        crop = _fitRectToAspectRatio(
          crop,
          nextAspectRatio,
          imageWidth: nextImage.width,
          imageHeight: nextImage.height,
        );
      }
      _recordUndoSnapshot(previousSnapshot);
      setState(() {
        _image = nextImage;
        _imageTransforms = transforms;
        _aspectRatio = nextAspectRatio;
        _dragStart = crop == null ? null : Offset(crop.left, crop.top);
        _dragEnd = crop == null ? null : Offset(crop.right, crop.bottom);
      });
      if (previousImage != null && previousImage != _sourceImage) {
        previousImage.dispose();
      }
      nextImage = null;
    } on Object {
      if (mounted) {
        AppFeedback.show(
          context,
          transform == MathWorksheetImageTransform.rotateClockwise
              ? '旋转图片失败，请重试'
              : '翻转图片失败，请重试',
          kind: AppFeedbackKind.error,
        );
      }
    } finally {
      if (nextImage != null && nextImage != _sourceImage) nextImage.dispose();
      if (mounted) setState(() => _isTransforming = false);
    }
  }

  Future<void> _chooseFlipDirection() async {
    final transform = await AppSelectionSheet.show<MathWorksheetImageTransform>(
      context: context,
      title: '翻转图片',
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return AppTileGroup(
          children: [
            AppTile(
              icon: Icons.swap_horiz,
              iconColor: theme.colorScheme.primary,
              title: '水平翻转',
              subtitle: '',
              onTap: () =>
                  Navigator.of(sheetContext)
                      .pop(MathWorksheetImageTransform.flipHorizontally),
            ),
            AppTile(
              icon: Icons.swap_vert,
              iconColor: theme.colorScheme.primary,
              title: '垂直翻转',
              subtitle: '',
              onTap: () =>
                  Navigator.of(sheetContext)
                      .pop(MathWorksheetImageTransform.flipVertically),
            ),
          ],
        );
      },
    );
    if (transform != null && mounted) await _applyImageTransform(transform);
  }

  Future<void> _undo() => _restoreHistory(_undoStack, _redoStack);

  Future<void> _redo() => _restoreHistory(_redoStack, _undoStack);

  Future<void> _restoreHistory(
    List<_CropEditorSnapshot> from,
    List<_CropEditorSnapshot> to,
  ) async {
    if (from.isEmpty || _isTransforming) return;
    final target = from.last;
    final currentSnapshot = _captureSnapshot();
    setState(() => _isTransforming = true);
    ui.Image? nextImage;
    try {
      nextImage = await _renderImageWithTransforms(target.imageTransforms);
      if (!mounted) return;
      final previousImage = _image;
      from.removeLast();
      to.add(currentSnapshot);
      setState(() {
        _image = nextImage;
        _imageTransforms = target.imageTransforms;
        _aspectRatioPreset = target.aspectRatioPreset;
        _aspectRatio = target.aspectRatio;
        _dragStart = target.cropRect == null
            ? null
            : Offset(target.cropRect!.left, target.cropRect!.top);
        _dragEnd = target.cropRect == null
            ? null
            : Offset(target.cropRect!.right, target.cropRect!.bottom);
        _selectionAnchor = null;
      });
      if (previousImage != null && previousImage != _sourceImage) {
        previousImage.dispose();
      }
      nextImage = null;
    } on Object {
      if (mounted) {
        AppFeedback.show(context, '恢复编辑操作失败，请重试', kind: AppFeedbackKind.error);
      }
    } finally {
      if (nextImage != null && nextImage != _sourceImage) nextImage.dispose();
      if (mounted) setState(() => _isTransforming = false);
    }
  }

  Future<void> _chooseAspectRatio() async {
    final selected = await AppSelectionSheet.show<_CropAspectRatioPreset>(
      context: context,
      title: '裁剪比例',
      builder: (sheetContext) => AppTileChoiceGroup<_CropAspectRatioPreset>(
        choices: [
          for (final preset in _CropAspectRatioPreset.values)
            AppTileChoice(value: preset, title: preset.title),
        ],
        selectedValue: _aspectRatioPreset,
        onChanged: (preset) => Navigator.of(sheetContext).pop(preset),
      ),
    );
    if (selected == null || !mounted || _isTransforming) return;
    final image = _image;
    if (image == null) return;
    final aspectRatio = switch (selected) {
      _CropAspectRatioPreset.free => null,
      _CropAspectRatioPreset.original => image.width / image.height,
      _CropAspectRatioPreset.square => 1.0,
      _CropAspectRatioPreset.landscapeFourThree => 4 / 3,
      _CropAspectRatioPreset.portraitThreeFour => 3 / 4,
      _CropAspectRatioPreset.landscapeSixteenNine => 16 / 9,
      _CropAspectRatioPreset.portraitNineSixteen => 9 / 16,
    };
    if (selected == _aspectRatioPreset && aspectRatio == _aspectRatio) return;
    final previousSnapshot = _captureSnapshot();
    var crop =
        _cropRect ??
        const MathWorksheetCropRect(left: 0, top: 0, right: 1, bottom: 1);
    if (aspectRatio != null) {
      crop = _fitRectToAspectRatio(crop, aspectRatio);
    }
    _recordUndoSnapshot(previousSnapshot);
    setState(() {
      _aspectRatioPreset = selected;
      _aspectRatio = aspectRatio;
      _dragStart = Offset(crop.left, crop.top);
      _dragEnd = Offset(crop.right, crop.bottom);
    });
  }

  void _save() {
    if (_image == null || _isTransforming) return;
    Navigator.of(context).pop(
      MathWorksheetCropDecision(
        cropRect: _isFullImageSelected ? null : _cropRect,
        imageTransforms: List.unmodifiable(_imageTransforms),
      ),
    );
  }

  @override
  void dispose() {
    final sourceImage = _sourceImage;
    final image = _image;
    if (image != null && image != sourceImage) image.dispose();
    sourceImage?.dispose();
    super.dispose();
  }

  Widget _buildEditorToolbar() => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: SpacingTokens.sm,
      vertical: SpacingTokens.xs,
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        IconButton(
          tooltip: '裁剪比例：${_aspectRatioPreset.title}',
          onPressed: _isTransforming ? null : _chooseAspectRatio,
          icon: const Icon(Icons.aspect_ratio),
        ),
        IconButton(
          tooltip: '翻转',
          onPressed: _isTransforming ? null : _chooseFlipDirection,
          icon: const Icon(Icons.flip),
        ),
        IconButton(
          tooltip: '撤销',
          onPressed: _undoStack.isEmpty || _isTransforming ? null : _undo,
          icon: const Icon(Icons.undo),
        ),
        IconButton(
          tooltip: '重做',
          onPressed: _redoStack.isEmpty || _isTransforming ? null : _redo,
          icon: const Icon(Icons.redo),
        ),
        IconButton(
          tooltip: '顺时针旋转90度',
          onPressed: _isTransforming
              ? null
              : () => _applyImageTransform(
                  MathWorksheetImageTransform.rotateClockwise,
                ),
          icon: const Icon(Icons.rotate_right),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final image = _image;
    return AppScaffold(
      appBar: AppBar(
        title: const Text('编辑图片'),
        actions: [
          IconButton(
            tooltip: '保存',
            onPressed: image == null || _isTransforming ? null : _save,
            icon: const Icon(Icons.save_outlined),
          ),
        ],
      ),
      body: SafeArea(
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
            : Column(
                children: [
                  _buildEditorToolbar(),
                  Expanded(
                    child: LayoutBuilder(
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
                                    onPanStart: _startMoveSelection,
                                    onPanUpdate: _moveSelection,
                                    child: const SizedBox.expand(),
                                  ),
                                ),
                                for (final corner in _CropCorner.values)
                                  _buildResizeHandle(
                                    corner: corner,
                                    selected: selected,
                                    viewport: viewport,
                                    theme: theme,
                                  ),
                              ],
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  bool get _isFullImageSelected {
    final crop = _cropRect;
    return crop != null &&
        crop.left == 0 &&
        crop.top == 0 &&
        crop.right == 1 &&
        crop.bottom == 1;
  }

  Widget _buildResizeHandle({
    required _CropCorner corner,
    required Rect selected,
    required Size viewport,
    required ThemeData theme,
  }) {
    const touchSize = 44.0;
    const halfTouchSize = touchSize / 2;
    final cornerPosition = _cornerPosition(selected, corner);
    final maxLeft = (viewport.width - touchSize).clamp(0.0, double.infinity);
    final maxTop = (viewport.height - touchSize).clamp(0.0, double.infinity);
    final left = (cornerPosition.dx - halfTouchSize).clamp(0.0, maxLeft);
    final top = (cornerPosition.dy - halfTouchSize).clamp(0.0, maxTop);
    return Positioned(
      left: left,
      top: top,
      width: touchSize,
      height: touchSize,
      child: GestureDetector(
        key: ValueKey('worksheet-crop-handle-${corner.name}'),
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => _startResize(corner),
        onPanUpdate: _updateResize,
        onPanEnd: (_) => _finishResize(),
        onPanCancel: _finishResize,
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              border: Border.all(color: theme.colorScheme.primary, width: 2),
              shape: BoxShape.circle,
            ),
            child: const SizedBox(width: 12, height: 12),
          ),
        ),
      ),
    );
  }
}

enum _CropAspectRatioPreset {
  free,
  original,
  square,
  landscapeFourThree,
  portraitThreeFour,
  landscapeSixteenNine,
  portraitNineSixteen,
}

extension on _CropAspectRatioPreset {
  String get title => switch (this) {
    _CropAspectRatioPreset.free => '自由',
    _CropAspectRatioPreset.original => '原图',
    _CropAspectRatioPreset.square => '1:1',
    _CropAspectRatioPreset.landscapeFourThree => '4:3',
    _CropAspectRatioPreset.portraitThreeFour => '3:4',
    _CropAspectRatioPreset.landscapeSixteenNine => '16:9',
    _CropAspectRatioPreset.portraitNineSixteen => '9:16',
  };
}

class _CropEditorSnapshot {
  _CropEditorSnapshot({
    required this.cropRect,
    required List<MathWorksheetImageTransform> imageTransforms,
    required this.aspectRatioPreset,
    required this.aspectRatio,
  }) : imageTransforms = List.unmodifiable(imageTransforms);

  final MathWorksheetCropRect? cropRect;
  final List<MathWorksheetImageTransform> imageTransforms;
  final _CropAspectRatioPreset aspectRatioPreset;
  final double? aspectRatio;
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
