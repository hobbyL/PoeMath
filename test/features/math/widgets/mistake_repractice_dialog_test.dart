// test/features/math/widgets/mistake_repractice_dialog_test.dart
//
// R6（错题重练可作答）专项测试：
// 余数（17…2）、分数（5/6）、负数（-15）、小数（0.5）四种答案形态
// 均可通过 NumberKeypad 输入并判对；取消返回 null；答错返回 false。

import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/features/math/widgets/mistake_repractice_dialog.dart';
import 'package:poemath/features/math/widgets/number_keypad.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../../helpers/app_feedback_test_host.dart';

/// 定位键盘上的按键（避免与答案显示区同文本冲突）。
Finder key(String text) =>
    find.descendant(of: find.byType(NumberKeypad), matching: find.text(text));

Future<void> pumpDialog(
  WidgetTester tester, {
  required String problemText,
  required String correctAnswer,
  MathProblem? problem,
  bool worksheetQuestion = false,
  required void Function(bool? result) onResult,
}) async {
  // 默认 800x600 逻辑视口下 AlertDialog content 高度上限约 384，
  // 容纳不下四行键盘（约 256 + 题目 + 答案框），故设置更高视口。
  tester.view.physicalSize = const Size(800, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: FilledButton(
              onPressed: () async {
                final result = await showDialog<bool>(
                  context: context,
                  builder: (_) => MistakeRepracticeDialog(
                    problemText: problemText,
                    correctAnswer: correctAnswer,
                    problem: problem,
                    worksheetQuestion: worksheetQuestion,
                  ),
                );
                onResult(result);
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Future<void> tapKeys(WidgetTester tester, List<String> keys) async {
  for (final k in keys) {
    await tester.tap(key(k));
    await tester.pump();
  }
}

void main() {
  testWidgets('回练弹窗渲染 OCR 的 LaTeX 题面并识别 LaTeX 比较答案', (tester) async {
    bool? result;
    await pumpDialog(
      tester,
      problemText: r'$$ 7\times9\bigcirc40\div5 $$',
      correctAnswer: r'$$ \gt $$',
      onResult: (value) => result = value,
    );

    expect(find.byType(Math), findsOneWidget);
    expect(find.textContaining(r'$$'), findsNothing);
    expect(find.widgetWithText(FilledButton, '>'), findsOneWidget);
    expect(find.byType(NumberKeypad), findsNothing);

    await tester.tap(find.widgetWithText(FilledButton, '>'));
    await tester.pump();
    expect(find.text('回答正确！'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('LaTeX 包裹的小数答案仍显示小数点键并可判对', (tester) async {
    bool? result;
    await pumpDialog(
      tester,
      problemText: r'$$ 1 - 0.5 = ? $$',
      correctAnswer: r'$$ 0.5 $$',
      onResult: (value) => result = value,
    );

    expect(key('.'), findsOneWidget);
    await tapKeys(tester, ['0', '.', '5']);
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pump();
    expect(find.text('回答正确！'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('LaTeX 分数答案显示分数线键并可判对', (tester) async {
    await pumpDialog(
      tester,
      problemText: r'$$ \frac{1}{4} + \frac{1}{4} = ? $$',
      correctAnswer: r'\frac{1}{2}',
      onResult: (_) {},
    );

    expect(key('/'), findsOneWidget);
    await tapKeys(tester, ['1', '/', '2']);
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pump();
    expect(find.text('回答正确！'), findsOneWidget);
  });

  testWidgets('试卷比较题同时提供比较符和数字键盘小数点', (tester) async {
    bool? result;
    await pumpDialog(
      tester,
      problemText: r'$$ 7\times9\bigcirc40\div5 $$',
      correctAnswer: r'$$ \gt $$',
      worksheetQuestion: true,
      onResult: (value) => result = value,
    );

    expect(find.widgetWithText(FilledButton, '>'), findsOneWidget);
    expect(key('.'), findsOneWidget);
    expect(find.byType(NumberKeypad), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '>'));
    await tester.pump();
    expect(find.text('回答正确！'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('试卷普通数值答案即使是整数也提供小数点输入', (tester) async {
    bool? result;
    await pumpDialog(
      tester,
      problemText: '求 20 除以 4 的结果',
      correctAnswer: '5',
      worksheetQuestion: true,
      onResult: (value) => result = value,
    );

    expect(key('.'), findsOneWidget);
    await tapKeys(tester, ['5']);
    await tester.tap(find.byIcon(Icons.check_rounded));
    await tester.pump();
    expect(find.text('回答正确！'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('标准答案未确认时阻止从已存在的今日清单打开重练', (tester) async {
    final mistake = MathMistake(
      id: 'unconfirmed-worksheet-mistake',
      profileId: 'default',
      problemText: r'$$ 7\times9\bigcirc40\div5 $$',
      correctAnswer: '',
      userAnswer: '',
      problemType: 'worksheet',
      grade: 2,
      answerConfirmed: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        builder: appFeedbackTestBuilder,
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showMistakeRepractice(context, mistake),
              child: const Text('继续'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('继续'));
    await tester.pump();

    expect(find.byType(MistakeRepracticeDialog), findsNothing);
    expect(find.text('这道题的标准答案还未由家长确认，暂时不能回练'), findsOneWidget);
  });

  testWidgets('试卷错题从今日回练入口打开后带有关系符和小数点输入', (tester) async {
    final mistake = MathMistake(
      id: 'confirmed-worksheet-mistake',
      profileId: 'default',
      problemText: r'$$ 7\times9\bigcirc40\div5 $$',
      correctAnswer: r'$$ \gt $$',
      userAnswer: '<',
      problemType: 'worksheet',
      grade: 2,
      worksheetSourcesJson:
          '[{"worksheetId":"w","pageId":"p","questionId":"q"}]',
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: appFeedbackTestBuilder,
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showMistakeRepractice(context, mistake),
              child: const Text('继续'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('继续'));
    await tester.pumpAndSettle();

    expect(find.byType(MistakeRepracticeDialog), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '>'), findsOneWidget);
    expect(key('.'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('整除极值错题重练，40正确而44错误', (tester) async {
    final problem = MathProblem(
      operands: [NumberValue.fromInt(40), NumberValue.fromInt(5)],
      operators: const [Operator.divide],
      result: NumberValue.fromInt(40),
      mode: ProblemMode.maxMissing,
      grade: 2,
      missingIndex: 0,
      compareRelation: CompareRelation.lessThan,
      compareTarget: NumberValue.fromInt(9),
    );
    for (final answer in ['40', '44']) {
      bool? result;
      await pumpDialog(
        tester,
        problemText: problem.problemText,
        correctAnswer: problem.answerText,
        problem: problem,
        onResult: (value) => result = value,
      );
      await tapKeys(tester, answer.split(''));
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();
      expect(find.text(answer == '40' ? '回答正确！' : '还是答错了'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, answer == '40');
    }
  });

  testWidgets('双算式比较错题使用符号按钮并正确判分', (tester) async {
    final problem = MathProblem(
      operands: [NumberValue.fromInt(6), NumberValue.fromInt(1)],
      operators: const [Operator.multiply],
      rightOperands: [NumberValue.fromInt(54), NumberValue.fromInt(9)],
      rightOperators: const [Operator.divide],
      result: NumberValue.fromInt(6),
      mode: ProblemMode.tableCompare,
      grade: 2,
      compareRelation: CompareRelation.equal,
      compareTarget: NumberValue.fromInt(6),
    );
    bool? result;
    await pumpDialog(
      tester,
      problemText: problem.problemText,
      correctAnswer: problem.answerText,
      problem: problem,
      onResult: (value) => result = value,
    );
    expect(find.byType(NumberKeypad), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '='));
    await tester.pump();
    expect(find.text('回答正确！'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  for (final tens in ['7', '8']) {
    testWidgets('竖式重练仅填结果，十位 $tens 判分正确', (tester) async {
      final problem = MathProblem(
        operands: [NumberValue.fromInt(38), NumberValue.fromInt(45)],
        operators: const [Operator.add],
        result: NumberValue.fromInt(83),
        mode: ProblemMode.vertical,
        grade: 2,
      );
      bool? result;
      await pumpDialog(
        tester,
        problemText: problem.problemText,
        correctAnswer: '83',
        problem: problem,
        onResult: (value) => result = value,
      );
      expect(find.byKey(const ValueKey('vertical_regroup')), findsNothing);
      for (final field in [('ones', '3'), ('tens', tens)]) {
        await tester.tap(find.byKey(ValueKey('vertical_${field.$1}')));
        await tester.pump();
        await tapKeys(tester, [field.$2]);
      }
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();
      expect(find.text(tens == '8' ? '回答正确！' : '还是答错了'), findsOneWidget);
      if (tens == '7') expect(find.text('个位写 3，向十位进 1'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, tens == '8');
    });
  }

  group('MistakeRepracticeDialog 四种答案形态', () {
    testWidgets('余数答案 17…2 可输入并判对', (tester) async {
      bool? result;
      await pumpDialog(
        tester,
        problemText: '87 ÷ 5 = ?',
        correctAnswer: '17…2',
        onResult: (r) => result = r,
      );

      // 余数模式：应出现省略号键，不出现分数线/小数点/负号
      expect(key('…'), findsOneWidget);
      expect(key('/'), findsNothing);
      expect(key('.'), findsNothing);
      expect(key('-'), findsNothing);

      await tapKeys(tester, ['1', '7', '…', '2']);
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();

      expect(find.text('回答正确！'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('分数答案 5/6 可输入并判对', (tester) async {
      bool? result;
      await pumpDialog(
        tester,
        problemText: '1/2 + 1/3 = ?',
        correctAnswer: '5/6',
        onResult: (r) => result = r,
      );

      expect(key('/'), findsOneWidget);
      expect(key('…'), findsNothing);
      expect(key('-'), findsNothing);

      await tapKeys(tester, ['5', '/', '6']);
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();

      expect(find.text('回答正确！'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('负数答案 -15 可输入并判对', (tester) async {
      bool? result;
      await pumpDialog(
        tester,
        problemText: '-8 - 7 = ?',
        correctAnswer: '-15',
        onResult: (r) => result = r,
      );

      expect(key('-'), findsOneWidget);
      expect(key('/'), findsNothing);
      expect(key('.'), findsNothing);

      await tapKeys(tester, ['-', '1', '5']);
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();

      expect(find.text('回答正确！'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('小数答案 0.5 可输入并判对', (tester) async {
      bool? result;
      await pumpDialog(
        tester,
        problemText: '1 - 0.5 = ?',
        correctAnswer: '0.5',
        onResult: (r) => result = r,
      );

      expect(key('.'), findsOneWidget);
      expect(key('/'), findsNothing);
      expect(key('…'), findsNothing);
      expect(key('-'), findsNothing);

      await tapKeys(tester, ['0', '.', '5']);
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();

      expect(find.text('回答正确！'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('负分数答案 -5/6 时负号与分数线同现', (tester) async {
      await pumpDialog(
        tester,
        problemText: '-1/2 - 1/3 = ?',
        correctAnswer: '-5/6',
        onResult: (_) {},
      );

      expect(key('-'), findsOneWidget);
      expect(key('/'), findsOneWidget);
      expect(key('.'), findsNothing);
    });
  });

  group('MistakeRepracticeDialog 判定与取消契约', () {
    testWidgets('比较题直接选择关系符号并判对', (tester) async {
      bool? result;
      await pumpDialog(
        tester,
        problemText: '1 + 2 ○ 4',
        correctAnswer: '<',
        onResult: (r) => result = r,
      );
      await tester.tap(find.text('<'));
      await tester.pump();
      expect(find.text('回答正确！'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, true);
    });

    testWidgets('等价分数 2/4 与标准答案 1/2 判分一致', (tester) async {
      await pumpDialog(
        tester,
        problemText: '1/4 + 1/4 = ?',
        correctAnswer: '1/2',
        onResult: (_) {},
      );
      await tapKeys(tester, ['2', '/', '4']);
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();
      expect(find.text('回答正确！'), findsOneWidget);
    });

    testWidgets('答错显示正确答案并返回 false', (tester) async {
      bool? result;
      await pumpDialog(
        tester,
        problemText: '1/2 + 1/3 = ?',
        correctAnswer: '5/6',
        onResult: (r) => result = r,
      );

      await tapKeys(tester, ['5', '/', '7']);
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();

      expect(find.text('还是答错了'), findsOneWidget);
      expect(find.text('正确答案：5/6'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
    });

    testWidgets('取消返回 null', (tester) async {
      bool? result = false; // 哨兵值：区分「未返回」与「返回 null」
      await pumpDialog(
        tester,
        problemText: '87 ÷ 5 = ?',
        correctAnswer: '17…2',
        onResult: (r) => result = r,
      );

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(result, isNull);
    });

    testWidgets('答案为空时提交键不可用', (tester) async {
      await pumpDialog(
        tester,
        problemText: '87 ÷ 5 = ?',
        correctAnswer: '17…2',
        onResult: (_) {},
      );

      // 输入后删除，回到空串
      await tapKeys(tester, ['1']);
      await tester.tap(find.byIcon(Icons.backspace_outlined));
      await tester.pump();

      // 空答案提交不产生判定
      await tester.tap(find.byIcon(Icons.check_rounded));
      await tester.pump();
      expect(find.text('回答正确！'), findsNothing);
      expect(find.text('还是答错了'), findsNothing);
    });
  });
}
