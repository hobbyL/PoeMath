import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_feedback.dart';

import '../../../helpers/picture_story_feedback_fixture.dart';

String _feedback(List<Map<String, Object?>> questions) {
  const answer = '孩子在踢球。';
  final value = pictureStoryFeedbackFixture(
    answer: answer,
    questionCount: questions.length,
  );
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
  testWidgets('点评内容和分项标题使用小字字号', (tester) async {
    await _mount(
      tester,
      _feedback([
        {'coverage': 'partial', 'reason': '可以再补充相关细节。'},
      ]),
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
    expect(find.text('你的原话：“孩子在踢球。”'), findsNWidgets(3));
    expect(find.text('这句提供了表达的依据。'), findsNWidgets(3));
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
