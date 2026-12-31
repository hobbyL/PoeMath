import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';

/// 完成结果与历史共用已保存的反馈，不重新请求评价。
class PictureStoryFeedback extends StatelessWidget {
  const PictureStoryFeedback({
    super.key,
    required this.feedbackJson,
    this.legacyHeading = '练习记录',
    this.separated = false,
  });

  final String feedbackJson;
  final String legacyHeading;

  /// 独立详情中的点评分区；练习完成页继续使用原有内嵌布局。
  final bool separated;

  static final _missingResponseReason = RegExp(
    r'^(?:未|没有)(?:回应|回答)(?:(?:该|这(?:一|个)?|本)?(?:问题|题目|题))?$',
  );

  bool _hasDistinctReason(PictureStoryFeedbackItem value) {
    if (value.coverage != PictureStoryQuestionCoverage.missing) return true;
    final reason = value.reason.replaceFirst(RegExp(r'[。.!！?？]+$'), '').trim();
    // 仅去除整句重复状态；含具体观察或建议的理由仍完整显示。
    return !_missingResponseReason.hasMatch(reason);
  }

  bool _needsAttention(PictureStoryFeedbackItem value) =>
      value.status != PictureStoryAssessment.met ||
      (value.coverage != null &&
          value.coverage != PictureStoryQuestionCoverage.answered);

  Widget _heading(BuildContext context, String title) {
    final theme = Theme.of(context);
    final headingStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: TypographyTokens.fsBodySmall,
      fontWeight: FontWeight.w600,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (separated) ...[
          const SizedBox(height: SpacingTokens.lg),
          const Divider(height: 1),
          const SizedBox(height: SpacingTokens.lg),
        ] else
          const SizedBox(height: SpacingTokens.md),
        Text(title, style: headingStyle),
        SizedBox(height: separated ? SpacingTokens.md : SpacingTokens.sm),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    try {
      final decoded = jsonDecode(feedbackJson);
      if (decoded is! Map<String, dynamic>) return const SizedBox.shrink();
      final isLocal = decoded['source'] == 'local';
      if (decoded['version'] == 1 &&
          (isLocal || decoded['source'] == 'vision')) {
        final prompts = (decoded['prompts'] as List).cast<String>();
        final evaluation = PictureStoryEvaluation.parse(
          feedbackJson,
          answer: decoded['answer'] as String,
          questionCount: prompts.length,
        );
        final theme = Theme.of(context);
        final contentStyle = theme.textTheme.bodySmall?.copyWith(
          fontSize: TypographyTokens.fsLabel,
          height: 1.2,
        );
        final headingStyle = theme.textTheme.bodySmall?.copyWith(
          fontSize: TypographyTokens.fsBodySmall,
          fontWeight: FontWeight.w600,
        );
        final quoteStyle = contentStyle?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        );
        final pictureEvidence = evaluation.dimensions
            .firstWhere((dimension) => dimension.id == 'picture')
            .evidence;
        final dimensionsNeedingAttention = evaluation.dimensions
            .where((dimension) => _needsAttention(dimension))
            .toList(growable: false);
        final questionsNeedingAttention = evaluation.questions
            .where((question) => _needsAttention(question))
            .toList(growable: false);
        final hasItemsNeedingAttention =
            dimensionsNeedingAttention.isNotEmpty ||
            questionsNeedingAttention.isNotEmpty;
        Widget item(String title, PictureStoryFeedbackItem value) => Padding(
          padding: const EdgeInsets.only(top: SpacingTokens.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(header: true, child: Text(title, style: headingStyle)),
              const SizedBox(height: SpacingTokens.sm),
              if (value.coverage != null &&
                  value.coverage != PictureStoryQuestionCoverage.answered) ...[
                Text(
                  '问题回应：${value.coverage!.label}',
                  style: headingStyle?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
              if (value.evidence.isNotEmpty) ...[
                if (value.coverage != null &&
                    value.coverage != PictureStoryQuestionCoverage.answered)
                  const SizedBox(height: SpacingTokens.xs),
                Text('你的原话：“${value.evidence}”', style: quoteStyle),
              ],
              if (_hasDistinctReason(value)) ...[
                if ((value.coverage != null &&
                        value.coverage !=
                            PictureStoryQuestionCoverage.answered) ||
                    value.evidence.isNotEmpty)
                  const SizedBox(height: SpacingTokens.xs),
                Text(value.reason, style: contentStyle),
              ],
            ],
          ),
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _heading(context, isLocal ? '点评' : 'AI 表达点评'),
            Text(evaluation.summary, style: contentStyle),
            if (isLocal && pictureEvidence.isNotEmpty) ...[
              const SizedBox(height: SpacingTokens.xs),
              Text('你的原话：“$pictureEvidence”', style: quoteStyle),
            ],
            if (!isLocal) ...[
              for (final dimension in dimensionsNeedingAttention)
                item(
                  PictureStoryEvaluation.dimensionLabels[dimension.id]!,
                  dimension,
                ),
              for (final question in questionsNeedingAttention)
                item(prompts[int.parse(question.id) - 1], question),
            ],
            if (hasItemsNeedingAttention &&
                evaluation.suggestions.isNotEmpty) ...[
              const SizedBox(height: SpacingTokens.lg),
              Text('试着这样改', style: headingStyle),
              for (final suggestion in evaluation.suggestions)
                Padding(
                  padding: const EdgeInsets.only(top: SpacingTokens.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('原句：${suggestion.original}', style: quoteStyle),
                      const SizedBox(height: SpacingTokens.xs),
                      Text('建议：${suggestion.replacement}', style: contentStyle),
                      const SizedBox(height: SpacingTokens.xs),
                      Text('原因：${suggestion.reason}', style: contentStyle),
                    ],
                  ),
                ),
            ],
            if (!isLocal) ...[
              const SizedBox(height: SpacingTokens.sm),
              Text('根据图片与文字提供建议，不评价发音和语调。', style: contentStyle),
            ],
          ],
        );
      }
      final theme = Theme.of(context);
      final text = decoded['text'] as String?;
      final suggestion = decoded['suggestion'] as String?;
      final highlights = (decoded['highlights'] as List?)?.whereType<String>();
      final lines = [
        if (text != null) text,
        ...?highlights,
        if (suggestion != null) suggestion,
      ].map((line) => line.trim()).where((line) => line.isNotEmpty).toList();
      if (lines.isEmpty) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _heading(
            context,
            decoded['source'] == 'vision' ? 'AI 反馈' : legacyHeading,
          ),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: SpacingTokens.xs),
              child: Text(
                line,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: TypographyTokens.fsLabel,
                  height: 1.2,
                ),
              ),
            ),
        ],
      );
    } on Object {
      return const SizedBox.shrink();
    }
  }
}
