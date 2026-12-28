import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/features/home/home_section.dart';

/// 诗词含四项练习进度，按目标数量分得双份宽度，空间不足时优先独占一行。
class HomeDailyGoalGroup extends StatelessWidget {
  const HomeDailyGoalGroup({
    super.key,
    this.poemGoal,
    required this.otherGoals,
  });

  final Widget? poemGoal;
  final List<Widget> otherGoals;

  // 与已确认预览一致，以 16dp 正文字号下的内容区宽度为基准。
  static const double _mediumWidth = 672;
  static const double _wideWidth = 1088;
  static const double _wideUnitWidth = _wideWidth / 5;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final poem = poemGoal;
    if (poem == null || otherGoals.isEmpty) {
      return HomeEntryGroup(
        preferredTileWidth: theme.appearance.storybook ? 144 : null,
        children: [if (poem != null) poem, ...otherGoals],
      );
    }

    final divided = theme.appearance.ink;
    final scale =
        MediaQuery.textScalerOf(context).scale(TypographyTokens.fsBody) /
        TypographyTokens.fsBody;
    final layout = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth / scale;
        // 宽屏阈值按当前目标数量折算。四项目标仍沿用 1088dp，目标较少时
        // 不让一张诗词卡片无故独占整行。
        final wideWidth = _wideUnitWidth * (otherGoals.length + 2);
        if (width >= wideWidth) {
          return _buildRow(
            [poem, ...otherGoals],
            divided: divided,
            emphasizeFirst: true,
          );
        }
        final rows = width >= _mediumWidth
            ? [poem, _buildRow(otherGoals, divided: divided)]
            : [poem, ...otherGoals];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var index = 0; index < rows.length; index++) ...[
              if (index > 0)
                if (divided)
                  const Divider(height: 0)
                else
                  const SizedBox(height: SpacingTokens.sm),
              rows[index],
            ],
          ],
        );
      },
    );
    return divided
        ? ColoredCard(
            color: theme.colorScheme.primary,
            padding: EdgeInsets.zero,
            child: layout,
          )
        : layout;
  }

  Widget _buildRow(
    List<Widget> children, {
    required bool divided,
    bool emphasizeFirst = false,
  }) => IntrinsicHeight(
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < children.length; index++) ...[
          if (index > 0)
            if (divided)
              const VerticalDivider(width: 0)
            else
              const SizedBox(width: SpacingTokens.sm),
          Expanded(
            flex: emphasizeFirst && index == 0 ? 2 : 1,
            child: children[index],
          ),
        ],
      ],
    ),
  );
}
