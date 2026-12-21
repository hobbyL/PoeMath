import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/math/math_practice_page.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/widgets/number_keypad.dart';
import 'package:poemath/features/math/widgets/calculation_work_view.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';
import 'package:poemath/features/math/widgets/math_scratchpad_floating_panel.dart';
import 'package:poemath/features/math/widgets/vertical_process_input.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  void expectFullWidthProgress(WidgetTester tester) {
    final progress = find.byType(LinearProgressIndicator);
    expect(progress, findsOneWidget);
    final rect = tester.getRect(progress);
    final pixelRatio = tester.view.devicePixelRatio;
    expect(rect.left, tester.view.padding.left / pixelRatio + SpacingTokens.md);
    expect(
      rect.right,
      (tester.view.physicalSize.width - tester.view.padding.right) /
              pixelRatio -
          SpacingTokens.md,
    );
  }

  void expectCenteredRightControls(WidgetTester tester, Finder controls) {
    final progress = tester.getRect(find.byType(LinearProgressIndicator));
    final availableTop = progress.bottom + SpacingTokens.sm;
    final availableBottom =
        (tester.view.physicalSize.height - tester.view.padding.bottom) /
        tester.view.devicePixelRatio;
    expect(
      tester.getRect(controls).center.dy,
      (availableTop + availableBottom) / 2,
    );
  }

  Future<void> openPractice(
    WidgetTester tester,
    ProblemMode mode, {
    MathProblem? problemOverride,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(914, 411);
    tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await SettingsRepository().setSoundEnabled(false);
      await SettingsRepository().setHapticEnabled(false);
    });
    final problem =
        problemOverride ??
        MathProblem(
          operands: [NumberValue.fromInt(23), NumberValue.fromInt(14)],
          operators: [Operator.add],
          result: NumberValue.fromInt(37),
          grade: 2,
          semester: '上',
          mode: mode,
          compareRelation: mode == ProblemMode.compare
              ? CompareRelation.lessThan
              : null,
          compareTarget: mode == ProblemMode.compare
              ? NumberValue.fromInt(40)
              : null,
        );
    await tester.runAsync(
      () => PracticeDraftRepository().save('math', {
        'sessionId': 'layout-practice',
        'startedAt': DateTime(2026, 11, 8).toIso8601String(),
        'elapsedMilliseconds': 0,
        'index': 0,
        'input': '',
        'request': MathPracticeRequest(
          grade: 2,
          semester: '上',
          count: 1,
          mode: mode,
          difficulty: DifficultyLevel.medium,
        ).toJson(),
        'problems': [problem.toJson()],
        'records': <Object>[],
      }),
    );
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: PageAnimationScope(
            enabled: false,
            child: MathPracticePage(resume: true),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(const ValueKey('q_0')), findsOneWidget);
    expectFullWidthProgress(tester);
  }

  Future<void> closePractice(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    await drainHiveWritesForTesting(tester);
  }

  testWidgets('短横屏同时显示题目、输入和键盘，旋转保持输入并可提交', (tester) async {
    await openPractice(tester, ProblemMode.findResult);
    expect(
      find.byKey(const ValueKey('math-practice-split-layout')),
      findsOneWidget,
    );
    final question = tester.getRect(find.byKey(const ValueKey('q_0')));
    final input = tester.getRect(find.text('输入答案'));
    final keypad = tester.getRect(find.byType(NumberKeypad));
    expectCenteredRightControls(tester, find.byType(NumberKeypad));
    final progress = tester.getRect(find.byType(LinearProgressIndicator));
    expect(progress.bottom, lessThan(question.top));
    expect(progress.bottom, lessThanOrEqualTo(keypad.top));
    expect(question.top, greaterThanOrEqualTo(84));
    expect(question.bottom, lessThan(input.top));
    expect(input.bottom, lessThanOrEqualTo(387));
    expect(input.right, lessThan(keypad.left));
    expect(
      tester.getRect(find.byIcon(Icons.check_rounded)).bottom,
      lessThanOrEqualTo(387),
    );

    await tester.tap(find.text('3'));
    await tester.pump();
    await tester.tap(find.text('7'));
    await tester.pump();
    expect(find.text('37'), findsOneWidget);
    tester.view.physicalSize = const Size(1200, 800);
    await tester.pump();
    expectFullWidthProgress(tester);
    expectCenteredRightControls(tester, find.byType(NumberKeypad));
    expect(find.text('37'), findsOneWidget);
    tester.view.physicalSize = const Size(411, 914);
    await tester.pump();
    expectFullWidthProgress(tester);
    expect(find.text('37'), findsOneWidget);
    expect(
      tester.getRect(find.text('37')).bottom,
      lessThan(tester.getRect(find.byType(NumberKeypad)).top),
    );
    tester.view.physicalSize = const Size(914, 411);
    await tester.pump();
    expectFullWidthProgress(tester);
    expectCenteredRightControls(tester, find.byType(NumberKeypad));
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check_rounded));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    final correctFeedback = find.text('回答正确！');
    expect(correctFeedback, findsOneWidget);
    expect(
      find.ancestor(of: correctFeedback, matching: find.byType(ColoredCard)),
      findsNothing,
    );
    final correctIcon = tester.getRect(find.byIcon(Icons.check_circle_rounded));
    final correctText = tester.getRect(correctFeedback);
    final questionRect = tester.getRect(find.byKey(const ValueKey('q_0')));
    expect(correctIcon.right, lessThan(correctText.left));
    expect(correctIcon.left, greaterThan(questionRect.right));
    expect(correctIcon.center.dy, closeTo(questionRect.center.dy, 1));
    expect(
      (questionRect.left + correctText.right) / 2,
      closeTo(
        tester.view.physicalSize.width / tester.view.devicePixelRatio / 2,
        1,
      ),
    );
    expect(find.text('查看成绩').hitTestable(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('math-practice-split-layout')),
      findsNothing,
    );
    expect(find.byType(NumberKeypad), findsNothing);
    final stepsButton = find.widgetWithText(TextButton, '查看解题步骤');
    final nextButton = find.byKey(const ValueKey('math-next-problem-button'));
    expect(stepsButton, findsOneWidget);
    expect(nextButton, findsOneWidget);
    final stepsRect = tester.getRect(stepsButton);
    final nextRect = tester.getRect(nextButton);
    expect(nextRect.left, greaterThanOrEqualTo(stepsRect.right));
    expect(nextRect.center.dy, closeTo(stepsRect.center.dy, 1));
    final scratchpadRect = tester.getRect(
      find.byKey(const ValueKey('math-scratchpad-open')),
    );
    expect(scratchpadRect.left, greaterThanOrEqualTo(nextRect.right));
    expect(scratchpadRect.center.dy, closeTo(nextRect.center.dy, 1));
    expect(scratchpadRect.center.dy, closeTo(stepsRect.center.dy, 1));
    final labelRect = tester.getRect(find.text('查看成绩'));
    final arrowRect = tester.getRect(find.byIcon(Icons.arrow_forward_rounded));
    expect(arrowRect.left, greaterThan(labelRect.right));
    expect(arrowRect.center.dy, closeTo(labelRect.center.dy, 1));

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(600, 320);
    await tester.pump();
    final largeSteps = tester.getRect(stepsButton);
    final largeNext = tester.getRect(nextButton);
    final scratchpadButton = find.byKey(const ValueKey('math-scratchpad-open'));
    final largeScratchpad = tester.getRect(scratchpadButton);
    expect(largeNext.center.dy, closeTo(largeSteps.center.dy, 1));
    expect(largeScratchpad.center.dy, closeTo(largeSteps.center.dy, 1));
    expect(largeScratchpad.left, greaterThanOrEqualTo(largeNext.right));
    await tester.ensureVisible(scratchpadButton);
    await tester.pump();
    expect(scratchpadButton.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.platformDispatcher.clearTextScaleFactorTestValue();

    final revealedQuestion = find.text('23 + 14 = 37');
    expect(revealedQuestion, findsOneWidget);
    tester.view.physicalSize = const Size(411, 914);
    await tester.pump();
    expect(revealedQuestion, findsOneWidget);
    expect(correctFeedback, findsOneWidget);
    await tester.tap(stepsButton);
    await tester.pump();
    final stepsContent = find.byKey(
      const ValueKey('math-practice-steps-content'),
    );
    expect(stepsContent, findsOneWidget);
    expect(
      find.descendant(of: stepsContent, matching: find.byType(ColoredCard)),
      findsNothing,
    );
    final stepsContentRect = tester.getRect(stepsContent);
    expect(
      stepsContentRect.center.dx,
      closeTo(tester.view.physicalSize.width / 2, 1),
    );
    expect(
      stepsContentRect.width,
      lessThan(tester.view.physicalSize.width - SpacingTokens.md * 2),
    );
    final unitsStep = tester.getRect(find.textContaining('个位：'));
    final tensStep = tester.getRect(find.textContaining('十位：'));
    final summaryStep = tester.getRect(find.textContaining('所以'));
    expect(unitsStep.left, closeTo(tensStep.left, 1));
    expect(unitsStep.left, closeTo(summaryStep.left, 1));
    final firstStepMarker = tester.getRect(
      find.byKey(const ValueKey('math-practice-step-marker-1')),
    );
    final firstStepText = tester.getRect(find.textContaining('个位：'));
    expect(firstStepMarker.top, closeTo(firstStepText.top, 1));
    final secondStepMarker = tester.getRect(
      find.byKey(const ValueKey('math-practice-step-marker-2')),
    );
    expect(secondStepMarker.top, closeTo(tensStep.top, 1));
    final summaryStepMarker = tester.getRect(
      find.byKey(const ValueKey('math-practice-step-marker-3')),
    );
    expect(summaryStepMarker.top, closeTo(summaryStep.top, 1));
    final finalResult = find.text('最终结果：37');
    expect(finalResult, findsOneWidget);
    final finalResultMarker = tester.getRect(
      find.byKey(const ValueKey('math-practice-step-marker-4')),
    );
    expect(
      finalResultMarker.center.dy,
      closeTo(tester.getRect(finalResult).center.dy, 1),
    );
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('括号混合运算步骤不重复显示等式结果和最终结果', (tester) async {
    final problem = MathProblem(
      operands: [
        NumberValue.fromInt(25),
        NumberValue.fromInt(35),
        NumberValue.fromInt(5),
      ],
      operators: [Operator.add, Operator.divide],
      result: NumberValue.fromInt(12),
      grade: 3,
      semester: '上',
      mode: ProblemMode.withBrackets,
      bracketRange: (0, 2),
    );
    await openPractice(
      tester,
      ProblemMode.withBrackets,
      problemOverride: problem,
    );

    await tester.tap(find.text('1'));
    await tester.pump();
    await tester.tap(find.text('2'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check_rounded));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    await tester.tap(find.widgetWithText(TextButton, '查看解题步骤'));
    await tester.pump();

    expect(find.text('(25 + 35) = 60'), findsOneWidget);
    expect(find.text('60 ÷ 5 = 12'), findsOneWidget);
    expect(find.byType(CalculationWorkView), findsNWidgets(2));
    final renderedCalculationWork = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
        .join('\n');
    expect(renderedCalculationWork, contains(' 25\n+35\n---\n 60'));
    expect(renderedCalculationWork, contains('5 60'));
    expect(
      find.byKey(const ValueKey('calculation-work-division-bracket')),
      findsOneWidget,
    );
    expect(renderedCalculationWork, contains('商 12，余 0。'));
    expect(find.text('60'), findsNothing);
    expect(find.text('12'), findsNothing);
    expect(find.text('最终结果'), findsNothing);
    expect(find.text('最终结果：12'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('math-practice-step-marker-4')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('math-practice-step-marker-5')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('表内乘法结果并入运算步骤而不单独成行', (tester) async {
    final problem = MathProblem(
      operands: [NumberValue.fromInt(1), NumberValue.fromInt(5)],
      operators: [Operator.multiply],
      result: NumberValue.fromInt(5),
      grade: 2,
      semester: '上',
      mode: ProblemMode.tableFill,
    );
    await openPractice(tester, ProblemMode.tableFill, problemOverride: problem);

    await tester.tap(find.text('5'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check_rounded));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    await tester.tap(find.widgetWithText(TextButton, '查看解题步骤'));
    await tester.pump();

    expect(find.text('计算 1 × 5 = 5'), findsOneWidget);
    expect(find.byType(CalculationWorkView), findsOneWidget);
    expect(find.text('把 5 填入空格，代回算式验算。'), findsOneWidget);
    expect(find.text('最终结果：5'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('答错后题目填入用户答案，错误反馈紧随题目', (tester) async {
    await openPractice(tester, ProblemMode.findResult);
    await tester.tap(find.text('3'));
    await tester.pump();
    await tester.tap(find.text('6'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check_rounded));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    final wrongQuestion = find.text('23 + 14 = 36');
    final wrongFeedback = find.text('再想想');
    final correctAnswer = find.text('正确答案：37');
    expect(wrongQuestion, findsOneWidget);
    expect(wrongFeedback, findsOneWidget);
    expect(correctAnswer, findsOneWidget);
    expect(
      find.ancestor(of: wrongFeedback, matching: find.byType(ColoredCard)),
      findsNothing,
    );
    var questionRect = tester.getRect(find.byKey(const ValueKey('q_0')));
    var feedbackRect = tester.getRect(wrongFeedback);
    var answerRect = tester.getRect(correctAnswer);
    var iconRect = tester.getRect(find.byIcon(Icons.lightbulb_outline_rounded));
    expect(iconRect.left, greaterThan(questionRect.right));
    expect(iconRect.right, lessThan(feedbackRect.left));
    expect(feedbackRect.right, lessThan(answerRect.left));
    expect(feedbackRect.center.dy, closeTo(answerRect.center.dy, 1));
    expect(iconRect.center.dy, closeTo(feedbackRect.center.dy, 1));
    expect(
      (questionRect.left + answerRect.right) / 2,
      closeTo(tester.view.physicalSize.width / 2, 1),
    );
    var nextButtonRect = tester.getRect(
      find.byKey(const ValueKey('math-next-problem-button')),
    );
    var scratchpadButtonRect = tester.getRect(
      find.byKey(const ValueKey('math-scratchpad-open')),
    );
    expect(
      scratchpadButtonRect.left,
      greaterThanOrEqualTo(nextButtonRect.right),
    );
    expect(
      scratchpadButtonRect.center.dy,
      closeTo(nextButtonRect.center.dy, 1),
    );

    tester.view.physicalSize = const Size(411, 914);
    await tester.pump();
    expect(wrongQuestion, findsOneWidget);
    expect(wrongFeedback, findsOneWidget);
    questionRect = tester.getRect(find.byKey(const ValueKey('q_0')));
    feedbackRect = tester.getRect(wrongFeedback);
    answerRect = tester.getRect(correctAnswer);
    iconRect = tester.getRect(find.byIcon(Icons.lightbulb_outline_rounded));
    expect(iconRect.top, greaterThan(questionRect.bottom));
    expect(feedbackRect.center.dy, closeTo(answerRect.center.dy, 1));
    expect(
      (iconRect.left + answerRect.right) / 2,
      closeTo(tester.view.physicalSize.width / 2, 1),
    );
    nextButtonRect = tester.getRect(
      find.byKey(const ValueKey('math-next-problem-button')),
    );
    scratchpadButtonRect = tester.getRect(
      find.byKey(const ValueKey('math-scratchpad-open')),
    );
    expect(
      scratchpadButtonRect.left,
      greaterThanOrEqualTo(nextButtonRect.right),
    );
    expect(
      scratchpadButtonRect.center.dy,
      closeTo(nextButtonRect.center.dy, 1),
    );
    expect(
      find.ancestor(of: wrongFeedback, matching: find.byType(ColoredCard)),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('18除以3答错后查看步骤显示长除法竖式并支持窄屏', (tester) async {
    final problem = MathProblem(
      operands: [NumberValue.fromInt(18), NumberValue.fromInt(3)],
      operators: [Operator.divide],
      result: NumberValue.fromInt(6),
      grade: 2,
      semester: '上',
      mode: ProblemMode.findResult,
    );
    await openPractice(
      tester,
      ProblemMode.findResult,
      problemOverride: problem,
    );
    await tester.tap(find.text('2'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check_rounded));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    await tester.tap(find.widgetWithText(TextButton, '查看解题步骤'));
    await tester.pump();
    expect(find.byType(CalculationWorkView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('calculation-work-division-bracket')),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            (widget.data ?? widget.textSpan?.toPlainText() ?? '').contains(
              '商 6，余 0',
            ),
      ),
      findsOneWidget,
    );

    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    final layoutError = tester.takeException();
    expect(layoutError, isNull, reason: layoutError?.toString());
    await closePractice(tester);
  });

  testWidgets('横屏展开错题步骤时题目固定且步骤区域独立滚动', (tester) async {
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    final problem = MathProblem(
      operands: [
        NumberValue.fromInt(1234),
        NumberValue.fromInt(2345),
        NumberValue.fromInt(3456),
        NumberValue.fromInt(4567),
      ],
      operators: [Operator.add, Operator.add, Operator.add],
      result: NumberValue.fromInt(11602),
      grade: 3,
      semester: '上',
      mode: ProblemMode.findResult,
    );
    await openPractice(
      tester,
      ProblemMode.findResult,
      problemOverride: problem,
    );

    await tester.tap(find.text('1'));
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check_rounded));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    final stepsButton = find.widgetWithText(TextButton, '查看解题步骤');
    await tester.ensureVisible(stepsButton);
    await tester.pump();
    await tester.tap(stepsButton);
    await tester.pump();

    final question = find.byKey(const ValueKey('q_0'));
    final questionViewport = find.byKey(
      const ValueKey('math-practice-landscape-question-scroll'),
    );
    final stepsViewport = find.byKey(
      const ValueKey('math-practice-landscape-steps-scroll'),
    );
    expect(question, findsOneWidget);
    expect(questionViewport, findsOneWidget);
    expect(
      find.descendant(of: questionViewport, matching: question),
      findsOneWidget,
    );
    expect(stepsViewport, findsOneWidget);
    final stepsScrollables = find.descendant(
      of: stepsViewport,
      matching: find.byType(Scrollable),
    );
    final stepsPosition = tester
        .state<ScrollableState>(stepsScrollables.first)
        .position;
    expect(stepsPosition.maxScrollExtent, greaterThan(0));
    final questionBeforeScroll = tester.getRect(question);
    final questionViewportRect = tester.getRect(questionViewport);
    final stepsViewportRect = tester.getRect(stepsViewport);
    expect(questionBeforeScroll.top, greaterThanOrEqualTo(0));
    expect(
      questionBeforeScroll.bottom,
      lessThanOrEqualTo(questionViewportRect.bottom),
      reason:
          'question $questionBeforeScroll should remain within $questionViewportRect',
    );
    expect(
      stepsViewportRect.top - questionBeforeScroll.bottom,
      lessThanOrEqualTo(24),
      reason: 'the steps area should follow the question without a large gap',
    );

    await tester.drag(stepsViewport, const Offset(0, -120));
    await tester.pump();

    expect(stepsPosition.pixels, greaterThan(0));
    expect(tester.getRect(question), questionBeforeScroll);
    expect(question.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('短横屏竖式输入可滚动而键盘位置保持固定', (tester) async {
    await openPractice(tester, ProblemMode.vertical);
    final input = find.byType(VerticalProcessInput);
    final keypadBefore = tester.getRect(find.byType(NumberKeypad));
    expectCenteredRightControls(tester, find.byType(NumberKeypad));
    await tester.ensureVisible(input);
    await tester.pump();
    expect(input.hitTestable(), findsOneWidget);
    expect(tester.getRect(find.byType(NumberKeypad)), keypadBefore);
    expect(find.byIcon(Icons.check_rounded).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('短横屏比大小的三个操作与题目并列可用', (tester) async {
    await openPractice(tester, ProblemMode.compare);
    final question = tester.getRect(find.byKey(const ValueKey('q_0')));
    for (final symbol in ['<', '=', '>']) {
      final button = find.widgetWithText(OutlinedButton, symbol);
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.getRect(button).left, greaterThan(question.right));
      expectCenteredRightControls(tester, button);
    }
    await tester.runAsync(() async {
      await tester.tap(find.text('>'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    for (var i = 0; i < 30; i++) {
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, '查看成绩'),
      );
      if (button.onPressed != null) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('23 + 14 > 40'), findsOneWidget);
    expect(find.text('再想想'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('横屏草稿窗不遮挡数字键盘，隐藏重开保留当前题笔迹', (tester) async {
    await openPractice(tester, ProblemMode.findResult);
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    final panel = find.byType(MathScratchpadFloatingPanel);
    final keypad = find.byType(NumberKeypad);
    expect(panel, findsOneWidget);
    expect(tester.getRect(panel).overlaps(tester.getRect(keypad)), isFalse);
    expect(find.text('23 + 14 = ?'), findsOneWidget);
    final toolbar = find.byKey(const ValueKey('math-scratchpad-toolbar'));
    final toolbarRect = tester.getRect(toolbar);
    expect(toolbarRect.height, lessThanOrEqualTo(44));
    final toolbarTitle = find.descendant(
      of: toolbar,
      matching: find.text('草稿'),
    );
    expect(
      tester.getRect(toolbarTitle).center.dy,
      closeTo(toolbarRect.center.dy, 1),
    );
    for (final tooltip in ['画笔', '橡皮', '撤销', '重做', '清空', '展开草稿窗', '隐藏草稿窗']) {
      final tooltipFinder = find.descendant(
        of: toolbar,
        matching: find.byTooltip(tooltip),
      );
      expect(tooltipFinder, findsOneWidget);
      expect(
        tester.getRect(tooltipFinder).center.dy,
        closeTo(toolbarRect.center.dy, 1),
      );
      final buttonFinder = find.ancestor(
        of: tooltipFinder,
        matching: find.byType(IconButton),
      );
      expect(buttonFinder, findsOneWidget);
      expect(
        tester.getSize(buttonFinder).shortestSide,
        greaterThanOrEqualTo(44),
      );
    }

    final compactRect = tester.getRect(panel);
    await tester.tap(find.byTooltip('展开草稿窗'));
    await tester.pump();
    final expandedRect = tester.getRect(panel);
    expect(expandedRect.width, greaterThan(compactRect.width));
    expect(expandedRect.height, greaterThan(compactRect.height));
    await tester.tap(find.byTooltip('收起草稿窗'));
    await tester.pump();
    final beforeDrag = tester.getRect(panel);
    await tester.drag(toolbarTitle, const Offset(30, 20));
    await tester.pump();
    expect(tester.getRect(panel).left, greaterThan(beforeDrag.left));

    final canvas = find.byType(InfiniteScratchCanvas);
    final canvasRect = tester.getRect(canvas);
    final gesture = await tester.startGesture(canvasRect.center);
    await gesture.moveTo(canvasRect.center + const Offset(25, 30));
    await gesture.up();
    await tester.pump();
    expect(
      tester.widget<InfiniteScratchCanvas>(canvas).document.strokes,
      hasLength(1),
    );

    final originalInk = tester
        .widget<InfiniteScratchCanvas>(canvas)
        .document
        .toJson();
    final beforeResize = tester.getRect(panel);
    await tester.drag(
      find.byKey(const ValueKey('math-scratchpad-resize-handle')),
      const Offset(80, 40),
    );
    await tester.pump();
    final customRect = tester.getRect(panel);
    expect(customRect.topLeft, beforeResize.topLeft);
    expect(customRect.width, beforeResize.width + 80);
    expect(customRect.height, beforeResize.height + 40);
    expect(
      tester.widget<InfiniteScratchCanvas>(canvas).document.toJson(),
      originalInk,
    );
    await tester.tap(find.byTooltip('展开草稿窗'));
    await tester.pump();
    await tester.tap(find.byTooltip('收起草稿窗'));
    await tester.pump();
    expect(tester.getRect(panel), customRect);

    await tester.tap(find.byTooltip('隐藏草稿窗'));
    await tester.pump();
    expect(panel, findsNothing);
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    expect(tester.getRect(panel), customRect);
    expect(
      tester.widget<InfiniteScratchCanvas>(canvas).document.strokes,
      hasLength(1),
    );
    expect(find.byType(NumberKeypad).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('横屏拉宽后旋转自适应安全区域，保留笔迹且窗口操作可达', (tester) async {
    await openPractice(tester, ProblemMode.findResult);
    tester.view.padding = const FakeViewPadding(left: 44, bottom: 24);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    final panel = find.byType(MathScratchpadFloatingPanel);
    final handle = find.byKey(const ValueKey('math-scratchpad-resize-handle'));
    final canvas = find.byType(InfiniteScratchCanvas);
    final stroke = await tester.startGesture(tester.getCenter(canvas));
    await stroke.moveBy(const Offset(20, 20));
    await stroke.up();
    await tester.pump();
    final originalInk = tester
        .widget<InfiniteScratchCanvas>(canvas)
        .document
        .toJson();

    await tester.drag(handle, const Offset(-1000, -1000));
    await tester.pump();
    expect(tester.getSize(panel), const Size(272, 176));
    await tester.drag(handle, const Offset(2000, 2000));
    await tester.pump();
    final landscapeRect = tester.getRect(panel);
    expect(landscapeRect.left, greaterThanOrEqualTo(44 + SpacingTokens.md));
    expect(landscapeRect.right, lessThanOrEqualTo(914 - SpacingTokens.md));
    expect(
      landscapeRect.bottom,
      lessThanOrEqualTo(411 - 24 - SpacingTokens.md),
    );
    expect(landscapeRect.width, greaterThan(600));

    tester.view.physicalSize = const Size(320, 640);
    tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
    await tester.pump();
    final portraitRect = tester.getRect(panel);
    expect(portraitRect.width, 320 - SpacingTokens.md * 2);
    expect(portraitRect.left, SpacingTokens.md);
    expect(portraitRect.right, 320 - SpacingTokens.md);
    expect(portraitRect.bottom, lessThanOrEqualTo(640 - 24 - SpacingTokens.md));
    expect(handle.hitTestable(), findsOneWidget);
    expect(find.byTooltip('展开草稿窗').hitTestable(), findsOneWidget);
    expect(find.byTooltip('隐藏草稿窗').hitTestable(), findsOneWidget);
    expect(
      tester.widget<InfiniteScratchCanvas>(canvas).document.toJson(),
      originalInk,
    );

    tester.view.physicalSize = const Size(914, 411);
    tester.view.padding = const FakeViewPadding(left: 44, bottom: 24);
    await tester.pump();
    expect(tester.getRect(panel), landscapeRect);
    tester.view.physicalSize = const Size(320, 640);
    tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
    await tester.pump();
    await tester.tap(find.byTooltip('隐藏草稿窗'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    expect(tester.getRect(panel), portraitRect);
    expect(
      tester.widget<InfiniteScratchCanvas>(canvas).document.toJson(),
      originalInk,
    );
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('竖式练习也显示草稿入口并保留竖式输入', (tester) async {
    await openPractice(tester, ProblemMode.vertical);
    expect(find.byType(VerticalProcessInput), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    expect(find.byType(MathScratchpadFloatingPanel), findsOneWidget);
    expect(find.byType(VerticalProcessInput), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });

  testWidgets('320 宽竖屏草稿小窗完整显示且答题键盘仍可用', (tester) async {
    await openPractice(tester, ProblemMode.findResult);
    tester.view.physicalSize = const Size(320, 640);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('math-scratchpad-open')));
    await tester.pump();
    final panelRect = tester.getRect(find.byType(MathScratchpadFloatingPanel));
    expect(panelRect.left, greaterThanOrEqualTo(0));
    expect(panelRect.right, lessThanOrEqualTo(320));
    expect(panelRect.top, greaterThanOrEqualTo(0));
    expect(
      panelRect.bottom,
      lessThanOrEqualTo(tester.view.physicalSize.height),
    );
    expect(find.byType(NumberKeypad).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closePractice(tester);
  });
}
