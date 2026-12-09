import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';

class MathScratchpadHistoryPage extends StatelessWidget {
  const MathScratchpadHistoryPage({
    super.key,
    required this.document,
    required this.problemText,
    required this.questionNumber,
  });

  final MathScratchpadDocument document;
  final String problemText;
  final int questionNumber;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppScaffold(
      appBar: AppBar(title: Text('第 $questionNumber 题草稿')),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(SpacingTokens.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(problemText, style: theme.textTheme.titleMedium),
              const SizedBox(height: SpacingTokens.sm),
              Expanded(
                child: ColoredCard(
                  color: theme.colorScheme.primary,
                  padding: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InfiniteScratchCanvas(
                    document: document,
                    onChanged: (_) {},
                    readOnly: true,
                  ),
                ),
              ),
              const SizedBox(height: SpacingTokens.xs),
              Text(
                '拖动可移动画布，双指或鼠标滚轮可缩放。草稿为只读记录。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
