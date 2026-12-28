import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/domain/daily_goal_progress.dart';

class CheckInCalendarDay {
  const CheckInCalendarDay({
    required this.date,
    required this.today,
    required this.checkedIn,
    this.isMakeUp = false,
    this.isParentMakeUp = false,
    this.usedMakeUpCard = false,
    this.availableMakeUpCards = 0,
    required this.goals,
  });

  final DateTime date;
  final DateTime today;
  final bool checkedIn;
  final bool isMakeUp;
  final bool isParentMakeUp;
  final bool usedMakeUpCard;
  final int availableMakeUpCards;
  final List<DailyGoalProgress> goals;

  bool get isFuture => date.isAfter(today);
  bool get isToday => date == today;
  bool get complete =>
      goals.isNotEmpty && goals.every((goal) => goal.isComplete);
  bool get canMakeUpForFree => date.isBefore(today) && !checkedIn && complete;
  bool get canParentMakeUp => date.isBefore(today) && !checkedIn && !complete;
  bool get canMakeUp =>
      canMakeUpForFree ||
      (date.isBefore(today) && !checkedIn && availableMakeUpCards > 0);
  bool get requiresMakeUpCard => canMakeUp && !complete;
  String get status => isFuture
      ? '未来日期'
      : isParentMakeUp
      ? '已由家长补卡'
      : checkedIn
      ? isMakeUp
            ? '已补签'
            : '已打卡'
      : canMakeUp
      ? requiresMakeUpCard
            ? '可用补签卡'
            : '可补签'
      : isToday && complete
      ? '待打卡'
      : '未完成';

  IconData get icon => isFuture
      ? Icons.remove
      : checkedIn
      ? Icons.check_circle_outline
      : canMakeUp || (isToday && complete)
      ? Icons.add_circle_outline
      : Icons.radio_button_unchecked;
}

/// 固定周一开头；格子只显示日期和状态图标，详细进度在下方展开。
class CheckInCalendarGrid extends StatelessWidget {
  const CheckInCalendarGrid({
    super.key,
    required this.days,
    required this.selected,
    required this.onSelected,
  });

  final List<CheckInCalendarDay> days;
  final DateTime selected;
  final ValueChanged<DateTime>? onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final leading = days.first.date.weekday - 1;
    final rows = (leading + days.length + 6) ~/ 7;
    return Column(
      children: [
        Row(
          children: [
            for (final label in ['一', '二', '三', '四', '五', '六', '日'])
              Expanded(
                child: Center(
                  child: Text(label, style: theme.textTheme.labelMedium),
                ),
              ),
          ],
        ),
        const SizedBox(height: SpacingTokens.xs),
        for (var row = 0; row < rows; row++)
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var column = 0; column < 7; column++)
                  Expanded(
                    child:
                        row * 7 + column < leading ||
                            row * 7 + column - leading >= days.length
                        ? const SizedBox.shrink()
                        : _cell(context, days[row * 7 + column - leading]),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _cell(BuildContext context, CheckInCalendarDay day) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isSelected = day.date == selected;
    final dayKey = day.date.toIso8601String().substring(0, 10);
    final foreground = day.checkedIn
        ? scheme.onPrimaryContainer
        : day.canMakeUp
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return Semantics(
      key: ValueKey('check-in-day-$dayKey'),
      label:
          '${day.date.year}年${day.date.month}月${day.date.day}日，'
          '${day.isToday ? '今天，' : ''}${day.status}',
      selected: isSelected,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            left: SpacingTokens.xs / 2,
            top: SpacingTokens.xs / 2,
            right: SpacingTokens.xs / 2,
            bottom: SpacingTokens.xs / 2,
            child: DecoratedBox(
              key: ValueKey('check-in-day-background-$dayKey'),
              decoration: BoxDecoration(
                color: day.checkedIn ? scheme.primaryContainer : null,
                border: isSelected ? Border.all(color: scheme.primary) : null,
                borderRadius: BorderRadius.circular(SpacingTokens.radiusSmall),
              ),
            ),
          ),
          TextButton(
            onPressed: day.isFuture || onSelected == null
                ? null
                : () => onSelected!(day.date),
            style: TextButton.styleFrom(
              minimumSize: const Size(
                SpacingTokens.minTapTarget,
                SpacingTokens.minTapTarget,
              ),
              padding: const EdgeInsets.symmetric(vertical: SpacingTokens.sm),
              foregroundColor: foreground,
              disabledForegroundColor: scheme.onSurfaceVariant,
              backgroundColor: Colors.transparent,
              side: BorderSide.none,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(SpacingTokens.radiusSmall),
              ),
            ),
            child: ExcludeSemantics(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${day.date.day}',
                    maxLines: 1,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                      fontWeight: day.isToday
                          ? FontWeight.bold
                          : FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.xs),
                  Icon(day.icon, size: SpacingTokens.md),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
