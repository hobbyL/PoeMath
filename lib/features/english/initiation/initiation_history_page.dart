import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/features/home/providers/home_providers.dart'
    show dayKeyProvider;
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/initiation/initiation_providers.dart';
import 'package:poemath/features/english/initiation/initiation_widgets.dart';

class EnglishInitiationHistoryPage extends ConsumerStatefulWidget {
  const EnglishInitiationHistoryPage({super.key});
  @override
  ConsumerState<EnglishInitiationHistoryPage> createState() => _HistoryState();
}

class _HistoryState extends InitiationAudioState<EnglishInitiationHistoryPage> {
  @override
  Widget build(BuildContext context) {
    final playing = ref.watch(englishAudioProvider(audioKey));
    return AppScaffold(
      appBar: AppBar(title: const Text('主题学习记录')),
      body: SafeArea(
        top: false,
        child: InitiationCourseBody(
          builder: (c) {
            final p = ref.watch(initiationProgressProvider(c));
            final editions = ref
                .read(initiationRepositoryProvider)
                .savedEditions();
            final attempts =
                {
                    for (final old in editions)
                      for (final a in old.attempts) a.id: a,
                    for (final a in p.attempts) a.id: a,
                  }.values.toList()
                  ..sort((a, b) => a.completedAt.compareTo(b.completedAt));
            if (attempts.isEmpty) {
              return const AppEmptyState(
                icon: Icons.history,
                title: '还没有主题学习记录',
                description: '完成步骤、练习或保存录音后，可以在这里回看。',
              );
            }
            return ListView(
              padding: const EdgeInsets.all(SpacingTokens.md),
              children: [
                Text(
                  '连续完成 ${initiationCompleted(c, p)} / ${c.lessons.length}课',
                ),
                const SizedBox(height: SpacingTokens.md),
                for (final a in attempts.reversed) ...[
                  InitiationCard(
                    title: a.title,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '${a.completedAt.toLocal().toString().substring(0, 16)} · ${a.kind == 'study'
                              ? '学过'
                              : a.kind == 'speaking'
                              ? '口语练习'
                              : '客观练习'}',
                        ),
                        if (a.kind == 'practice')
                          Text(
                            '独立答对 ${a.correct} / ${a.answers.length} · 跳过 ${a.answers.where((v) => v.skipped).length}',
                          ),
                        for (final answer in a.answers)
                          _AnswerEvidence(answer: answer),
                        for (final s in a.spokenItems) ...[
                          Text(s.text),
                          if (s.recordingId == null)
                            const Text('有练习记录，录音仅保存在原设备。')
                          else
                            Wrap(
                              spacing: SpacingTokens.sm,
                              runSpacing: SpacingTokens.sm,
                              children: [
                                OutlinedButton(
                                  onPressed: playing.busy
                                      ? null
                                      : () async {
                                          await audio.replay(id: s.recordingId);
                                          if (context.mounted &&
                                              audio.message != '回听结束') {
                                            AppFeedback.show(
                                              context,
                                              audio.message,
                                              kind: AppFeedbackKind.warning,
                                            );
                                          }
                                        },
                                  child: const Text('回听'),
                                ),
                                TextButton(
                                  onPressed: playing.busy
                                      ? null
                                      : () async {
                                          try {
                                            await stopAudio();
                                            await ref
                                                .read(
                                                  initiationRepositoryProvider,
                                                )
                                                .deleteRecording(
                                                  c,
                                                  a.id,
                                                  s.targetId,
                                                );
                                            if (mounted) {
                                              ref.invalidate(
                                                initiationProgressProvider(c),
                                              );
                                            }
                                          } on Object catch (e) {
                                            if (context.mounted) {
                                              englishMessage(context, e);
                                            }
                                          }
                                        },
                                  child: const Text('删除录音'),
                                ),
                              ],
                            ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.md),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _AnswerEvidence extends StatelessWidget {
  const _AnswerEvidence({required this.answer});
  final EnglishAnswer answer;

  @override
  Widget build(BuildContext context) {
    final snapshot = InitiationQuestionSnapshot.read(answer.question);
    return Padding(
      padding: const EdgeInsets.only(top: SpacingTokens.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            answer.question.prompt,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(
            answer.skipped
                ? '未答'
                : answer.hinted
                ? '提示后作答'
                : answer.correct == true
                ? '独立答对'
                : '需要再练',
          ),
          if (snapshot == null)
            const Text('这条旧记录未包含材料和解释。')
          else ...[
            for (final item in snapshot.materials)
              Text(
                '${item.role == null ? '' : '${item.role}: '}${item.text}\n${item.meaning}',
              ),
            if (!answer.skipped)
              Text(
                '我的选择：${snapshot.answerText(answer.question, answer.answer) ?? '未记录'}',
              ),
            Text(
              '参考答案：${[for (final id in snapshot.question.answerOptionIds) snapshot.question.options[id]!].join(' → ')}',
            ),
            Text(snapshot.question.explanation),
          ],
        ],
      ),
    );
  }
}

class InitiationReviewEntry extends ConsumerWidget {
  const InitiationReviewEntry({super.key, this.practice = false});
  final bool practice;
  @override
  Widget build(BuildContext context, WidgetRef ref) => InitiationCourseBody(
    builder: (c) {
      ref.watch(dayKeyProvider);
      final theme = Theme.of(context),
          p = ref.watch(initiationProgressProvider(c)),
          voice = ref.watch(englishVoiceProvider);
      final voiceKey = voice == null ? null : englishVoiceKey(voice);
      final due = initiationReviewKeys(
        c,
        p,
        DateTime.now(),
        voiceKey: voiceKey,
      );
      final retry = initiationReviewKeys(
        c,
        p,
        DateTime.now(),
        retry: true,
        voiceKey: voiceKey,
      );
      return AppTileGroup(
        children: [
          if (practice)
            AppTile(
              icon: Icons.forum_outlined,
              iconColor: theme.colorScheme.primary,
              title: '主题课程练习',
              subtitle: '从已学课时进入练习',
              onTap: () =>
                  context.push(AppRoutes.englishInitiationReviewOf('practice')),
            ),
          if (!practice) ...[
            AppTile(
              icon: Icons.event_repeat,
              iconColor: theme.colorScheme.primary,
              title: '主题到期复习 · ${due.length}项',
              subtitle: '复现原学习目标，听辨单独记录',
              onTap: () =>
                  context.push(AppRoutes.englishInitiationReviewOf('due')),
            ),
            AppTile(
              icon: Icons.replay,
              iconColor: theme.colorScheme.primary,
              title: '主题再练 · ${retry.length}项',
              subtitle: '最近作答仍需再练的客观题',
              onTap: () =>
                  context.push(AppRoutes.englishInitiationReviewOf('retry')),
            ),
            AppTile(
              icon: Icons.mic_none,
              iconColor: theme.colorScheme.primary,
              title: '口语再练 · ${p.speakingQueue.length}句',
              subtitle: '自选队列，不计入客观正确率',
              onTap: () =>
                  context.push(AppRoutes.englishInitiationReviewOf('speaking')),
            ),
          ],
        ],
      );
    },
  );
}

class EnglishInitiationReviewPage extends ConsumerWidget {
  const EnglishInitiationReviewPage({super.key, required this.mode});
  final String mode;
  @override
  Widget build(BuildContext context, WidgetRef ref) => AppScaffold(
    appBar: AppBar(
      title: Text(
        mode == 'speaking'
            ? '口语再练'
            : mode == 'retry'
            ? '主题再练'
            : mode == 'practice'
            ? '主题课程练习'
            : '主题到期复习',
      ),
    ),
    body: SafeArea(
      top: false,
      child: InitiationCourseBody(
        builder: (c) {
          ref.watch(dayKeyProvider);
          final p = ref.watch(initiationProgressProvider(c)),
              theme = Theme.of(context),
              voice = ref.watch(englishVoiceProvider);
          final keys = initiationReviewKeys(
            c,
            p,
            DateTime.now(),
            retry: mode == 'retry',
            voiceKey: voice == null ? null : englishVoiceKey(voice),
          );
          final entries = <Widget>[];
          if (mode == 'speaking') {
            for (final target in p.speakingQueue.values) {
              final item = c.items[target.targetId],
                  lesson = c.lesson(target.lessonId);
              final valid =
                  item != null &&
                  lesson != null &&
                  item.fingerprint == target.fingerprint &&
                  initiationUnlocked(c, p, lesson);
              entries.add(
                AppTile(
                  icon: Icons.mic_none,
                  iconColor: theme.colorScheme.primary,
                  title: item?.text ?? target.targetId,
                  subtitle: valid
                      ? '${lesson.title} · 进入对应句次跟读'
                      : '内容已变化，历史记录保留',
                  trailingPrefix: IconButton(
                    tooltip: '移出口语再练',
                    onPressed: () async {
                      try {
                        await ref
                            .read(initiationRepositoryProvider)
                            .removeSpeakingQueue(c, target.targetId);
                        ref.invalidate(initiationProgressProvider(c));
                      } on Object catch (e) {
                        if (context.mounted) englishMessage(context, e);
                      }
                    },
                    icon: const Icon(Icons.close),
                  ),
                  onTap: valid
                      ? () => context.push(
                          AppRoutes.englishInitiationLessonOf(
                            lesson.id,
                            target: target.targetId,
                          ),
                        )
                      : null,
                ),
              );
            }
          } else {
            for (final l in c.lessons) {
              final frontier = initiationCompletedSteps(c, p, l),
                  questionStep = l.steps.indexWhere(
                    (s) => s.kind == 'questions',
                  );
              if (!initiationUnlocked(c, p, l) || frontier < questionStep) {
                continue;
              }
              final selected = l.questions
                  .where(
                    (q) => keys.contains(initiationQuestion(c, q).recordKey),
                  )
                  .length;
              if (mode != 'practice' && (l.kind == 'review' || selected == 0)) {
                continue;
              }
              entries.add(
                AppTile(
                  icon: Icons.extension_outlined,
                  iconColor: theme.colorScheme.primary,
                  title: '${l.code} · ${l.title}',
                  subtitle:
                      '${mode == 'practice' ? l.questions.length : selected}题',
                  onTap: () => context.push(
                    AppRoutes.englishInitiationPracticeOf(
                      l.id,
                      mode: mode == 'practice' ? 'learn' : mode,
                    ),
                  ),
                ),
              );
            }
          }
          if (entries.isEmpty) {
            return const AppEmptyState(
              icon: Icons.event_available_outlined,
              title: '当前没有待练内容',
              description: '学习后完成练习，或主动加入口语再练。',
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.all(SpacingTokens.md),
            itemCount: entries.length,
            separatorBuilder: (_, _) =>
                const SizedBox(height: SpacingTokens.md),
            itemBuilder: (_, i) => entries[i],
          );
        },
      ),
    ),
  );
}
