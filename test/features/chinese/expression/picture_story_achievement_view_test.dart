import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_achievement_view.dart';

void main() {
  testWidgets('达标结论与 AI 点评文案分开展示', (tester) async {
    tester.view.physicalSize = const Size(640, 320);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.resolve(subject: subject, brightness: brightness),
            home: Scaffold(
              body: ListView(
                children: [
                  PictureStoryAchievementView(
                    feedbackJson: jsonEncode({'achievementStatus': 'notMet'}),
                  ),
                  const Text('AI 表达点评'),
                  const Text('根据图片与文字给出建议。'),
                ],
              ),
            ),
          ),
        );

        expect(find.text('达标情况'), findsOneWidget);
        expect(find.text('未达标'), findsOneWidget);
        expect(find.text('AI 表达点评'), findsOneWidget);
        expect(find.text('根据图片与文字给出建议。'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('旧结果显示未评估，不猜测达标状态', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: PictureStoryAchievementView(
            feedbackJson: '{"source":"vision","summary":"旧点评"}',
          ),
        ),
      ),
    );

    expect(find.text('未评估'), findsOneWidget);
    expect(find.text('这条记录没有保存达标结果。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
