import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/today_plan.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/home_check_in_header.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/providers/today_plan_providers.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

class _CheckIns extends CheckInRepository {
  _CheckIns({required super.clock});

  int calls = 0;
  bool fail = false;
  void Function()? beforeWrite;

  @override
  Future<CheckIn> checkInToday({String? expectedDate}) async {
    calls++;
    if (fail) throw HiveError('打卡写入失败');
    beforeWrite?.call();
    return super.checkInToday(expectedDate: expectedDate);
  }
}

class _Stats extends UserStatsRepository {
  bool fail = false;
  int calls = 0;
  Completer<void>? pending;
  bool finished = false;

  @override
  Future<void> updateStreak(int currentStreak) async {
    calls++;
    await pending?.future;
    if (fail) throw HiveError('统计写入失败');
    await super.updateStreak(currentStreak);
    finished = true;
  }
}

Future<void> _waitUntil(WidgetTester tester, bool Function() complete) async {
  final stopwatch = Stopwatch()..start();
  while (!complete() && stopwatch.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(complete(), isTrue, reason: '等待实际操作完成');
}

Future<void> _waitFor(WidgetTester tester, String text) =>
    _waitUntil(tester, () => find.text(text).evaluate().length == 1);

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  required DateTime exerciseDay,
  required String dayKey,
  required CheckInRepository checkIns,
  required UserStatsRepository stats,
}) async {
  tester.view.physicalSize = const Size(411, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.runAsync(() async {
    final settings = SettingsRepository();
    await settings.setDailyGoalTypes({DailyGoalActivity.math});
    await settings.setDailyMathGroupGoal(1);
    await settings.setSoundEnabled(false);
    await settings.setHapticEnabled(false);
    await MathSessionRepository().save(
      MathSession(
        id: 'completed-math',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 20,
        correctCount: 20,
        startedAt: exerciseDay,
        finishedAt: exerciseDay,
      ),
    );
  });
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, __) => const HomePage()),
      GoRoute(
        path: AppRoutes.mathTab,
        builder: (_, __) => const Scaffold(body: Text('数学学习入口')),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        staticDayKeyOverride(dayKey),
        checkInRepoProvider.overrideWithValue(checkIns),
        userStatsRepoProvider.overrideWithValue(stats),
        todayPlanProvider.overrideWith(
          (ref) async => TodayPlan(
            dateKey: dayKey,
            profileId: 'default',
            grade: 1,
            semester: '上',
            tasks: const [],
          ),
        ),
      ],
      child: MaterialApp.router(
        builder: appFeedbackTestBuilder,
        routerConfig: router,
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
  await drainHiveWritesForTesting(tester);
  return ProviderScope.containerOf(tester.element(find.byType(HomePage)));
}

Future<void> _tap(WidgetTester tester, String label) =>
    tester.runAsync(() => tester.tap(find.widgetWithText(FilledButton, label)));

Future<void> _dispose(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 2));
  await tester.pumpWidget(const SizedBox.shrink());
  await drainHiveWritesForTesting(tester);
}

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  final today = DateTime(2026, 12, 8, 12);
  final yesterday = DateTime(2026, 12, 7, 23, 50);

  testWidgets('首页仅显示日历图标并位于连续打卡数字前', (tester) async {
    final repo = _CheckIns(clock: () => today);
    await _mount(
      tester,
      exerciseDay: today,
      dayKey: '2026-12-08',
      checkIns: repo,
      stats: _Stats(),
    );
    try {
      final header = find.byType(HomeCheckInHeader);
      final calendarButton = find.descendant(
        of: header,
        matching: find.byKey(const ValueKey('home-check-in-calendar')),
      );
      final streakValue = find.descendant(
        of: header,
        matching: find.byKey(const ValueKey('home-check-in-streak-value')),
      );
      final calendarGlyph = find.descendant(
        of: calendarButton,
        matching: find.byIcon(Icons.calendar_month_outlined),
      );
      final heading = find.descendant(of: header, matching: find.text('今日待打卡'));
      expect(calendarButton, findsOneWidget);
      expect(streakValue, findsOneWidget);
      expect(calendarGlyph, findsOneWidget);
      expect(heading, findsOneWidget);
      expect(find.text('打卡日历'), findsNothing);
      final iconButton = tester.widget<IconButton>(calendarButton);
      expect(iconButton.tooltip, '打卡日历');
      expect(iconButton.onPressed, isNotNull);
      expect(
        tester.getRect(calendarButton).right,
        lessThanOrEqualTo(tester.getRect(streakValue).left),
      );
      expect(
        tester.getRect(calendarGlyph).left,
        closeTo(tester.getRect(heading).left, 1),
      );
      expect(tester.getSize(calendarButton), const Size(44, 44));
      expect(
        tester.getRect(streakValue).left - tester.getRect(calendarGlyph).right,
        closeTo(SpacingTokens.sm, 0.1),
      );
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('统计写入失败仍显示已打卡和真实连续天数，不使用旧统计检查成就', (tester) async {
    final repo = _CheckIns(clock: () => today);
    final stats = _Stats()..fail = true;
    final container = await _mount(
      tester,
      exerciseDay: today,
      dayKey: '2026-12-08',
      checkIns: repo,
      stats: stats,
    );
    expect(container.read(todayCheckInProvider), isNull);
    expect(container.read(isCheckedInProvider), isFalse);
    expect(container.read(streakProvider), 0);
    try {
      await _tap(tester, '打卡');
      await _waitFor(tester, '打卡成功！');
      expect(repo.calls, 1);
      expect(stats.calls, 1);
      expect(repo.getToday()!.isCheckedIn, isTrue);
      expect(container.read(todayCheckInProvider)!.isCheckedIn, isTrue);
      expect(container.read(isCheckedInProvider), isTrue);
      expect(container.read(streakProvider), 1);
      expect(find.text('今日已打卡 ✓'), findsOneWidget);
      expect(find.text('连续打卡 1 天！继续保持！'), findsOneWidget);
      expect(find.textContaining('打卡失败'), findsNothing);
      expect(find.widgetWithText(FilledButton, '打卡'), findsNothing);
      expect(HiveBoxes.userStats.values, isEmpty);
      expect(HiveBoxes.achievements.values, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('跨午夜点击重新读取今天目标，昨日完成不能给今天打卡', (tester) async {
    final repo = _CheckIns(clock: () => today);
    final stats = _Stats();
    final container = await _mount(
      tester,
      exerciseDay: yesterday,
      dayKey: '2026-12-07',
      checkIns: repo,
      stats: stats,
    );
    try {
      expect(container.read(todayMathPracticeGroupsProvider), 1);
      await _tap(tester, '打卡');
      await _waitFor(tester, '数学学习入口');
      expect(container.read(dayKeyProvider), '2026-12-08');
      expect(container.read(todayMathPracticeGroupsProvider), 0);
      expect(container.read(todayMathCheckInAccuracyMetProvider), isFalse);
      expect(repo.calls, 0);
      expect(stats.calls, 0);
      expect(HiveBoxes.checkIns.values, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('跨午夜今天已达标时，不沿用昨日未完成的按钮跳转', (tester) async {
    final repo = _CheckIns(clock: () => today);
    final stats = _Stats();
    final container = await _mount(
      tester,
      exerciseDay: today,
      dayKey: '2026-12-07',
      checkIns: repo,
      stats: stats,
    );
    try {
      expect(container.read(todayMathPracticeGroupsProvider), 0);
      await _tap(tester, '去练口算');
      await _waitFor(tester, '打卡成功！');
      expect(container.read(dayKeyProvider), '2026-12-08');
      expect(repo.getToday()!.date, '2026-12-08');
      expect(repo.getToday()!.isCheckedIn, isTrue);
      expect(repo.getByDate(yesterday), isNull);
      expect(stats.get().currentStreak, 1);
      expect(stats.get().longestStreak, 1);
      expect(find.text('今日已打卡 ✓'), findsOneWidget);
      expect(find.text('数学学习入口'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('资格判断与提交之间再次跨日时刷新目标，不误报存储失败', (tester) async {
    var now = yesterday;
    final repo = _CheckIns(clock: () => now)..beforeWrite = () => now = today;
    final stats = _Stats();
    final container = await _mount(
      tester,
      exerciseDay: yesterday,
      dayKey: '2026-12-07',
      checkIns: repo,
      stats: stats,
    );
    try {
      await _tap(tester, '打卡');
      await _waitFor(tester, '日期已更新，请重新确认今天的学习目标');
      expect(container.read(dayKeyProvider), '2026-12-08');
      expect(find.text('口算 0/1 组'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '去练口算'), findsOneWidget);
      expect(HiveBoxes.checkIns.values, isEmpty);
      expect(stats.calls, 0);
      expect(find.textContaining('打卡失败'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('打卡本身写入失败仍提示失败，重试只保存一份记录', (tester) async {
    final repo = _CheckIns(clock: () => today)..fail = true;
    final stats = _Stats();
    final container = await _mount(
      tester,
      exerciseDay: today,
      dayKey: '2026-12-08',
      checkIns: repo,
      stats: stats,
    );
    try {
      await _tap(tester, '打卡');
      await _waitFor(tester, '打卡失败，请检查设备存储空间后重试');
      expect(repo.getToday(), isNull);
      expect(container.read(isCheckedInProvider), isFalse);
      expect(find.text('今日待打卡'), findsOneWidget);
      expect(stats.calls, 0);
      repo.fail = false;
      await tester.pump(const Duration(seconds: 5));
      await _tap(tester, '打卡');
      await _waitFor(tester, '打卡成功！');
      expect(repo.calls, 2);
      expect(HiveBoxes.checkIns.values.single.isCheckedIn, isTrue);
      expect(stats.calls, 1);
      expect(stats.get().currentStreak, 1);
      expect(container.read(isCheckedInProvider), isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      await _dispose(tester);
    }
  });

  testWidgets('统计仍在写入时首页已同步，连点及离开页面不重复或中断结算', (tester) async {
    final repo = _CheckIns(clock: () => today);
    final release = Completer<void>();
    final stats = _Stats()..pending = release;
    final container = await _mount(
      tester,
      exerciseDay: today,
      dayKey: '2026-12-08',
      checkIns: repo,
      stats: stats,
    );
    try {
      // 同一帧连点，第二次调用必须被同步的提交标记拦住。
      await _tap(tester, '打卡');
      await _tap(tester, '打卡');
      await _waitUntil(tester, () => stats.calls == 1);
      await tester.pump();
      expect(repo.calls, 1);
      expect(container.read(isCheckedInProvider), isTrue);
      expect(container.read(streakProvider), 1);
      expect(find.text('今日已打卡 ✓'), findsOneWidget);
      expect(stats.finished, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      release.complete();
      await _waitUntil(tester, () => stats.finished);
      expect(stats.get().currentStreak, 1);
      expect(HiveBoxes.checkIns.values.single.isCheckedIn, isTrue);
      expect(tester.takeException(), isNull);
    } finally {
      if (!release.isCompleted) release.complete();
      await _dispose(tester);
    }
  });
}
