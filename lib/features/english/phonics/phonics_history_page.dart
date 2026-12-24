import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/domain/english_phonics.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/phonics/phonics_providers.dart';
import 'package:poemath/features/english/phonics/phonics_widgets.dart';

class EnglishPhonicsHistoryPage extends ConsumerStatefulWidget {
  const EnglishPhonicsHistoryPage({super.key});
  @override
  ConsumerState<EnglishPhonicsHistoryPage> createState() => _HistoryState();
}

class _HistoryState extends PhonicsAudioState<EnglishPhonicsHistoryPage> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = ref.watch(phonicsProgressProvider);
    ref.watch(englishAudioProvider(audioKey));
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(title: const Text('拼读学习记录')),
      body: SafeArea(
        top: false,
        child: PhonicsCourseBody(
          builder: (course) {
            if (progress.attempts.isEmpty && progress.lastLessonId == null) {
              return const AppEmptyState(
                icon: Icons.history,
                title: '还没有拼读学习记录',
                description: '学习、练习和跟读分别记录，可以从任意课时开始。',
              );
            }
            return ListView(
              padding: const EdgeInsets.all(SpacingTokens.md),
              children: [
                Text('课时与单词', style: theme.textTheme.titleMedium),
                const SizedBox(height: SpacingTokens.sm),
                for (final lesson in course.lessons.where(
                  (l) =>
                      progress.lastLessonId == l.id ||
                      progress.attempts.any((a) => a.lessonId == l.id),
                )) ...[
                  ColoredCard(
                    color: theme.colorScheme.primary,
                    padding: EdgeInsets.zero,
                    child: Material(
                      type: MaterialType.transparency,
                      child: ExpansionTile(
                        title: Text(lesson.title),
                        subtitle: Text(_lessonSummary(lesson, progress)),
                        children: [
                          for (final word in lesson.words)
                            _wordTile(course, lesson, word, progress),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                ],
                const SizedBox(height: SpacingTokens.sm),
                Text('最近的学习', style: theme.textTheme.titleMedium),
                const SizedBox(height: SpacingTokens.sm),
                for (final attempt in progress.attempts.reversed) ...[
                  ColoredCard(
                    color: theme.colorScheme.primary,
                    padding: EdgeInsets.zero,
                    child: Material(
                      type: MaterialType.transparency,
                      child: ExpansionTile(
                        title: Text(attempt.title),
                        subtitle: Text(
                          '${attempt.completedAt.toLocal().toString().substring(0, 16)} · ${_attemptSummary(attempt)}',
                        ),
                        children: [
                          if (attempt.kind == 'study')
                            const Padding(
                              padding: EdgeInsets.all(SpacingTokens.md),
                              child: Text('已完成本课学习，掌握情况继续看后续练习与复习。'),
                            ),
                          for (final answer in attempt.answers)
                            AppTile(
                              flat: true,
                              icon: answer.objectiveCorrect
                                  ? Icons.check_circle_outline
                                  : Icons.replay,
                              iconColor: answer.objectiveCorrect
                                  ? theme.semantic.success
                                  : theme.colorScheme.onSurfaceVariant,
                              title:
                                  '${phonicsQuestionLabel(answer.question)} · ${answer.question.prompt}',
                              titleMaxLines: 4,
                              subtitle: answer.skipped
                                  ? '已跳过，未记错'
                                  : '${answer.hinted ? '参考了提示 · ' : ''}你的答案：${answer.answer}\n${answer.question.target.meaning}',
                              trailing: const SizedBox.shrink(),
                            ),
                          for (final (index, text)
                              in attempt.spokenTexts.indexed)
                            AppTile(
                              flat: true,
                              iconColor: theme.colorScheme.primary,
                              title: text,
                              subtitle: '跟读已记录，未判定发音是否正确',
                              trailing: index >= attempt.recordingIds.length
                                  ? const Text('录音未随备份迁移')
                                  : PhonicsActionButton(
                                      tooltip: '回听录音',
                                      icon: Icons.play_arrow_outlined,
                                      onPressed: () => replay(
                                        id: attempt.recordingIds[index],
                                      ),
                                    ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  String _lessonSummary(PhonicsLesson lesson, EnglishProgress progress) {
    final attempts = progress.attempts.where((a) => a.lessonId == lesson.id);
    return '客观练习 ${attempts.where((a) => a.kind == 'practice').length} 次 · 跟读录音 ${attempts.where((a) => a.kind == 'speaking').length} 次';
  }

  String _attemptSummary(EnglishAttempt attempt) {
    if (attempt.kind == 'study') return '完成学习';
    if (attempt.kind == 'speaking') return '跟读录音 · 不计客观练习正确率';
    final objective = attempt.answers.where(
      (a) => a.question.kind != EnglishPracticeKind.listening && !a.skipped,
    );
    final listening = attempt.answers.where(
      (a) => a.question.kind == EnglishPracticeKind.listening && !a.skipped,
    );
    return '客观 ${objective.where((a) => a.objectiveCorrect).length}/${objective.length} · 听辨 ${listening.where((a) => a.objectiveCorrect).length}/${listening.length}';
  }

  Widget _wordTile(
    EnglishPhonicsCourse course,
    PhonicsLesson lesson,
    PhonicsWord word,
    EnglishProgress progress,
  ) {
    final theme = Theme.of(context);
    final canonical = buildPhonicsQuestions(course, lesson);
    String evidence(String dimension) {
      final q = canonical.firstWhere(
        (q) => q.target.id == 'phonics-${word.text}-$dimension',
      );
      final review = progress.reviews[q.recordKey];
      if (review == null || review.fingerprint != q.target.fingerprint) {
        return '未练';
      }
      return '答对 ${review.correct} 次${review.nextDay == null ? '' : ' · ${review.nextDay} 复习'}';
    }

    final recordings = progress.attempts
        .where(
          (a) =>
              a.kind == 'speaking' &&
              a.lessonId == lesson.id &&
              a.spokenFingerprints[word.text] ==
                  course.fingerprint(lesson, word),
        )
        .length;
    return AppTile(
      flat: true,
      iconColor: theme.colorScheme.primary,
      title: '${word.text} · ${word.meaning}',
      titleMaxLines: 3,
      subtitle:
          '词义：${evidence('meaning')}\n拼写：${evidence('spelling')}\n跟读：$recordings 次（未做发音评分）',
      onTap: () async {
        try {
          await stopAudio();
          await ref
              .read(phonicsRepositoryProvider)
              .remember(course, lesson.id, word.text);
          if (mounted) {
            await context.push(AppRoutes.englishPhonicsLessonOf(lesson.id));
          }
        } on Object catch (error) {
          if (mounted) englishMessage(context, error);
        }
      },
    );
  }
}
