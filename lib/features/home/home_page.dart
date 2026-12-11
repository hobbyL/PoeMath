// lib/features/home/home_page.dart
//
// 层级：features/home
// 职责：首页 — 每日概览、连续打卡、快捷入口、今日推荐。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/services/sound_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/celebration_dialog.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/daily_goal_progress.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/home_check_in_header.dart';
import 'package:poemath/features/home/home_section.dart';
import 'package:poemath/features/home/practice_resume_section.dart';
import 'package:poemath/features/home/today_plan_section.dart';
import 'package:poemath/features/english/english_home_section.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';

typedef _ProviderReader = T Function<T>(ProviderListenable<T> provider);

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  final _scroll = ScrollController();
  bool _checkingIn = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _refreshCheckInState(DateTime today) {
    ref.read(dayKeyProvider.notifier).refresh(now: today);
    ref.invalidate(todayCheckInProvider);
    ref.invalidate(isCheckedInProvider);
    ref.invalidate(streakProvider);
  }

  PoemDailyModeProgress? _activePoemProgress(
    List<PoemDailyModeProgress> progress,
  ) =>
      progress.where((poem) => !poem.allModesComplete).firstOrNull ??
      progress.firstOrNull;

  String? _nextIncompletePoemPracticeRoute(PoemDailyModeProgress progress) {
    final poemId = Uri.encodeComponent(progress.poemId);
    if (!progress.progressiveRecitationComplete) {
      return AppRoutes.poemReciteOf(poemId);
    }
    if (!progress.choiceQuizComplete) {
      return '${AppRoutes.poemQuizOf(poemId)}?type=choice';
    }
    if (!progress.fullDictationComplete) {
      return AppRoutes.poemDictationOf(poemId);
    }
    if (!progress.readAlongComplete) {
      return AppRoutes.poemReadAlongOf(poemId);
    }
    return null;
  }

  Future<void> _checkIn() async {
    if (_checkingIn) return;
    final checkInRepo = ref.read(checkInRepoProvider);
    final dateKey = ref
        .read(dayKeyProvider.notifier)
        .refresh(now: checkInRepo.today);
    if (checkInRepo.isCheckedInToday()) {
      _refreshCheckInState(checkInRepo.today);
      return;
    }
    // 点击时读取同一日的最新目标，不能沿用 build 时捕获的完成状态。
    final pendingGoal = _dailyGoals(ref.read)
        .where((goal) => !goal.isComplete)
        .firstOrNull;
    if (pendingGoal != null) {
      if (pendingGoal.type == DailyGoalActivity.poem) {
        final activePoem = _activePoemProgress(
          ref.read(todayPoemModeProgressProvider),
        );
        final practiceRoute = activePoem == null
            ? null
            : _nextIncompletePoemPracticeRoute(activePoem);
        if (practiceRoute != null) {
          context.push(practiceRoute);
          return;
        }
      }
      context.go(pendingGoal.route);
      return;
    }

    final statsRepo = ref.read(userStatsRepoProvider);
    final achievementService = ref.read(achievementServiceProvider);
    final mutation = PracticeDraftRepository();
    final sound = ref.read(soundServiceProvider);
    final haptic = ref.read(hapticServiceProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _checkingIn = true);
    try {
      try {
        await checkInRepo.checkInToday(expectedDate: dateKey);
      } on CheckInDateChangedException {
        if (!mounted) return;
        _refreshCheckInState(checkInRepo.today);
        messenger
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text('日期已更新，请重新确认今天的学习目标')));
        return;
      } on Object catch (error, stackTrace) {
        // HiveError 继承 Error，只有打卡本身未保存才报告打卡失败。
        AppLogger.e(
          '打卡落库失败',
          tag: 'Home',
          error: error,
          stackTrace: stackTrace,
        );
        if (!mounted) return;
        messenger
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text('打卡失败，请检查设备存储空间后重试')));
        return;
      }

      final newStreak = checkInRepo.calculateStreak();
      // 打卡记录是真源，立即刷新，统计同步失败也保留已保存的成功状态。
      if (mounted) _refreshCheckInState(checkInRepo.today);
      var statsUpdated = false;
      try {
        await statsRepo.updateStreak(newStreak);
        statsUpdated = true;
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '打卡已保存，连续天数统计更新失败',
          tag: 'Home',
          error: error,
          stackTrace: stackTrace,
        );
      }
      if (!mounted) return;
      ref.invalidate(userStatsProvider);
      unawaited(sound.play(SoundEffect.checkIn));
      await haptic.medium();
      if (!mounted) return;

      // 成就依赖 UserStats，统计未同步时不能用旧连续天数推进成就。
      var newlyUnlocked = <Achievement>[];
      if (statsUpdated) {
        try {
          newlyUnlocked = await achievementService.check(mutation: mutation);
        } on Object catch (error, stackTrace) {
          AppLogger.e(
            '打卡后成就检查失败',
            tag: 'Home',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      if (!mounted) return;
      ref.invalidate(unlockedAchievementsCountProvider);

      final checkInDone = showCelebration(
        context,
        type: CelebrationType.checkIn,
        subtitle: '连续打卡 $newStreak 天！继续保持！',
      );
      if (newlyUnlocked.isNotEmpty) {
        unawaited(
          checkInDone.then((_) async {
            if (!mounted) return;
            final names = newlyUnlocked.map((a) => a.title).join('、');
            await showCelebration(
              context,
              type: CelebrationType.achievement,
              subtitle: names,
            );
          }),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingIn = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stats = ref.watch(userStatsProvider);
    final streak = ref.watch(streakProvider);
    final isCheckedIn = ref.watch(isCheckedInProvider);
    final learnedPoems = ref.watch(learnedCountProvider);
    final mistakeCount = ref.watch(mistakeCountProvider);
    final dueReviews = ref.watch(dueReviewCountProvider);
    final recommendedPoem = ref.watch(dailyRecommendedPoemProvider);
    final theme = Theme.of(context);

    final media = MediaQuery.of(context);
    final reduceMotion = media.disableAnimations;
    final content = <Widget>[
      _buildDailyGoal(context, ref),
      const SizedBox(height: SpacingTokens.lg),
      const PracticeResumeSection(),
      const EnglishHomeSection(),
      const TodayPlanSection(),

      const HomeSectionHeading('累计进步'),
      const SizedBox(height: SpacingTokens.sm),
      StatOverviewCard(
        items: [
          StatOverviewItem(value: '$learnedPoems', label: '已学诗词'),
          StatOverviewItem(value: '${stats.mathTotalProblems}', label: '数学做题'),
          StatOverviewItem(value: '${stats.totalStars}', label: '总星星'),
        ],
      ),
      const SizedBox(height: SpacingTokens.lg),

      const HomeSectionHeading('快捷入口'),
      const SizedBox(height: SpacingTokens.sm),
      _buildQuickActions(context, mistakeCount),
      const SizedBox(height: SpacingTokens.lg),

      // 今日推荐
      if (recommendedPoem != null) ...[
        const HomeSectionHeading('今日推荐'),
        const SizedBox(height: SpacingTokens.sm),
        _buildDailyRecommendation(context, recommendedPoem),
        const SizedBox(height: SpacingTokens.lg),
      ],

      // 复习提醒（有待复习时显示）
      if (dueReviews > 0) ...[_buildReviewReminder(context, dueReviews)],
    ];
    var contentIndex = 0;
    final pageOverlayStyle =
        (theme.brightness == Brightness.dark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemStatusBarContrastEnforced: false,
            );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: pageOverlayStyle,
      child: Scaffold(
        // 背景贴边，前景分别避开安全区。后续实色内容覆盖顶部视差背景。
        body: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
          child: SingleChildScrollView(
            controller: _scroll,
            physics: reduceMotion
                ? const ClampingScrollPhysics()
                : const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HomeCheckInHeader(
                  scrollController: _scroll,
                  pending: !isCheckedIn,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: SpacingTokens.lg,
                    vertical: media.orientation == Orientation.landscape
                        ? SpacingTokens.sm
                        : media.size.width < 360 &&
                              media.textScaler.scale(16) > 20
                        ? SpacingTokens.xs
                        : theme.appearance.pine &&
                              media.textScaler.scale(16) <= 20
                        ? SpacingTokens.xl
                        : SpacingTokens.lg,
                  ),
                  child: _buildStreakCard(
                    context,
                    streak,
                    isCheckedIn,
                    stats,
                    learnedPoems,
                    ref,
                  ),
                ),
                // 覆盖背景时也覆盖它的状态栏样式，避免浅底仍显示白图标。
                AnnotatedRegion<SystemUiOverlayStyle>(
                  value: pageOverlayStyle,
                  child: ThemePagePanel(
                    child: SafeArea(
                      top: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final child in content)
                            if (child is SizedBox)
                              child
                            else
                              child.animateListItem(
                                context,
                                index: contentIndex++,
                              ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStreakCard(
    BuildContext context,
    int streak,
    bool isCheckedIn,
    UserStats stats,
    int learnedPoems,
    WidgetRef ref,
  ) {
    final theme = Theme.of(context);
    final colors = HomeCheckInColors(theme);
    final goals = _dailyGoals(ref.watch);
    final pendingGoal = goals.where((goal) => !goal.isComplete).firstOrNull;
    final activePoemProgress = _activePoemProgress(
      ref.watch(todayPoemModeProgressProvider),
    );
    final pendingActionLabel = pendingGoal == null
        ? '打卡'
        : pendingGoal.type == DailyGoalActivity.poem
        ? '${pendingGoal.action} ${activePoemProgress?.completedModeCount ?? 0}/4'
        : pendingGoal.action;
    final actionLabel = pendingGoal?.type == DailyGoalActivity.poem
        ? Text.rich(
            TextSpan(
              children: [
                TextSpan(text: pendingGoal!.action),
                TextSpan(
                  text: ' ${activePoemProgress?.completedModeCount ?? 0}/4',
                  style: TextStyle(
                    fontSize:
                        (theme.textTheme.labelSmall?.fontSize ?? 12) * 0.85,
                  ),
                ),
              ],
            ),
          )
        : Text(pendingActionLabel);
    final action = isCheckedIn
        ? Icon(
            Icons.check_circle_rounded,
            size: SpacingTokens.xxl,
            color: colors.foreground,
          )
        : FilledButton.tonal(
            onPressed: _checkingIn ? null : _checkIn,
            style: FilledButton.styleFrom(
              backgroundColor: theme.appearance.space
                  ? ColorTokens.spaceSecondaryLight
                  : theme.appearance.playful || theme.appearance.ink
                  ? theme.colorScheme.primary
                  : colors.foreground,
              foregroundColor: theme.appearance.space
                  ? ColorTokens.spaceNight
                  : theme.appearance.playful || theme.appearance.ink
                  ? theme.colorScheme.onPrimary
                  : colors.base,
            ),
            child: actionLabel,
          );

    final media = MediaQuery.of(context);
    final textScale = media.textScaler.scale(16) / 16;
    final compactHeading =
        textScale > 1.25 &&
        (media.size.width < 360 || media.orientation == Orientation.landscape);
    final summary = Column(
      key: const ValueKey('home-check-in-summary'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Wrap(
          spacing: SpacingTokens.sm,
          runSpacing: SpacingTokens.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              isCheckedIn ? '今日已打卡 ✓' : '今日待打卡',
              style:
                  (compactHeading
                          ? theme.textTheme.bodyMedium
                          : theme.textTheme.titleLarge)
                      ?.copyWith(
                        color: colors.foreground,
                        fontWeight: FontWeight.w500,
                      ),
            ),
            _LevelBadge(levelName: stats.levelName, colors: colors),
          ],
        ),
        SizedBox(height: compactHeading ? SpacingTokens.xs : SpacingTokens.sm),
        Transform.translate(
          offset: const Offset(SpacingTokens.xs - SpacingTokens.md, 0),
          child: Wrap(
            spacing: 0,
            runSpacing: SpacingTokens.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                key: const ValueKey('home-check-in-calendar'),
                onPressed: () => context.push(AppRoutes.learningCalendar),
                tooltip: '打卡日历',
                alignment: Alignment.centerLeft,
                style: IconButton.styleFrom(
                  foregroundColor: colors.foreground,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size.square(SpacingTokens.minTapTarget),
                  maximumSize: const Size.square(SpacingTokens.minTapTarget),
                  padding: EdgeInsets.zero,
                ),
                iconSize: SpacingTokens.lg,
                icon: Transform.translate(
                  offset: const Offset(SpacingTokens.md - SpacingTokens.xs, 0),
                  child: const Icon(Icons.calendar_month_outlined),
                ),
              ),
              Wrap(
                spacing: SpacingTokens.xs,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  Text(
                    '$streak',
                    key: const ValueKey('home-check-in-streak-value'),
                    style:
                        (compactHeading
                                ? theme.textTheme.bodyMedium
                                : theme.textTheme.displaySmall)
                            ?.copyWith(
                              color: colors.foreground,
                              fontWeight: FontWeight.w500,
                            ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: SpacingTokens.xs),
                    child: Text(
                      '天连续',
                      style:
                          (compactHeading
                                  ? theme.textTheme.bodySmall
                                  : theme.textTheme.bodyMedium)
                              ?.copyWith(color: colors.foreground),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
    final reminder = isCheckedIn ? action : HomeCheckInReminder(child: action);
    final checkInActions = SizedBox(
      key: const ValueKey('home-check-in-actions'),
      child: reminder,
    );
    // 顶部始终铺满页面，前景宽度扣除安全区和共享背景的左右留白。
    // 不在前景放 LayoutBuilder，避免手势帧重新布局时钳制滚动偏移。
    final contentWidth =
        media.size.width - media.padding.horizontal - SpacingTokens.lg * 2;
    final effectiveWidth = contentWidth / textScale;
    // 四主题复用宣纸布局，横屏保持信息和操作同排，窄竖屏时纵排。
    final narrowPortrait =
        media.orientation == Orientation.portrait && media.size.width < 360;
    if (!narrowPortrait &&
        (media.orientation == Orientation.landscape ||
            effectiveWidth >= ResponsiveLayout.mediumBreakpoint ||
            textScale <= 1.25)) {
      return Row(
        key: const ValueKey('home-check-in-content'),
        children: [
          Expanded(child: summary),
          const SizedBox(width: SpacingTokens.lg),
          checkInActions,
        ],
      );
    }
    return Column(
      key: const ValueKey('home-check-in-content'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        summary,
        SizedBox(height: compactHeading ? SpacingTokens.sm : SpacingTokens.md),
        Align(child: checkInActions),
      ],
    );
  }

  Widget _buildQuickActions(BuildContext context, int mistakeCount) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return Row(
      children: [
        Expanded(
          child: _QuickActionButton(
            icon: Icons.menu_book_rounded,
            label: '背诗词',
            color: primary,
            onTap: () => context.go(AppRoutes.poemTab),
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        Expanded(
          child: _QuickActionButton(
            icon: Icons.calculate_rounded,
            label: '做口算',
            color: primary,
            onTap: () => context.go(AppRoutes.mathTab),
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        Expanded(
          child: _QuickActionButton(
            icon: Icons.functions_rounded,
            label: '查公式',
            color: primary,
            onTap: () => context.push(AppRoutes.studyHub),
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        Expanded(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              SizedBox(
                width: double.infinity,
                child: _QuickActionButton(
                  icon: Icons.error_outline_rounded,
                  label: '错题本',
                  color: primary,
                  onTap: () => context.push(AppRoutes.mathMistake),
                ),
              ),
              if (mistakeCount > 0)
                Positioned(
                  right: -2,
                  top: -2,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.error,
                      shape: BoxShape.circle,
                    ),
                    child: Text(
                      '$mistakeCount',
                      style: TextStyle(
                        color: theme.colorScheme.onError,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDailyRecommendation(BuildContext context, Poem poem) {
    final theme = Theme.of(context);
    // 取首句（第一个换行前的文本）
    final firstLine = poem.content.split('\n').first.trim();

    return ColoredCard(
      color: theme.colorScheme.primary,
      onTap: () => context.push(AppRoutes.poemDetailOf(poem.id)),
      child: Row(
        children: [
          // 诗词信息
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: poem.title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const WidgetSpan(
                        child: SizedBox(width: SpacingTokens.sm),
                      ),
                      TextSpan(
                        text: '${poem.dynasty} · ${poem.author}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: SpacingTokens.sm),
                Text(
                  firstLine,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: SpacingTokens.sm),
          // 右侧图标
          Icon(
            Icons.auto_stories_outlined,
            size: 36,
            color: theme.colorScheme.primary.withValues(alpha: 0.5),
          ),
        ],
      ),
    );
  }

  Widget _buildReviewReminder(BuildContext context, int count) {
    final theme = Theme.of(context);
    return AppTile(
      key: const ValueKey('home-review-reminder'),
      icon: Icons.notifications_active,
      iconColor: theme.colorScheme.error,
      title: '$count 首诗词待复习',
      subtitle: '按艾宾浩斯记忆曲线，现在是最佳复习时间',
      onTap: () => context.push(AppRoutes.poemReview),
    );
  }

  Widget _buildDailyGoal(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final checkInAccuracyPercent = ref.watch(
      mathCheckInAccuracyPercentProvider,
    );
    final goals = _dailyGoals(ref.watch);
    final poemProgress = ref.watch(todayPoemModeProgressProvider);
    final poems = ref.watch(poemRepositoryProvider);
    final currentPoemProgress = _activePoemProgress(poemProgress);
    final currentPoemProgressDetail = currentPoemProgress == null
        ? null
        : (
            progress: currentPoemProgress,
            title:
                poems.getById(currentPoemProgress.poemId)?.title ??
                currentPoemProgress.poemId,
          );

    final goalGroup = HomeEntryGroup(
      preferredTileWidth: theme.appearance.storybook ? 144 : null,
      children: [
        for (final goal in goals)
          _buildDailyGoalTile(
            context,
            theme,
            goal,
            checkInAccuracyPercent,
            currentPoemProgressDetail,
          ),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const HomeSectionHeading('今日学习目标 · 完成后可打卡'),
        const SizedBox(height: SpacingTokens.sm),
        goalGroup,
        Padding(
          padding: const EdgeInsets.only(top: SpacingTokens.xs),
          child: Text(
            '今日练习清单提供额外复习建议，不影响打卡目标。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  AppTile _buildDailyGoalTile(
    BuildContext context,
    ThemeData theme,
    _DailyGoalStatus goal,
    int checkInAccuracyPercent,
    ({PoemDailyModeProgress progress, String title})? poemProgress,
  ) {
    final subtitle = goal.isComplete
        ? '目标已完成'
        : goal.type == DailyGoalActivity.math &&
              goal.count >= goal.goal &&
              !goal.additionalRequirementMet
        ? '普通口算或挑战需达到 '
              '$checkInAccuracyPercent% · ${goal.action}'
        : '还差 ${goal.goal - goal.count} ${goal.unit} · ${goal.action}';
    final currentPoemProgress = goal.type == DailyGoalActivity.poem
        ? poemProgress?.progress
        : null;
    final currentPoemTitle = goal.type == DailyGoalActivity.poem
        ? poemProgress?.title
        : null;
    final showPoemProgress =
        currentPoemProgress != null && currentPoemTitle != null;
    final defaultLayout =
        theme.appearance.storybook &&
            MediaQuery.orientationOf(context) != Orientation.landscape
        ? AppTileLayout.poster
        : AppTileLayout.row;
    return AppTile(
      flat: theme.appearance.storybook || theme.appearance.ink,
      layout: showPoemProgress ? AppTileLayout.row : defaultLayout,
      icon: goal.isComplete ? Icons.check_circle_outline : goal.icon,
      iconColor:
          theme.appearance.storybook && goal.type == DailyGoalActivity.math
          ? theme.colorScheme.secondary
          : theme.colorScheme.primary,
      title: showPoemProgress ? '' : goal.title,
      titleMaxLines: 1,
      subtitle: showPoemProgress ? '' : subtitle,
      subtitleContent: showPoemProgress
          ? _buildPoemModeProgressDetails(
              theme,
              currentPoemProgress,
              currentPoemTitle,
            )
          : null,
      onTap: () {
        final practiceRoute = currentPoemProgress == null
            ? null
            : _nextIncompletePoemPracticeRoute(currentPoemProgress);
        if (practiceRoute != null) {
          context.push(practiceRoute);
          return;
        }
        context.go(goal.route);
      },
    );
  }

  Widget _buildPoemModeProgressDetails(
    ThemeData theme,
    PoemDailyModeProgress progress,
    String poemTitle,
  ) {
    final completed = progress.completedModeCount;
    final modes = <({String title, bool complete})>[
      (title: '渐进背诵', complete: progress.progressiveRecitationComplete),
      (title: '选择题', complete: progress.choiceQuizComplete),
      (title: '全诗听写', complete: progress.fullDictationComplete),
      (title: '跟读', complete: progress.readAlongComplete),
    ];
    final summary = progress.allModesComplete
        ? progress.countedToday
              ? '四项已完成，已计入今日诗词目标'
              : '四项已完成，仍在五日间隔内，今日不计入目标'
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                poemTitle,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Text(
              '$completed/4 项',
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: SpacingTokens.xs),
        Semantics(
          label: '$poemTitle 完成进度',
          child: LinearProgressIndicator(
            value: completed / 4,
            semanticsLabel: '$poemTitle 四项练习完成进度',
            semanticsValue: '${completed * 25}',
            minHeight: SpacingTokens.xs,
            borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
            color: theme.colorScheme.primary,
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
          ),
        ),
        const SizedBox(height: SpacingTokens.sm),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var index = 0; index < modes.length; index++) ...[
                if (index > 0) const SizedBox(width: SpacingTokens.xs),
                _buildPoemModeStatusItem(
                  theme,
                  title: modes[index].title,
                  complete: modes[index].complete,
                ),
              ],
            ],
          ),
        ),
        if (summary != null) ...[
          const SizedBox(height: SpacingTokens.xs),
          Text(
            summary,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPoemModeStatusItem(
    ThemeData theme, {
    required String title,
    required bool complete,
  }) => Semantics(
    label: '$title，${complete ? '已完成' : '待完成'}',
    child: ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            complete
                ? Icons.check_circle_outline_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 16,
            color: complete
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: SpacingTokens.xs),
          Text(
            title,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    ),
  );

  List<_DailyGoalStatus> _dailyGoals(_ProviderReader read) {
    final selectedGoals = read(dailyGoalTypesProvider);
    return [
      for (final type in DailyGoalActivity.values)
        if (selectedGoals.contains(type)) _dailyGoalStatus(read, type),
    ];
  }

  _DailyGoalStatus _dailyGoalStatus(
    _ProviderReader read,
    DailyGoalActivity type,
  ) {
    return switch (type) {
      DailyGoalActivity.english => _DailyGoalStatus(
        type: type,
        count: read(todayLearningActivityCountsProvider).english,
        goal: 1,
        icon: Icons.translate_outlined,
        action: '去学英语',
        route: AppRoutes.englishTab,
      ),
      DailyGoalActivity.poem => _DailyGoalStatus(
        type: type,
        count: read(todayPoemCountProvider),
        goal: read(dailyPoemGoalProvider),
        icon: Icons.menu_book_outlined,
        action: '去学诗词',
        route: AppRoutes.poemTab,
      ),
      DailyGoalActivity.math => _DailyGoalStatus(
        type: type,
        count: read(todayMathPracticeGroupsProvider),
        goal: read(dailyMathGroupGoalProvider),
        additionalRequirementMet: read(todayMathCheckInAccuracyMetProvider),
        icon: Icons.calculate_outlined,
        action: '去练口算',
        route: AppRoutes.mathTab,
      ),
      DailyGoalActivity.textbookRecognition => _DailyGoalStatus(
        type: type,
        count: read(todayLearningActivityCountsProvider).textbookRecognition,
        goal: 1,
        icon: Icons.spellcheck_rounded,
        action: '去认一认',
        route: AppRoutes.chineseSectionOf('textbook'),
      ),
      DailyGoalActivity.textbookWriting => _DailyGoalStatus(
        type: type,
        count: read(todayLearningActivityCountsProvider).textbookWriting,
        goal: 1,
        icon: Icons.gesture_rounded,
        action: '去写一写',
        route: AppRoutes.chineseSectionOf('textbook'),
      ),
      DailyGoalActivity.pictureStoryExpression => _DailyGoalStatus(
        type: type,
        count: read(todayLearningActivityCountsProvider).pictureStoryExpression,
        goal: 1,
        icon: Icons.record_voice_over_outlined,
        action: '去看图表达',
        route: AppRoutes.chineseSectionOf('expression'),
      ),
    };
  }
}

class _DailyGoalStatus extends DailyGoalProgress {
  const _DailyGoalStatus({
    required super.type,
    required super.count,
    required super.goal,
    required this.icon,
    required this.action,
    required this.route,
    super.additionalRequirementMet,
  });

  final IconData icon;
  final String action;
  final String route;
}

/// 等级徽章：`⭐ 童生`。
///
/// 与打卡操作共用实色前景/背景组合，避免光晕改变徽章文字对比度。
class _LevelBadge extends StatelessWidget {
  const _LevelBadge({required this.levelName, required this.colors});

  final String levelName;
  final HomeCheckInColors colors;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (theme.appearance.ink) {
      return ColoredCard(
        color: theme.colorScheme.secondary,
        backgroundOpacity: 1,
        borderRadius: BorderRadius.circular(SpacingTokens.radiusCompact),
        padding: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.sm,
          vertical: SpacingTokens.xs,
        ),
        child: Text(
          levelName,
          style: theme.textTheme.labelSmall?.copyWith(
            fontFamily: TypographyTokens.inkFontFamily,
            color: theme.colorScheme.onSecondary,
          ),
        ),
      );
    }
    final foreground = theme.appearance.playful
        ? theme.colorScheme.onPrimaryContainer
        : colors.base;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SpacingTokens.sm,
        vertical: SpacingTokens.xs,
      ),
      decoration: BoxDecoration(
        color: theme.appearance.playful
            ? theme.colorScheme.primaryContainer
            : colors.foreground,
        borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.stars_rounded, size: 14, color: foreground),
          const SizedBox(width: 4),
          Text(
            levelName,
            style: theme.textTheme.labelSmall?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickActionButton extends StatelessWidget {
  const _QuickActionButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredCard(
      color: color,
      onTap: onTap,
      padding: const EdgeInsets.symmetric(vertical: SpacingTokens.md),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(height: SpacingTokens.xs),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
