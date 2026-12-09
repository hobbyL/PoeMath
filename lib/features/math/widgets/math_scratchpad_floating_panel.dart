import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';

class MathScratchpadFloatingPanel extends StatefulWidget {
  // 小窗保持紧凑，更多工具横向滚动；窗口可拉宽以显示全部操作。
  static const preferredWidth =
      SpacingTokens.minTapTarget * 8 + SpacingTokens.xs * 2;
  static const minimumWidth =
      SpacingTokens.minTapTarget * 6 + SpacingTokens.xs * 2;
  static const minimumHeight = SpacingTokens.minTapTarget * 4;

  const MathScratchpadFloatingPanel({
    super.key,
    required this.document,
    required this.onChanged,
    required this.onClose,
    required this.onMove,
    required this.onResize,
    required this.expanded,
    this.onSizeChanged,
    this.readOnly = false,
  });

  final MathScratchpadDocument document;
  final ValueChanged<MathScratchpadDocument> onChanged;
  final VoidCallback onClose;
  final ValueChanged<Offset> onMove;
  final ValueChanged<bool> onResize;
  final bool expanded;
  final ValueChanged<Size>? onSizeChanged;
  final bool readOnly;

  @override
  State<MathScratchpadFloatingPanel> createState() =>
      _MathScratchpadFloatingPanelState();
}

class _MathScratchpadFloatingPanelState
    extends State<MathScratchpadFloatingPanel> {
  final _canvasKey = GlobalKey<InfiniteScratchCanvasState>();
  final _toolsScrollController = ScrollController();
  ScratchTool _tool = ScratchTool.pen;
  Offset? _resizeStartPosition;
  Size? _resizeStartSize;

  @override
  void dispose() {
    _toolsScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ColoredCard(
      color: scheme.primary,
      padding: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SpacingTokens.xs,
                ),
                child: Row(
                  key: const ValueKey('math-scratchpad-toolbar'),
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanUpdate: widget.readOnly
                          ? null
                          : (details) => widget.onMove(details.delta),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: SpacingTokens.minTapTarget,
                          minHeight: SpacingTokens.minTapTarget,
                        ),
                        child: Center(
                          widthFactor: 1,
                          heightFactor: 1,
                          child: Text(
                            widget.readOnly ? '草稿回看' : '草稿',
                            maxLines: 1,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: scheme.onSurface,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!widget.readOnly) ...[
                      Expanded(
                        // 窄屏/大字号只横向滚动工具，不换行或缩小点击区域。
                        child: MediaQuery.removePadding(
                          context: context,
                          removeTop: true,
                          removeBottom: true,
                          removeLeft: true,
                          removeRight: true,
                          child: Scrollbar(
                            controller: _toolsScrollController,
                            thumbVisibility: true,
                            scrollbarOrientation: ScrollbarOrientation.bottom,
                            thickness: SpacingTokens.xs / 2,
                            child: SingleChildScrollView(
                              controller: _toolsScrollController,
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  _toolButton(
                                    context,
                                    tool: ScratchTool.pen,
                                    icon: const Icon(Icons.edit_outlined),
                                    selectedIcon: const Icon(Icons.edit),
                                    tooltip: '画笔',
                                  ),
                                  _toolButton(
                                    context,
                                    tool: ScratchTool.eraser,
                                    icon: const _ScratchEraserIcon(),
                                    tooltip: '橡皮',
                                  ),
                                  _toolButton(
                                    context,
                                    tool: ScratchTool.pan,
                                    icon: const Icon(Icons.pan_tool_outlined),
                                    selectedIcon: const Icon(Icons.pan_tool),
                                    tooltip: '移动画布',
                                  ),
                                  IconButton(
                                    tooltip: '缩小画布',
                                    onPressed:
                                        widget.document.scale >
                                            MathScratchpadDocument.minScale
                                        ? () => _canvasKey.currentState?.zoomBy(
                                            1 / 1.25,
                                          )
                                        : null,
                                    icon: const Icon(Icons.zoom_out_rounded),
                                    style: _toolbarButtonStyle(context),
                                  ),
                                  IconButton(
                                    tooltip: '放大画布',
                                    onPressed:
                                        widget.document.scale <
                                            MathScratchpadDocument.maxScale
                                        ? () => _canvasKey.currentState?.zoomBy(
                                            1.25,
                                          )
                                        : null,
                                    icon: const Icon(Icons.zoom_in_rounded),
                                    style: _toolbarButtonStyle(context),
                                  ),
                                  IconButton(
                                    tooltip: '撤销',
                                    onPressed:
                                        _canvasKey.currentState?.canUndo == true
                                        ? _canvasKey.currentState?.undo
                                        : null,
                                    icon: const Icon(Icons.undo_rounded),
                                    style: _toolbarButtonStyle(context),
                                  ),
                                  IconButton(
                                    tooltip: '重做',
                                    onPressed:
                                        _canvasKey.currentState?.canRedo == true
                                        ? _canvasKey.currentState?.redo
                                        : null,
                                    icon: const Icon(Icons.redo_rounded),
                                    style: _toolbarButtonStyle(context),
                                  ),
                                  IconButton(
                                    tooltip: '清空',
                                    onPressed: widget.document.isEmpty
                                        ? null
                                        : () =>
                                              _canvasKey.currentState?.clear(),
                                    icon: const Icon(
                                      Icons.delete_outline_rounded,
                                    ),
                                    style: _toolbarButtonStyle(context),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: widget.expanded ? '收起草稿窗' : '展开草稿窗',
                        onPressed: () => widget.onResize(!widget.expanded),
                        icon: Icon(
                          widget.expanded
                              ? Icons.close_fullscreen_rounded
                              : Icons.open_in_full_rounded,
                        ),
                        style: _toolbarButtonStyle(context),
                      ),
                    ] else
                      const Spacer(),
                    IconButton(
                      tooltip: widget.readOnly ? '返回练习记录' : '隐藏草稿窗',
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded),
                      style: _toolbarButtonStyle(context),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ColoredBox(
                  color: scheme.surface,
                  child: InfiniteScratchCanvas(
                    key: _canvasKey,
                    document: widget.document,
                    onChanged: _onCanvasChanged,
                    readOnly: widget.readOnly,
                    tool: _tool,
                  ),
                ),
              ),
            ],
          ),
          if (!widget.readOnly && widget.onSizeChanged != null)
            Positioned(
              right: 0,
              bottom: 0,
              child: Tooltip(
                message: '拖动调整草稿窗大小',
                child: Semantics(
                  label: '调整草稿窗大小',
                  hint: '拖动右下角调整宽度和高度',
                  child: MouseRegion(
                    cursor: SystemMouseCursors.resizeDownRight,
                    child: GestureDetector(
                      key: const ValueKey('math-scratchpad-resize-handle'),
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onPanStart: (details) {
                        _resizeStartPosition = details.globalPosition;
                        _resizeStartSize = context.size;
                      },
                      onPanUpdate: (details) {
                        final start = _resizeStartPosition;
                        final size = _resizeStartSize;
                        if (start == null || size == null) return;
                        final delta = details.globalPosition - start;
                        widget.onSizeChanged!(
                          Size(size.width + delta.dx, size.height + delta.dy),
                        );
                      },
                      child: SizedBox.square(
                        dimension: SpacingTokens.minTapTarget,
                        child: Icon(
                          Icons.south_east_rounded,
                          color: scheme.onSurfaceVariant,
                          size: SpacingTokens.md,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  void _onCanvasChanged(MathScratchpadDocument document) {
    widget.onChanged(document);
    if (mounted) setState(() {});
  }

  Widget _toolButton(
    BuildContext context, {
    required ScratchTool tool,
    required Widget icon,
    Widget? selectedIcon,
    required String tooltip,
  }) {
    final selected = _tool == tool;
    return Stack(
      children: [
        IconButton(
          tooltip: tooltip,
          onPressed: () => setState(() => _tool = tool),
          isSelected: selected,
          icon: icon,
          selectedIcon: selectedIcon ?? icon,
          style: _toolbarButtonStyle(context, selected: selected),
        ),
        if (selected)
          Positioned(
            bottom: SpacingTokens.xs,
            left: (SpacingTokens.minTapTarget - SpacingTokens.md) / 2,
            width: SpacingTokens.md,
            height: SpacingTokens.xs / 2,
            child: IgnorePointer(
              child: ColoredBox(
                key: const ValueKey('math-scratchpad-selected-tool-marker'),
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
      ],
    );
  }

  ButtonStyle _toolbarButtonStyle(
    BuildContext context, {
    bool selected = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final foreground = selected ? scheme.primary : scheme.onSurface;
    return IconButton.styleFrom(
      foregroundColor: foreground,
      disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
      backgroundColor: Colors.transparent,
      overlayColor: foreground.withValues(alpha: 0.12),
      padding: EdgeInsets.zero,
      minimumSize: const Size.square(SpacingTokens.minTapTarget),
      maximumSize: const Size.square(SpacingTokens.minTapTarget),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(
          Radius.circular(SpacingTokens.radiusSmall),
        ),
      ),
    );
  }
}

/// A beveled rubber block, drawn on a 24-unit grid like the adjacent icons.
class _ScratchEraserIcon extends StatelessWidget {
  const _ScratchEraserIcon();

  @override
  Widget build(BuildContext context) {
    final iconTheme = IconTheme.of(context);
    return CustomPaint(
      size: Size.square(iconTheme.size ?? SpacingTokens.lg),
      painter: _ScratchEraserIconPainter(
        iconTheme.color ?? Theme.of(context).colorScheme.onSurface,
      ),
    );
  }
}

class _ScratchEraserIconPainter extends CustomPainter {
  const _ScratchEraserIconPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final outline = Path()
      ..moveTo(14, 3)
      ..quadraticBezierTo(15, 2, 16, 3)
      ..lineTo(21, 8)
      ..quadraticBezierTo(22, 9, 21, 10)
      ..lineTo(11, 20)
      ..lineTo(7, 20)
      ..lineTo(2, 15)
      ..quadraticBezierTo(1, 14, 2, 13)
      ..close();
    canvas.drawPath(outline, paint);
    canvas.drawLine(const Offset(8, 8), const Offset(16, 15), paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _ScratchEraserIconPainter oldDelegate) =>
      color != oldDelegate.color;
}
