// lib/core/widgets/app_tile.dart
//
// 层级：core/widgets
// 职责：通用设置行/列表行组件 — 图标 + 标题 + 副标题 + 尾部操作。
//
// 用法：
//   AppTile(
//     icon: Icons.palette_outlined,
//     iconColor: theme.colorScheme.primary,
//     title: '主题设置',
//     subtitle: '诗词',
//     onTap: () => ...,
//   )
//
// 所有设置项、功能列表项等都应使用此组件。

import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/colored_card.dart';

enum AppTileLayout { row, poster, stacked }

/// 通用列表行组件。
///
/// 视觉规则继承 [ColoredCard]（纸面 + 细墨线），额外提供：
/// - 裸图标（无背景容器，颜色跟随 iconColor）
/// - 自定义前导内容（如题目缩略图）
/// - 标题 + 副标题文本列
/// - 尾部组件（默认为 chevron 箭头；可替换为 Switch 等）
class AppTile extends StatelessWidget {
  const AppTile({
    super.key,
    this.icon,
    this.leading,
    this.leadingEdgeWidth,
    this.leadingGap,
    required this.iconColor,
    this.backgroundColor,
    required this.title,
    this.titleContent,
    this.titleMaxLines,
    this.titleWrap = false,
    this.titleSuffix,
    this.titleSuffixInline = false,
    required this.subtitle,
    this.subtitleContent,
    this.onTap,
    this.allowTapWithTrailing = false,
    this.trailing,
    this.trailingPrefix,
    this.trailingPrefixGap,
    this.trailingText,
    this.trailingTextMaxLines = 1,
    this.trailingAction,
    this.trailingInTitle = false,
    this.trailingIcon = Icons.chevron_right,
    this.onTrailingTap,
    this.trailingTooltip,
    this.subtitleMaxLines,
    this.flat = false,
    this.flatLeadingEdgeAligned = false,
    this.flatTrailingEdgeAligned = false,
    this.selected = false,
    this.crossAxisAlignment = CrossAxisAlignment.center,
    this.layout = AppTileLayout.row,
  }) : assert(trailing == null || trailingAction == null),
       assert(trailing == null || trailingPrefix == null),
       assert(trailingPrefixGap == null || trailingPrefix != null),
       assert(
         onTrailingTap == null || (trailing == null && trailingAction == null),
       ),
       assert(titleMaxLines == null || titleMaxLines > 0),
       assert(titleContent == null || titleSuffix == null),
       assert(subtitleMaxLines == null || subtitleMaxLines > 0),
       assert(trailingTextMaxLines == null || trailingTextMaxLines > 0),
       assert(!selected || flat),
       assert(leadingEdgeWidth == null || leadingEdgeWidth > 0),
       assert(leadingGap == null || leadingGap >= 0),
       assert(leadingEdgeWidth == null || (leading != null && !flat)),
       assert(layout == AppTileLayout.row || leadingEdgeWidth == null);

  /// 图标；未提供 [leading] 时展示，省略时不保留图标占位。
  final IconData? icon;

  /// 自定义前导内容，优先于 [icon]；未设置 [leadingEdgeWidth] 时应限制其宽度。
  final Widget? leading;

  /// 贴边前导内容的宽度；设置后铺满卡片起始侧的完整高度并沿卡片圆角裁切。
  /// 仅适用于提供 [leading] 的卡片列表行，文字和尾部操作保留默认内边距。
  final double? leadingEdgeWidth;

  /// 行布局中前导内容与标题之间的间距，默认使用 [SpacingTokens.md]。
  final double? leadingGap;

  /// 图标前景；未指定 [backgroundColor] 时也决定卡片的背景色调。
  final Color iconColor;

  /// 可选背景色调（由 ColoredCard 应用透明度），用于浅色背景搭配深色图标。
  final Color? backgroundColor;

  /// 标题文本；为空时省略标题行，仅显示副标题内容。
  final String title;

  /// 富文本标题内容，例如 OCR 识别出的公式。
  /// 设置后 [title] 仅保留构造参数兼容性，且不能同时设置 [titleSuffix]。
  final Widget? titleContent;

  /// 标题最大行数；设置后超出部分以省略号显示。
  final int? titleMaxLines;

  /// 有尾部状态或辅助信息时也允许标题自然换行；[titleMaxLines] 仍优先。
  final bool titleWrap;

  /// 紧跟标题的辅助信息；标题过长时省略，大字号空间不足时辅助信息另起一行。
  final String? titleSuffix;

  /// 将辅助信息作为标题内的文本，按基线对齐并随标题自然换行。
  final bool titleSuffixInline;

  /// 副标题文本。
  final String subtitle;

  /// 附加在副标题下方的内容；适用于在列表行内显示进度等补充信息。
  final Widget? subtitleContent;

  /// 点击回调；自定义 [trailing] 默认独立处理交互，开启
  /// [allowTapWithTrailing] 后卡片内容也可响应此回调。
  final VoidCallback? onTap;

  /// 自定义尾部控件仍独立响应；为 true 时也允许点击卡片内容。
  final bool allowTapWithTrailing;

  /// 尾部组件。为 null 时显示 chevron 箭头。
  final Widget? trailing;

  /// 默认箭头左侧的独立操作；保留统一箭头占位和整行点击。
  /// 如“放弃草稿”按钮。不能与替换整段尾部的 [trailing] 同时使用。
  final Widget? trailingPrefix;

  /// 设置后指定前置操作与箭头图形之间的可见间距，箭头仍贴齐原有右边缘。
  final double? trailingPrefixGap;

  /// 箭头前靠右显示的状态文字；保留整行点击，长文字省略。
  final String? trailingText;

  /// 尾部状态文字最大行数，默认单行；null 时允许完整换行。
  final int? trailingTextMaxLines;

  /// 默认箭头下方的独立操作，与主行并排；不能与 [trailing] 同时使用。
  final Widget? trailingAction;

  /// 将尾部组件放在标题行右侧，副标题可使用整行宽度。
  final bool trailingInTitle;

  /// 默认尾部箭头，可用于同一行的展开/收起状态。
  final IconData trailingIcon;

  /// 行末按钮可独立处理展开，主行仍可使用 [onTap] 导航。
  final VoidCallback? onTrailingTap;
  final String? trailingTooltip;

  /// 副标题最大行数；设置后超出部分以省略号显示，默认不限制。
  final int? subtitleMaxLines;

  /// 普通列表行，无独立卡片背景或圆角，适用于抽屉目录。
  final bool flat;

  /// 普通列表行中将起始内容贴到内容区边界，避免与外层页面边距叠加。
  final bool flatLeadingEdgeAligned;

  /// 普通列表行中将尾部图形贴到内容区右边界；整行仍保留 44dp 点击高度。
  final bool flatTrailingEdgeAligned;

  /// 普通列表行（[flat]）的选中语义；视觉反馈由前导选择图标表达。
  final bool selected;

  /// 主行内前导内容、文本及尾部组件的垂直对齐方式。
  final CrossAxisAlignment crossAxisAlignment;

  /// 海报式入口将操作置于文字上方；纵向卡片将操作放在文字下方。
  /// 两者保留相同点击和尾部控件规则。
  final AppTileLayout layout;

  AppTile copyWith({bool? flat}) => AppTile(
    key: key,
    icon: icon,
    leading: leading,
    leadingEdgeWidth: leadingEdgeWidth,
    iconColor: iconColor,
    backgroundColor: backgroundColor,
    title: title,
    titleContent: titleContent,
    titleMaxLines: titleMaxLines,
    titleWrap: titleWrap,
    titleSuffix: titleSuffix,
    titleSuffixInline: titleSuffixInline,
    subtitle: subtitle,
    subtitleContent: subtitleContent,
    onTap: onTap,
    allowTapWithTrailing: allowTapWithTrailing,
    trailing: trailing,
    trailingPrefix: trailingPrefix,
    trailingPrefixGap: trailingPrefixGap,
    trailingText: trailingText,
    trailingTextMaxLines: trailingTextMaxLines,
    trailingAction: trailingAction,
    trailingInTitle: trailingInTitle,
    trailingIcon: trailingIcon,
    onTrailingTap: onTrailingTap,
    trailingTooltip: trailingTooltip,
    subtitleMaxLines: subtitleMaxLines,
    flat: flat ?? this.flat,
    flatLeadingEdgeAligned: flatLeadingEdgeAligned,
    flatTrailingEdgeAligned: flatTrailingEdgeAligned,
    selected: selected,
    crossAxisAlignment: crossAxisAlignment,
    layout: layout,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = theme.textTheme.titleSmall?.copyWith(
      fontFamily: flat || theme.appearance.ink
          ? null
          : theme.textTheme.titleLarge?.fontFamily,
      fontWeight: FontWeight.w600,
    );
    final maxTitleLines =
        titleMaxLines ??
        (titleWrap || titleSuffix == null && trailingText == null ? null : 1);
    final titleText = Text(
      title,
      maxLines: maxTitleLines,
      overflow: maxTitleLines == null ? null : TextOverflow.ellipsis,
      style: titleStyle,
    );
    final titleWidget =
        titleContent ??
        (titleSuffix == null
            ? titleText
            : LayoutBuilder(
                builder: (context, constraints) {
                  final suffixStyle = theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  );
                  if (titleSuffixInline) {
                    return Text.rich(
                      TextSpan(
                        text: title,
                        children: [
                          TextSpan(text: ' $titleSuffix', style: suffixStyle),
                        ],
                      ),
                      style: titleStyle,
                      maxLines: titleMaxLines,
                      overflow: titleMaxLines == null
                          ? null
                          : TextOverflow.ellipsis,
                    );
                  }
                  final suffix = Text(titleSuffix!, style: suffixStyle);
                  final painter = TextPainter(
                    text: TextSpan(text: titleSuffix, style: suffixStyle),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                  )..layout();
                  final suffixWidth = painter.width;
                  painter.dispose();
                  if (suffixWidth + SpacingTokens.xs > constraints.maxWidth) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [titleText, suffix],
                    );
                  }
                  return Row(
                    children: [
                      Flexible(child: titleText),
                      const SizedBox(width: SpacingTokens.xs),
                      suffix,
                    ],
                  );
                },
              ));

    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final subtitleText = Text(
      subtitle,
      maxLines: subtitleMaxLines,
      overflow: subtitleMaxLines == null ? null : TextOverflow.ellipsis,
      style: subtitleStyle,
    );
    final hasSubtitle = subtitle.isNotEmpty || subtitleContent != null;
    final subtitleWidget = subtitleContent == null
        ? subtitleText
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (subtitle.isNotEmpty) ...[
                subtitleText,
                const SizedBox(height: SpacingTokens.sm),
              ],
              subtitleContent!,
            ],
          );
    final trailingContent =
        trailing ??
        (onTrailingTap != null
            ? IconButton(
                tooltip: trailingTooltip,
                onPressed: onTrailingTap,
                alignment: AlignmentDirectional.centerEnd,
                padding: EdgeInsets.zero,
                style: const ButtonStyle(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                constraints: const BoxConstraints(
                  minWidth: SpacingTokens.minTapTarget,
                  minHeight: SpacingTokens.minTapTarget,
                ),
                icon: Icon(
                  trailingIcon,
                  size: SpacingTokens.navigationArrowSize,
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Icon(
                    trailingIcon,
                    size: SpacingTokens.navigationArrowSize,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  if (trailingAction != null) trailingAction!,
                ],
              ));
    final trailingSlot = flat
        ? trailing != null || trailingAction != null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: SpacingTokens.minTapTarget,
                    minHeight: SpacingTokens.minTapTarget,
                  ),
                  child: trailingContent,
                )
              : flatTrailingEdgeAligned
              ? SizedBox(
                  height: SpacingTokens.minTapTarget,
                  child: Align(
                    widthFactor: 1,
                    alignment: AlignmentDirectional.centerEnd,
                    child: trailingContent,
                  ),
                )
              : trailingPrefixGap != null
              ? SizedBox(
                  width: SpacingTokens.navigationArrowSize,
                  height: SpacingTokens.minTapTarget,
                  child: Align(
                    alignment: switch (crossAxisAlignment) {
                      CrossAxisAlignment.start => AlignmentDirectional.topEnd,
                      CrossAxisAlignment.end => AlignmentDirectional.bottomEnd,
                      _ => AlignmentDirectional.centerEnd,
                    },
                    child: trailingContent,
                  ),
                )
              : SizedBox.square(
                  dimension: SpacingTokens.minTapTarget,
                  child: Align(
                    alignment: switch (crossAxisAlignment) {
                      CrossAxisAlignment.start => AlignmentDirectional.topEnd,
                      CrossAxisAlignment.end => AlignmentDirectional.bottomEnd,
                      _ => AlignmentDirectional.centerEnd,
                    },
                    child: trailingContent,
                  ),
                )
        : trailingContent;
    final trailingWidget = trailingPrefix == null
        ? trailingSlot
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: SpacingTokens.sm),
              trailingPrefix!,
              SizedBox(width: trailingPrefixGap ?? SpacingTokens.sm),
              trailingSlot,
            ],
          );
    final hasTitleRow =
        title.isNotEmpty ||
        titleContent != null ||
        titleSuffix != null ||
        trailingInTitle;
    Widget buildContent(double maxTrailingWidth) {
      final trailingWithText = trailingText == null
          ? trailingWidget
          : ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxTrailingWidth),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  const SizedBox(width: SpacingTokens.sm),
                  Flexible(
                    child: Text(
                      trailingText!,
                      maxLines: trailingTextMaxLines,
                      overflow: trailingTextMaxLines == null
                          ? null
                          : TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (flat && flatTrailingEdgeAligned)
                    const SizedBox(width: SpacingTokens.xs),
                  trailingWidget,
                ],
              ),
            );

      final leadingWidget =
          leading ??
          (icon == null
              ? null
              : Icon(
                  icon,
                  color: iconColor,
                  size: layout == AppTileLayout.poster ? SpacingTokens.xl : 22,
                ));
      if (layout != AppTileLayout.row) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (layout == AppTileLayout.poster) ...[
              Row(
                children: [
                  if (leadingWidget != null) leadingWidget,
                  const Spacer(),
                  trailingWithText,
                ],
              ),
              const SizedBox(height: SpacingTokens.md),
            ] else if (leadingWidget != null) ...[
              leadingWidget,
              const SizedBox(height: SpacingTokens.sm),
            ],
            if (hasTitleRow) titleWidget,
            if (hasSubtitle) ...[
              const SizedBox(height: SpacingTokens.xs),
              subtitleWidget,
            ],
            if (layout == AppTileLayout.stacked) ...[
              const SizedBox(height: SpacingTokens.sm),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: trailingWithText,
              ),
            ],
          ],
        );
      }
      return Row(
        crossAxisAlignment: crossAxisAlignment,
        children: <Widget>[
          if (leadingEdgeWidth == null &&
              (leading != null || icon != null)) ...[
            leadingWidget!,
            SizedBox(width: leadingGap ?? SpacingTokens.md),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (hasTitleRow && trailingInTitle)
                  Row(
                    children: [
                      Expanded(child: titleWidget),
                      const SizedBox(width: SpacingTokens.sm),
                      trailingWithText,
                    ],
                  )
                else if (hasTitleRow)
                  titleWidget,
                if (hasSubtitle) ...[
                  if (hasTitleRow) const SizedBox(height: 2),
                  subtitleWidget,
                ],
              ],
            ),
          ),
          if (!trailingInTitle) trailingWithText,
        ],
      );
    }

    final content = trailingText == null
        ? buildContent(double.infinity)
        : LayoutBuilder(
            builder: (context, constraints) =>
                buildContent(constraints.maxWidth / 2),
          );
    if (flat) {
      return Semantics(
        selected: selected ? true : null,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(theme.appearance.controlRadius),
            onTap: trailing == null || allowTapWithTrailing ? onTap : null,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: SpacingTokens.minTapTarget,
              ),
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(
                  flatLeadingEdgeAligned ? 0 : SpacingTokens.sm,
                  SpacingTokens.xs,
                  flatTrailingEdgeAligned || flatLeadingEdgeAligned
                      ? 0
                      : SpacingTokens.navigationArrowInset,
                  SpacingTokens.xs,
                ),
                child: content,
              ),
            ),
          ),
        ),
      );
    }
    final contentPadding = EdgeInsetsDirectional.fromSTEB(
      SpacingTokens.md,
      SpacingTokens.sm + SpacingTokens.xs / 2,
      trailing == null ? SpacingTokens.navigationArrowInset : SpacingTokens.md,
      SpacingTokens.sm + SpacingTokens.xs / 2,
    );
    final edgeWidth = leadingEdgeWidth;
    final cardContent = edgeWidth == null
        ? content
        : ClipRRect(
            borderRadius: BorderRadius.circular(theme.appearance.cardRadius),
            child: Stack(
              fit: StackFit.passthrough,
              children: [
                Padding(
                  padding: contentPadding.add(
                    EdgeInsetsDirectional.only(start: edgeWidth),
                  ),
                  child: content,
                ),
                PositionedDirectional(
                  start: 0,
                  top: 0,
                  bottom: 0,
                  width: edgeWidth,
                  child: leading!,
                ),
              ],
            ),
          );
    return ColoredCard(
      color: backgroundColor ?? iconColor,
      onTap: trailing == null || allowTapWithTrailing ? onTap : null,
      constraints: const BoxConstraints(
        minHeight: SpacingTokens.minTapTarget + SpacingTokens.md,
      ),
      padding: edgeWidth != null
          ? EdgeInsets.zero
          : layout == AppTileLayout.poster
          ? contentPadding.copyWith(
              top: SpacingTokens.md,
              bottom: SpacingTokens.md,
            )
          : contentPadding,
      child: cardContent,
    );
  }
}
