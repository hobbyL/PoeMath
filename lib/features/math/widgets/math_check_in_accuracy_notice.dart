import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/domain/math_check_in_eligibility.dart';

String formatMathAccuracyPercent({
  required int correctCount,
  required int totalCount,
}) {
  final accuracy = totalCount > 0 ? correctCount / totalCount : 0.0;
  return '${(accuracy * 100).toStringAsFixed(1)}%';
}

class MathCheckInAccuracyNotice extends StatelessWidget {
  const MathCheckInAccuracyNotice({
    super.key,
    required this.requiredForCheckIn,
    required this.correctCount,
    required this.totalCount,
  });

  final bool requiredForCheckIn;
  final int correctCount;
  final int totalCount;

  @override
  Widget build(BuildContext context) {
    if (!requiredForCheckIn ||
        MathCheckInEligibility.meetsAccuracy(
          correctCount: correctCount,
          totalCount: totalCount,
        )) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: SpacingTokens.md),
      child: Text(
        '本次正确率 ${formatMathAccuracyPercent(correctCount: correctCount, totalCount: totalCount)}，'
        '未达到口算打卡要求（至少 ${MathCheckInEligibility.minimumAccuracyPercent}%），请再练一组。',
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
