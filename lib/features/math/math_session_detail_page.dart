// lib/features/math/math_session_detail_page.dart
//
// 层级：features/math
// 职责：练习组详情 — 展示某次练习的所有题目及作答情况。
//       错题行点击可跳转错题详情页查看错因和解题步骤。

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/models/math_textbook_session_context.dart';
import 'package:poemath/features/textbook/math_textbook_record_page.dart';
import 'package:poemath/data/repositories/math_mistake_repository.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/math/math_scratchpad_history_page.dart';
import 'package:poemath/core/utils/responsive_layout.dart';

class MathSessionDetailPage extends ConsumerStatefulWidget {
  const MathSessionDetailPage({
    super.key,
    required this.session,
    this.initiallyMistakesOnly = false,
  });

  final MathSession session;
  final bool initiallyMistakesOnly;

  @override
  ConsumerState<MathSessionDetailPage> createState() =>
      _MathSessionDetailPageState();
}

class _MathSessionDetailPageState extends ConsumerState<MathSessionDetailPage> {
  late bool _mistakesOnly = widget.initiallyMistakesOnly;

  @override
  void didUpdateWidget(covariant MathSessionDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session.id != widget.session.id ||
        oldWidget.initiallyMistakesOnly != widget.initiallyMistakesOnly) {
      _mistakesOnly = widget.initiallyMistakesOnly;
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final theme = Theme.of(context);
    final records = session.problemRecords;
    // 筛选后仍使用原题下标，保持题号和错题 ID 一致。
    final visibleRecords = records.indexed
        .where((entry) => !_mistakesOnly || !entry.$2.isCorrect)
        .toList();
    final mistakeCount = records.where((record) => !record.isCorrect).length;
    final accuracy = session.accuracy;
    final accuracyPct = (accuracy * 100).toStringAsFixed(0);

    // 难度标签
    final difficultyLabel = switch (session.difficulty) {
      'easy' => '简单',
      'hard' => '困难',
      _ => '中等',
    };

    // 学期标签
    final semesterLabel = session.semester == '下' ? '下学期' : '上学期';

    // 时间格式化
    final time = session.startedAt;
    final timeStr =
        '${time.year}/${time.month}/${time.day} ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

    // 用时格式化
    final dur = session.durationSeconds;
    final durStr = dur >= 60 ? '${dur ~/ 60}分${dur % 60}秒' : '$dur秒';

    return AppScaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final columns = ResponsiveLayout.columns(constraints.maxWidth);

          return CustomScrollView(
            slivers: [
              SliverAppBar(
                floating: true,
                snap: true,
                title: Text(
                  '${session.grade}年级$semesterLabel · $difficultyLabel',
                ),
              ),

              // 概要卡片
              SliverToBoxAdapter(
                child:
                    Padding(
                          padding: const EdgeInsets.all(SpacingTokens.md),
                          child: ColoredCard(
                            color: theme.colorScheme.primary,
                            child: Wrap(
                              alignment: WrapAlignment.spaceAround,
                              spacing: SpacingTokens.md,
                              runSpacing: SpacingTokens.sm,
                              children: [
                                _SummaryItem(
                                  label: '正确率',
                                  value: '$accuracyPct%',
                                  color: accuracy >= 0.9
                                      ? theme.semantic.success
                                      : accuracy >= 0.7
                                      ? theme.semantic.caution
                                      : theme.colorScheme.error,
                                ),
                                _SummaryItem(
                                  label: '题数',
                                  value:
                                      '${session.correctCount}/${session.totalProblems}',
                                  color: theme.colorScheme.primary,
                                ),
                                _SummaryItem(
                                  label: '用时',
                                  value: durStr,
                                  color: theme.semantic.secondaryForeground,
                                ),
                                _SummaryItem(
                                  label: '时间',
                                  value: timeStr,
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ],
                            ),
                          ),
                        )
                        .animatePage(context)
                        .fadeIn(duration: 400.ms)
                        .slideY(begin: 0.1, end: 0, duration: 400.ms),
              ),

              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(SpacingTokens.md),
                  child: Wrap(
                    spacing: SpacingTokens.sm,
                    runSpacing: SpacingTokens.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ChoiceChip(
                        label: const Text('全部作答'),
                        selected: !_mistakesOnly,
                        onSelected: (_) =>
                            setState(() => _mistakesOnly = false),
                      ),
                      ChoiceChip(
                        label: Text('本轮错题（$mistakeCount）'),
                        selected: _mistakesOnly,
                        onSelected: (_) => setState(() => _mistakesOnly = true),
                      ),
                      TextButton(
                        onPressed: () => context.push(AppRoutes.mathMistake),
                        child: const Text('全部错题'),
                      ),
                    ],
                  ),
                ),
              ),

              // 题目列表
              if (records.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppEmptyState(
                    icon: Icons.history_outlined,
                    title: '该练习无题目详情记录',
                    description: '本次练习的成绩统计仍可在上方查看。',
                  ),
                )
              else if (visibleRecords.isEmpty)
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: AppEmptyState(
                    icon: Icons.check_circle_outline,
                    title: '本轮没有错题',
                    description: '可以切换到全部作答查看练习记录。',
                  ),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.md,
                  ),
                  sliver: SliverList.builder(
                    itemCount: (visibleRecords.length + columns - 1) ~/ columns,
                    itemBuilder: (context, rowIndex) {
                      final start = rowIndex * columns;
                      final rowWidgets = <Widget>[];
                      for (int col = 0; col < columns; col++) {
                        if (col > 0) {
                          rowWidgets.add(
                            const SizedBox(width: SpacingTokens.sm),
                          );
                        }
                        final idx = start + col;
                        if (idx < visibleRecords.length) {
                          final (originalIndex, record) = visibleRecords[idx];
                          rowWidgets.add(
                            Expanded(
                              child: _ProblemRow(
                                index: originalIndex,
                                record: record,
                                sessionId: session.id,
                              ).animateListItem(context, index: idx),
                            ),
                          );
                        } else {
                          rowWidgets.add(const Expanded(child: SizedBox()));
                        }
                      }
                      return Padding(
                        padding: const EdgeInsets.only(
                          bottom: SpacingTokens.sm,
                        ),
                        child: IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: rowWidgets,
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _SummaryItem extends StatelessWidget {
  const _SummaryItem({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
        const SizedBox(height: SpacingTokens.xs),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// 单题行 — 错题可点击跳转详情页。
class _ProblemRow extends ConsumerWidget {
  const _ProblemRow({
    required this.index,
    required this.record,
    required this.sessionId,
  });

  /// 0-based 索引（与错题 ID 对应）。
  final int index;
  final ProblemRecord record;
  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isCorrect = record.isCorrect;

    // 当前错题按题面聚合；旧历史仍可能使用 session/index 标识。
    String? mistakeId;
    if (!isCorrect) {
      final repo = ref.watch(mathMistakeRepoProvider);
      final legacyId = '${sessionId}_$index';
      final id = MathMistakeRepository.problemKey(
        problemText: record.problemText,
        correctAnswer: record.answerText,
      );
      final mistake = repo.getById(id) ?? repo.getById(legacyId);
      mistakeId = mistake?.id;
    }

    final canNavigate = mistakeId != null;
    MathTextbookSessionContext? snapshot;
    if (record.textbookContext != null) {
      try {
        snapshot = MathTextbookSessionContext.fromJson(record.textbookContext);
      } on FormatException {
        /* 旧记录文本仍可查看。 */
      }
    }

    // 参考 _SessionCard 配色：用 primary/tertiary 做主视觉
    final statusColor = isCorrect
        ? theme.colorScheme.tertiary
        : theme.colorScheme.primary;

    return GestureDetector(
      onTap: snapshot != null
          ? () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => MathTextbookRecordPage(snapshot: snapshot!),
              ),
            )
          : canNavigate
          ? () => context.push(AppRoutes.mathMistakeDetail, extra: mistakeId)
          : null,
      child: ColoredCard(
        color: theme.colorScheme.primary,
        padding: EdgeInsetsDirectional.fromSTEB(
          SpacingTokens.md,
          SpacingTokens.sm,
          canNavigate ? SpacingTokens.navigationArrowInset : SpacingTokens.md,
          SpacingTokens.sm,
        ),
        child: Row(
          children: [
            // 序号圆圈 — 用 primary/tertiary 区分对错
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.15),
                shape: BoxShape.circle,
              ),
              alignment: Alignment.center,
              child: Text(
                '${index + 1}',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: statusColor,
                ),
              ),
            ),
            const SizedBox(width: SpacingTokens.sm),

            // 题目
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    record.problemText,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (record.scratchpad case final document?)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: ValueKey('math-scratchpad-history-$index'),
                        onPressed: () => _openScratchpad(context, document),
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(44, 40),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.edit_note_rounded, size: 18),
                        label: const Text('查看草稿'),
                      ),
                    )
                  else if (record.scratchpadInvalid)
                    Padding(
                      padding: const EdgeInsets.only(top: SpacingTokens.xs),
                      child: Text(
                        '草稿暂时无法读取',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // 用户答案
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isCorrect
                          ? Icons.check_circle_rounded
                          : Icons.cancel_rounded,
                      size: 16,
                      color: statusColor,
                    ),
                    const SizedBox(width: SpacingTokens.xs),
                    Text(
                      record.userAnswer,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: statusColor,
                      ),
                    ),
                  ],
                ),
                if (!isCorrect)
                  Text(
                    '正确: ${record.answerText}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.tertiary,
                    ),
                  ),
              ],
            ),

            // 导航箭头（仅错题且有对应记录）
            if (canNavigate) ...[
              const SizedBox(width: SpacingTokens.xs),
              Icon(
                Icons.chevron_right,
                size: SpacingTokens.navigationArrowSize,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _openScratchpad(BuildContext context, MathScratchpadDocument document) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => MathScratchpadHistoryPage(
          document: document,
          problemText: record.problemText,
          questionNumber: index + 1,
        ),
      ),
    );
  }
}
