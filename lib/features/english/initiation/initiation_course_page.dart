import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/features/english/initiation/initiation_providers.dart';
import 'package:poemath/features/english/initiation/initiation_widgets.dart';
import 'package:poemath/features/home/home_section.dart';

class EnglishInitiationHome extends ConsumerWidget {
  const EnglishInitiationHome({
    super.key,
    this.navigationTitle,
    this.navigationToolbarHeight,
    this.showAppBar = true,
    this.bodySwipeWrapper,
  });
  final Widget? navigationTitle;
  final double? navigationToolbarHeight;
  final bool showAppBar;
  final Widget Function(Widget)? bodySwipeWrapper;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final body = SafeArea(
      top: false,
      bottom: false,
      child: InitiationCourseBody(
        builder: (c) {
          final p = ref.watch(initiationProgressProvider(c)),
              next = initiationContinue(
                c,
                ref.watch(initiationProgressProvider(c)),
              );
          return ListView(
            key: const PageStorageKey('english-initiation-home'),
            padding: const EdgeInsets.all(SpacingTokens.md),
            children: [
              ResponsiveCardGrid(
                children: [
                  AppTile(
                    icon: Icons.play_circle_outline,
                    iconColor: theme.colorScheme.primary,
                    title: next == null ? '主题课程已学完' : '继续学习 · ${next.title}',
                    subtitle: next == null
                        ? '回看学过的课程'
                        : '${next.code} · ${next.steps[initiationCompletedSteps(c, p, next).clamp(0, next.steps.length - 1)].title}',
                    onTap: () => context.push(
                      next == null
                          ? AppRoutes.englishInitiation
                          : AppRoutes.englishInitiationLessonOf(next.id),
                    ),
                  ),
                  AppTile(
                    icon: Icons.forum_outlined,
                    iconColor: theme.colorScheme.primary,
                    title: '主题课程',
                    subtitle: '词语、表达、句子、情景对话与听读\n3个阶段 · 24个单元 · 96课',
                    onTap: () => context.push(AppRoutes.englishInitiation),
                  ),
                  AppTile(
                    icon: Icons.abc_outlined,
                    iconColor: theme.colorScheme.primary,
                    title: '拼读',
                    subtitle: '认识字音，练习合音、拆音与拼写\n9个单元 · 52课',
                    onTap: () => context.push(AppRoutes.englishPhonics),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
    return Scaffold(
      appBar: showAppBar
          ? AppBar(
              automaticallyImplyLeading: false,
              centerTitle: true,
              titleSpacing: SpacingTokens.sm,
              leadingWidth: SpacingTokens.xxl,
              leading: const SizedBox.shrink(),
              actions: const [SizedBox(width: SpacingTokens.xxl * 2)],
              title: navigationTitle,
              toolbarHeight: navigationToolbarHeight,
            )
          : null,
      body: bodySwipeWrapper?.call(body) ?? body,
    );
  }
}

class EnglishInitiationCoursePage extends ConsumerWidget {
  const EnglishInitiationCoursePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return AppScaffold(
      appBar: AppBar(
        title: const Text('主题课程'),
        actions: [
          IconButton(
            tooltip: '主题学习记录',
            onPressed: () => context.push(AppRoutes.englishInitiationHistory),
            icon: const Icon(Icons.history),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: InitiationCourseBody(
          builder: (c) {
            final p = ref.watch(initiationProgressProvider(c));
            return ListView(
              padding: const EdgeInsets.all(SpacingTokens.md),
              children: [
                for (final (index, stage) in c.stages.entries.indexed) ...[
                  if (index > 0) const SizedBox(height: SpacingTokens.lg),
                  HomeSectionHeading('第${index + 1}阶段 · ${stage.value}'),
                  const SizedBox(height: SpacingTokens.md),
                  ResponsiveCardGrid(
                    children: [
                      for (final u in c.units.where(
                        (u) => u.stageId == stage.key,
                      ))
                        Builder(
                          builder: (_) {
                            final lessons = u.lessonIds.map(
                              (id) => c.lesson(id)!,
                            );
                            final open = initiationUnlocked(
                              c,
                              p,
                              lessons.first,
                            );
                            final completed = lessons
                                .where((l) => initiationLessonFinished(c, p, l))
                                .length;
                            final finished = completed == lessons.length;
                            final started = lessons.any(
                              (l) => initiationCompletedSteps(c, p, l) > 0,
                            );
                            final status = !open
                                ? '未解锁'
                                : finished
                                ? '已学完'
                                : started
                                ? '学习中'
                                : '可学习';
                            return AppTile(
                              key: ValueKey('initiation-unit-${u.id}'),
                              icon: open && finished
                                  ? Icons.check_circle_outline
                                  : Icons.menu_book_outlined,
                              iconColor: open && finished
                                  ? theme.semantic.success
                                  : theme.colorScheme.primary,
                              title: u.title,
                              titleWrap: true,
                              trailingInTitle: true,
                              trailingText: status,
                              trailingTextMaxLines: null,
                              trailingIcon: open
                                  ? Icons.chevron_right
                                  : Icons.lock_outline,
                              subtitle:
                                  '$completed / ${u.lessonIds.length}课学过\n${u.goal}',
                              onTap: () => context.push(
                                AppRoutes.englishInitiationUnitOf(u.id),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class EnglishInitiationUnitPage extends ConsumerWidget {
  const EnglishInitiationUnitPage({super.key, required this.unitId});
  final String unitId;
  @override
  Widget build(BuildContext context, WidgetRef ref) => InitiationCourseBody(
    pageTitle: '主题课程',
    builder: (c) {
      final u = c.units.where((u) => u.id == unitId).firstOrNull,
          theme = Theme.of(context);
      final p = ref.watch(initiationProgressProvider(c));
      return AppScaffold(
        appBar: AppBar(title: Text(u?.title ?? '主题课程')),
        body: u == null
            ? const AppEmptyState(
                icon: Icons.menu_book_outlined,
                title: '未找到单元',
              )
            : SafeArea(
                top: false,
                child: ListView(
                  padding: const EdgeInsets.all(SpacingTokens.md),
                  children: [
                    ResponsiveCardGrid(
                      children: [
                        for (final id in u.lessonIds)
                          Builder(
                            builder: (_) {
                              final l = c.lesson(id)!,
                                  open = initiationUnlocked(
                                    c,
                                    p,
                                    c.lesson(id)!,
                                  );
                              final finished = initiationLessonFinished(
                                c,
                                p,
                                l,
                              );
                              return AppTile(
                                icon: finished
                                    ? Icons.check_circle_outline
                                    : open
                                    ? Icons.menu_book_outlined
                                    : Icons.lock_outline,
                                iconColor: theme.colorScheme.primary,
                                title: '${l.code} · ${l.title}',
                                subtitle: finished
                                    ? '学过 · 可回看'
                                    : open
                                    ? '${l.kind == 'review' ? '复习课' : '学习课'} · ${l.goal}'
                                    : '完成《${c.lesson(l.unlockAfterLessonId)?.title ?? '前一课'}》后解锁',
                                trailing: open
                                    ? null
                                    : const Icon(Icons.lock_outline),
                                allowTapWithTrailing: true,
                                onTap: () => open
                                    ? context.push(
                                        AppRoutes.englishInitiationLessonOf(
                                          l.id,
                                        ),
                                      )
                                    : AppFeedback.show(
                                        context,
                                        '先完成前一课，再来学习这一课。',
                                        kind: AppFeedbackKind.info,
                                      ),
                              );
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
      );
    },
  );
}
