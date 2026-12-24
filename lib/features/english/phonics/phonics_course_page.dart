import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/repositories/english_phonics_repository.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/phonics/phonics_providers.dart';
import 'package:poemath/features/english/phonics/phonics_widgets.dart';
import 'package:poemath/features/home/providers/home_providers.dart'
    show dayKeyProvider;

class PhonicsReviewEntry extends ConsumerWidget {
  const PhonicsReviewEntry({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(dayKeyProvider);
    final theme = Theme.of(context);
    return PhonicsCourseBody(
      builder: (course) {
        final progress = ref.watch(phonicsProgressProvider);
        final voice = ref.watch(englishVoiceProvider);
        final voiceKey = voice == null ? null : englishVoiceKey(voice);
        final due = phonicsReviewKeys(
          course,
          progress,
          DateTime.now(),
          voiceKey: voiceKey,
        );
        final retry = phonicsReviewKeys(
          course,
          progress,
          DateTime.now(),
          voiceKey: voiceKey,
          retry: true,
        );
        return AppTileGroup(
          children: [
            AppTile(
              icon: Icons.event_repeat,
              iconColor: theme.colorScheme.primary,
              title: '拼读到期复习 · ${due.length} 项',
              subtitle: '按课时查看；听辨结果单独记录',
              onTap: () =>
                  context.push(AppRoutes.englishPhonicsOf(mode: 'review')),
            ),
            AppTile(
              icon: Icons.replay,
              iconColor: theme.colorScheme.primary,
              title: '拼读再练 · ${retry.length} 项',
              subtitle: '回到最近一次需要练习的题目',
              onTap: () =>
                  context.push(AppRoutes.englishPhonicsOf(mode: 'retry')),
            ),
          ],
        );
      },
    );
  }
}

class EnglishPhonicsCoursePage extends ConsumerWidget {
  const EnglishPhonicsCoursePage({
    super.key,
    this.mode = 'learn',
    this.navigationTitle,
    this.navigationToolbarHeight,
    this.showAppBar = true,
    this.bodySwipeWrapper,
  });
  final String mode;
  final Widget? navigationTitle;
  final double? navigationToolbarHeight;
  final bool showAppBar;
  final Widget Function(Widget child)? bodySwipeWrapper;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(dayKeyProvider);
    final theme = Theme.of(context);
    final progress = ref.watch(phonicsProgressProvider);
    final voice = ref.watch(englishVoiceProvider);
    final isReview = mode == 'review' || mode == 'retry';
    final historyButton = IconButton(
      tooltip: '拼读学习记录',
      onPressed: () => context.push(AppRoutes.englishPhonicsHistory),
      icon: const Icon(Icons.history),
    );
    final body = SafeArea(
      top: false,
      bottom: false,
      child: PhonicsCourseBody(
        builder: (course) {
          final keys = isReview
              ? phonicsReviewKeys(
                  course,
                  progress,
                  DateTime.now(),
                  voiceKey: voice == null ? null : englishVoiceKey(voice),
                  retry: mode == 'retry',
                )
              : null;
          final lessons = course.lessons
              .where(
                (lesson) =>
                    keys == null ||
                    keys.any((key) => key.startsWith('${lesson.id}/')),
              )
              .toList();
          if (lessons.isEmpty) {
            return const AppEmptyState(
              icon: Icons.event_available_outlined,
              title: '当前没有需要复习的拼读内容',
              description: '可以从“拼读”栏目选择课时，学习后进入本课练习。',
            );
          }
          final last = mode == 'learn'
              ? course.lesson(progress.lastLessonId)
              : null;
          return ListView(
            key: PageStorageKey('english-phonics-$mode'),
            padding: const EdgeInsets.all(SpacingTokens.md),
            children: [
              if (last != null) ...[
                AppTile(
                  icon: Icons.play_circle_outline,
                  iconColor: theme.colorScheme.primary,
                  title: '继续拼读 · ${last.title}',
                  titleMaxLines: 2,
                  subtitle: progress.lastTargetId == null
                      ? last.unitTitle
                      : '${last.unitTitle} · ${progress.lastTargetId}',
                  onTap: () =>
                      context.push(AppRoutes.englishPhonicsLessonOf(last.id)),
                ),
                const SizedBox(height: SpacingTokens.md),
              ],
              for (final unitId in lessons.map((l) => l.unitId).toSet()) ...[
                Padding(
                  padding: EdgeInsets.only(
                    top: unitId == lessons.first.unitId ? 0 : SpacingTokens.md,
                    bottom: SpacingTokens.sm,
                  ),
                  child: Text(
                    lessons.firstWhere((l) => l.unitId == unitId).unitTitle,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                ResponsiveCardGrid(
                  children: [
                    for (final lesson in lessons.where(
                      (l) => l.unitId == unitId,
                    ))
                      AppTile(
                        key: ValueKey('phonics-lesson-${lesson.id}'),
                        icon: lesson.review
                            ? Icons.replay
                            : Icons.menu_book_outlined,
                        iconColor: theme.colorScheme.primary,
                        title:
                            '第 ${course.lessons.indexOf(lesson) + 1} 课 · ${lesson.title}',
                        titleMaxLines: 3,
                        subtitle:
                            '${lesson.words.map((w) => w.text).join(' · ')}\n${_status(course, lesson, progress.attempts.any((a) => a.lessonId == lesson.id), keys?.where((key) => key.startsWith('${lesson.id}/')).length)}',
                        onTap: () => context.push(
                          AppRoutes.englishPhonicsLessonOf(
                            lesson.id,
                            practice: mode != 'learn',
                            due: mode == 'review',
                            retry: mode == 'retry',
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: showAppBar
          ? AppBar(
              automaticallyImplyLeading: navigationTitle == null,
              centerTitle: navigationTitle != null ? true : null,
              titleSpacing: navigationTitle != null ? SpacingTokens.sm : null,
              leadingWidth: navigationTitle != null ? SpacingTokens.xxl : null,
              leading: navigationTitle != null ? const SizedBox.shrink() : null,
              title:
                  navigationTitle ??
                  Text(switch (mode) {
                    'practice' => '拼读练习',
                    'review' => '拼读到期复习',
                    'retry' => '拼读再练',
                    _ => '拼读',
                  }),
              toolbarHeight: navigationToolbarHeight,
              actions: [
                if (navigationTitle != null)
                  SizedBox(
                    width: SpacingTokens.xxl * 2,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: historyButton,
                    ),
                  )
                else
                  historyButton,
              ],
            )
          : null,
      body: bodySwipeWrapper?.call(body) ?? body,
    );
  }

  String _status(
    EnglishPhonicsCourse course,
    PhonicsLesson lesson,
    bool hasRecords,
    int? due,
  ) => due != null
      ? '$due 项待练'
      : hasRecords
      ? '已有学习记录'
      : '尚未学习';
}
