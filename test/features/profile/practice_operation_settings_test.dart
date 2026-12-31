import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/app_scaffold.dart';
import 'package:poemath/core/widgets/page_animation_scope.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/features/math/math_practice_page.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/widgets/math_text.dart';
import 'package:poemath/features/profile/math_practice_settings_page.dart';
import 'package:poemath/features/profile/practice_settings_page.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  testWidgets('每日目标页只保留四类目标，应用题目标可调且口算设置独立', (tester) async {
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const app = ProviderScope(
      child: MaterialApp(
        home: PageAnimationScope(enabled: false, child: PracticeSettingsPage()),
      ),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    for (final label in ['诗词', '口算', '应用题', '看图表达']) {
      expect(find.widgetWithText(FilterChip, label), findsOneWidget);
    }
    for (final label in ['认一认', '写一写', '英语']) {
      expect(find.text(label), findsNothing);
    }
    expect(find.text('这里只显示已选练习项的目标量；勾选其他类型即可设置对应目标。'), findsNothing);
    expect(find.text('每组题数'), findsNothing);
    expect(find.byTooltip('口算设置'), findsOneWidget);
    final reviewTile = find.byKey(
      const ValueKey('picture-story-ai-review-setting'),
    );
    expect(reviewTile, findsOneWidget);
    final dailyPracticeCard = find.byKey(
      const ValueKey('daily-practice-goals'),
    );
    expect(
      find.descendant(of: dailyPracticeCard, matching: reviewTile),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Switch>(
            find.descendant(of: reviewTile, matching: find.byType(Switch)),
          )
          .value,
      isFalse,
    );
    await tester.tap(
      find.descendant(of: reviewTile, matching: find.byType(Switch)),
    );
    await tester.pump();
    expect(
      tester
          .widget<Switch>(
            find.descendant(of: reviewTile, matching: find.byType(Switch)),
          )
          .value,
      isTrue,
    );
    final pageScaffold = tester.widget<AppScaffold>(find.byType(AppScaffold));
    final saveButton = find.widgetWithText(FilledButton, '保存');
    expect(
      find.descendant(
        of: find.byWidget(pageScaffold.bottomNavigationBar!),
        matching: saveButton,
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '应用题'))
          .selected,
      isFalse,
    );
    expect(find.byKey(const ValueKey('daily-word-problem-goal')), findsNothing);
    expect(
      find.byKey(const ValueKey('daily-picture-story-goal')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('daily-poem-goal')), findsOneWidget);
    expect(find.byKey(const ValueKey('daily-math-group-goal')), findsOneWidget);

    await tester.tap(find.byTooltip('口算设置'));
    await tester.pumpAndSettle();
    expect(find.text('口算设置'), findsOneWidget);
    expect(find.text('每组题数'), findsOneWidget);
    expect(find.text('普通方案题型'), findsOneWidget);
    expect(find.text('每日参与目标'), findsNothing);
    final mathSettingsPage = find.byType(MathPracticeSettingsPage);
    final mathSettingsScaffold = tester.widget<AppScaffold>(
      find.descendant(of: mathSettingsPage, matching: find.byType(AppScaffold)),
    );
    expect(
      find.descendant(
        of: find.byWidget(mathSettingsScaffold.bottomNavigationBar!),
        matching: find.widgetWithText(FilledButton, '保存'),
      ),
      findsOneWidget,
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    final appGoalChip = find.widgetWithText(FilterChip, '应用题');
    await tester.tap(appGoalChip);
    await tester.pumpAndSettle();

    final card = find.byKey(const ValueKey('daily-word-problem-goal'));
    await tester.ensureVisible(card);
    await tester.pumpAndSettle();
    expect(find.text('完整做完一轮计 1 次'), findsOneWidget);
    final plus = find.descendant(
      of: card,
      matching: find.widgetWithIcon(IconButton, Icons.add),
    );
    await tester.tap(plus);
    await tester.pump();
    expect(find.text('2 次'), findsOneWidget);

    await tester.tap(appGoalChip);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    await tester.tap(appGoalChip);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(find.text('2 次'), findsOneWidget);

    final pictureStoryChip = find.widgetWithText(FilterChip, '看图表达');
    await tester.ensureVisible(pictureStoryChip);
    await tester.tap(pictureStoryChip);
    await tester.pumpAndSettle();
    final pictureStoryGoal = find.byKey(
      const ValueKey('daily-picture-story-goal'),
    );
    await tester.ensureVisible(pictureStoryGoal);
    final pictureStoryAmount = find.descendant(
      of: pictureStoryGoal,
      matching: find.text('1 次'),
    );
    final reviewDescription = find.descendant(
      of: pictureStoryGoal,
      matching: find.text('看图说话评审'),
    );
    expect(reviewDescription, findsOneWidget);
    final reviewSwitch = find.descendant(
      of: reviewTile,
      matching: find.byType(Switch),
    );
    expect(
      tester.getRect(reviewDescription).right,
      lessThanOrEqualTo(tester.getRect(reviewSwitch).left),
    );
    expect(
      tester.getRect(reviewSwitch).left -
          tester.getRect(reviewDescription).right,
      lessThan(SpacingTokens.lg),
    );
    expect(
      tester.getRect(reviewSwitch).right,
      lessThan(tester.getRect(pictureStoryAmount).left),
    );

    final save = find.widgetWithText(FilledButton, '保存');
    await tester.ensureVisible(save);
    final onSave = tester.widget<FilledButton>(save).onPressed!;
    await tester.runAsync(() async => (onSave as Future<void> Function())());
    await tester.pump();
    final settings = SettingsRepository();
    expect(settings.dailyMathGroupGoal, 1);
    expect(settings.dailyWordProblemGoal, 2);
    expect(settings.dailyPictureStoryGoal, 1);
    expect(settings.pictureStoryAiReviewEnabled, isTrue);
    expect(
      settings.dailyGoalTypes.map((activity) => activity.name),
      contains('wordProblem'),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('每日目标数量调节器在窄屏大字号下保持右侧单行', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsRepository();
    await tester.runAsync(() async {
      await settings.setDailyMathGroupGoal(100);
      await settings.setDailyGoalTypes({
        DailyGoalActivity.math,
        DailyGoalActivity.pictureStoryExpression,
      });
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: const PageAnimationScope(
            enabled: false,
            child: PracticeSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final mathGoal = find.byKey(const ValueKey('daily-math-group-goal'));
    final title = find.descendant(of: mathGoal, matching: find.text('口算'));
    final minus = find.descendant(
      of: mathGoal,
      matching: find.byTooltip('减少口算目标'),
    );
    final value = find.descendant(of: mathGoal, matching: find.text('100 组'));
    final plus = find.descendant(
      of: mathGoal,
      matching: find.byTooltip('增加口算目标'),
    );
    final minusButton = find.descendant(
      of: mathGoal,
      matching: find.widgetWithIcon(IconButton, Icons.remove),
    );
    final plusButton = find.descendant(
      of: mathGoal,
      matching: find.widgetWithIcon(IconButton, Icons.add),
    );
    final minusMaterial = find.descendant(
      of: minusButton,
      matching: find.byType(Material),
    );
    final plusMaterial = find.descendant(
      of: plusButton,
      matching: find.byType(Material),
    );
    expect(tester.getCenter(plus).dx, greaterThan(tester.getCenter(title).dx));
    expect(tester.getRect(plus).right, lessThanOrEqualTo(320));
    for (final button in [minusButton, plusButton]) {
      final tapTarget = tester.getSize(button);
      expect(tapTarget.width, greaterThanOrEqualTo(SpacingTokens.minTapTarget));
      expect(
        tapTarget.height,
        greaterThanOrEqualTo(SpacingTokens.minTapTarget),
      );
    }
    expect(tester.getRect(plusButton).right, lessThanOrEqualTo(320));
    expect(tester.getSize(minusMaterial).width, SpacingTokens.xl);
    expect(tester.getSize(plusMaterial).width, SpacingTokens.xl);
    expect(tester.widget<IconButton>(minusButton).iconSize, 16);
    expect(tester.widget<IconButton>(plusButton).iconSize, 16);
    expect(
      tester.widget<IconButton>(minusButton).style?.tapTargetSize,
      MaterialTapTargetSize.padded,
    );
    expect(
      tester.widget<IconButton>(plusButton).style?.tapTargetSize,
      MaterialTapTargetSize.padded,
    );
    expect(tester.widget<Text>(value).maxLines, 1);
    expect(tester.getCenter(minus).dy, closeTo(tester.getCenter(plus).dy, 1));
    final pictureStoryGoal = find.byKey(
      const ValueKey('daily-picture-story-goal'),
    );
    final reviewSwitch = find.byKey(
      const ValueKey('picture-story-ai-review-setting'),
    );
    expect(pictureStoryGoal, findsOneWidget);
    expect(reviewSwitch, findsOneWidget);
    final fallbackReviewTile = find.widgetWithText(AppTile, '看图说话完成需要 AI 评审');
    expect(fallbackReviewTile, findsOneWidget);
    expect(
      find.descendant(of: fallbackReviewTile, matching: reviewSwitch),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  for (final option in [
    (ProblemMode.mixedArithmetic, '无括号混合运算'),
    (ProblemMode.bracketArithmetic, '带括号混合运算'),
    (ProblemMode.tableFill, '表内乘除法填空'),
    (ProblemMode.tableCompare, '表内乘除算式比大小'),
    (ProblemMode.maxMissing, '乘除法最大填几'),
    (ProblemMode.minMissing, '乘除法最小填几'),
  ]) {
    testWidgets('${option.$2} 可选择、按题型调整次数并保存', (tester) async {
      tester.view.physicalSize = const Size(440, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = SettingsRepository();
      await tester.runAsync(() async {
        await settings.setLearningBackground(2, '上');
        await settings.setMathOperationCounts(OperationCounts([1, 2, 3]));
      });
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: PageAnimationScope(
              enabled: false,
              child: MathPracticeSettingsPage(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final chip = find.widgetWithText(FilterChip, option.$2);
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pump();
      expect(tester.widget<FilterChip>(chip).selected, isTrue);
      if (option.$1.isExtremum) {
        expect(find.textContaining('除法必须整除'), findsOneWidget);
      }
      final supported = OperationCounts.configurableForModes(
        PracticeModes([option.$1]),
      );
      if (supported.isEmpty) {
        expect(
          find.byKey(const ValueKey('practice-calculation-steps')),
          findsNothing,
        );
      } else {
        await tester.scrollUntilVisible(find.text('计算步数'), 200);
        for (final count in [1, 2, 3, 4]) {
          final finder = find.widgetWithText(FilterChip, '$count 步');
          if (supported.contains(count)) {
            if (count == 4) {
              await tester.tap(finder);
              await tester.pump();
            }
            expect(tester.widget<FilterChip>(finder).selected, isTrue);
          } else {
            expect(finder, findsNothing);
          }
        }
      }
      final save = find.widgetWithText(FilledButton, '保存');
      await tester.scrollUntilVisible(save, 200);
      final onSave = tester.widget<FilledButton>(save).onPressed!;
      await tester.runAsync(() async {
        await (onSave as Future<void> Function())();
      });
      await tester.pump();
      expect(settings.mathPracticeMode, option.$1.name);
      expect(
        settings.mathOperationCounts?.values,
        supported.isEmpty ? null : (supported.toList()..sort()),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    });
  }

  testWidgets('口算打卡正确率默认95%，可调整并保存', (tester) async {
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: PageAnimationScope(
            enabled: false,
            child: MathPracticeSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final settings = SettingsRepository();
    expect(settings.mathCheckInAccuracyPercent, 95);
    final sliderFinder = find.byKey(
      const ValueKey('math-check-in-accuracy-slider'),
    );
    await tester.scrollUntilVisible(find.text('口算打卡正确率'), 300);
    final slider = tester.widget<Slider>(sliderFinder);
    expect(slider.value, 95);
    expect(slider.min, 0);
    expect(slider.max, 100);
    expect(slider.divisions, 100);
    slider.onChanged!(82);
    await tester.pump();
    expect(find.text('82%'), findsOneWidget);

    final saveFinder = find.widgetWithText(FilledButton, '保存');
    await tester.ensureVisible(saveFinder);
    final onSave = tester.widget<FilledButton>(saveFinder).onPressed!;
    await tester.runAsync(() async {
      await (onSave as Future<void> Function())();
    });
    await tester.pumpAndSettle();
    expect(find.text('保存失败，请重试'), findsNothing);
    expect(settings.mathCheckInAccuracyPercent, 82);
  });

  testWidgets('次数至少保留一项，题型切换给出明确调整，简单难度仍保留三步', (tester) async {
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => SettingsRepository().setLearningBackground(3, '下'),
    );
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: PageAnimationScope(
            enabled: false,
            child: MathPracticeSettingsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.widgetWithText(FilterChip, '1 步'),
      200,
    );
    await tester.tap(find.widgetWithText(FilterChip, '1 步'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilterChip, '1 步'));
    await tester.pump();
    expect(find.text('至少保留一种计算步数'), findsOneWidget);
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '1 步'))
          .selected,
      isTrue,
    );
    await tester.scrollUntilVisible(
      find.widgetWithText(FilterChip, '带括号'),
      -200,
    );
    await Scrollable.ensureVisible(
      tester.element(find.widgetWithText(FilterChip, '带括号')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '带括号'));
    await tester.pump();
    expect(find.widgetWithText(FilterChip, '1 步'), findsNothing);
    await tester.scrollUntilVisible(
      find.widgetWithText(FilterChip, '2 步'),
      200,
    );
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '2 步'))
          .selected,
      isTrue,
    );
    expect(find.text('当前题型支持2、3、4步计算，已调整为2步'), findsOneWidget);
    await Scrollable.ensureVisible(
      tester.element(find.widgetWithText(FilterChip, '3 步')),
      alignment: 0.5,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '3 步'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilterChip, '2 步'));
    await tester.pump();
    final easy = find.widgetWithText(ChoiceChip, '简单');
    await tester.scrollUntilVisible(easy, 200);
    await Scrollable.ensureVisible(tester.element(easy), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '简单'));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.widgetWithText(FilterChip, '3 步'),
      -200,
    );
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '3 步'))
          .selected,
      isTrue,
    );
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '综合')).selected,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('题型可连续多选、取消并保存回填，步数只约束可变题型', (tester) async {
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsRepository();
    await tester.runAsync(() async {
      await settings.setLearningBackground(2, '上');
      await settings.setMathOperationCounts(OperationCounts([2, 3]));
    });
    Widget app() => ProviderScope(
      key: UniqueKey(),
      child: const MaterialApp(
        home: PageAnimationScope(
          enabled: false,
          child: MathPracticeSettingsPage(),
        ),
      ),
    );
    Future<void> choose(String label) async {
      final finder = find.widgetWithText(FilterChip, label);
      await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
      await tester.pumpAndSettle();
      expect(finder.hitTestable(), findsOneWidget);
      await tester.tap(finder);
      await tester.pump();
    }

    try {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await choose('表内乘除法填空');
      await choose('无括号混合运算');
      await choose('乘除法最大填几');
      for (final label in ['表内乘除法填空', '无括号混合运算', '乘除法最大填几']) {
        expect(
          tester
              .widget<FilterChip>(find.widgetWithText(FilterChip, label))
              .selected,
          isTrue,
        );
      }
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '综合'))
            .selected,
        isFalse,
      );
      await choose('表内乘除法填空');
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '表内乘除法填空'))
            .selected,
        isFalse,
      );
      final save = find.widgetWithText(FilledButton, '保存');
      await tester.scrollUntilVisible(save, 200);
      final onSave = tester.widget<FilledButton>(save).onPressed!;
      await tester.runAsync(() async {
        await (onSave as Future<void> Function())();
      });
      await tester.pump();
      final expected = PracticeModes([
        ProblemMode.mixedArithmetic,
        ProblemMode.maxMissing,
      ]);
      expect(settings.mathPracticeModes, expected);
      expect(settings.mathOperationCounts!.values, [2, 3]);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(FilterChip, '乘除法最大填几'));
      for (final label in ['无括号混合运算', '乘除法最大填几']) {
        expect(
          tester
              .widget<FilterChip>(find.widgetWithText(FilterChip, label))
              .selected,
          isTrue,
        );
      }
      await choose('综合');
      for (final label in ['无括号混合运算', '乘除法最大填几']) {
        expect(
          tester
              .widget<FilterChip>(find.widgetWithText(FilterChip, label))
              .selected,
          isFalse,
        );
      }
      await choose('直接计算');
      await choose('直接计算');
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '综合'))
            .selected,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    }
  });

  testWidgets('先选题型再选步数，三步不被固定题型补回其他选项', (tester) async {
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsRepository();
    await tester.runAsync(() async {
      await settings.setLearningBackground(2, '上');
      await settings.setMathPracticeModes(
        PracticeModes([
          ProblemMode.mixedArithmetic,
          ProblemMode.tableFill,
          ProblemMode.tableCompare,
        ]),
      );
      await settings.setMathOperationCounts(OperationCounts([3]));
    });
    Widget app() => ProviderScope(
      key: UniqueKey(),
      child: const MaterialApp(
        home: PageAnimationScope(
          enabled: false,
          child: MathPracticeSettingsPage(),
        ),
      ),
    );
    Future<void> reach(Finder finder, double delta) async {
      await tester.scrollUntilVisible(finder, delta);
      await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
      await tester.pumpAndSettle();
    }

    Future<void> save() async {
      final button = find.widgetWithText(FilledButton, '保存');
      await reach(button, 250);
      final onSave = tester.widget<FilledButton>(button).onPressed!;
      await tester.runAsync(() async => (onSave as Future<void> Function())());
      await tester.pump();
    }

    try {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      final two = find.widgetWithText(FilterChip, '2 步');
      final three = find.widgetWithText(FilterChip, '3 步');
      await reach(three, 200);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('practice-modes'))).dy,
        lessThan(
          tester
              .getTopLeft(
                find.byKey(const ValueKey('practice-calculation-steps')),
              )
              .dy,
        ),
      );
      expect(find.text('每题运算次数'), findsNothing);
      expect(find.widgetWithText(FilterChip, '1 步'), findsNothing);
      expect(tester.widget<FilterChip>(three).selected, isTrue);
      expect(tester.widget<FilterChip>(two).selected, isFalse);
      await tester.tap(two);
      await tester.pump();
      await tester.tap(two);
      await tester.pump();
      expect(tester.widget<FilterChip>(two).selected, isFalse);
      expect(tester.widget<FilterChip>(three).selected, isTrue);
      await save();
      expect(settings.mathOperationCounts!.values, [3]);
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await reach(three, 200);
      expect(tester.widget<FilterChip>(three).selected, isTrue);
      final mixed = find.widgetWithText(FilterChip, '无括号混合运算');
      await reach(mixed, -200);
      await tester.tap(mixed);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('practice-calculation-steps')),
        findsNothing,
      );
      await save();
      expect(settings.mathOperationCounts, isNull);
      expect(
        settings.mathPracticeModes,
        PracticeModes([ProblemMode.tableFill, ProblemMode.tableCompare]),
      );
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    }
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      for (final size in [const Size(320, 800), const Size(914, 411)]) {
        testWidgets('${subject.name}/${brightness.name}/$size 设置和三步题支持两倍字号', (
          tester,
        ) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final problem = MathProblem(
            operands: [96, 3, 9, 100].map(NumberValue.fromInt).toList(),
            operators: [Operator.add, Operator.multiply, Operator.subtract],
            result: NumberValue.fromInt(791),
            mode: ProblemMode.withBrackets,
            bracketRange: (0, 2),
            grade: 3,
            semester: '下',
          );
          await tester.runAsync(() async {
            final settings = SettingsRepository();
            await settings.setLearningBackground(3, '下');
            await settings.setMathPracticeModes(
              PracticeModes([
                ProblemMode.mixedArithmetic,
                ProblemMode.tableFill,
                ProblemMode.tableCompare,
              ]),
            );
            await settings.setMathOperationCounts(OperationCounts([2, 3]));
            await settings.setSoundEnabled(false);
            await settings.setHapticEnabled(false);
            await PracticeDraftRepository().save('math', {
              'sessionId': 'operation-layout',
              'startedAt': DateTime.now().toIso8601String(),
              'elapsedMilliseconds': 0,
              'index': 0,
              'input': '',
              'request': MathPracticeRequest(
                grade: 3,
                semester: '下',
                count: 1,
                difficulty: DifficultyLevel.medium,
                mode: ProblemMode.withBrackets,
                operationCounts: OperationCounts([3]),
              ).toJson(),
              'problems': [problem.toJson()],
              'records': <Object>[],
            });
          });
          Widget app(Widget child) => ProviderScope(
            key: UniqueKey(),
            child: MaterialApp(
              theme: AppTheme.resolve(subject: subject, brightness: brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: PageAnimationScope(enabled: false, child: child),
            ),
          );
          try {
            await tester.pumpWidget(app(const MathPracticeSettingsPage()));
            await tester.pumpAndSettle();
            await tester.scrollUntilVisible(
              find.widgetWithText(FilterChip, '无括号混合运算'),
              200,
            );
            for (final label in ['无括号混合运算', '表内乘除法填空', '表内乘除算式比大小']) {
              expect(
                tester
                    .widget<FilterChip>(find.widgetWithText(FilterChip, label))
                    .selected,
                isTrue,
              );
            }
            await tester.scrollUntilVisible(
              find.widgetWithText(FilterChip, '3 步'),
              200,
            );
            await tester.pump();
            expect(
              tester
                  .widget<FilterChip>(find.widgetWithText(FilterChip, '3 步'))
                  .selected,
              isTrue,
            );
            await tester.scrollUntilVisible(
              find.widgetWithText(FilledButton, '保存'),
              300,
            );
            await tester.pump();
            expect(
              find.widgetWithText(FilledButton, '保存').hitTestable(),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(app(const MathPracticePage(resume: true)));
            await tester.pump();
            await tester.pump(const Duration(seconds: 1));
            expect(
              tester
                  .widgetList<MathText>(find.byType(MathText))
                  .any((w) => w.text == problem.problemText),
              isTrue,
            );
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump(const Duration(seconds: 1));
            await drainHiveWritesForTesting(tester);
          }
        });
      }
    }
  }
}
