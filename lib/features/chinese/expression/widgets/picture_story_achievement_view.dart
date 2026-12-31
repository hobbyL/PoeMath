import 'package:flutter/material.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';

/// 达标状态与文字点评分开呈现，旧结果缺少状态时保留未评估语义。
class PictureStoryAchievementView extends StatelessWidget {
  const PictureStoryAchievementView({super.key, required this.feedbackJson});

  final String feedbackJson;

  @override
  Widget build(BuildContext context) {
    if (feedbackJson.trim().isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final status = PictureStoryAchievementStatus.fromFeedbackJson(feedbackJson);
    final (icon, color, description) = switch (status) {
      PictureStoryAchievementStatus.met => (
        Icons.check_circle_outline,
        theme.colorScheme.primary,
        '本次表达达到了看图说话目标。',
      ),
      PictureStoryAchievementStatus.notMet => (
        Icons.info_outline,
        theme.colorScheme.error,
        '本次表达还有目标需要补充，可以再讲一遍。',
      ),
      PictureStoryAchievementStatus.pending => (
        Icons.hourglass_empty,
        theme.colorScheme.onSurfaceVariant,
        '本次暂时无法确认，可以修改表达后重新检查。',
      ),
      PictureStoryAchievementStatus.unassessed => (
        Icons.history_outlined,
        theme.colorScheme.onSurfaceVariant,
        '这条记录没有保存达标结果。',
      ),
    };
    return Padding(
      padding: const EdgeInsets.only(top: SpacingTokens.md),
      child: Semantics(
        container: true,
        label: '达标情况：${status.label}。$description',
        child: ExcludeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('达标情况', style: theme.textTheme.titleSmall),
              const SizedBox(height: SpacingTokens.xs),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: color, size: SpacingTokens.lg),
                  const SizedBox(width: SpacingTokens.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          status.label,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: SpacingTokens.xs),
                        Text(
                          description,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
