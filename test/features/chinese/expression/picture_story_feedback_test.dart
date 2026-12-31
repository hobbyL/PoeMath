import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/picture_story_local_evaluator.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_achievement_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_feedback.dart';

import '../../../helpers/picture_story_feedback_fixture.dart';
import '../../../helpers/picture_story_fixture.dart';

String _feedback(
  List<Map<String, Object?>> questions, {
  Map<String, String> dimensionStatuses = const {},
}) {
  const answer = '孩子在踢球。';
  final value = pictureStoryFeedbackFixture(
    answer: answer,
    questionCount: questions.length,
  );
  for (final dimension in value['dimensions']! as List<Map<String, Object?>>) {
    dimension['status'] = dimensionStatuses[dimension['id']] ?? 'met';
  }
  value['questions'] = [
    for (final (index, question) in questions.indexed)
      {
        'id': '${index + 1}',
        'status': 'developing',
        'evidence': '',
        ...question,
      },
  ];
  return jsonEncode({
    ...value,
    'source': 'vision',
    'answer': answer,
    'prompts': [for (var i = 0; i < questions.length; i++) '第 ${i + 1} 个问题'],
  });
}

Future<void> _mount(WidgetTester tester, String feedbackJson) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PictureStoryFeedback(feedbackJson: feedbackJson),
          ),
        ),
      ),
    );

void main() {
  testWidgets('AI点评只显示待补充项，内容和分项标题使用小字字号', (tester) async {
    await _mount(
      tester,
      _feedback(
        [
          {'coverage': 'partial', 'reason': '可以再补充相关细节。'},
        ],
        dimensionStatuses: const {'picture': 'developing'},
      ),
    );

    for (final text in ['你说清了地点。再补充一个动作。', '你的原话：“孩子在踢球。”', '这句提供了表达的依据。']) {
      final widget = tester.widget<Text>(find.text(text).first);
      expect(widget.style?.fontSize, TypographyTokens.fsLabel, reason: text);
    }
    for (final text in ['AI 表达点评', '画面是否符合', '问题回应：部分回应']) {
      final widget = tester.widget<Text>(find.text(text).first);
      expect(
        widget.style?.fontSize,
        TypographyTokens.fsBodySmall,
        reason: text,
      );
    }
    expect(find.text('问题是否回应'), findsNothing);
    expect(find.text('表达是否清楚'), findsNothing);
    expect(find.text('问题回应：已回应'), findsNothing);
  });

  testWidgets('评审关闭的空反馈不显示达标状态或点评', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              PictureStoryAchievementView(feedbackJson: ''),
              PictureStoryFeedback(feedbackJson: ''),
            ],
          ),
        ),
      ),
    );

    expect(find.text('达标情况'), findsNothing);
    expect(find.text('AI 表达点评'), findsNothing);
    expect(find.text('练习记录'), findsNothing);
  });

  testWidgets('符合的维度和已回应问题不展示', (tester) async {
    await _mount(
      tester,
      _feedback([
        {
          'coverage': 'answered',
          'status': 'met',
          'evidence': '孩子在踢球。',
          'reason': '已经回应。',
        },
        {'coverage': 'missing', 'status': 'developing', 'reason': '可以回答第二个问题。'},
      ]),
    );

    expect(find.text('AI 表达点评'), findsOneWidget);
    expect(find.text('画面是否符合'), findsNothing);
    expect(find.text('问题是否回应'), findsNothing);
    expect(find.text('表达是否清楚'), findsNothing);
    expect(find.text('第 1 个问题'), findsNothing);
    expect(find.text('第 2 个问题'), findsOneWidget);
    expect(find.text('问题回应：未回应'), findsOneWidget);
    expect(find.text('问题回应：已回应'), findsNothing);
  });

  testWidgets('全部符合时只保留整体点评，不列出合格分项', (tester) async {
    await _mount(
      tester,
      _feedback([
        {
          'coverage': 'answered',
          'status': 'met',
          'evidence': '孩子在踢球。',
          'reason': '已经回应。',
        },
      ]),
    );

    expect(find.text('AI 表达点评'), findsOneWidget);
    expect(find.text('你说清了地点。再补充一个动作。'), findsOneWidget);
    expect(find.text('画面是否符合'), findsNothing);
    expect(find.text('问题是否回应'), findsNothing);
    expect(find.text('表达是否清楚'), findsNothing);
    expect(find.text('第 1 个问题'), findsNothing);
    expect(find.text('问题回应：已回应'), findsNothing);
  });

  testWidgets('本地点评保留命中原话，不重复显示画面分项', (tester) async {
    final raw = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: '小猫坐在窗前。',
    );
    await _mount(tester, raw);

    expect(find.text('点评'), findsOneWidget);
    expect(find.text('本地表达点评'), findsNothing);
    expect(find.text('AI 表达点评'), findsNothing);
    expect(find.text('画面是否符合'), findsNothing);
    expect(find.text('问题是否回应'), findsNothing);
    expect(find.text('你的原话：“小猫坐在窗前。”'), findsOneWidget);
    expect(find.textContaining('漏答其他引导题不会影响达标。'), findsOneWidget);
    expect(find.textContaining('本地规则只检查'), findsNothing);
  });

  testWidgets('未达标的本地点评说明规则未匹配并给出题图事实示例', (tester) async {
    final raw = PictureStoryLocalEvaluator.evaluate(
      prompt: pictureStoryFixture(),
      answer: '我今天很开心。',
    );
    await _mount(tester, raw);

    expect(find.text('点评'), findsOneWidget);
    expect(find.textContaining('本地规则暂时没能把你的说法和题目事实对应起来。'), findsOneWidget);
    expect(find.textContaining('题目记录的一条具体事实是：“小猫坐在窗前”。'), findsOneWidget);
    expect(find.text('画面是否符合'), findsNothing);
    expect(find.textContaining('本地规则只检查'), findsNothing);
  });

  testWidgets('未回应状态省略同义短理由，包括该问题和句末标点', (tester) async {
    const reasons = [
      '未回应该问题',
      '未回应该问题。',
      '没有回应这个问题！',
      '未回答本题',
      '未回应',
      '未回应问题',
      '没有回应问题',
      '没有回答该问题。',
    ];
    await _mount(
      tester,
      _feedback([
        for (final reason in reasons) {'coverage': 'missing', 'reason': reason},
      ]),
    );

    expect(find.text('问题回应：未回应'), findsNWidgets(reasons.length));
    for (final reason in reasons) {
      expect(find.text(reason), findsNothing, reason: reason);
    }
    expect(find.textContaining('表达质量：'), findsNothing);
    expect(find.text('你的原话：“孩子在踢球。”'), findsNothing);
    expect(find.text('这句提供了表达的依据。'), findsNothing);
  });

  testWidgets('保留具体建议与旧点评理由，不因含有未回应就删除', (tester) async {
    const detailedReason = '未回应该问题，可以先说说足球飞向哪里。';
    await _mount(
      tester,
      _feedback([
        {'coverage': 'missing', 'reason': detailedReason},
        {'reason': '未回应该问题'},
        {'coverage': 'partial', 'reason': '没有回应问题'},
      ]),
    );

    expect(find.text('问题回应：未回应'), findsOneWidget);
    expect(find.text('问题回应：部分回应'), findsOneWidget);
    expect(find.text(detailedReason), findsOneWidget);
    expect(find.text('未回应该问题'), findsOneWidget);
    expect(find.text('没有回应问题'), findsOneWidget);
  });
}
