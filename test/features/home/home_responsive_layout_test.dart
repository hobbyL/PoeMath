import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/today_plan.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/home_check_in_header.dart';
import 'package:poemath/features/home/home_section.dart';
import 'package:poemath/features/home/practice_resume_section.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/providers/today_plan_providers.dart';
import 'package:poemath/features/home/textbook_resume_section.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/textbook_fixture.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  testWidgets('首页三组卡片随宽度切换列数，续读与草稿共同排列且空内容不占位', (tester) async {
    final book = textbookFixture();
    final drafts = [
      for (final kind in ['math', 'word'])
        <String, dynamic>{
          'kind': kind,
          'sessionId': 'resume-$kind',
          'records': [<String, dynamic>{}],
          'problems': List.filled(10, <String, dynamic>{}),
        },
    ];
    final draftState = StateProvider((ref) => drafts);
    final goalTypes = StateProvider((ref) => DailyGoalActivity.defaults);
    final readingState = StateProvider<({Textbook book, int page})?>(
      (ref) => (book: book, page: 2),
    );
    final container = ProviderContainer(
      overrides: [
        staticDayKeyOverride(),
        isCheckedInProvider.overrideWithValue(true),
        dailyGoalTypesProvider.overrideWith((ref) => ref.watch(goalTypes)),
        dailyPoemGoalProvider.overrideWithValue(2),
        dailyMathGroupGoalProvider.overrideWithValue(2),
        todayPoemCountProvider.overrideWithValue(0),
        todayMathPracticeGroupsProvider.overrideWithValue(0),
        practiceDraftsProvider.overrideWith(
          (ref) => Stream.value(ref.watch(draftState)),
        ),
        recentTextbookProvider.overrideWith((ref) => ref.watch(readingState)),
        textbookPathProvider(book.pdfSha256)
            .overrideWith((ref) async => '/book.pdf'),
        todayPlanProvider.overrideWith(
          (ref) async => const TodayPlan(
            dateKey: '2026-11-08',
            profileId: 'default',
            grade: 3,
            semester: '上',
            tasks: [
              TodayPlanTask(
                kind: TodayTaskKind.newPoem,
                targetId: 'a',
                title: '静夜思',
                baseline: 0,
                completed: true,
              ),
              TodayPlanTask(
                kind: TodayTaskKind.review,
                targetId: 'b',
                title: '登鹳雀楼',
                baseline: 0,
                completed: true,
              ),
              TodayPlanTask(
                kind: TodayTaskKind.mistake,
                targetId: 'c',
                title: '口算错题',
                baseline: 0,
                completed: true,
              ),
              TodayPlanTask(
                kind: TodayTaskKind.newPoem,
                targetId: 'd',
                title: '第三项任务',
                baseline: 0,
                completed: true,
              ),
              TodayPlanTask(
                kind: TodayTaskKind.review,
                targetId: 'e',
                title: '第四项任务',
                baseline: 0,
                completed: true,
              ),
            ],
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Future<void> pumpHome(double contentWidth, double scale) async {
      tester.view.physicalSize = Size(
        contentWidth + SpacingTokens.lg * 2,
        1000,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: AppTheme.resolve(
              subject: AppSubject.poem,
              brightness: Brightness.light,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: PageAnimationScope(enabled: false, child: child!),
            ),
            home: const HomePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Rect cardRect(String title) => tester.getRect(
      find.ancestor(of: find.text(title), matching: find.byType(AppTile)),
    );

    void checkGoalGrid(List<String> titles, double width, double scale) {
      final cards = titles.map(cardRect).toList();
      final wideWidth = 1088 * (cards.length + 1) / 5;
      if (width >= wideWidth * scale) {
        final unitWidth = width / (cards.length + 1);
        expect(cards.first.width, closeTo(unitWidth * 2, .01));
        for (final card in cards.skip(1)) {
          expect(card.width, closeTo(unitWidth, .01));
          expect(card.top, closeTo(cards.first.top, .01));
          expect(card.bottom, closeTo(cards.first.bottom, .01));
        }
      } else if (width >= 672 * scale) {
        expect(cards.first.width, closeTo(width, .01));
        expect(cards[1].top, closeTo(cards.first.bottom, .01));
        for (final card in cards.skip(1)) {
          expect(card.width, closeTo(width / (cards.length - 1), .01));
          expect(card.top, closeTo(cards[1].top, .01));
          expect(card.bottom, closeTo(cards[1].bottom, .01));
        }
      } else {
        for (var index = 0; index < cards.length; index++) {
          expect(cards[index].width, closeTo(width, .01));
          if (index > 0) {
            expect(cards[index].top, closeTo(cards[index - 1].bottom, .01));
          }
        }
      }
      for (var index = 0; index < cards.length; index++) {
        for (var previous = 0; previous < index; previous++) {
          expect(cards[index].overlaps(cards[previous]), isFalse);
        }
      }
    }

    void checkGrid(
      List<String> titles,
      double width,
      int maxColumns, {
      double gap = SpacingTokens.sm,
    }) {
      final columns = math.min(maxColumns, titles.length);
      final cardWidth = (width - gap * (columns - 1)) / columns;
      final cards = titles.map(cardRect).toList();
      final referenceTile = find.ancestor(
        of: find.text('诗词 0/2 首'),
        matching: find.byType(AppTile),
      );
      final referenceArrow = find.descendant(
        of: referenceTile,
        matching: find.byIcon(Icons.chevron_right),
      );
      final arrowInset =
          tester.getRect(referenceTile).right -
          tester.getCenter(referenceArrow).dx;
      for (var i = 0; i < cards.length; i++) {
        final tile = find.ancestor(
          of: find.text(titles[i]),
          matching: find.byType(AppTile),
        );
        final leading = find.descendant(
          of: tile,
          matching: find.byIcon(tester.widget<AppTile>(tile).icon!),
        );
        expect(
          tester.getCenter(leading).dy,
          closeTo(cards[i].center.dy, .01),
          reason: '${titles[i]} 的左侧图标应在整行内垂直居中',
        );
        final arrow = find.descendant(
          of: tile,
          matching: find.byIcon(Icons.chevron_right),
        );
        if (arrow.evaluate().isNotEmpty) {
          expect(
            cards[i].right - tester.getCenter(arrow).dx,
            closeTo(arrowInset, .01),
            reason: '${titles[i]} 的箭头应与目标、续练、续读使用同一个右边距',
          );
          expect(tester.getCenter(arrow).dy, closeTo(cards[i].center.dy, .01));
        }
        expect(cards[i].width, closeTo(cardWidth, .01));
        if (i < columns) {
          expect(cards[i].top, closeTo(cards.first.top, .01));
          expect(
            cards[i].left,
            closeTo(SpacingTokens.lg + i * (cardWidth + gap), .01),
          );
        }
        if (columns == 1 && i > 0) {
          expect(cards[i].top - cards[i - 1].bottom, closeTo(gap, .01));
        }
        for (var j = 0; j < i; j++) {
          expect(cards[i].overlaps(cards[j]), isFalse);
        }
      }
    }

    final readingTitle = '继续读《${book.title}》';
    const goals = ['诗词 0/2 首', '口算 0/2 组'];
    const tasks = [
      '新学 · 静夜思',
      '复习 · 登鹳雀楼',
      '错题回练 · 口算错题',
      '新学 · 第三项任务',
      '复习 · 第四项任务',
    ];
    for (final (width, columns, scale) in [
      (320.0, 1, 1.0),
      (599.0, 1, 1.0),
      (600.0, 2, 1.0),
      (899.0, 2, 1.0),
      (900.0, 3, 1.0),
      (900.0, 3, 2.0),
      (1200.0, 4, 1.0),
      (1500.0, 5, 1.0),
    ]) {
      await pumpHome(width, scale);
      if (width == 320) await drainHiveWritesForTesting(tester);
      checkGoalGrid(goals, width, scale);
      checkGrid(['继续上次口算', '继续上次应用题', readingTitle], width, columns, gap: 0);
      checkGrid(tasks, width, columns, gap: 0);
      expect(tester.takeException(), isNull);
    }

    // 四项目标使用独立布局，继续练习和清单仍按原有栅格排列。
    container.read(goalTypes.notifier).state = DailyGoalActivity.values.toSet();
    const allGoals = [...goals, '应用题 0/1 次', '看图表达 0/1 次'];
    for (final (width, scale) in [
      (320.0, 2.0),
      (600.0, 1.0),
      (900.0, 1.0),
      (900.0, 2.0),
      (1200.0, 1.0),
    ]) {
      await pumpHome(width, scale);
      checkGoalGrid(allGoals, width, scale);
      expect(tester.takeException(), isNull);
    }
    container.read(goalTypes.notifier).state = DailyGoalActivity.defaults;

    await pumpHome(900, 1);
    container.read(draftState.notifier).state = [drafts.first];
    await tester.pumpAndSettle();
    checkGrid(['继续上次口算', readingTitle], 900, 3, gap: 0);

    container.read(readingState.notifier).state = null;
    await tester.pumpAndSettle();
    checkGrid(['继续上次口算'], 900, 3);
    expect(find.text(readingTitle), findsNothing);

    container.read(readingState.notifier).state = (book: book, page: 2);
    container.read(draftState.notifier).state = [];
    await tester.pumpAndSettle();
    checkGrid([readingTitle], 900, 3);
    expect(find.text('继续练习'), findsOneWidget);

    container.read(readingState.notifier).state = null;
    await tester.pumpAndSettle();
    expect(find.text('继续练习'), findsNothing);
    final checkInHeader = find.byType(HomeCheckInHeader);
    final calendarEntry = find.descendant(
      of: checkInHeader,
      matching: find.byKey(const ValueKey('home-check-in-calendar')),
    );
    final streakValue = find.descendant(
      of: checkInHeader,
      matching: find.byKey(const ValueKey('home-check-in-streak-value')),
    );
    expect(calendarEntry, findsOneWidget);
    expect(streakValue, findsOneWidget);
    expect(find.text('打卡日历'), findsNothing);
    expect(
      tester.getRect(calendarEntry).right,
      lessThanOrEqualTo(tester.getRect(streakValue).left),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('童趣首页目标在更宽屏幕扩展列数但保留海报目标宽度', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const titles = ['目标一', '目标二', '目标三', '目标四', '目标五', '目标六'];
    final theme = AppTheme.resolve(
      subject: AppSubject.candy,
      brightness: Brightness.light,
    );

    for (final (width, columns) in [(900.0, 3), (1200.0, 4), (1500.0, 5)]) {
      tester.view.physicalSize = Size(width, 800);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: HomeEntryGroup(
                  preferredTileWidth: 144,
                  children: [
                    for (final title in titles)
                      AppTile(
                        icon: Icons.school_outlined,
                        iconColor: theme.colorScheme.primary,
                        title: title,
                        subtitle: '今日学习目标',
                        onTap: () {},
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final cards = [
        for (final title in titles)
          tester.getRect(
            find.ancestor(of: find.text(title), matching: find.byType(AppTile)),
          ),
      ];
      final gap = SpacingTokens.sm;
      final expectedWidth = (width - gap * (columns - 1)) / columns;
      for (var index = 0; index < columns; index++) {
        expect(cards[index].width, closeTo(expectedWidth, .01));
        expect(cards[index].top, closeTo(cards.first.top, .01));
      }
      expect(cards[columns].top, greaterThan(cards.first.top));
      expect(tester.takeException(), isNull);
    }
  });
}
