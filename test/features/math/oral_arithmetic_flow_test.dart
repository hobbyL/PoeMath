import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/widgets/page_animation_scope.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/math/math_practice_page.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/math_tab_page.dart';
import 'package:poemath/features/math/widgets/math_text.dart';
import 'package:poemath/features/math/widgets/number_keypad.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/math_practice_test_helper.dart';

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100 && !ready(); attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  testWidgets('从真实口算入口混合多选题型，草稿续练不受之后的题型设置影响', (tester) async {
    tester.view.physicalSize = const Size(440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final settings = SettingsRepository();
    final modes = PracticeModes(
      ProblemMode.values.where((mode) => mode.isOralPractice),
    );
    await tester.runAsync(() async {
      await settings.setLearningBackground(2, '上');
      await settings.setMathBatchSize(12);
      await settings.setMathPracticeModes(modes);
      await settings.setMathOperationCounts(OperationCounts([1, 2, 3]));
      await settings.setSoundEnabled(false);
      await settings.setHapticEnabled(false);
    });
    final container = ProviderContainer();
    final resumed = ProviderContainer();
    addTearDown(container.dispose);
    addTearDown(resumed.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => const MathTabPage()),
        GoRoute(
          path: AppRoutes.mathPractice,
          builder: (_, __) => const MathPracticePage(),
        ),
      ],
    );
    addTearDown(router.dispose);
    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            builder: (_, child) =>
                PageAnimationScope(enabled: false, child: child!),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('口算练习'));
      await _until(
        tester,
        () =>
            find.byType(MathPracticePage).evaluate().isNotEmpty &&
            mathPracticeStateOf(tester).problems.length == 12,
      );
      final problems = mathPracticeStateOf(tester).problems;
      for (final mode in modes.values) {
        expect(problems.where((p) => p.mode == mode), hasLength(2));
      }
      final original = problems.map((p) => p.toJson()).toList();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
      final draft = PracticeDraftRepository().get('math')!;
      expect((draft['request'] as Map)['modes'], modes.toJson());
      expect((draft['request'] as Map)['operationCounts'], [2, 3]);
      expect(draft['problems'], original);
      await tester.runAsync(() async {
        await settings.setMathPracticeMode('findResult');
        await settings.setMathOperationCounts(OperationCounts([1]));
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: resumed,
          child: const MaterialApp(
            home: PageAnimationScope(
              enabled: false,
              child: MathPracticePage(resume: true),
            ),
          ),
        ),
      );
      await _until(
        tester,
        () => find.byKey(const ValueKey('q_0')).evaluate().isNotEmpty,
      );
      expect(
        mathPracticeStateOf(tester).problems.map((p) => p.toJson()).toList(),
        original,
      );
      expect(settings.mathPracticeModes!.values, [ProblemMode.findResult]);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
    }
  });

  for (final legacy in [false, true]) {
    testWidgets('${legacy ? '旧' : '新'}步数草稿保留固定填空和三步混合题', (tester) async {
      tester.view.physicalSize = const Size(440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final modes = PracticeModes([
        ProblemMode.tableFill,
        ProblemMode.mixedArithmetic,
      ]);
      final problems = MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        count: 4,
        modes: modes,
        operationCounts: OperationCounts([3]),
        random: Random(17),
      );
      await tester.runAsync(() async {
        await SettingsRepository().setSoundEnabled(false);
        await PracticeDraftRepository().save('math', {
          'sessionId': 'scoped-steps-$legacy',
          'startedAt': DateTime.now().toIso8601String(),
          'elapsedMilliseconds': 0,
          'index': 0,
          'input': '',
          'request': MathPracticeRequest(
            grade: 2,
            semester: '上',
            count: 4,
            difficulty: DifficultyLevel.medium,
            modes: modes,
            operationCounts: OperationCounts(legacy ? [1, 3] : [3]),
          ).toJson(),
          'problems': problems.map((p) => p.toJson()).toList(),
          'records': <Object>[],
        });
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: PageAnimationScope(
                enabled: false,
                child: MathPracticePage(resume: true),
              ),
            ),
          ),
        );
        await _until(
          tester,
          () => find.byKey(const ValueKey('q_0')).evaluate().isNotEmpty,
        );
        expect(
          mathPracticeStateOf(tester).problems.map((p) => p.toJson()).toList(),
          problems.map((p) => p.toJson()).toList(),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
        await drainHiveWritesForTesting(tester);
      }
    });
  }

  for (final mode in ProblemMode.values.where((m) => m.isOralPractice)) {
    testWidgets('${mode.name} 从持久设置进入、展示、输入与逐题保存一致', (tester) async {
      tester.view.physicalSize = const Size(440, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final settings = SettingsRepository();
        await settings.setLearningBackground(2, '上');
        await settings.setMathBatchSize(2);
        await settings.setMathPracticeMode(mode.name);
        await settings.setMathOperationCounts(
          OperationCounts(OperationCounts.supportedForMode(mode)),
        );
        await settings.setSoundEnabled(false);
        await settings.setHapticEnabled(false);
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      try {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: PageAnimationScope(
                enabled: false,
                child: MathPracticePage(),
              ),
            ),
          ),
        );
        await _until(
          tester,
          () => find.byKey(const ValueKey('q_0')).evaluate().isNotEmpty,
        );
        final problems = mathPracticeStateOf(tester).problems;
        expect(problems, hasLength(2));
        expect(problems.every((p) => p.mode == mode), isTrue);
        final problem = problems.first;
        expect(
          tester
              .widgetList<MathText>(find.byType(MathText))
              .any((w) => w.text == problem.problemText),
          isTrue,
        );
        if (mode.isComparison) {
          expect(find.byType(NumberKeypad), findsNothing);
          for (final sign in ['<', '=', '>']) {
            expect(find.widgetWithText(OutlinedButton, sign), findsOneWidget);
          }
          await tester.runAsync(
            () => tester.tap(
              find.widgetWithText(OutlinedButton, problem.answerText),
            ),
          );
        } else {
          for (final digit in problem.answerText.split('')) {
            await tester.tap(
              find.descendant(
                of: find.byType(NumberKeypad),
                matching: find.text(digit),
              ),
            );
            await tester.pump();
          }
          await tester.runAsync(
            () => tester.tap(find.byIcon(Icons.check_rounded)),
          );
        }
        await _until(tester, () => find.text('回答正确！').evaluate().isNotEmpty);
        expect(mathPracticeStateOf(tester).correctCount, 1);
        await drainHiveWritesForTesting(tester);
        Map<String, dynamic>? draft;
        await _until(tester, () {
          draft = PracticeDraftRepository().get('math');
          return (draft?['records'] as List?)?.isNotEmpty ?? false;
        });
        final record =
            (draft!['records'] as List).first as Map<String, dynamic>;
        expect(record['problem'], problem.toJson());
        expect(jsonEncode(record), contains(mode.name));
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
        await drainHiveWritesForTesting(tester);
      }
    });
  }

  testWidgets('答案文本是小数时，即使结果形式元数据不一致也可输入并判对', (tester) async {
    tester.view.physicalSize = const Size(440, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    // 模拟答案文本为小数、resultForm 却仍为默认整数的恢复题目。
    final problem = MathProblem(
      operands: [NumberValue.fromInt(1), NumberValue.fromInt(2)],
      operators: const [Operator.divide],
      result: NumberValue.fromFraction(1, 2),
      mode: ProblemMode.findResult,
      grade: 4,
      semester: '下',
    );
    expect(problem.resultForm, ResultForm.integer);
    expect(problem.answerText, '0.5');

    await tester.runAsync(() async {
      await SettingsRepository().setSoundEnabled(false);
      await SettingsRepository().setHapticEnabled(false);
      await PracticeDraftRepository().save('math', {
        'sessionId': 'oral-decimal-answer-form-mismatch',
        'startedAt': DateTime.now().toIso8601String(),
        'elapsedMilliseconds': 0,
        'index': 0,
        'input': '',
        'request': const MathPracticeRequest(
          grade: 4,
          semester: '下',
          count: 1,
          difficulty: DifficultyLevel.medium,
        ).toJson(),
        'problems': [problem.toJson()],
        'records': <Object>[],
      });
    });

    try {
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
      await _until(
        tester,
        () => find.byKey(const ValueKey('q_0')).evaluate().isNotEmpty,
      );

      final keypad = find.byType(NumberKeypad);
      expect(
        find.descendant(of: keypad, matching: find.text('.')),
        findsOneWidget,
      );

      for (final key in ['0', '.', '5']) {
        await tester.tap(find.descendant(of: keypad, matching: find.text(key)));
        await tester.pump();
        if (key == '.') {
          await tester.tap(
            find.descendant(of: keypad, matching: find.text(key)),
          );
          await tester.pump();
        }
      }
      expect(mathPracticeStateOf(tester).input, '0.5');

      await tester.runAsync(
        () => tester.tap(
          find.descendant(
            of: keypad,
            matching: find.byIcon(Icons.check_rounded),
          ),
        ),
      );
      await _until(tester, () => find.text('回答正确！').evaluate().isNotEmpty);
      expect(mathPracticeStateOf(tester).correctCount, 1);
      expect(mathPracticeStateOf(tester).records.single.userAnswer, '0.5');
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
    }
  });

  testWidgets('双算式比较草稿按两次运算恢复完整右侧', (tester) async {
    final problem = MathProblem(
      operands: [NumberValue.fromInt(6), NumberValue.fromInt(1)],
      operators: const [Operator.multiply],
      rightOperands: [NumberValue.fromInt(54), NumberValue.fromInt(9)],
      rightOperators: const [Operator.divide],
      result: NumberValue.fromInt(6),
      mode: ProblemMode.tableCompare,
      grade: 2,
      semester: '上',
      compareRelation: CompareRelation.equal,
      compareTarget: NumberValue.fromInt(6),
    );
    await tester.runAsync(() async {
      await SettingsRepository().setSoundEnabled(false);
      await PracticeDraftRepository().save('math', {
        'sessionId': 'oral-compare-resume',
        'startedAt': DateTime.now().toIso8601String(),
        'elapsedMilliseconds': 0,
        'index': 0,
        'input': '',
        'request': MathPracticeRequest(
          grade: 2,
          semester: '上',
          count: 1,
          difficulty: DifficultyLevel.medium,
          mode: ProblemMode.tableCompare,
          operationCounts: OperationCounts([2]),
        ).toJson(),
        'problems': [problem.toJson()],
        'records': <Object>[],
      });
    });
    try {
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
      await _until(
        tester,
        () => find.byKey(const ValueKey('q_0')).evaluate().isNotEmpty,
      );
      expect(
        tester
            .widgetList<MathText>(find.byType(MathText))
            .any((w) => w.text == '6 × 1 ○ 54 ÷ 9'),
        isTrue,
      );
      expect(find.widgetWithText(OutlinedButton, '='), findsOneWidget);
      expect(find.byType(NumberKeypad), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
    }
  });
}
