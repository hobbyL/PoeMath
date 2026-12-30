import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_guidance.dart';

import '../../../helpers/picture_story_fixture.dart';

void main() {
  testWidgets('逐问观察与自由讲述可切换，帮手仅在主动展开时显示原题提示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    var guided = true;
    var question = 0;
    var used = 0;
    final prompt = pictureStoryFixture();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => SingleChildScrollView(
              padding: const EdgeInsets.all(SpacingTokens.md),
              child: Column(
                children: [
                  PictureStoryGuidance(
                    prompt: prompt,
                    guided: guided,
                    questionIndex: question,
                    answeredQuestionIndices: const {0},
                    hasUnassignedNarration: true,
                    busy: false,
                    onQuestionChanged: (value) =>
                        setState(() => question = value),
                    onModeChanged: (value) => setState(() => guided = value),
                  ),
                  PictureStoryLanguageHelp(
                    prompt: prompt,
                    canViewReference: false,
                    onUsed: () => used++,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final titleRect = tester.getRect(find.text(prompt.title));
    final modesRect = tester.getRect(find.byType(SegmentedButton<bool>));
    final questionModeRect = tester.getRect(find.text('逐题回答'));
    final fullModeRect = tester.getRect(find.text('自由讲述'));
    expect(titleRect.center.dy, closeTo(modesRect.center.dy, 1));
    expect(titleRect.right, lessThan(modesRect.left));
    expect(
      questionModeRect.left - modesRect.left,
      greaterThanOrEqualTo(SpacingTokens.sm),
    );
    expect(
      modesRect.right - fullModeRect.right,
      greaterThanOrEqualTo(SpacingTokens.sm),
    );
    expect(find.text(prompt.levelLabel), findsNothing);
    expect(find.text(prompt.theme), findsNothing);
    expect(find.text(prompt.questions.first), findsOneWidget);
    expect(find.text(prompt.questions.last), findsNothing);
    expect(find.text('已单独回答 1/${prompt.questions.length} 题'), findsOneWidget);
    expect(find.text('这道题已有回答，可以继续补充。'), findsOneWidget);
    expect(find.text('另有未关联到单题的讲述，仍会交给 AI 一起参考。'), findsOneWidget);
    final answeredStatus = tester.widget<Text>(find.text('这道题已有回答，可以继续补充。'));
    expect(answeredStatus.style?.fontSize, TypographyTokens.fsLabel);
    final questionSemantics = tester.getSemantics(
      find.text(prompt.questions.first),
    );
    expect(questionSemantics.label, prompt.questions.first);
    expect(questionSemantics.flagsCollection.isLiveRegion, isTrue);
    final progressRect = tester.getRect(
      find.text('观察问题 1/${prompt.questions.length}'),
    );
    final previousButton = find.ancestor(
      of: find.text('上一问'),
      matching: find.byType(TextButton),
    );
    final nextButton = find.ancestor(
      of: find.text('下一问'),
      matching: find.byType(TextButton),
    );
    final previousButtonRect = tester.getRect(previousButton);
    final nextButtonRect = tester.getRect(nextButton);
    expect(previousButtonRect.center.dy, closeTo(progressRect.center.dy, 1));
    expect(nextButtonRect.center.dy, closeTo(progressRect.center.dy, 1));
    expect(progressRect.right, lessThan(previousButtonRect.left));
    expect(nextButtonRect.left, closeTo(previousButtonRect.right, .01));
    expect(nextButtonRect.right, closeTo(modesRect.right, .01));
    expect(
      previousButtonRect.height,
      greaterThanOrEqualTo(SpacingTokens.minTapTarget),
    );
    expect(
      nextButtonRect.height,
      greaterThanOrEqualTo(SpacingTokens.minTapTarget),
    );
    expect(
      tester.getRect(find.text(prompt.questions.first)).top,
      greaterThan(nextButtonRect.bottom),
    );
    final nextLabelRect = tester.getRect(find.text('下一问'));
    final nextIconRect = tester.getRect(find.byIcon(Icons.chevron_right));
    final previousLabelRect = tester.getRect(find.text('上一问'));
    expect(
      nextLabelRect.left - previousLabelRect.right,
      lessThanOrEqualTo(SpacingTokens.sm),
    );
    expect(nextIconRect.center.dy, closeTo(nextLabelRect.center.dy, 1));
    expect(nextIconRect.left, greaterThan(nextLabelRect.right));
    expect(nextIconRect.right, closeTo(modesRect.right, .01));
    expect(
      tester
          .getSemantics(nextButton)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    await tester.tap(find.text('下一问'));
    await tester.pump();
    expect(find.text(prompt.questions.last), findsOneWidget);
    expect(find.text(prompt.questions.first), findsNothing);
    await tester.tap(find.text('自由讲述'));
    await tester.pump();
    expect(find.text(prompt.questions.first), findsOneWidget);
    expect(find.text(prompt.questions.last), findsOneWidget);
    expect(find.text(prompt.reference), findsNothing);
    expect(find.text(prompt.sceneFacts.single).hitTestable(), findsNothing);
    await tester.ensureVisible(find.text('观察线索'));
    await tester.tap(find.text('观察线索'));
    await tester.pumpAndSettle();
    expect(find.text(prompt.sceneFacts.single).hitTestable(), findsOneWidget);
    expect(used, 1);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('把话说完整'));
    await tester.pumpAndSettle();
    final expandedHint = tester.widget<Text>(find.text('想想“谁、在哪里、做什么”。'));
    final expandedTitle = tester.widget<Text>(find.text('把话说完整'));
    expect(expandedTitle.style?.fontSize, TypographyTokens.fsBodySmall);
    expect(expandedHint.style?.fontSize, TypographyTokens.fsLabel);
    final firstHint = tester.getRect(find.text('想想“谁、在哪里、做什么”。'));
    final secondHint = tester.getRect(find.text('图中有……正在……'));
    expect(
      secondHint.top - firstHint.bottom,
      lessThanOrEqualTo(SpacingTokens.xs),
    );
    semantics.dispose();
  });

  for (final size in [const Size(320, 900), const Size(900, 320)]) {
    testWidgets('窄屏和横屏双倍字号下提示可读且按钮自然换行 $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final prompt = pictureStoryFixture();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(SpacingTokens.md),
              child: Column(
                children: [
                  PictureStoryGuidance(
                    prompt: prompt,
                    guided: true,
                    questionIndex: 0,
                    answeredQuestionIndices: const {},
                    hasUnassignedNarration: false,
                    busy: true,
                    onQuestionChanged: (_) => fail('忙碌时不能换问题'),
                    onModeChanged: (_) => fail('忙碌时不能换练法'),
                  ),
                  PictureStoryLanguageHelp(
                    prompt: prompt,
                    canViewReference: true,
                    onUsed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final modesRect = tester.getRect(find.byType(SegmentedButton<bool>));
      final nextButtonRect = tester.getRect(
        find.ancestor(of: find.text('下一问'), matching: find.byType(TextButton)),
      );
      expect(nextButtonRect.right, closeTo(modesRect.right, .01));
      await tester.ensureVisible(find.text('看看另一种说法'));
      await tester.tap(find.text('看看另一种说法'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text(prompt.reference));
      expect(find.text(prompt.reference).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
