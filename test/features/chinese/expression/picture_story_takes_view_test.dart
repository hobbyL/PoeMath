import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_takes_view.dart';

void main() {
  testWidgets('折叠模式默认收起并且同一时刻只展开一段', (tester) async {
    final now = DateTime(2026, 11, 17);
    final record =
        PictureStoryPracticeRecord(
          id: 'collapsible-record',
          profileId: 'default',
          promptId: 'prompt',
          promptVersion: 1,
          startedAt: now,
          completedAt: now,
          status: 'completed',
          segmentsJson: '[]',
        )..setSegments(const [
          PictureStorySegment(
            id: 'segment-1',
            position: 0,
            audioPath: '/segment-1.wav',
            durationSeconds: 3,
            transcript: '第一段的表达',
            questionIndex: 0,
          ),
          PictureStorySegment(
            id: 'segment-2',
            position: 1,
            audioPath: '/segment-2.wav',
            durationSeconds: 5,
            transcript: '第二段的表达',
            questionIndex: 1,
          ),
        ]);
    PictureStorySegment? played;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PictureStoryTakesView(
              record: record,
              playingId: null,
              collapsibleSegments: true,
              questionTitles: const ['第一道题？', '第二道题？'],
              onPlay: (segment) => played = segment,
              onSelectionChanged: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('第一道题？'), findsOneWidget);
    expect(find.text('第二道题？'), findsOneWidget);
    expect(find.text('第一段的表达'), findsNothing);
    expect(find.text('第二段的表达'), findsNothing);
    expect(find.text('第 1 段录音'), findsNothing);

    await tester.tap(find.text('第一道题？'));
    await tester.pumpAndSettle();
    expect(find.text('第一段的表达'), findsOneWidget);
    final firstSection = tester.widget<ExpansionTile>(
      find.widgetWithText(ExpansionTile, '第一道题？'),
    );
    final firstAnswer = tester.widget<Text>(find.text('第一段的表达'));
    expect(
      (firstSection.title as Text).style,
      Theme.of(tester.element(find.text('第一道题？'))).textTheme.bodySmall
          ?.copyWith(fontSize: TypographyTokens.fsBodySmall),
    );
    expect(firstAnswer.style, isNotNull);
    expect(firstAnswer.style?.fontSize, TypographyTokens.fsLabel);
    expect(find.text('第 1 段录音'), findsOneWidget);
    await tester.tap(find.text('第 1 段录音'));
    expect(played?.id, 'segment-1');

    await tester.tap(find.text('第二道题？'));
    await tester.pumpAndSettle();
    expect(find.text('第一段的表达'), findsNothing);
    expect(find.text('第 1 段录音'), findsNothing);
    expect(find.text('第二段的表达'), findsOneWidget);
    expect(find.text('第 2 段录音'), findsOneWidget);
    await tester.tap(find.text('第 2 段录音'));
    expect(played?.id, 'segment-2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('整段答案与分段转写不一致时优先显示整段并保留原录音入口', (tester) async {
    final now = DateTime(2026, 11, 17);
    final record =
        PictureStoryPracticeRecord(
          id: 'edited-answer-record',
          profileId: 'default',
          promptId: 'prompt',
          promptVersion: 1,
          startedAt: now,
          completedAt: now,
          status: 'completed',
          segmentsJson: '[]',
        )..setSegments(const [
          PictureStorySegment(
            id: 'stale-audio',
            position: 0,
            audioPath: '/stale.wav',
            durationSeconds: 4,
            transcript: '已过期的录音转写',
          ),
        ]);
    record.answerText = '重评后保存的完整表达';
    PictureStorySegment? played;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PictureStoryTakesView(
              record: record,
              playingId: null,
              collapsibleSegments: true,
              onPlay: (segment) => played = segment,
              onSelectionChanged: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('当前保存的完整表达'), findsOneWidget);
    expect(find.text('重评后保存的完整表达'), findsNothing);
    expect(find.text('已过期的录音转写'), findsNothing);
    expect(find.text('原录音片段'), findsOneWidget);
    expect(find.text('第 1 段录音'), findsOneWidget);
    await tester.tap(find.text('第 1 段录音'));
    expect(played?.id, 'stale-audio');

    await tester.tap(find.text('当前保存的完整表达'));
    await tester.pumpAndSettle();
    expect(find.text('重评后保存的完整表达'), findsOneWidget);
    expect(find.text('已过期的录音转写'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自由讲述详情默认展开唯一回答项并合并多段表达', (tester) async {
    final now = DateTime(2026, 11, 17);
    final record =
        PictureStoryPracticeRecord(
          id: 'free-detail-record',
          profileId: 'default',
          promptId: 'prompt',
          promptVersion: 1,
          startedAt: now,
          completedAt: now,
          status: 'completed',
          segmentsJson: '[]',
        )..setSegments(const [
          PictureStorySegment(
            id: 'free-1',
            position: 0,
            audioPath: '/free-1.wav',
            durationSeconds: 3,
            transcript: '自由讲述第一段',
          ),
          PictureStorySegment(
            id: 'free-2',
            position: 1,
            audioPath: '/free-2.wav',
            durationSeconds: 4,
            transcript: '自由讲述补充内容',
          ),
        ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PictureStoryTakesView(
              record: record,
              playingId: null,
              collapsibleSegments: true,
              questionTitles: const ['题目一'],
              onPlay: (_) {},
              onSelectionChanged: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ExpansionTile, '自由讲述'), findsOneWidget);
    expect(find.text('自由讲述第一段').hitTestable(), findsOneWidget);
    expect(find.text('自由讲述补充内容').hitTestable(), findsOneWidget);
    expect(find.text('第 1 段录音').hitTestable(), findsOneWidget);
    expect(find.text('第 2 段录音').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一题的多段回答合并在同一个题目折叠项中', (tester) async {
    final now = DateTime(2026, 11, 17);
    final record =
        PictureStoryPracticeRecord(
          id: 'same-question-record',
          profileId: 'default',
          promptId: 'prompt',
          promptVersion: 1,
          startedAt: now,
          completedAt: now,
          status: 'completed',
          segmentsJson: '[]',
        )..setSegments(const [
          PictureStorySegment(
            id: 'same-question-1',
            position: 0,
            audioPath: '/same-question-1.wav',
            durationSeconds: 3,
            transcript: '第一次回答',
            questionIndex: 0,
          ),
          PictureStorySegment(
            id: 'same-question-2',
            position: 1,
            audioPath: '/same-question-2.wav',
            durationSeconds: 4,
            transcript: '补充回答',
            questionIndex: 0,
          ),
          PictureStorySegment(
            id: 'other-question',
            position: 2,
            audioPath: '/other-question.wav',
            durationSeconds: 5,
            transcript: '另一题回答',
            questionIndex: 1,
          ),
        ]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PictureStoryTakesView(
              record: record,
              playingId: null,
              collapsibleSegments: true,
              questionTitles: const ['第一道题？', '第二道题？'],
              onPlay: (_) {},
              onSelectionChanged: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.widgetWithText(ExpansionTile, '第一道题？'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, '第二道题？'), findsOneWidget);
    await tester.tap(find.text('第一道题？'));
    await tester.pumpAndSettle();
    expect(find.text('第一次回答'), findsOneWidget);
    expect(find.text('补充回答'), findsOneWidget);
    expect(find.text('第 1 段录音'), findsOneWidget);
    expect(find.text('第 2 段录音'), findsOneWidget);
    expect(find.text('另一题回答'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换遍次配对各自文字点评和录音，比较时可展开原修订记录', (tester) async {
    final now = DateTime(2026, 11, 17);
    const firstSegment = PictureStorySegment(
      id: 'first-audio',
      position: 0,
      audioPath: '/first.wav',
      durationSeconds: 5,
      transcript: '第一遍原表达',
    );
    const secondSegment = PictureStorySegment(
      id: 'second-audio',
      position: 0,
      audioPath: '/second.wav',
      durationSeconds: 7,
      transcript: '第二遍原表达',
    );
    final first = PictureStoryTake(
      id: 'take-1',
      startedAt: now,
      completedAt: now,
      segments: [firstSegment],
      answerText: '第一遍修改后的表达',
      feedbackJson: '{"achievementStatus":"notMet","text":"第一遍点评"}',
      totalDurationSeconds: 5,
      usedHints: false,
      revisionsJson: jsonEncode([
        PictureStoryAnswerRevision(
          answer: '第一遍原表达',
          feedbackJson: '{"achievementStatus":"pending","text":"第一遍原点评"}',
          createdAt: now,
        ).toJson(),
        PictureStoryAnswerRevision(
          answer: '第一遍修改后的表达',
          feedbackJson: '{"achievementStatus":"met","text":"第一遍修改点评"}',
          createdAt: now,
        ).toJson(),
      ]),
    );
    final record = PictureStoryPracticeRecord(
      id: 'practice',
      profileId: 'default',
      promptId: 'prompt',
      promptVersion: 1,
      startedAt: now,
      completedAt: now,
      status: 'completed',
      segmentsJson: '[]',
      feedbackJson: '{"achievementStatus":"met","text":"第二遍点评"}',
      revisionsJson: '[]',
    )..setSegments([secondSegment]);
    record.retellingStateJson = jsonEncode(
      PictureStoryRetellingState(
        archived: [first],
        currentId: 'take-2',
        currentStartedAt: now,
        currentCompletedAt: now,
      ).toJson(),
    );
    var changed = 0;
    PictureStorySegment? played;
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            key: const PageStorageKey('picture-story-result'),
            controller: scrollController,
            children: [
              ColoredCard(
                color: ThemeData().colorScheme.primary,
                child: PictureStoryTakesView(
                  record: record,
                  playingId: null,
                  onPlay: (segment) => played = segment,
                  onSelectionChanged: () => changed++,
                ),
              ),
              const SizedBox(height: 1000),
            ],
          ),
        ),
      ),
    );

    expect(find.text('第二遍原表达'), findsOneWidget);
    expect(find.text('第二遍点评'), findsOneWidget);
    expect(find.text('达标'), findsOneWidget);
    expect(find.text('第一遍修改后的表达'), findsNothing);
    // 先保存页面滚动位置，再切到含历史折叠区的遍次。
    scrollController.jumpTo(1);
    await tester.pumpAndSettle();
    scrollController.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 遍'));
    await tester.pumpAndSettle();
    expect(find.text('第一遍修改后的表达'), findsOneWidget);
    expect(find.text('第一遍点评'), findsOneWidget);
    expect(find.text('未达标'), findsOneWidget);
    expect(find.text('第 1 段录音'), findsOneWidget);
    expect(changed, 1);

    await tester.ensureVisible(find.text('第 1 段录音'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第 1 段录音'));
    expect(played!.id, firstSegment.id);
    expect(played!.audioPath, firstSegment.audioPath);
    await tester.ensureVisible(find.text('比较两遍表达'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('比较两遍表达'));
    await tester.pumpAndSettle();
    expect(find.text('第一遍修改后的表达'), findsOneWidget);
    expect(find.text('第二遍原表达'), findsOneWidget);
    await tester.ensureVisible(find.text('这一遍的文字修改记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('这一遍的文字修改记录'));
    await tester.pumpAndSettle();
    expect(find.text('第一遍原表达'), findsOneWidget);
    expect(find.text('第一遍原点评'), findsOneWidget);
    expect(find.text('待评估'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
