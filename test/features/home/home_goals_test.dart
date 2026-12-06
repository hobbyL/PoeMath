import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/today_plan.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/providers/today_plan_providers.dart';

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  for (final subject in AppSubject.values) {
    testWidgets('$subject 已完成目标保留箭头并可继续学习', (tester) async {
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, __) => const HomePage()),
          GoRoute(
            path: AppRoutes.poemTab,
            builder: (_, __) => const Scaffold(body: Text('诗词学习入口')),
          ),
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
            staticDayKeyOverride(),
            dailyGoalTypesProvider.overrideWithValue({
              DailyGoalActivity.poem,
              DailyGoalActivity.math,
            }),
            dailyPoemGoalProvider.overrideWithValue(1),
            dailyMathGroupGoalProvider.overrideWithValue(2),
            todayPoemCountProvider.overrideWithValue(1),
            todayMathPracticeGroupsProvider.overrideWithValue(3),
            todayMathCheckInAccuracyMetProvider.overrideWithValue(true),
          ],
          child: MaterialApp.router(
            theme: AppTheme.resolve(
              subject: subject,
              brightness: Brightness.light,
            ),
            routerConfig: router,
          ),
        ),
      );
      for (final (title, destination) in [
        ('诗词 1/1 首', '诗词学习入口'),
        ('口算 3/2 组', '数学学习入口'),
      ]) {
        router.go('/');
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await drainHiveWritesForTesting(tester);
        final card = find.ancestor(
          of: find.text(title),
          matching: find.byType(AppTile),
        );
        expect(
          find.descendant(of: card, matching: find.text('目标已完成')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card, matching: find.byIcon(Icons.chevron_right)),
          findsOneWidget,
        );
        await tester.ensureVisible(card);
        await tester.tap(card);
        await tester.pumpAndSettle();
        expect(find.text(destination), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
  }

  testWidgets('组数达标但普通练习和挑战都未达标时，打卡仍引导重练', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
          staticDayKeyOverride(),
          dailyGoalTypesProvider.overrideWithValue({DailyGoalActivity.math}),
          dailyMathGroupGoalProvider.overrideWithValue(2),
          todayMathPracticeGroupsProvider.overrideWithValue(2),
          todayMathCheckInAccuracyMetProvider.overrideWithValue(false),
          mathCheckInAccuracyPercentProvider.overrideWithValue(87),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('口算 2/2 组'), findsOneWidget);
    expect(find.textContaining('普通口算或挑战需达到 87%'), findsOneWidget);
    await tester.ensureVisible(find.widgetWithText(FilledButton, '去练口算'));
    await tester.tap(find.widgetWithText(FilledButton, '去练口算'));
    await tester.pumpAndSettle();

    expect(find.text('数学学习入口'), findsOneWidget);
    expect(HiveBoxes.checkIns.values, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  for (final poem in [true, false]) {
    testWidgets('已完成练习清单仍显示真实打卡差额，进入${poem ? '诗词' : '口算'}', (tester) async {
      tester.view.physicalSize = const Size(320, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, __) => const HomePage()),
          GoRoute(
            path: AppRoutes.poemTab,
            builder: (_, __) => const Scaffold(body: Text('诗词学习入口')),
          ),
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
            staticDayKeyOverride(),
            dailyPoemGoalProvider.overrideWithValue(2),
            dailyMathGroupGoalProvider.overrideWithValue(2),
            todayPoemCountProvider.overrideWithValue(1),
            todayMathPracticeGroupsProvider.overrideWithValue(1),
            todayPlanProvider.overrideWith(
              (ref) async => const TodayPlan(
                dateKey: '2026-11-04',
                profileId: 'default',
                grade: 1,
                semester: '上',
                tasks: [
                  TodayPlanTask(
                    kind: TodayTaskKind.newPoem,
                    targetId: 'old',
                    title: '已完成内容',
                    baseline: 0,
                    completed: true,
                  ),
                ],
              ),
            ),
          ],
          child: MaterialApp.router(
            routerConfig: router,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.5)),
              child: child!,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('今日练习清单 1/1'), findsOneWidget);
      expect(find.text('还差 1 首 · 去学诗词'), findsOneWidget);
      expect(find.text('还差 1 组 · 去练口算'), findsOneWidget);
      expect(find.text('今日学习目标 · 完成后可打卡'), findsOneWidget);
      final target = find.text(poem ? '还差 1 首 · 去学诗词' : '还差 1 组 · 去练口算');
      if (poem) {
        await tester.tap(find.text('去学诗词'));
        await tester.pumpAndSettle();
        expect(find.text('诗词学习入口'), findsOneWidget);
      } else {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
        expect(find.text('数学学习入口'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
  }

  for (final scenario in [
    (
      activity: DailyGoalActivity.textbookWriting,
      title: '写一写 0/1 次',
      action: '去写一写',
      section: 'textbook',
    ),
    (
      activity: DailyGoalActivity.pictureStoryExpression,
      title: '看图表达 0/1 次',
      action: '去看图表达',
      section: 'expression',
    ),
  ]) {
    testWidgets('${scenario.activity.label}目标进入对应语文分区', (tester) async {
      tester.view.physicalSize = const Size(390, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, __) => const HomePage()),
          GoRoute(
            path: AppRoutes.chineseTab,
            builder: (_, state) => Scaffold(
              body: Text('语文分区 ${state.uri.queryParameters['section']}'),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staticDayKeyOverride(),
            dailyGoalTypesProvider.overrideWithValue({scenario.activity}),
            todayLearningActivityCountsProvider.overrideWithValue(
              const TodayLearningActivityCounts(),
            ),
            todayPlanProvider.overrideWith(
              (ref) async => const TodayPlan(
                dateKey: '2026-11-04',
                profileId: 'default',
                grade: 1,
                semester: '上',
                tasks: [],
              ),
            ),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(scenario.title), findsOneWidget);
      await tester.ensureVisible(find.text(scenario.action));
      await tester.tap(find.text(scenario.action));
      await tester.pumpAndSettle();
      expect(find.text('语文分区 ${scenario.section}'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
  }
}
