import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/domain/today_plan.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/providers/today_plan_providers.dart';
import 'package:poemath/features/math/word_problem/word_problem_library_page.dart';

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

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject/$brightness 开始诗词学习后只显示当前四项进度', (tester) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.runAsync(
          () => HiveBoxes.poems.put(
            'poem_core_004',
            Poem(
              id: 'poem_core_004',
              title: '静夜思',
              author: '李白',
              dynasty: '唐',
              content: '床前明月光，疑是地上霜。',
              pinyin: '',
              layer: 'core',
              grade: 1,
              semester: '上',
              isRequired: true,
            ),
          ),
        );
        final router = GoRouter(
          routes: [
            GoRoute(path: '/', builder: (_, __) => const HomePage()),
            GoRoute(
              path: AppRoutes.poemTab,
              builder: (_, __) => const Scaffold(body: Text('诗词学习入口')),
            ),
            GoRoute(
              path: AppRoutes.poemQuiz,
              builder: (_, state) => Scaffold(
                body: Text(
                  '选择题学习页 ${state.pathParameters['id']} '
                  '${state.uri.queryParameters['type']}',
                ),
              ),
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
              }),
              dailyPoemGoalProvider.overrideWithValue(1),
              todayPoemCountProvider.overrideWithValue(0),
              todayPoemModeProgressProvider.overrideWithValue([
                PoemDailyModeProgress(
                  poemId: 'poem_core_004',
                  progressiveRecitationComplete: true,
                  choiceQuizComplete: false,
                  fullDictationComplete: false,
                  readAlongComplete: false,
                  countedToday: false,
                  lastActivityAt: DateTime(2026, 12, 10),
                ),
              ]),
            ],
            child: MaterialApp.router(
              theme: AppTheme.resolve(subject: subject, brightness: brightness),
              routerConfig: router,
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('今日诗词四项进度'), findsNothing);
        final poemGoal = find.ancestor(
          of: find.text('静夜思'),
          matching: find.byType(AppTile),
        );
        expect(poemGoal, findsOneWidget);
        expect(find.text('诗词 0/1 首'), findsNothing);
        expect(find.text('还差 1 首 · 去学诗词'), findsNothing);
        expect(
          find.descendant(of: poemGoal, matching: find.text('1/4 项')),
          findsOneWidget,
        );
        final poemIcon = find.descendant(
          of: poemGoal,
          matching: find.byIcon(Icons.menu_book_outlined),
        );
        final poemArrow = find.descendant(
          of: poemGoal,
          matching: find.byIcon(Icons.chevron_right),
        );
        expect(
          tester.getRect(poemIcon).center.dx,
          lessThan(tester.getRect(find.text('静夜思')).center.dx),
        );
        expect(
          tester.getRect(poemArrow).center.dx,
          greaterThan(tester.getRect(find.text('1/4 项')).center.dx),
        );
        expect(
          find.descendant(of: poemGoal, matching: find.text('渐进背诵')),
          findsOneWidget,
        );
        for (final mode in ['选择题', '全诗听写', '跟读']) {
          expect(
            find.descendant(of: poemGoal, matching: find.text(mode)),
            findsOneWidget,
          );
        }
        final modeRows = [
          '渐进背诵',
          '选择题',
          '全诗听写',
          '跟读',
        ].map((mode) => tester.getRect(find.text(mode)));
        final poemBounds = tester.getRect(poemGoal);
        for (final rect in modeRows) {
          expect(rect.left, greaterThanOrEqualTo(poemBounds.left));
          expect(rect.right, lessThanOrEqualTo(poemBounds.right));
          expect(rect.top, greaterThanOrEqualTo(poemBounds.top));
          expect(rect.bottom, lessThanOrEqualTo(poemBounds.bottom));
        }
        expect(modeRows.last.top, greaterThan(modeRows.first.top));
        expect(
          find.descendant(
            of: poemGoal,
            matching: find.byType(SingleChildScrollView),
          ),
          findsNothing,
        );
        expect(
          tester
              .widget<LinearProgressIndicator>(
                find.descendant(
                  of: poemGoal,
                  matching: find.byType(LinearProgressIndicator),
                ),
              )
              .value,
          0.25,
        );

        await tester.ensureVisible(poemGoal);
        await tester.tap(poemGoal);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('选择题学习页 poem_core_004 choice'), findsOneWidget);
        router.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(HiveBoxes.checkIns, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await drainHiveWritesForTesting(tester);
      });
    }
  }

  testWidgets('已有诗词进度会保留，不要求四项全部完成', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      for (final (id, title) in [('poem-a', 'A诗词'), ('poem-b', 'B诗词')]) {
        await HiveBoxes.poems.put(
          id,
          Poem(
            id: id,
            title: title,
            author: '作者',
            dynasty: '朝代',
            content: '诗句',
            pinyin: '',
            layer: 'core',
            grade: 1,
            semester: '上',
            isRequired: true,
          ),
        );
      }
    });

    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => const HomePage()),
        GoRoute(
          path: AppRoutes.poemTab,
          builder: (_, __) => const Scaffold(body: Text('诗词学习入口')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staticDayKeyOverride(),
          dailyGoalTypesProvider.overrideWithValue({DailyGoalActivity.poem}),
          dailyPoemGoalProvider.overrideWithValue(1),
          todayPoemCountProvider.overrideWithValue(0),
          isCheckedInProvider.overrideWithValue(false),
          dailyRecommendedPoemProvider.overrideWithValue(null),
          todayPoemModeProgressProvider.overrideWithValue([
            PoemDailyModeProgress(
              poemId: 'poem-b',
              progressiveRecitationComplete: true,
              choiceQuizComplete: false,
              fullDictationComplete: false,
              readAlongComplete: false,
              countedToday: false,
              lastActivityAt: DateTime(2026, 12, 17, 12, 5),
            ),
            PoemDailyModeProgress(
              poemId: 'poem-a',
              progressiveRecitationComplete: true,
              choiceQuizComplete: false,
              fullDictationComplete: true,
              readAlongComplete: false,
              countedToday: false,
              lastActivityAt: DateTime(2026, 12, 17, 12),
            ),
          ]),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    final poemGoal = find.ancestor(
      of: find.text('A诗词'),
      matching: find.byType(AppTile),
    );
    expect(poemGoal, findsOneWidget);
    expect(
      find.descendant(of: poemGoal, matching: find.text('2/4 项')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: poemGoal, matching: find.text('B诗词')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('还没开始诗词学习时保留原目标数量和差额', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, __) => const HomePage())],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staticDayKeyOverride(),
          dailyGoalTypesProvider.overrideWithValue({DailyGoalActivity.poem}),
          dailyPoemGoalProvider.overrideWithValue(1),
          todayPoemCountProvider.overrideWithValue(0),
          todayPoemModeProgressProvider.overrideWithValue(
            const <PoemDailyModeProgress>[],
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('诗词 0/1 首'), findsOneWidget);
    expect(find.text('还差 1 首 · 去学诗词'), findsOneWidget);
    expect(find.text('渐进背诵'), findsNothing);
    expect(find.text('今日诗词四项进度'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  for (final scenario in [
    (
      mode: '渐进背诵',
      count: 0,
      progressive: false,
      choice: false,
      dictation: false,
      readAlong: false,
      route: AppRoutes.poemRecite,
    ),
    (
      mode: '全诗听写',
      count: 2,
      progressive: true,
      choice: true,
      dictation: false,
      readAlong: false,
      route: AppRoutes.poemDictation,
    ),
    (
      mode: '跟读',
      count: 3,
      progressive: true,
      choice: true,
      dictation: true,
      readAlong: false,
      route: AppRoutes.poemReadAlong,
    ),
  ]) {
    testWidgets('顶部诗词目标可直接继续${scenario.mode}', (tester) async {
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
            path: AppRoutes.poemRecite,
            builder: (_, state) =>
                Scaffold(body: Text('渐进背诵页 ${state.pathParameters['id']}')),
          ),
          GoRoute(
            path: AppRoutes.poemDictation,
            builder: (_, state) =>
                Scaffold(body: Text('全诗听写页 ${state.pathParameters['id']}')),
          ),
          GoRoute(
            path: AppRoutes.poemReadAlong,
            builder: (_, state) =>
                Scaffold(body: Text('跟读页 ${state.pathParameters['id']}')),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staticDayKeyOverride(),
            dailyGoalTypesProvider.overrideWithValue({DailyGoalActivity.poem}),
            dailyPoemGoalProvider.overrideWithValue(1),
            todayPoemCountProvider.overrideWithValue(0),
            todayPoemModeProgressProvider.overrideWithValue([
              PoemDailyModeProgress(
                poemId: 'poem_core_004',
                progressiveRecitationComplete: scenario.progressive,
                choiceQuizComplete: scenario.choice,
                fullDictationComplete: scenario.dictation,
                readAlongComplete: scenario.readAlong,
                countedToday: false,
                lastActivityAt: DateTime(2026, 12, 10),
              ),
            ]),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      final action = find.widgetWithText(
        FilledButton,
        '去学诗词 ${scenario.count}/4',
      );
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('${scenario.mode}页 poem_core_004'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
  }

  testWidgets('四项齐全但在五日间隔中时显示不计入说明', (tester) async {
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
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staticDayKeyOverride(),
          dailyGoalTypesProvider.overrideWithValue({DailyGoalActivity.poem}),
          dailyPoemGoalProvider.overrideWithValue(1),
          todayPoemCountProvider.overrideWithValue(0),
          todayPoemModeProgressProvider.overrideWithValue([
            PoemDailyModeProgress(
              poemId: 'missing-poem',
              progressiveRecitationComplete: true,
              choiceQuizComplete: true,
              fullDictationComplete: true,
              readAlongComplete: true,
              countedToday: false,
              lastActivityAt: DateTime(2026, 12, 10),
            ),
          ]),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('四项已完成，仍在五日间隔内，今日不计入目标'), findsOneWidget);
    expect(find.text('诗词 0/1 首'), findsNothing);
    expect(find.text('还差 1 首 · 去学诗词'), findsNothing);
    expect(find.text('missing-poem'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('组数达标但口算和竖式都未达标时，打卡仍引导重练', (tester) async {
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
    expect(find.textContaining('口算或竖式需达到 87%'), findsOneWidget);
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
            path: AppRoutes.poemQuiz,
            builder: (_, state) => Scaffold(
              body: Text(
                '选择题学习页 ${state.pathParameters['id']} '
                '${state.uri.queryParameters['type']}',
              ),
            ),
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
            todayPoemModeProgressProvider.overrideWithValue(
              poem
                  ? [
                      PoemDailyModeProgress(
                        poemId: 'poem_core_004',
                        progressiveRecitationComplete: true,
                        choiceQuizComplete: false,
                        fullDictationComplete: false,
                        readAlongComplete: false,
                        countedToday: false,
                        lastActivityAt: DateTime(2026, 11, 4),
                      ),
                    ]
                  : const [],
            ),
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
      expect(find.text('诗词 1/2 首'), poem ? findsNothing : findsOneWidget);
      expect(find.text('还差 1 首 · 去学诗词'), poem ? findsNothing : findsOneWidget);
      expect(find.text('还差 1 组 · 去练口算'), findsOneWidget);
      expect(find.text('今日学习目标 · 完成后可打卡'), findsOneWidget);
      expect(find.text('今日练习清单提供额外复习建议，不影响打卡目标。'), findsNothing);
      final target = find.text(poem ? '还差 1 首 · 去学诗词' : '还差 1 组 · 去练口算');
      if (poem) {
        await tester.tap(find.text('去学诗词 1/4'));
        await tester.pumpAndSettle();
        expect(find.text('选择题学习页 poem_core_004 choice'), findsOneWidget);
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
      activity: DailyGoalActivity.wordProblem,
      title: '应用题 0/1 次',
      action: '去做应用题',
      section: 'wordProblem',
    ),
    (
      activity: DailyGoalActivity.pictureStoryExpression,
      title: '看图表达 0/1 次',
      action: '去看图表达',
      section: 'expression',
    ),
  ]) {
    testWidgets('${scenario.activity.label}目标进入对应练习入口', (tester) async {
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
          GoRoute(
            path: AppRoutes.wordProblemLibrary,
            builder: (_, __) => const WordProblemLibraryPage(),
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
      if (scenario.section == 'wordProblem') {
        expect(find.text('应用题题库'), findsOneWidget);
        expect(find.byType(BackButton), findsOneWidget);
        await tester.tap(find.byType(BackButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(scenario.title), findsOneWidget);
      } else {
        expect(find.text('语文分区 expression'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
  }
}
