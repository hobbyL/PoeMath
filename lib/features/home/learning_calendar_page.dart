// 学习与打卡日历：按当前目标核对历史记录，补记已完成但忘记打卡的日期。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/daily_goal_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/daily_goal_progress.dart';
import 'package:poemath/features/profile/providers/stats_chart_providers.dart';
import 'package:poemath/features/home/check_in_calendar_grid.dart';
import 'package:poemath/features/home/providers/check_in_calendar_providers.dart';
import 'package:poemath/features/home/providers/home_providers.dart';

class LearningCalendarPage extends ConsumerStatefulWidget {
  const LearningCalendarPage({super.key});

  @override
  ConsumerState<LearningCalendarPage> createState() =>
      _LearningCalendarPageState();
}

class _LearningCalendarPageState extends ConsumerState<LearningCalendarPage> {
  late DateTime _currentMonth;
  late DateTime _selectedDay;
  late final PracticeDraftRepository _mutation;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _selectedDay = ref.read(checkInRepoProvider).today;
    _currentMonth = DateTime(_selectedDay.year, _selectedDay.month);
    _mutation = PracticeDraftRepository();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    ref.watch(dayKeyProvider);
    ref.watch(checkInCalendarRevisionProvider);
    final repo = ref.watch(checkInRepoProvider);
    final goalsRepo = ref.watch(dailyGoalRepositoryProvider);
    final history = ref.watch(calendarGoalHistoryProvider);
    final records = repo.getByMonth(_currentMonth.year, _currentMonth.month);
    final checkIns = {
      for (final record in records) DateTime.parse(record.date).day: record,
    };
    final dailyStats = buildDailyStats(
      days: DateUtils.getDaysInMonth(_currentMonth.year, _currentMonth.month),
      now: DateTime(_currentMonth.year, _currentMonth.month + 1, 0),
    );
    final today = repo.today;
    final availableMakeUpCards = repo.availableMakeUpCardCount;
    final days = [
      for (
        var day = 1;
        day <=
            DateUtils.getDaysInMonth(_currentMonth.year, _currentMonth.month);
        day++
      )
        CheckInCalendarDay(
          date: DateTime(_currentMonth.year, _currentMonth.month, day),
          today: today,
          checkedIn: checkIns[day]?.isCheckedIn ?? false,
          isMakeUp: checkIns[day]?.isMakeUp ?? false,
          isParentMakeUp: checkIns[day]?.isParentMakeUp ?? false,
          usedMakeUpCard: checkIns[day]?.usedMakeUpCard ?? false,
          availableMakeUpCards: availableMakeUpCards,
          goals: goalsRepo.forDay(
            DateTime(_currentMonth.year, _currentMonth.month, day),
            history: history,
          ),
        ),
    ];
    final selected = days[_selectedDay.day - 1];
    final checkedCount = days
        .where((day) => day.checkedIn && !day.isFuture)
        .length;
    final availableCount = days.where((day) => day.canMakeUpForFree).length;
    final statsHeight =
        _textHeight(context, '0', theme.textTheme.titleLarge) +
        _textHeight(context, '连续打卡', theme.textTheme.labelSmall) +
        SpacingTokens.xs +
        SpacingTokens.sm * 2;

    return AppScaffold(
      appBar: AppBar(
        toolbarHeight: statsHeight < kToolbarHeight
            ? kToolbarHeight
            : statsHeight,
        centerTitle: true,
        titleSpacing: SpacingTokens.xs,
        title: AutoFitLine(
          child: Row(
            key: const ValueKey('learning-calendar-navigation-stats'),
            mainAxisSize: MainAxisSize.min,
            children: [
              _stat(theme, '${repo.calculateStreak()}', '连续打卡'),
              const SizedBox(width: SpacingTokens.sm),
              _stat(theme, '${_learningDays(history, records)}', '本月学习'),
              const SizedBox(width: SpacingTokens.sm),
              _stat(
                theme,
                '${dailyStats.fold<int>(0, (sum, day) => sum + day.starsEarned)}',
                '本月星星',
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: AnimatedPageBody(
          // 320dp 下保留七个至少 44dp 的日期点击区。
          padding: const EdgeInsets.symmetric(
            horizontal: SpacingTokens.xs,
            vertical: SpacingTokens.sm,
          ),
          children: [
            ColoredCard(
              color: theme.colorScheme.primary,
              padding: const EdgeInsets.symmetric(vertical: SpacingTokens.sm),
              child: Column(
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final labelMaxWidth =
                          (constraints.maxWidth -
                                  kMinInteractiveDimension * 2 -
                                  SpacingTokens.sm)
                              .clamp(0.0, double.infinity);
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            onPressed: _saving ? null : () => _changeMonth(-1),
                            tooltip: '上个月',
                            icon: const Icon(Icons.chevron_left),
                          ),
                          const SizedBox(width: SpacingTokens.xs),
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: labelMaxWidth,
                            ),
                            child: AutoFitLine(
                              child: Text(
                                '${_currentMonth.year}年${_currentMonth.month}月',
                                style: theme.textTheme.titleMedium,
                              ),
                            ),
                          ),
                          const SizedBox(width: SpacingTokens.xs),
                          IconButton(
                            onPressed:
                                _saving ||
                                    (_currentMonth.year == today.year &&
                                        _currentMonth.month == today.month)
                                ? null
                                : () => _changeMonth(1),
                            tooltip: '下个月',
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      );
                    },
                  ),
                  CheckInCalendarGrid(
                    days: days,
                    selected: _selectedDay,
                    onSelected: _saving
                        ? null
                        : (date) => setState(() => _selectedDay = date),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  Wrap(
                    spacing: SpacingTokens.md,
                    runSpacing: SpacingTokens.xs,
                    children: [
                      _legend(theme, Icons.check_circle_outline, '已打卡'),
                      _legend(theme, Icons.add_circle_outline, '可补签'),
                      _legend(theme, Icons.radio_button_unchecked, '未完成'),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: SpacingTokens.sm),
                    child: Column(
                      children: [
                        Text(
                          '本月已打卡 $checkedCount 天 · 可免费补签 $availableCount 天',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall,
                        ),
                        Text(
                          '补签卡 $availableMakeUpCards 张',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: SpacingTokens.md),
            _dayDetail(theme, selected, dailyStats[selected.date.day - 1]),
          ],
        ),
      ),
    );
  }

  void _changeMonth(int offset) {
    final today = ref.read(checkInRepoProvider).today;
    setState(() {
      _currentMonth = DateTime(
        _currentMonth.year,
        _currentMonth.month + offset,
      );
      final last = DateUtils.getDaysInMonth(
        _currentMonth.year,
        _currentMonth.month,
      );
      var day = _selectedDay.day.clamp(1, last);
      if (_currentMonth.year == today.year &&
          _currentMonth.month == today.month) {
        day = day.clamp(1, today.day);
      }
      _selectedDay = DateTime(_currentMonth.year, _currentMonth.month, day);
    });
  }

  int _learningDays(DailyGoalHistory history, List<CheckIn> records) {
    final dates = <int>{
      for (final record in records)
        if (!record.isParentMakeUp ||
            record.hasActivitySummary ||
            record.appliedActivityIds.isNotEmpty ||
            record.durationSeconds > 0 ||
            record.poemCount > 0 ||
            record.mathTotalCount > 0 ||
            record.starsEarned > 0)
          DateTime.parse(record.date).day,
    };
    void include(DateTime? value) {
      if (value == null) return;
      final day = value.toLocal();
      if (day.year == _currentMonth.year && day.month == _currentMonth.month) {
        dates.add(day.day);
      }
    }

    for (final activity in history.activities) {
      include(activity.completedAt);
    }
    for (final session in history.sessions) {
      if (session.isComplete) include(session.finishedAt);
    }
    for (final challenge in history.challenges) {
      include(challenge.createdAt);
    }
    for (final poem in history.poems) {
      include(poem.firstStudiedAt);
      include(poem.lastStudiedAt);
    }
    return dates.length;
  }

  double _textHeight(BuildContext context, String text, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.height;
  }

  Widget _stat(ThemeData theme, String value, String label) => Column(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      AutoFitLine(child: Text(value, style: theme.textTheme.titleLarge)),
      AutoFitLine(
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: theme.textTheme.labelSmall,
        ),
      ),
    ],
  );

  Widget _legend(ThemeData theme, IconData icon, String label) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: SpacingTokens.md, color: theme.colorScheme.primary),
      const SizedBox(width: SpacingTokens.xs),
      Text(label, style: theme.textTheme.labelSmall),
    ],
  );

  String _dayDescription(CheckInCalendarDay day) {
    if (day.isParentMakeUp) {
      return '家长补卡已计入连续打卡和补签卡奖励天数，未消耗补签卡。';
    }
    if (day.checkedIn && !day.isMakeUp) return '这一天的打卡已记录。';
    if (!day.checkedIn && day.isToday) return '今天的目标已完成，去首页打卡吧。';
    if (day.usedMakeUpCard || day.requiresMakeUpCard) {
      final action = day.checkedIn ? '已使用 1 张补签卡' : '目标未完成，可使用 1 张补签卡';
      return '$action。用卡补签计入连续打卡，不计入补签卡奖励天数。';
    }
    final action = day.checkedIn ? '已免费补签' : '目标已完成，可免费补签';
    return '$action。免费补签计入连续打卡和补签卡奖励天数。';
  }

  Widget _dayDetail(ThemeData theme, CheckInCalendarDay day, DailyStat stats) {
    final englishCount =
        stats.englishPracticeCount + stats.englishSpeakingCount;
    final statStyle = theme.textTheme.bodyMedium;
    final showStatusCard =
        day.checkedIn || day.canMakeUp || (day.isToday && day.complete);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showStatusCard) ...[
          ColoredCard(
            color: theme.colorScheme.primary,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${day.date.month}月${day.date.day}日 · ${day.status}',
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: SpacingTokens.sm),
                Text(_dayDescription(day)),
                if (day.canMakeUp) ...[
                  const SizedBox(height: SpacingTokens.md),
                  FilledButton.icon(
                    onPressed: _saving ? null : () => _makeUp(day.date),
                    icon: const Icon(Icons.event_available_outlined),
                    label: Text(
                      _saving
                          ? '正在补签…'
                          : day.requiresMakeUpCard
                          ? '使用补签卡'
                          : '免费补签',
                    ),
                  ),
                ] else if (day.isToday && !day.checkedIn) ...[
                  const SizedBox(height: SpacingTokens.md),
                  TextButton(
                    onPressed: () => context.go(AppRoutes.home),
                    child: const Text('去首页打卡'),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: SpacingTokens.md),
        ],
        if (day.canParentMakeUp) ...[
          OutlinedButton.icon(
            onPressed: _saving ? null : () => _makeUp(day.date, byParent: true),
            icon: const Icon(Icons.lock_outline),
            label: const Text('家长补卡'),
          ),
          const SizedBox(height: SpacingTokens.md),
        ],
        AppTileGroup(
          children: [
            for (final goal in day.goals)
              AppTile(
                icon: goal.isComplete
                    ? Icons.check_circle_outline
                    : Icons.radio_button_unchecked,
                iconColor: theme.colorScheme.primary,
                title: goal.title,
                titleWrap: true,
                subtitle: _goalDescription(goal),
                trailing: const SizedBox.shrink(),
              ),
          ],
        ),
        const SizedBox(height: SpacingTokens.md),
        ColoredCard(
          color: theme.colorScheme.primary,
          child: Wrap(
            spacing: SpacingTokens.md,
            runSpacing: SpacingTokens.sm,
            children: [
              Text('学习诗词 ${stats.poemCount} 首', style: statStyle),
              Text(
                '口算答对 ${stats.mathCorrect}/${stats.mathTotal} 题',
                style: statStyle,
              ),
              Text('获得星星 ${stats.starsEarned}', style: statStyle),
              Text('学习时长 ${stats.durationMinutes} 分钟', style: statStyle),
              if (englishCount > 0)
                Text('英语练习与跟读 $englishCount 次', style: statStyle),
            ],
          ),
        ),
      ],
    );
  }

  String _goalDescription(DailyGoalProgress goal) => switch (goal.type) {
    DailyGoalActivity.math =>
      '至少一组正确率达到 ${ref.read(dailyGoalRepositoryProvider).settings.mathCheckInAccuracyPercent}%：'
          '${goal.additionalRequirementMet ? '已满足' : '未满足'}',
    DailyGoalActivity.poem ||
    DailyGoalActivity.pictureStoryExpression => '同一内容五天内只计入一天',
    _ => goal.isComplete ? '目标已完成' : '尚未完成',
  };

  Future<void> _makeUp(DateTime date, {bool byParent = false}) async {
    if (_saving) return;
    final repo = ref.read(checkInRepoProvider);
    final goals = ref.read(dailyGoalRepositoryProvider);
    final stats = ref.read(userStatsRepoProvider);
    final achievements = ref.read(achievementServiceProvider);
    final profileId = ProfileScope.currentId, revision = ProfileScope.revision;
    void ensureCurrent() {
      _mutation.assertCurrent();
      if (profileId != ProfileScope.currentId ||
          revision != ProfileScope.revision) {
        throw StateError('档案已切换，请重新查看打卡日历');
      }
    }

    var saved = false;
    CheckIn? savedRecord;
    final label = '${date.month}月${date.day}日';
    setState(() => _saving = true);
    try {
      ParentActionAuthorization? authorization;
      if (byParent) {
        authorization = await confirmParentAction(
          context,
          title: '家长补卡',
          message:
              '请家长输入密码，为${date.year}年$label补卡。'
              '当天计入连续打卡和每 30 天赠卡进度，不扣补签卡，学习进度保持不变。',
          action: '确认补卡',
        );
        if (authorization == null || !mounted) return;
      }
      await _mutation.guard(() async {
        ensureCurrent();
        savedRecord = await repo.makeUpForDate(
          date,
          isEligible: () => goals.canCheckIn(date),
          parentAuthorization: authorization,
        );
        saved = true;
        if (mounted) {
          ref.read(dayKeyProvider.notifier).refresh(now: repo.today);
          ref.invalidate(checkInCalendarRevisionProvider);
          ref.invalidate(streakProvider);
          ref.invalidate(todayCheckInProvider);
          ref.invalidate(isCheckedInProvider);
        }
        try {
          ensureCurrent();
          await stats.updateCheckInStreaks(
            currentStreak: repo.calculateStreak(),
            longestStreak: repo.calculateLongestStreak(),
          );
        } on Object catch (error, stackTrace) {
          AppLogger.e(
            '补卡已保存，连续天数统计更新失败',
            tag: 'CheckInCalendar',
            error: error,
            stackTrace: stackTrace,
          );
          return;
        }
        try {
          await achievements.check(
            mutation: _mutation,
            ensureCurrent: ensureCurrent,
          );
        } on Object catch (error, stackTrace) {
          AppLogger.e(
            '补卡后成就检查失败',
            tag: 'CheckInCalendar',
            error: error,
            stackTrace: stackTrace,
          );
        }
      });
      if (mounted) {
        final reward = savedRecord?.streakCardRewardGranted == true
            ? '，获赠 1 张补签卡'
            : '';
        final message = switch (savedRecord) {
          CheckIn(isParentMakeUp: true) => '$label家长补卡成功$reward',
          CheckIn(usedMakeUpCard: true) => '$label已补签，使用 1 张补签卡',
          _ => '$label免费补签成功$reward',
        };
        _message(message, kind: AppFeedbackKind.success);
      }
    } on ParentAccessDenied {
      if (mounted) {
        _message('家长验证已失效，请重新补卡', kind: AppFeedbackKind.warning);
      }
    } on CheckInNotEligibleException {
      if (mounted) {
        _message('这一天尚未完成目标，且没有可用补签卡', kind: AppFeedbackKind.warning);
      }
    } on ArgumentError {
      if (mounted) {
        _message('只能补卡今天以前的日期', kind: AppFeedbackKind.warning);
      }
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '补卡处理失败',
        tag: 'CheckInCalendar',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _message(
          saved ? '补卡已保存' : '补卡失败，请稍后重试',
          kind: saved ? AppFeedbackKind.success : AppFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) {
        ref.invalidate(checkInCalendarRevisionProvider);
        ref.invalidate(userStatsProvider);
        ref.invalidate(unlockedAchievementsCountProvider);
        setState(() => _saving = false);
      }
    }
  }

  void _message(String text, {required AppFeedbackKind kind}) =>
      AppFeedback.show(context, text, kind: kind);
}
