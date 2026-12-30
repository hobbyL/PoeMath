import 'package:flutter/material.dart';

import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/picture_story_prompt.dart';

/// 使用原题问题组织观察，不推断题图内容，也不把浏览进度当作答题结果。
class PictureStoryGuidance extends StatelessWidget {
  const PictureStoryGuidance({
    super.key,
    required this.prompt,
    required this.guided,
    required this.questionIndex,
    required this.answeredQuestionIndices,
    required this.hasUnassignedNarration,
    required this.busy,
    required this.onQuestionChanged,
    required this.onModeChanged,
  });

  final PictureStoryPrompt prompt;
  final bool guided;
  final int questionIndex;
  final Set<int> answeredQuestionIndices;
  final bool hasUnassignedNarration;
  final bool busy;
  final ValueChanged<int> onQuestionChanged;
  final ValueChanged<bool> onModeChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final contentStyle = theme.textTheme.bodySmall;
    final detailStyle = contentStyle?.copyWith(
      fontSize: TypographyTokens.fsLabel,
      height: 1.2,
    );
    final questions = prompt.questions;
    final largeText = MediaQuery.textScalerOf(context).scale(14) > 20;
    SegmentedButton<bool> modeSelector(Axis direction) => SegmentedButton<bool>(
      direction: direction,
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        minimumSize: const Size(0, SpacingTokens.xxl),
        padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.sm),
      ),
      segments: const [
        ButtonSegment<bool>(value: true, label: Text('逐题回答')),
        ButtonSegment<bool>(value: false, label: Text('自由讲述')),
      ],
      selected: {guided},
      onSelectionChanged: busy
          ? null
          : (selection) => onModeChanged(selection.first),
    );
    return ColoredCard(
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (largeText)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(prompt.title, style: theme.textTheme.titleLarge),
                const SizedBox(height: SpacingTokens.xs),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: modeSelector(Axis.vertical),
                ),
              ],
            )
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(prompt.title, style: theme.textTheme.titleLarge),
                ),
                const SizedBox(width: SpacingTokens.xs),
                modeSelector(Axis.horizontal),
              ],
            ),
          const SizedBox(height: SpacingTokens.md),
          if (guided && questions.isNotEmpty) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                '已单独回答 ${answeredQuestionIndices.length}/${questions.length} 题',
                style: theme.textTheme.labelLarge,
              ),
            ),
            const SizedBox(height: SpacingTokens.xs),
            LinearProgressIndicator(
              value: answeredQuestionIndices.length / questions.length,
              semanticsLabel: '逐题回答进度',
              semanticsValue:
                  '${(answeredQuestionIndices.length / questions.length * 100).round()}',
            ),
            const SizedBox(height: SpacingTokens.sm),
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: SpacingTokens.sm,
              overflowSpacing: SpacingTokens.xs,
              children: [
                Text(
                  '观察问题 ${questionIndex + 1}/${questions.length}',
                  style: theme.textTheme.labelLarge,
                ),
                if (questions.length > 1)
                  Wrap(
                    alignment: WrapAlignment.end,
                    runSpacing: SpacingTokens.xs,
                    children: [
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, SpacingTokens.xxl),
                          padding: const EdgeInsets.symmetric(
                            horizontal: SpacingTokens.xs,
                          ),
                        ),
                        onPressed: busy || questionIndex == 0
                            ? null
                            : () => onQuestionChanged(questionIndex - 1),
                        icon: const Icon(Icons.chevron_left),
                        label: const Text('上一问'),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, SpacingTokens.xxl),
                          padding: const EdgeInsetsDirectional.only(
                            start: SpacingTokens.xs,
                          ),
                        ),
                        onPressed: busy || questionIndex == questions.length - 1
                            ? null
                            : () => onQuestionChanged(questionIndex + 1),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('下一问'),
                            SizedBox(width: SpacingTokens.xs),
                            Icon(Icons.chevron_right),
                          ],
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const SizedBox(height: SpacingTokens.sm),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(questions[questionIndex], style: contentStyle),
                ),
                const SizedBox(height: SpacingTokens.xs),
                Text(
                  answeredQuestionIndices.contains(questionIndex)
                      ? '这道题已有回答，可以继续补充。'
                      : '这道题还没有单独关联的回答。',
                  style: detailStyle?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (hasUnassignedNarration) ...[
                  const SizedBox(height: SpacingTokens.xs),
                  Text(
                    '另有未关联到单题的讲述，仍会交给 AI 一起参考。',
                    style: detailStyle?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ] else ...[
            Text('看一看画面，把你发现的事情连起来讲。', style: contentStyle),
            for (final question in questions)
              Padding(
                padding: const EdgeInsets.only(top: SpacingTokens.sm),
                child: Text(question, style: contentStyle),
              ),
          ],
        ],
      ),
    );
  }
}

/// 所有帮手均为本地提示，展开不生成答案或请求 AI。
class PictureStoryLanguageHelp extends StatelessWidget {
  const PictureStoryLanguageHelp({
    super.key,
    required this.prompt,
    required this.canViewReference,
    required this.onUsed,
  });

  final PictureStoryPrompt prompt;
  final bool canViewReference;
  final VoidCallback onUsed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final helpTitleStyle = theme.textTheme.bodyMedium?.copyWith(
      fontSize: TypographyTokens.fsBodySmall,
      fontWeight: FontWeight.w500,
    );
    final helpLineStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: TypographyTokens.fsLabel,
      height: 1.2,
    );
    Widget section(String title, List<String> lines) => Material(
      type: MaterialType.transparency,
      child: ExpansionTile(
        key: PageStorageKey('picture-story-language-help-${prompt.id}-$title'),
        dense: true,
        visualDensity: VisualDensity.compact,
        minTileHeight: SpacingTokens.minTapTarget,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: SpacingTokens.xs),
        title: Text(title, style: helpTitleStyle),
        onExpansionChanged: (open) {
          if (open) onUsed();
        },
        children: [
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: SpacingTokens.xs),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(line, style: helpLineStyle),
              ),
            ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (prompt.sceneFacts.isNotEmpty) section('观察线索', prompt.sceneFacts),
        section('把话说完整', ['想想“谁、在哪里、做什么”。', '图中有……正在……']),
        section('把事情讲顺', ['先……接着……最后……', '图里没有画出的情节，可以说“我猜”或“我想”。']),
        section('加上原因和心情', ['因为……所以……', '我猜……，图里的线索是……']),
        if (prompt.reference.isNotEmpty)
          if (canViewReference)
            section('看看另一种说法', ['这是一种说法，也可以有自己的表达。', prompt.reference])
          else
            Padding(
              padding: const EdgeInsets.symmetric(vertical: SpacingTokens.sm),
              child: Text('先试着录一段，再看看另一种说法。', style: helpLineStyle),
            ),
      ],
    );
  }
}
