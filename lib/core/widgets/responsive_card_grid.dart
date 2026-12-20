import 'package:flutter/material.dart';

import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/masonry_layout.dart';

/// 按内容区宽度排列自然高度的卡片；卡片不足时铺满可用列。
class ResponsiveCardGrid extends StatelessWidget {
  const ResponsiveCardGrid({
    super.key,
    required this.children,
    this.preferredTileWidth,
    this.divided = false,
    this.maxColumns = 3,
  }) : assert(preferredTileWidth == null || preferredTileWidth > 0),
       assert(maxColumns > 0 && maxColumns <= ResponsiveLayout.maxGridColumns);

  final List<Widget> children;

  /// 海报式入口可缩小目标列宽；随文字缩放降低列数。
  final double? preferredTileWidth;

  /// 同一纸面内的功能组使用等高行与分隔线；独立卡片仍按自然高度排布。
  final bool divided;

  /// 最大列数；普通栅格默认三列，首页入口可扩展到共享上限。
  final int maxColumns;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        // 使用目标列宽的卡片仍保留原有三列布局，超过宽屏断点后才随屏幕
        // 继续扩列。普通卡片直接使用宽度驱动的响应式列数。
        final maxColumnsAtWidth = ResponsiveLayout.columns(
          preferredTileWidth == null ||
                  constraints.maxWidth >= ResponsiveLayout.wideBreakpoint
              ? constraints.maxWidth
              : ResponsiveLayout.wideBreakpoint,
          maxColumns: maxColumns,
        );
        final columns =
            (preferredTileWidth == null
                    ? maxColumnsAtWidth
                    : (constraints.maxWidth /
                              (preferredTileWidth! *
                                  (MediaQuery.textScalerOf(context).scale(16) /
                                      16)))
                          .floor()
                          .clamp(1, maxColumnsAtWidth))
                .clamp(1, children.length);
        if (divided) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var row = 0; row < children.length; row += columns) ...[
                if (row > 0) const Divider(height: 0),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var column = 0; column < columns; column++) ...[
                        if (column > 0) const VerticalDivider(width: 0),
                        Expanded(
                          child: row + column < children.length
                              ? children[row + column]
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          );
        }
        return MasonryLayout(
          columnCount: columns,
          gap: SpacingTokens.sm,
          children: children,
        );
      },
    );
  }
}

/// Lazy rows with natural heights, for long card collections in a sliver view.
class SliverCardGrid extends StatelessWidget {
  const SliverCardGrid({
    super.key,
    required this.columnCount,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int columnCount;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final columns = (columnCount / scale).floor().clamp(1, columnCount);
    return SliverList.builder(
      itemCount: (itemCount / columns).ceil(),
      itemBuilder: (context, row) => Padding(
        padding: EdgeInsets.only(top: row == 0 ? 0 : SpacingTokens.sm),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var column = 0; column < columns; column++) ...[
                if (column > 0) const SizedBox(width: SpacingTokens.sm),
                Expanded(
                  child: row * columns + column < itemCount
                      ? itemBuilder(context, row * columns + column)
                      : const SizedBox.shrink(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
