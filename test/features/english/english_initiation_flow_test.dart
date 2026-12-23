import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/services/speech/speech_audio_recorder.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_initiation_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/initiation/initiation_course_page.dart';
import 'package:poemath/features/english/initiation/initiation_history_page.dart';
import 'package:poemath/features/english/initiation/initiation_lesson_page.dart';
import 'package:poemath/features/english/initiation/initiation_practice_page.dart';
import 'package:poemath/features/english/initiation/initiation_providers.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/english_fixture.dart';
import '../../helpers/narration_fakes.dart';

class _Recorder implements SpeechAudioRecorder {
  final stream = StreamController<Uint8List>.broadcast();
  bool started = false;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<Stream<Uint8List>> startStream() async {
    started = true;
    return stream.stream;
  }

  @override
  Future<void> stop() async {
    started = false;
  }

  @override
  Future<void> cancel() async {
    started = false;
  }

  @override
  Future<void> dispose() async {
    await stream.close();
  }
}

class _RetryRepository extends EnglishInitiationRepository {
  int saves = 0;
  @override
  Future<void> completePractice(
    EnglishInitiationCourse c,
    EnglishAttempt a, {
    required Set<String> heardIds,
    required String? voiceKey,
  }) async {
    await super.completePractice(c, a, heardIds: heardIds, voiceKey: voiceKey);
    if (++saves == 1) throw StateError('已写入，模拟返回中断，请重试');
  }
}

void main() {
  late EnglishInitiationCourse course;
  late EnglishInitiationRepository repo;
  setUp(() async {
    await setUpHiveForTesting();
    course = EnglishInitiationCourse.fromJson(
      jsonDecode(
        File('assets/data/english_initiation.json').readAsStringSync(),
      ),
    );
    repo = EnglishInitiationRepository();
  });
  tearDown(tearDownHiveForWidgetTesting);
  Future<void> settle(WidgetTester tester) async {
    await drainHiveWritesForTesting(tester);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    Size size = const Size(390, 844),
    double scale = 1,
    AppSubject subject = AppSubject.poem,
    Brightness brightness = Brightness.light,
    List<Override> extraOverrides = const [],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          initiationCourseProvider.overrideWith((ref) async => course),
          initiationRepositoryProvider.overrideWithValue(repo),
          englishVoiceProvider.overrideWith((ref) => null),
          ...extraOverrides,
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          builder: (context, child) => appFeedbackTestHost(
            MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
          ),
          home: page,
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(finder));
    await settle(tester);
  }

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    final elapsed = Stopwatch()..start();
    while (!ready() && elapsed.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue, reason: '异步录音写入必须完成');
    await settle(tester);
  }

  void reset(WidgetTester tester) {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> reachQuestions() async {
    final l = course.lessons.first;
    for (final s in l.steps.take(l.steps.length - 1)) {
      await repo.completeStep(course, l.id, s.id);
    }
  }

  final complete = find.byKey(const ValueKey('initiation-complete-step'));

  testWidgets('主题单元状态随真实步骤更新，学完整个单元才解锁下一单元', (tester) async {
    reset(tester);
    final first = course.units.first, second = course.units[1];
    Finder unit(String id) => find.byKey(ValueKey('initiation-unit-$id'));
    Finder status(String id, String text) =>
        find.descendant(of: unit(id), matching: find.text(text));

    await show(tester, const EnglishInitiationCoursePage());
    expect(status(first.id, '可学习'), findsOneWidget);
    expect(status(first.id, '0 / 4课学过\n${first.goal}'), findsOneWidget);
    expect(status(second.id, '未解锁'), findsOneWidget);
    expect(
      find.descendant(
        of: unit(second.id),
        matching: find.byIcon(Icons.lock_outline),
      ),
      findsOneWidget,
    );

    final lesson = course.lessons.first;
    await tester.runAsync(
      () => repo.completeStep(course, lesson.id, lesson.steps.first.id),
    );
    await settle(tester);
    expect(status(first.id, '学习中'), findsOneWidget);
    expect(status(second.id, '未解锁'), findsOneWidget);

    await tester.runAsync(() async {
      for (final step in lesson.steps.skip(1)) {
        await repo.completeStep(course, lesson.id, step.id);
      }
    });
    await settle(tester);
    expect(status(first.id, '学习中'), findsOneWidget);
    expect(status(first.id, '1 / 4课学过\n${first.goal}'), findsOneWidget);
    expect(status(second.id, '未解锁'), findsOneWidget);

    await tester.runAsync(() async {
      for (final id in first.lessonIds.skip(1)) {
        final l = course.lesson(id)!;
        for (final step in l.steps) {
          await repo.completeStep(course, id, step.id);
        }
      }
    });
    await settle(tester);
    expect(status(first.id, '已学完'), findsOneWidget);
    expect(status(first.id, '4 / 4课学过\n${first.goal}'), findsOneWidget);
    expect(status(second.id, '可学习'), findsOneWidget);
    expect(
      find.descendant(
        of: unit(second.id),
        matching: find.byIcon(Icons.lock_outline),
      ),
      findsNothing,
    );
    expect(status(course.units[2].id, '未解锁'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未主动完成不解锁；学习步骤、角色和句次恢复，无音色仍能学完', (tester) async {
    reset(tester);
    final l = course.lessons.first;
    await show(tester, EnglishInitiationLessonPage(lessonId: l.id));
    expect(repo.load(course).lessonStates, isEmpty);
    expect(repo.load(course).studyItems, isNotEmpty);
    await tap(tester, find.byTooltip('本课步骤'));
    expect(find.text('完成前一步后解锁'), findsWidgets);
    await tap(tester, find.text('听懂词句'));
    await tap(tester, complete);
    expect(initiationCompletedSteps(course, repo.load(course), l), 1);
    await tap(tester, find.text('逐句跟读'));
    await tap(tester, find.text('下一句／跳过'));
    expect(find.text('当前第2句 · Sam'), findsOneWidget);
    await show(tester, EnglishInitiationLessonPage(lessonId: l.id));
    expect(find.text('当前第2句 · Sam'), findsOneWidget);
    expect(
      repo.load(course).studyItems.values.every((v) => v.heardAt == null),
      isTrue,
    );
    for (var i = 1; i < l.steps.length; i++) {
      await tap(tester, complete);
    }
    expect(find.text('本课学过了'), findsOneWidget);
    expect(
      initiationContinue(course, repo.load(course))?.id,
      course.lessons[1].id,
    );
    expect(repo.load(course).attempts.single.kind, 'study');
    expect(tester.takeException(), isNull);
  });

  testWidgets('未解锁课时及练习深链拒绝，保持进度', (tester) async {
    reset(tester);
    final id = course.lessons[5].id;
    await show(tester, EnglishInitiationLessonPage(lessonId: id));
    expect(find.text('这节课还未解锁'), findsOneWidget);
    await show(tester, EnglishInitiationPracticePage(lessonId: id));
    expect(find.text('当前练习不可用'), findsOneWidget);
    expect(repo.load(course).attempts, isEmpty);
  });

  testWidgets('跳过听力、提示后作答和断点恢复分别记录，结束不推进课时', (tester) async {
    reset(tester);
    await tester.runAsync(reachQuestions);
    final l = course.lessons.first;
    await show(tester, EnglishInitiationPracticePage(lessonId: l.id));
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认答案'))
          .onPressed,
      isNull,
    );
    await tap(tester, find.text('先听声音'));
    expect(find.text('请先在音频设置中配置英语朗读音色。'), findsOneWidget);
    expect(repo.load(course).reviews, isEmpty);
    await tap(tester, find.text('跳过这题'));
    await tap(tester, find.text('下一题'));
    await tap(tester, find.text('查看材料提示'));
    final q = l.questions[1];
    await tap(
      tester,
      find.byKey(ValueKey('initiation-option-${q.answerOptionIds.single}')),
    );
    await show(tester, EnglishInitiationPracticePage(lessonId: l.id));
    expect(find.text('2 / 4'), findsOneWidget);
    await tap(tester, find.text('确认答案'));
    expect(find.text('提示后完成'), findsOneWidget);
    await tap(tester, find.text('结束并保存已答题目'));
    expect(find.text('练习已保存'), findsOneWidget);
    final a = repo.load(course).attempts.single;
    expect(a.correct, 0);
    expect(a.answers.first.skipped, isTrue);
    expect(a.answers.last.hinted, isTrue);
    expect(initiationCompleted(course, repo.load(course)), 0);
    await show(tester, const EnglishInitiationHistoryPage());
    expect(find.text(q.explanation), findsOneWidget);
    expect(
      find.text('我的选择：${q.options[q.answerOptionIds.single]}'),
      findsOneWidget,
    );
    expect(find.textContaining('参考答案：'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交已写入但返回中断后重试，结算身份和耗时不变', (tester) async {
    reset(tester);
    repo = _RetryRepository();
    await tester.runAsync(reachQuestions);
    await show(
      tester,
      EnglishInitiationPracticePage(lessonId: course.lessons.first.id),
    );
    await tap(tester, find.text('跳过这题'));
    await tap(tester, find.text('结束并保存已答题目'));
    expect(repo.load(course).attempts, hasLength(1));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1100)),
    );
    await show(
      tester,
      EnglishInitiationPracticePage(lessonId: course.lessons.first.id),
    );
    await tap(tester, find.text('重试保存'));
    expect(find.text('练习已保存'), findsOneWidget);
    expect(repo.load(course).attempts, hasLength(1));
    expect((repo as _RetryRepository).saves, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('角色轮练只播放对方台词，连续本人两句不跳过，录音绑定台词且恢复不自动开麦', (tester) async {
    reset(tester);
    final lesson = course.lesson('init-a-u02-l03')!;
    await tester.runAsync(() async {
      for (final l in course.lessons.takeWhile((l) => l.id != lesson.id)) {
        for (final s in l.steps) {
          await repo.completeStep(course, l.id, s.id);
        }
      }
      await repo.completeStep(course, lesson.id, lesson.steps.first.id);
    });
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('initiation-role-flow-'),
    ))!;
    final store = EnglishRecordingStore(directory: () async => root),
        cloud = NarrationCloud();
    final recorders = <_Recorder>[];
    final tts = TtsService(
      NarrationSettings()..enabled = true,
      flutterTts: NarrationEngine(),
      cloudClient: cloud.client,
      narrationPlayerFactory: () =>
          RecordingNarrationPlayer()..automatic = true,
    );
    addTearDown(tts.dispose);
    addTearDown(() => root.delete(recursive: true));
    repo = EnglishInitiationRepository(recordings: store);
    final overrides = <Override>[
      englishVoiceProvider.overrideWith((ref) => englishTestVoice),
      englishAudioProvider.overrideWith(
        (ref, key) => EnglishAudio(
          bookId: key.$1,
          tts: tts,
          cache: MemoryNarrationCache(),
          store: store,
          recorderFactory: () {
            final recorder = _Recorder();
            recorders.add(recorder);
            return recorder;
          },
        ),
      ),
    ];
    await show(
      tester,
      EnglishInitiationLessonPage(lessonId: lesson.id),
      extraOverrides: overrides,
    );
    await tap(tester, find.text('我演一个角色'));
    await tap(tester, find.text('我演：Mia'));
    await tap(tester, find.text('Ben'));
    await tap(tester, find.byTooltip('开始角色轮练'));
    expect(cloud.texts, ['This is my friend, Ben.', 'Hello, Ben!']);
    expect(find.text('当前第3句 · Ben'), findsOneWidget);
    expect(recorders, isEmpty);
    await tap(tester, find.text('录这一句'));
    expect(recorders.single.started, isTrue);
    await tester.runAsync(() async {
      recorders.single.stream.add(Uint8List(3200));
    });
    await tester.pump();
    await tap(tester, find.text('结束录音'));
    await tap(tester, find.text('保存录音'));
    await waitFor(
      tester,
      () => repo.load(course).attempts.any((a) => a.spokenItems.isNotEmpty),
    );
    expect(find.text('录音已保存，仅记录练习，不评判发音。'), findsOneWidget);
    final spoken = repo.load(course).attempts.last.spokenItems.single;
    expect(spoken.targetId, 'init-a-u02-l03-d03');
    expect(spoken.text, 'Hi, Sam!');
    expect(spoken.recordingId, isNotNull);
    expect(repo.load(course).reviews, isEmpty);
    await tap(tester, find.text('下一句／跳过'));
    expect(find.text('当前第4句 · Ben'), findsOneWidget);
    expect(cloud.texts, hasLength(2));
    await show(
      tester,
      EnglishInitiationLessonPage(lessonId: lesson.id),
      extraOverrides: overrides,
    );
    expect(find.text('当前第4句 · Ben'), findsOneWidget);
    expect(cloud.texts, hasLength(2));
    expect(recorders, hasLength(1));
    expect(recorders.single.started, isFalse);
    expect(tester.takeException(), isNull);
    await tap(tester, find.text('逐句跟读'));
    await tap(tester, find.text('下一句／跳过'));
    await tap(tester, find.byTooltip('播放当前句'));
    expect(find.text('当前第2句 · Sam'), findsOneWidget);
    expect(
      repo.load(course).studyItems['init-a-u02-l03-d02']!.heardAt,
      isNotNull,
    );
    await tap(tester, find.text('我演一个角色'));
    await tester.scrollUntilVisible(complete, 300);
    await tap(tester, complete);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '朗读第1句',
            ),
          )
          .onPressed,
      isNotNull,
    );
    await tap(tester, find.byTooltip('播放完整听读'));
    final reading = course.blocks[lesson.readingIds.first]!;
    await waitFor(
      tester,
      () => reading.items.every(
        (item) => repo.load(course).studyItems[item.id]?.heardAt != null,
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('恢复的角色不属于当前对话时使用本对话角色，播放提示与模式一致', (tester) async {
    reset(tester);
    final lesson = course.lessons.first;
    await tester.runAsync(() async {
      await repo.completeStep(course, lesson.id, lesson.steps.first.id);
      final drafts = PracticeDraftRepository();
      final scope = 'initiation/${course.editionId}/${lesson.id}/study';
      drafts.claim('englishSpeaking', scope: scope);
      await drafts.save('englishSpeaking', {
        'sessionId': 'role-from-other-dialogue',
        'signature': course.fingerprint(lesson),
        'step': 1,
        'mode': 'playRole',
        'role': 'Ben',
        'block': lesson.dialogueIds.first,
        'turn': 0,
      }, scope: scope);
    });
    await show(tester, EnglishInitiationLessonPage(lessonId: lesson.id));
    expect(find.text('我演：Mia'), findsOneWidget);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '录这一句'))
          .onPressed,
      isNotNull,
    );
    expect(find.byTooltip('开始角色轮练'), findsOneWidget);
    await tap(tester, find.text('逐句跟读'));
    expect(find.byTooltip('播放当前句'), findsOneWidget);
    await tap(tester, find.text('听完整对话'));
    expect(find.byTooltip('播放完整对话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('启蒙完整页面 $subject $brightness 支持320dp、横屏、2倍字号和选择弹层', (
        tester,
      ) async {
        reset(tester);
        await tester.runAsync(reachQuestions);
        final l = course.lessons.first;
        final pages = <Widget>[
          const EnglishInitiationHome(),
          const EnglishInitiationCoursePage(),
          EnglishInitiationUnitPage(unitId: l.unitId),
          EnglishInitiationLessonPage(lessonId: l.id),
          EnglishInitiationLessonPage(
            lessonId: l.id,
            targetId: course.blocks[l.dialogueIds.first]!.items.first.id,
          ),
          EnglishInitiationLessonPage(
            lessonId: l.id,
            targetId: course.blocks[l.readingIds.first]!.items.first.id,
          ),
          EnglishInitiationPracticePage(lessonId: l.id),
          const EnglishInitiationHistoryPage(),
          const EnglishInitiationReviewPage(mode: 'due'),
          const EnglishInitiationReviewPage(mode: 'speaking'),
        ];
        for (final size in [const Size(320, 740), const Size(844, 390)]) {
          for (final page in pages) {
            await show(
              tester,
              page,
              size: size,
              scale: 2,
              subject: subject,
              brightness: brightness,
            );
            expect(
              tester.takeException(),
              isNull,
              reason: '$subject $brightness $size ${page.runtimeType}',
            );
            if (page is EnglishInitiationLessonPage &&
                page.targetId ==
                    course.blocks[l.dialogueIds.first]!.items.first.id) {
              await tap(tester, find.byTooltip('本课步骤'));
              expect(tester.takeException(), isNull);
              await tap(
                tester,
                find.text(
                  l.steps.firstWhere((s) => s.kind == 'dialogue').title,
                ),
              );
              await tap(tester, find.text('我演一个角色'));
              await tap(tester, find.textContaining('我演：'));
              expect(tester.takeException(), isNull);
              await tap(tester, find.text('Sam'));
              expect(find.text('我演：Sam'), findsOneWidget);
              expect(tester.takeException(), isNull);
            }
          }
        }
      });
    }
  }
}
