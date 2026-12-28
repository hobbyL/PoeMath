import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/widgets/auto_fit_line.dart';
import 'package:poemath/core/widgets/page_animation_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/achievement_checker.dart';
import 'package:poemath/domain/today_plan.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/learning_calendar_page.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/providers/today_plan_providers.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _CheckIns extends CheckInRepository {
  _CheckIns() : super(clock: () => DateTime(2026, 12, 8));
  bool fail = false;
  int calls = 0;

  @override
  Future<CheckIn> makeUpForDate(
    DateTime date, {
    required bool Function() isEligible,
    ParentActionAuthorization? parentAuthorization,
  }) async {
    calls++;
    if (fail) throw HiveError('补卡写入失败');
    return super.makeUpForDate(
      date,
      isEligible: isEligible,
      parentAuthorization: parentAuthorization,
    );
  }
}

class _Stats extends UserStatsRepository {
  bool fail = false;
  int calls = 0;
  Completer<void>? pending;
  bool finished = false;

  @override
  Future<void> updateCheckInStreaks({
    required int currentStreak,
    required int longestStreak,
  }) async {
    calls++;
    await pending?.future;
    if (fail) throw HiveError('统计写入失败');
    await super.updateCheckInStreaks(
      currentStreak: currentStreak,
      longestStreak: longestStreak,
    );
    finished = true;
  }
}

Finder _date(int day, {int month = 12}) => find.byKey(
  ValueKey(
    'check-in-day-2026-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}',
  ),
);

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  final deadline = Stopwatch()..start();
  while (!ready() && deadline.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: '等待真实状态更新完成');
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      250,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.runAsync(() => tester.tap(finder));
  await tester.pump(const Duration(milliseconds: 200));
}

Future<({GoRouter router, ProviderContainer container})> _mount(
  WidgetTester tester, {
  required _CheckIns repo,
  required _Stats stats,
  bool fromHome = false,
  AppSubject subject = AppSubject.poem,
  Brightness brightness = Brightness.light,
  Size size = const Size(411, 914),
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final router = GoRouter(
    initialLocation: fromHome ? AppRoutes.home : AppRoutes.learningCalendar,
    routes: [
      GoRoute(path: AppRoutes.home, builder: (_, __) => const HomePage()),
      GoRoute(
        path: AppRoutes.learningCalendar,
        builder: (_, __) => const LearningCalendarPage(),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        staticDayKeyOverride('2026-12-08'),
        checkInRepoProvider.overrideWithValue(repo),
        userStatsRepoProvider.overrideWithValue(stats),
        todayPlanProvider.overrideWith(
          (ref) async => const TodayPlan(
            dateKey: '2026-12-08',
            profileId: 'default',
            grade: 1,
            semester: '上',
            tasks: [],
          ),
        ),
      ],
      child: RepaintBoundary(
        key: const ValueKey('check-in-calendar-capture'),
        child: MaterialApp.router(
          routerConfig: router,
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          builder: (context, child) => appFeedbackTestHost(
            MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: PageAnimationScope(enabled: false, child: child!),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  await drainHiveWritesForTesting(tester);
  return (
    router: router,
    container: ProviderScope.containerOf(
      tester.element(find.byType(fromHome ? HomePage : LearningCalendarPage)),
    ),
  );
}

Future<void> _dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
  await drainHiveWritesForTesting(tester);
}

void main() => defineCheckInCalendarTests();

/// 同一套真实页面流程同时用于 host 回归与 Android 集成验收。
void defineCheckInCalendarTests({
  Future<void> Function(WidgetTester tester, String name)? capture,
}) {
  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    final settings = SettingsRepository();
    await settings.setDailyGoalTypes({DailyGoalActivity.math});
    await settings.setDailyMathGroupGoal(1);
    await settings.setSoundEnabled(false);
    await settings.setHapticEnabled(false);
    await MathSessionRepository().save(
      MathSession(
        id: 'forgot-check-in',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 20,
        correctCount: 20,
        startedAt: DateTime(2026, 12, 7, 12),
        finishedAt: DateTime(2026, 12, 7, 12, 1),
      ),
    );
    for (final date in ['2026-12-06', '2026-12-08']) {
      await HiveBoxes.checkIns.put(
        ProfileScope.key(date),
        CheckIn(profileId: 'default', date: date),
      );
    }
  });
  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForWidgetTesting();
  });

  testWidgets('首页进入日历，补历史漏卡并返回首页同步连续天数', (tester) async {
    final repo = _CheckIns(), stats = _Stats();
    final app = await _mount(tester, repo: repo, stats: stats, fromHome: true);
    try {
      expect(app.container.read(streakProvider), 1);
      await _tap(tester, find.byTooltip('打卡日历'));
      expect(
        app.router.routerDelegate.currentConfiguration.last.matchedLocation,
        AppRoutes.learningCalendar,
      );
      await _wait(
        tester,
        () => find.text('本月已打卡 2 天 · 可免费补签 1 天').evaluate().isNotEmpty,
      );
      expect(find.text('本月已打卡 2 天 · 可免费补签 1 天'), findsOneWidget);
      await capture?.call(tester, 'calendar');
      await _tap(tester, _date(7));
      expect(find.text('家长补卡'), findsNothing);
      await _tap(tester, find.widgetWithText(FilledButton, '免费补签'));
      await _wait(tester, () => find.text('12月7日免费补签成功').evaluate().isNotEmpty);
      expect(repo.getByDate(DateTime(2026, 12, 7))!.isCheckedIn, isTrue);
      expect(app.container.read(streakProvider), 3);
      expect(stats.get().currentStreak, 3);
      expect(stats.get().longestStreak, 3);
      expect(stats.get().totalStars, 0);
      expect(HiveBoxes.mathSessions.length, 1);
      expect(find.text('12月7日 · 已补签'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '免费补签'), findsNothing);
      await capture?.call(tester, 'made-up');
      app.router.pop();
      await tester.pump(const Duration(seconds: 1));
      await tester.drag(
        find.byType(SingleChildScrollView).first,
        const Offset(0, 1500),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('今日已打卡 ✓'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('日期按真实星期对齐，只有过去未打卡且未完成的日期可由家长补卡', (tester) async {
    await _mount(tester, repo: _CheckIns(), stats: _Stats());
    try {
      final appBarFinder = find.byType(AppBar);
      final appBar = tester.widget<AppBar>(appBarFinder);
      expect(appBar.bottom, isNull);
      expect(appBar.title, isA<AutoFitLine>());
      final navigationStats = find.byKey(
        const ValueKey('learning-calendar-navigation-stats'),
      );
      expect(navigationStats, findsOneWidget);
      expect(
        tester.getRect(navigationStats).width,
        lessThan(tester.getRect(appBarFinder).width * .75),
      );
      for (final label in ['连续打卡', '本月学习', '本月星星']) {
        final stat = find.descendant(
          of: navigationStats,
          matching: find.text(label),
        );
        expect(stat, findsOneWidget);
        expect(
          tester.getRect(stat).bottom,
          lessThanOrEqualTo(tester.getRect(appBarFinder).bottom),
        );
      }
      expect(find.text('打卡日历'), findsNothing);
      expect(
        tester.getRect(appBarFinder).bottom,
        lessThan(tester.getRect(find.text('2026年12月')).top),
      );
      final previousMonth = tester.getRect(find.byTooltip('上个月'));
      final monthLabel = tester.getRect(find.text('2026年12月'));
      final nextMonth = tester.getRect(find.byTooltip('下个月'));
      expect(previousMonth.right, lessThanOrEqualTo(monthLabel.left));
      expect(monthLabel.right, lessThanOrEqualTo(nextMonth.left));
      expect(monthLabel.left - previousMonth.right, lessThan(SpacingTokens.xl));
      expect(nextMonth.left - monthLabel.right, lessThan(SpacingTokens.xl));
      final monthlyCount = find.text('本月已打卡 2 天 · 可免费补签 1 天');
      expect(monthlyCount, findsOneWidget);
      final countRect = tester.getRect(monthlyCount);
      expect(
        countRect.top,
        greaterThan(tester.getRect(find.text('未完成')).bottom),
      );
      final countStyle = tester.widget<Text>(monthlyCount).style;
      final countTheme = Theme.of(tester.element(monthlyCount));
      expect(
        countStyle?.fontSize,
        lessThan(countTheme.textTheme.bodyMedium!.fontSize!),
      );
      expect(find.text('补卡按当前目标核对历史学习记录，调整目标会影响补卡资格。'), findsNothing);
      final first = find.descendant(of: _date(1), matching: find.text('1'));
      expect(
        tester.getCenter(first).dx,
        closeTo(tester.getCenter(find.text('二')).dx, 1),
      );
      final last = find.descendant(of: _date(31), matching: find.text('31'));
      expect(
        tester.getCenter(last).dx,
        closeTo(tester.getCenter(find.text('四')).dx, 1),
      );
      final future = tester.widget<TextButton>(
        find.descendant(of: _date(9), matching: find.byType(TextButton)),
      );
      expect(future.onPressed, isNull);
      expect(
        tester.widget<Semantics>(_date(7)).properties.label,
        contains('可补签'),
      );
      await _tap(tester, _date(5));
      expect(find.text('家长补卡'), findsOneWidget);
      expect(find.text('12月5日 · 未完成'), findsNothing);
      expect(find.text('这一天的记录尚未满足当前打卡目标。'), findsNothing);
      expect(find.widgetWithText(FilledButton, '免费补签'), findsNothing);
      await _tap(tester, _date(6));
      expect(find.text('家长补卡'), findsNothing);
      expect(find.text('12月6日 · 已打卡'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '免费补签'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('今天未达标时隐藏状态卡和底部入口，保留目标进度', (tester) async {
    await tester.runAsync(
      () => HiveBoxes.checkIns.delete(ProfileScope.key('2026-12-08')),
    );
    await _mount(tester, repo: _CheckIns(), stats: _Stats());
    try {
      expect(find.text('12月8日 · 未完成'), findsNothing);
      expect(find.text('家长补卡'), findsNothing);
      expect(find.text('这一天的记录尚未满足当前打卡目标。'), findsNothing);
      expect(find.text('口算 0/1 组'), findsOneWidget);
      expect(find.text('去完成今日目标'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('切换上个月可补月末漏卡，返回本月不会选中未来日期', (tester) async {
    await tester.runAsync(
      () => MathSessionRepository().save(
        MathSession(
          id: 'previous-month',
          profileId: 'default',
          grade: 1,
          problemType: 'mixed',
          totalProblems: 20,
          correctCount: 20,
          startedAt: DateTime(2026, 11, 30, 12),
          finishedAt: DateTime(2026, 11, 30, 12, 1),
        ),
      ),
    );
    final repo = _CheckIns();
    await _mount(tester, repo: repo, stats: _Stats());
    try {
      await _tap(tester, find.byTooltip('上个月'));
      expect(find.text('2026年11月'), findsOneWidget);
      expect(find.text('本月已打卡 0 天 · 可免费补签 1 天'), findsOneWidget);
      expect(_date(31, month: 11), findsNothing);
      await _tap(tester, _date(30, month: 11));
      await _tap(tester, find.widgetWithText(FilledButton, '免费补签'));
      await _wait(
        tester,
        () => find.text('11月30日免费补签成功').evaluate().isNotEmpty,
      );
      expect(repo.getByDate(DateTime(2026, 11, 30))!.isCheckedIn, isTrue);
      expect(repo.calculateStreak(), 1);
      await _tap(tester, find.byTooltip('下个月'));
      expect(find.text('2026年12月'), findsOneWidget);
      expect(find.text('本月已打卡 2 天 · 可免费补签 1 天'), findsOneWidget);
      expect(tester.widget<Semantics>(_date(8)).properties.selected, isTrue);
      expect(
        tester
            .widget<IconButton>(
              find.widgetWithIcon(IconButton, Icons.chevron_right),
            )
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('免费补签接通前后共 30 天，日历立即显示赠卡和更新后的库存', (tester) async {
    await tester.runAsync(() async {
      // 已有 12 月 6 日和 8 日，补 7 日后连续 30 天。
      for (var i = 0; i < 27; i++) {
        final date = DateTime(
          2026,
          12,
          5 - i,
        ).toIso8601String().split('T').first;
        await HiveBoxes.checkIns.put(
          ProfileScope.key(date),
          CheckIn(profileId: 'default', date: date),
        );
      }
    });
    final repo = _CheckIns();
    await _mount(tester, repo: repo, stats: _Stats());
    try {
      await _tap(tester, _date(7));
      expect(find.text('补签卡 0 张'), findsOneWidget);
      final rule = find.textContaining('免费补签计入连续打卡和补签卡奖励天数');
      expect(rule, findsOneWidget);
      await _tap(tester, find.widgetWithText(FilledButton, '免费补签'));
      await _wait(
        tester,
        () => find.text('12月7日免费补签成功，获赠 1 张补签卡').evaluate().isNotEmpty,
      );
      expect(repo.calculateStreak(), 30);
      expect(find.text('补签卡 1 张'), findsOneWidget);
      expect(rule, findsOneWidget);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('家长区已解锁也须逐次输入 PIN，错码或取消不补卡，成功保留真实进度', (tester) async {
    await tester.runAsync(() async {
      await unlockParentForTesting();
      await SettingsRepository().setDailyMathGroupGoal(2);
    });
    final repo = _CheckIns(), stats = _Stats();
    final app = await _mount(tester, repo: repo, stats: stats);
    final parent = find.widgetWithText(OutlinedButton, '家长补卡');
    final pin = find.widgetWithText(TextField, '6 位数字 PIN');
    try {
      expect(ParentAccessService.instance.isUnlocked, isTrue);
      await _tap(tester, _date(7));
      await _tap(tester, parent);
      await _wait(tester, () => pin.evaluate().isNotEmpty);
      expect(find.textContaining('2026年12月7日'), findsOneWidget);
      expect(find.text('忘记 PIN，使用恢复码'), findsNothing);
      await tester.enterText(pin, '000000');
      await _tap(tester, find.text('确认补卡'));
      await _wait(
        tester,
        () => find.textContaining('PIN 不正确').evaluate().isNotEmpty,
      );
      expect(repo.calls, 0);
      await tester.enterText(pin, testParentPin);
      await _tap(tester, find.text('确认补卡'));
      await _wait(tester, () => find.text('12月7日家长补卡成功').evaluate().isNotEmpty);
      expect(find.text('12月7日 · 已由家长补卡'), findsOneWidget);
      expect(find.text('口算 1/2 组'), findsOneWidget);
      expect(parent, findsNothing);
      expect(app.container.read(streakProvider), 3);
      expect(stats.get().longestStreak, 3);
      expect(stats.get().totalStars, 0);
      expect(repo.getByDate(DateTime(2026, 12, 7))!.isParentMakeUp, isTrue);
      await _tap(tester, _date(5));
      await _tap(tester, parent);
      await _wait(tester, () => pin.evaluate().isNotEmpty);
      expect(tester.widget<TextField>(pin).controller!.text, isEmpty);
      await _tap(tester, find.text('取消'));
      await tester.pumpAndSettle();
      expect(repo.calls, 1);
      expect(repo.getByDate(DateTime(2026, 12, 5)), isNull);
    } finally {
      lockParentForTesting();
      await _dispose(tester);
    }
  });

  testWidgets('无学习记录且没有卡时家长补卡凑满 30 天，赠卡但不增加本月学习天数', (tester) async {
    final repo = _CheckIns();
    await tester.runAsync(() async {
      await unlockParentForTesting();
      lockParentForTesting();
      await repo.makeUpForDate(DateTime(2026, 12, 7), isEligible: () => true);
      for (var i = 0; i < 26; i++) {
        final day = DateTime(2026, 12, 4 - i);
        await CheckInRepository(clock: () => day).checkInToday();
      }
    });
    await _mount(tester, repo: repo, stats: _Stats());
    final learning = find
        .ancestor(of: find.text('本月学习'), matching: find.byType(Column))
        .first;
    try {
      expect(repo.availableMakeUpCardCount, 0);
      expect(
        find.descendant(of: learning, matching: find.text('7')),
        findsOneWidget,
      );
      await _tap(tester, _date(5));
      await _tap(tester, find.widgetWithText(OutlinedButton, '家长补卡'));
      final pin = find.widgetWithText(TextField, '6 位数字 PIN');
      await _wait(tester, () => pin.evaluate().isNotEmpty);
      await tester.enterText(pin, testParentPin);
      await _tap(tester, find.text('确认补卡'));
      await _wait(
        tester,
        () => find.text('12月5日家长补卡成功，获赠 1 张补签卡').evaluate().isNotEmpty,
      );
      expect(repo.availableMakeUpCardCount, 1);
      expect(repo.calculateStreak(), 30);
      expect(
        find.descendant(of: learning, matching: find.text('7')),
        findsOneWidget,
      );
      expect(ParentAccessService.instance.isUnlocked, isFalse);
      expect(find.text('口算 0/1 组'), findsOneWidget);
    } finally {
      lockParentForTesting();
      await _dispose(tester);
    }
  });

  testWidgets('未完成目标时可以用卡补签，扣除库存并计入首页连续天数', (tester) async {
    await tester.runAsync(() async {
      for (var offset = 0; offset < 30; offset++) {
        final date = DateTime(2026, 11, 1 + offset);
        final dateKey =
            '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
        await HiveBoxes.checkIns.put(
          ProfileScope.key(dateKey),
          CheckIn(
            profileId: 'default',
            date: dateKey,
            streakCardRewardGranted: offset == 29,
          ),
        );
      }
      await SettingsRepository().setDailyMathGroupGoal(2);
    });
    final repo = _CheckIns();
    await _mount(tester, repo: repo, stats: _Stats());
    try {
      expect(repo.availableMakeUpCardCount, 1);
      await _tap(tester, _date(7));
      expect(find.text('12月7日 · 可用补签卡'), findsOneWidget);
      expect(find.text('家长补卡'), findsOneWidget);
      final rule = find.textContaining('用卡补签计入连续打卡，不计入补签卡奖励天数');
      expect(rule, findsOneWidget);
      expect(find.widgetWithText(FilledButton, '使用补签卡'), findsOneWidget);

      await _tap(tester, find.widgetWithText(FilledButton, '使用补签卡'));
      await _wait(
        tester,
        () => find.text('12月7日已补签，使用 1 张补签卡').evaluate().isNotEmpty,
      );

      final saved = repo.getByDate(DateTime(2026, 12, 7))!;
      expect(saved.isCheckedIn, isTrue);
      expect(saved.isMakeUp, isTrue);
      expect(saved.usedMakeUpCard, isTrue);
      expect(rule, findsOneWidget);
      expect(saved.streakCardRewardGranted, isFalse);
      expect(repo.availableMakeUpCardCount, 0);
      expect(repo.calculateStreak(), 3);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('当前目标调整及档案切换立即刷新补卡资格', (tester) async {
    await _mount(tester, repo: _CheckIns(), stats: _Stats());
    try {
      await _tap(tester, _date(7));
      expect(find.widgetWithText(FilledButton, '免费补签'), findsOneWidget);
      await tester.runAsync(
        () => SettingsRepository().setDailyMathGroupGoal(2),
      );
      await _wait(tester, () => find.text('口算 1/2 组').evaluate().isNotEmpty);
      expect(find.text('12月7日 · 未完成'), findsNothing);
      expect(find.text('这一天的记录尚未满足当前打卡目标。'), findsNothing);
      expect(find.text('口算 1/2 组'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '免费补签'), findsNothing);
      await tester.runAsync(
        () => SettingsRepository().setDailyMathGroupGoal(1),
      );
      await _wait(
        tester,
        () => find.widgetWithText(FilledButton, '免费补签').evaluate().isNotEmpty,
      );
      ProfileScope.switchTo('other');
      await _wait(tester, () => find.text('口算 0/1 组').evaluate().isNotEmpty);
      expect(find.widgetWithText(FilledButton, '免费补签'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('连续打卡'),
        -250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pump();
      final streakStat = find
          .ancestor(of: find.text('连续打卡'), matching: find.byType(Column))
          .first;
      expect(
        find.descendant(of: streakStat, matching: find.text('0')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('补卡统计写入失败仍刷新打卡状态，且不使用旧统计检查成就', (tester) async {
    final repo = _CheckIns(), stats = _Stats()..fail = true;
    final app = await _mount(tester, repo: repo, stats: stats);
    try {
      await _tap(tester, _date(7));
      await _tap(tester, find.widgetWithText(FilledButton, '免费补签'));
      await _wait(tester, () => find.text('12月7日免费补签成功').evaluate().isNotEmpty);
      expect(repo.getByDate(DateTime(2026, 12, 7))!.isCheckedIn, isTrue);
      expect(app.container.read(streakProvider), 3);
      expect(HiveBoxes.userStats.values, isEmpty);
      expect(HiveBoxes.achievements.values, isEmpty);
      expect(find.textContaining('补卡失败'), findsNothing);
      expect(find.text('12月7日 · 已补签'), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('补卡落库失败可重试，成功后只保留一条历史记录', (tester) async {
    final repo = _CheckIns()..fail = true;
    await _mount(tester, repo: repo, stats: _Stats());
    try {
      await _tap(tester, _date(7));
      await _tap(tester, find.widgetWithText(FilledButton, '免费补签'));
      await _wait(tester, () => find.text('补卡失败，请稍后重试').evaluate().isNotEmpty);
      expect(repo.getByDate(DateTime(2026, 12, 7)), isNull);
      expect(find.widgetWithText(FilledButton, '免费补签'), findsOneWidget);
      repo.fail = false;
      await _tap(tester, find.widgetWithText(FilledButton, '免费补签'));
      await _wait(tester, () => find.text('12月7日免费补签成功').evaluate().isNotEmpty);
      expect(HiveBoxes.checkIns.length, 3);
      expect(repo.calls, 2);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('补卡连点及统计写入期间离开页面不会重复或中断结算', (tester) async {
    final repo = _CheckIns(), stats = _Stats();
    final release = Completer<void>();
    stats.pending = release;
    await _mount(tester, repo: repo, stats: stats);
    try {
      await _tap(tester, _date(7));
      final button = find.widgetWithText(FilledButton, '免费补签');
      await tester.ensureVisible(button);
      await tester.runAsync(() async {
        await tester.tap(button);
        await tester.tap(button);
      });
      await _wait(tester, () => stats.calls == 1);
      expect(repo.calls, 1);
      expect(repo.getByDate(DateTime(2026, 12, 7))!.isCheckedIn, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      release.complete();
      await _wait(tester, () => stats.finished);
      // 连续天数写完之后仍有真实成就写链，等待扫描到末项再关库。
      await _wait(
        tester,
        () =>
            HiveBoxes.achievements.length == AchievementDefinitions.all.length,
      );
      await drainHiveWritesForTesting(tester);
      expect(stats.get().currentStreak, 3);
      expect(HiveBoxes.checkIns.length, 3);
      expect(tester.takeException(), isNull);
    } finally {
      if (!release.isCompleted) release.complete();
      await _dispose(tester);
    }
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      for (final size in [const Size(320, 800), const Size(914, 411)]) {
        testWidgets('日历及补卡详情适配 $subject $brightness $size 两倍字号', (
          tester,
        ) async {
          await _mount(
            tester,
            repo: _CheckIns(),
            stats: _Stats(),
            subject: subject,
            brightness: brightness,
            size: size,
            scale: 2,
          );
          try {
            await capture?.call(
              tester,
              '${subject.name}-${brightness.name}-${size.width.toInt()}-grid',
            );
            await _tap(tester, _date(7));
            final date = find.descendant(
              of: _date(7),
              matching: find.text('7'),
            );
            final bounds = tester.getRect(date),
                cell = tester.getRect(_date(7));
            expect(cell.contains(bounds.topLeft), isTrue);
            expect(cell.contains(bounds.bottomRight), isTrue);
            expect(cell.width, greaterThanOrEqualTo(44));
            expect(cell.height, greaterThanOrEqualTo(44));
            final button = find.widgetWithText(FilledButton, '免费补签');
            if (button.evaluate().isEmpty) {
              await tester.scrollUntilVisible(
                button,
                200,
                scrollable: find.byType(Scrollable).first,
              );
            }
            await tester.ensureVisible(button);
            await tester.pump();
            expect(button.hitTestable(), findsOneWidget);
            expect(tester.getRect(button).right, lessThanOrEqualTo(size.width));
            await tester.scrollUntilVisible(
              find.text('口算 1/1 组'),
              160,
              scrollable: find.byType(Scrollable).first,
            );
            expect(find.text('口算 1/1 组').hitTestable(), findsOneWidget);
            await capture?.call(
              tester,
              '${subject.name}-${brightness.name}-${size.width.toInt()}',
            );
            expect(tester.takeException(), isNull);
          } finally {
            await _dispose(tester);
          }
        });
      }
    }
  }
}
