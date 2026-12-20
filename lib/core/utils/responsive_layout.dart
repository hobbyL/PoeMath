// lib/core/utils/responsive_layout.dart
//
// 层级：core/utils
// 职责：跨页面共用的响应式布局换算（栅格列数、内容最大宽度）。

/// 响应式栅格换算。
///
/// 原先 7 个页面各自私有一份完全相同的 `_responsiveColumns`
/// （收起/错题/挑战历史/练习详情/诗词/知识库/收藏），断点漂移一处就会
/// 出现「同一块屏不同页面列数不同」的观感割裂。统一收敛到此处，页面只
/// 负责把 `constraints.maxWidth` 传进来。
class ResponsiveLayout {
  const ResponsiveLayout._();

  /// 宽屏（平板横屏 / 桌面）断点：三列。
  static const double wideBreakpoint = 900;

  /// 从宽屏断点继续增加列数时，每列所需的基准可用宽度。
  static const double wideColumnWidth = wideBreakpoint / 3;

  /// 瀑布流和其他共享网格使用的最大列数。
  static const int maxGridColumns = 8;

  /// 窄屏（平板竖屏）断点：两列。
  static const double mediumBreakpoint = 600;

  /// 文字与操作上下排列的紧凑卡片目标列宽；交给栅格随字号缩放。
  static const double compactCardWidth = 160;

  /// 按可用宽度返回栅格列数：≥900 每 [wideColumnWidth] 增加一列，
  /// ≥600 至少两列，否则一列。默认最多三列，首页可请求更多列。
  ///
  /// 断点与 [wideBreakpoint] / [mediumBreakpoint] 保持一致，页面若需
  /// 自定义阈值请直接比较这两个常量，不要复制魔法数字。
  static int columns(double width, {int maxColumns = 3}) {
    assert(maxColumns > 0 && maxColumns <= maxGridColumns);
    final columns = width >= mediumBreakpoint
        ? (width / wideColumnWidth).floor()
        : 1;
    return columns.clamp(1, maxColumns);
  }
}
