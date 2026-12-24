import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/celebration_dialog.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/today_plan.dart';
import 'package:poemath/features/home/home_section.dart';
import 'package:poemath/features/home/providers/home_providers.dart' as home;
import 'package:poemath/features/home/providers/today_plan_providers.dart';
import 'package:poemath/features/home/today_plan_editor.dart';
import 'package:poemath/features/math/widgets/mistake_repractice_dialog.dart';
import 'package:poemath/features/poem/poem_practice_result.dart';
import 'package:poemath/features/poem/poem_practice_score.dart';
import 'package:poemath/features/poem/poem_practice_switch_dialog.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart' as poem;

class TodayPlanSection extends ConsumerStatefulWidget {
  const TodayPlanSection({super.key});
  @override
  ConsumerState<TodayPlanSection> createState() => _TodayPlanSectionState();
}

class _TodayPlanSectionState extends ConsumerState<TodayPlanSection> {
  bool _opening = false;
  bool _configuring = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final adjustPlan = TextButton(
      style: TextButton.styleFrom(
        padding: EdgeInsets.zero,
        minimumSize: const Size(
          kMinInteractiveDimension,
          kMinInteractiveDimension,
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: theme.textTheme.bodySmall?.copyWith(height: 1.2),
      ),
      onPressed: _configuring ? null : _configure,
      child: const Text('调整计划'),
    );
    return ref
        .watch(todayPlanProvider)
        .when(
          loading: () => const Padding(
            padding: EdgeInsets.all(SpacingTokens.md),
            child: Text('正在准备今日任务…'),
          ),
          error: (error, stack) => AppTile(
            icon: Icons.refresh,
            iconColor: theme.colorScheme.error,
            title: '今日任务暂未读取成功',
            titleMaxLines: 1,
            subtitle: '点此重试，已生成的任务不会替换',
            onTap: () => ref.invalidate(todayPlanProvider),
          ),
          data: (plan) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: HomeSectionHeading(
                      '今日练习清单 ${plan.completedCount}/${plan.tasks.length}',
                    ),
                  ),
                  const SizedBox(width: SpacingTokens.sm),
                  adjustPlan,
                ],
              ),
              const SizedBox(height: SpacingTokens.sm),
              if (plan.tasks.isEmpty)
                AppEmptyState(
                  icon: Icons.event_note_outlined,
                  title: '今天没有待安排的任务',
                  description: '可按自己的节奏学习。',
                  padding: EdgeInsets.all(
                    theme.appearance.ink ? SpacingTokens.md : SpacingTokens.xl,
                  ),
                ),
              if (plan.tasks.isNotEmpty) ...[
                HomeEntryGroup(
                  children: [
                    for (final task in plan.tasks)
                      AppTile(
                        flat:
                            theme.appearance.storybook || theme.appearance.ink,
                        icon: task.completed
                            ? Icons.check_circle_outline
                            : _icon(task.kind),
                        iconColor: task.completed
                            ? theme.semantic.success
                            : theme.colorScheme.primary,
                        crossAxisAlignment: theme.appearance.ink
                            ? CrossAxisAlignment.center
                            : CrossAxisAlignment.start,
                        title: task.kind == TodayTaskKind.mistake
                            ? ''
                            : '${task.kind.label} · ${task.title}',
                        titleContent: task.kind == TodayTaskKind.mistake
                            ? Wrap(
                                crossAxisAlignment: WrapCrossAlignment.center,
                                runSpacing: SpacingTokens.xs,
                                children: [
                                  Text(
                                    '${task.kind.label} · ',
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontFamily:
                                          theme.appearance.ink ||
                                              theme.appearance.storybook
                                          ? null
                                          : theme
                                                .textTheme
                                                .titleLarge
                                                ?.fontFamily,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  OcrMarkdownContent(
                                    task.title,
                                    style: theme.textTheme.titleSmall?.copyWith(
                                      fontFamily:
                                          theme.appearance.ink ||
                                              theme.appearance.storybook
                                          ? null
                                          : theme
                                                .textTheme
                                                .titleLarge
                                                ?.fontFamily,
                                      fontWeight: FontWeight.w600,
                                    ),
                                    allowHorizontalLatexScroll: false,
                                  ),
                                ],
                              )
                            : null,
                        titleMaxLines: 1,
                        subtitle: _subtitle(task),
                        onTap: task.completed || _opening || !_taskExists(task)
                            ? null
                            : () => _open(task),
                        trailing: task.completed || !_taskExists(task)
                            ? const SizedBox.shrink()
                            : null,
                      ),
                  ],
                ),
                const SizedBox(height: SpacingTokens.sm),
              ],
              const SizedBox(height: SpacingTokens.md),
            ],
          ),
        );
  }

  IconData _icon(TodayTaskKind kind) => switch (kind) {
    TodayTaskKind.review => Icons.history_edu,
    TodayTaskKind.mistake => Icons.calculate_outlined,
    TodayTaskKind.newPoem => Icons.menu_book_outlined,
  };

  String _subtitle(TodayPlanTask task) {
    if (task.completed) return '今日已完成';
    if (task.kind == TodayTaskKind.mistake) {
      final mistake = ref
          .read(mathMistakeRepositoryProvider)
          .getById(task.targetId);
      if (mistake == null) return '内容已移除，今天不补发';
      if (!mistake.answerConfirmed || mistake.correctAnswer.trim().isEmpty) {
        return '标准答案待家长确认，点此去核对';
      }
      return '开始这一项';
    }
    return _available(task) ? '开始这一项' : '内容已移除，今天不补发';
  }

  bool _taskExists(TodayPlanTask task) => switch (task.kind) {
    TodayTaskKind.mistake =>
      ref.read(mathMistakeRepositoryProvider).getById(task.targetId) != null,
    TodayTaskKind.newPoem =>
      ref.read(poemRepositoryProvider).getById(task.targetId) != null,
    TodayTaskKind.review =>
      ref.read(poemRepositoryProvider).getById(task.targetId) != null &&
          ref.read(reviewRepositoryProvider).get(task.targetId) != null,
  };

  bool _available(TodayPlanTask task) =>
      _taskExists(task) &&
      (task.kind != TodayTaskKind.mistake ||
          _mistakeAnswerConfirmed(task.targetId));

  bool _mistakeAnswerConfirmed(String id) {
    final mistake = ref.read(mathMistakeRepositoryProvider).getById(id);
    return mistake != null &&
        mistake.answerConfirmed &&
        mistake.correctAnswer.trim().isNotEmpty;
  }

  Future<void> _open(TodayPlanTask task) async {
    if (_opening) return;
    final feedback = AppFeedback.targetOf(context);
    setState(() => _opening = true);
    final plan = ref.read(todayPlanProvider).asData?.value;
    try {
      switch (task.kind) {
        case TodayTaskKind.newPoem:
          final canOpen = await confirmPoemPracticeSwitch(
            context: context,
            ref: ref,
            poemId: task.targetId,
          );
          if (!mounted || !canOpen) return;
          await context.push<PoemPracticeResult>(
            AppRoutes.poemReciteOf(task.targetId),
          );
        case TodayTaskKind.review:
          final reviews = ref.read(reviewRepositoryProvider);
          final progress = ref.read(poemProgressRepositoryProvider);
          final stats = ref.read(userStatsRepositoryProvider);
          ref.read(lastPracticeScoreProvider.notifier).state = null;
          final result = await context.push<PoemPracticeResult>(
            '${AppRoutes.poemQuizOf(task.targetId)}?type=choice',
          );
          if (!mounted) return;
          final score = ref.read(lastPracticeScoreProvider);
          ref.read(lastPracticeScoreProvider.notifier).state = null;
          if ((result == PoemPracticeResult.quizPassed ||
                  result == PoemPracticeResult.quizFailed) &&
              score != null) {
            await reviews.completeReview(
              task.targetId,
              score: score,
              activityId:
                  'today_plan:${plan?.dateKey}:${task.id}:${task.baseline}',
            );
            if (reviews.get(task.targetId)?.isCompleted == true) {
              final current = progress.get(task.targetId);
              if (current != null &&
                  current.status != LearningStatus.mastered) {
                await progress.save(
                  current.copyWith(status: LearningStatus.mastered),
                );
              }
              await stats.updatePoemStats(mastered: progress.masteredCount);
            }
            if (!mounted) return;
            ref.invalidate(poem.dueReviewCountProvider);
            ref.invalidate(poem.poemProgressProvider(task.targetId));
            ref.invalidate(home.userStatsProvider);
            final unlocked = await ref
                .read(achievementServiceProvider)
                .check(mutation: PracticeDraftRepository());
            if (!mounted) return;
            ref.invalidate(home.unlockedAchievementsCountProvider);
            if (unlocked.isNotEmpty) {
              showCelebration(
                context,
                type: CelebrationType.achievement,
                subtitle: unlocked
                    .map((achievement) => achievement.title)
                    .join('、'),
              );
            }
            if (score < 0.8) {
              AppFeedback.show(
                context,
                '本次测试未达 80%，复习尚未完成，明天再测',
                kind: AppFeedbackKind.warning,
              );
            }
          }
        case TodayTaskKind.mistake:
          final mistakes = ref.read(mathMistakeRepositoryProvider);
          var mistake = mistakes.getById(task.targetId);
          if (mistake == null) return;
          if (!_mistakeAnswerConfirmed(task.targetId)) {
            final sources = mistake.worksheetSources;
            final source = sources.isEmpty ? null : sources.first;
            final worksheets = ref.read(mathWorksheetRepositoryProvider);
            final question = source == null
                ? null
                : worksheets.questionForMistakeSource(
                    source,
                    fallbackProblemText: mistake.problemText,
                  );
            final confirmedAnswer =
                question != null &&
                    question.worksheetId == source?.worksheetId &&
                    question.answerConfirmed &&
                    question.answerText.trim().isNotEmpty
                ? question.answerText
                : null;
            if (source != null && confirmedAnswer != null) {
              await mistakes.syncConfirmedWorksheetAnswer(
                source,
                confirmedAnswer,
                fallbackProblemText: question!.displayText,
              );
              mistake = mistakes.getById(task.targetId) ?? mistake;
            } else {
              final shouldOpenWorksheet = await showDialog<bool>(
                context: context,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('标准答案待家长确认'),
                  content: Text(
                    source == null
                        ? '请先由家长确认这道题的标准答案，再进行回练。'
                        : '请先由家长在练习卷中确认这道题的标准答案，再进行回练。',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      child: Text(source == null ? '知道了' : '取消'),
                    ),
                    if (source != null)
                      FilledButton(
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                        child: const Text('去核对练习卷'),
                      ),
                  ],
                ),
              );
              if (shouldOpenWorksheet == true && mounted && source != null) {
                await context.push(
                  AppRoutes.mathWorksheetOf(source.worksheetId),
                );
                if (!mounted) return;
                final updatedQuestion = worksheets.questionForMistakeSource(
                  source,
                  fallbackProblemText: mistake.problemText,
                );
                if (updatedQuestion == null ||
                    updatedQuestion.worksheetId != source.worksheetId ||
                    !updatedQuestion.answerConfirmed ||
                    updatedQuestion.answerText.trim().isEmpty) {
                  return;
                }
                await mistakes.syncConfirmedWorksheetAnswer(
                  source,
                  updatedQuestion.answerText,
                  fallbackProblemText: updatedQuestion.displayText,
                );
                mistake = mistakes.getById(task.targetId) ?? mistake;
              } else {
                return;
              }
            }
          }
          if (!mounted) return;
          final result = await showMistakeRepractice(context, mistake);
          if (result != null) {
            await mistakes.recordRepracticeResult(
              task.targetId,
              isCorrect: result,
            );
          }
      }
    } on Object catch (error, stack) {
      AppLogger.e(
        '今日任务打开或保存失败',
        tag: 'TodayPlan',
        error: error,
        stackTrace: stack,
      );
      feedback.show('任务未能更新，请重试', kind: AppFeedbackKind.error);
    } finally {
      if (mounted) {
        ref.invalidate(todayPlanProvider);
        setState(() => _opening = false);
      }
    }
  }

  Future<void> _configure() async {
    if (_configuring) return;
    setState(() => _configuring = true);
    try {
      if (!await ensureParentAccess(context) || !mounted) return;
      final repository = ref.read(todayPlanRepositoryProvider);
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        // 关闭必须经过保存结果，禁止拖动/遮罩直接 pop 绕过失败处理。
        isDismissible: false,
        enableDrag: false,
        builder: (context) => ParentAccessBoundary(
          child: TodayPlanEditor(
            initial: repository.config,
            onSave: repository.saveConfig,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _configuring = false);
    }
  }
}
