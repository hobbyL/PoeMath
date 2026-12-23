import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_phonics_repository.dart';
import 'package:poemath/domain/english_phonics.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/phonics/phonics_course_page.dart';
import 'package:poemath/features/english/phonics/phonics_history_page.dart';
import 'package:poemath/features/english/phonics/phonics_lesson_page.dart';
import 'package:poemath/features/english/phonics/phonics_practice_page.dart';
import 'package:poemath/features/english/phonics/phonics_providers.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/english_fixture.dart';
import '../../helpers/narration_fakes.dart';

class _RetryRepository extends EnglishPhonicsRepository {
  int saves = 0;
  @override
  Future<void> completePractice(
    EnglishPhonicsCourse course,
    EnglishAttempt submitted, {
    required Set<String> heardKeys,
    String? voiceKey,
  }) async {
    if (++saves == 1) throw StateError('保存失败，请重试');
    await super.completePractice(
      course,
      submitted,
      heardKeys: heardKeys,
      voiceKey: voiceKey,
    );
  }
}

void main() {
  late EnglishPhonicsCourse course;
  late EnglishPhonicsRepository repository;
  setUp(() async {
    await setUpHiveForTesting();
    course = EnglishPhonicsCourse.fromJson(
      jsonDecode(File('assets/data/english_phonics.json').readAsStringSync()),
    );
    repository = EnglishPhonicsRepository();
  });
  tearDown(tearDownHiveForWidgetTesting);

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
          phonicsCourseProvider.overrideWith((ref) async => course),
          phonicsRepositoryProvider.overrideWithValue(repository),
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
    await tester.pumpAndSettle();
  }

  Future<void> settleIo(WidgetTester tester) async {
    await drainHiveWritesForTesting(tester);
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(finder));
    await settleIo(tester);
  }

  void resetView(WidgetTester tester) {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('正式练习逐题作答，退出恢复并幂等保存真实进度', (tester) async {
    resetView(tester);
    const page = EnglishPhonicsPracticePage(lessonId: 'u01-l01');
    final questions = buildPhonicsQuestions(course, course.lessons.first);
    await show(tester, page);
    for (final (index, q) in questions.indexed) {
      if (q.kind == EnglishPracticeKind.spelling) {
        final used = <int>{};
        for (final letter in q.answers.single.split('')) {
          final at = q.options
              .asMap()
              .entries
              .firstWhere((e) => e.value == letter && !used.contains(e.key))
              .key;
          used.add(at);
          await tap(
            tester,
            find.byKey(ValueKey('phonics-practice-letter-$at')),
          );
        }
      } else {
        await tap(
          tester,
          find.byKey(ValueKey('phonics-answer-${q.answers.single}')),
        );
      }
      await tap(tester, find.byKey(const ValueKey('phonics-submit-answer')));
      if (index == 2) {
        await show(tester, page);
        expect(find.text('3 / 10'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('phonics-next-question')),
          findsOneWidget,
        );
      }
      await tap(tester, find.byKey(const ValueKey('phonics-next-question')));
    }
    expect(find.text('练习结果已保存'), findsOneWidget);
    expect(repository.load().attempts, hasLength(1));
    expect(repository.load().attempts.single.correct, 10);
    expect(repository.load().reviews, hasLength(10));
    await show(tester, const EnglishPhonicsHistoryPage());
    expect(find.text('客观练习 1 次 · 跟读录音 0 次'), findsOneWidget);
    await tap(tester, find.text('短元音 a').first);
    expect(find.text('cat · 猫'), findsOneWidget);
    expect(find.textContaining('词义：答对 1 次'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
  testWidgets('全部跳过仍能结束并保存事实，不增加错误或复习队列', (tester) async {
    resetView(tester);
    await show(tester, const EnglishPhonicsPracticePage(lessonId: 'u01-l01'));
    for (var i = 0; i < 10; i++) {
      await tap(tester, find.byKey(const ValueKey('phonics-skip-question')));
      await tap(tester, find.byKey(const ValueKey('phonics-next-question')));
    }
    expect(find.text('练习结果已保存'), findsOneWidget);
    expect(repository.load().reviews, isEmpty);
    expect(
      repository.load().attempts.single.answers.every(
        (a) => a.skipped && a.correct == null,
      ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('末题保存失败可重试，同一轮练习只保存一次', (tester) async {
    resetView(tester);
    final retry = _RetryRepository();
    repository = retry;
    await show(tester, const EnglishPhonicsPracticePage(lessonId: 'u01-l01'));
    for (var i = 0; i < 10; i++) {
      await tap(tester, find.byKey(const ValueKey('phonics-skip-question')));
      await tap(tester, find.byKey(const ValueKey('phonics-next-question')));
    }
    expect(find.text('重试保存'), findsOneWidget);
    expect(repository.load().attempts, isEmpty);
    await show(tester, const EnglishPhonicsPracticePage(lessonId: 'u01-l01'));
    expect(find.text('结果尚未保存'), findsOneWidget);
    await tap(tester, find.text('重试保存'));
    expect(retry.saves, 2);
    expect(repository.load().attempts, hasLength(1));
    expect(find.text('练习结果已保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('听辨播放失败时保持选项不可答，可以跳过且不记为错误', (tester) async {
    resetView(tester);
    final tts = TtsService(
      NarrationSettings()
        ..enabled = true
        ..verified = false,
      flutterTts: NarrationEngine(),
      narrationPlayerFactory: RecordingNarrationPlayer.new,
    );
    addTearDown(tts.dispose);
    await show(
      tester,
      const EnglishPhonicsPracticePage(lessonId: 'u01-l01'),
      extraOverrides: [
        englishVoiceProvider.overrideWith((ref) => englishTestVoice),
        englishAudioProvider.overrideWith(
          (ref, key) => EnglishAudio(
            bookId: key.$1,
            tts: tts,
            cache: MemoryNarrationCache(),
            store: EnglishRecordingStore(),
          ),
        ),
      ],
    );
    for (var i = 0; i < 3; i++) {
      await tap(tester, find.byKey(const ValueKey('phonics-skip-question')));
      await tap(tester, find.byKey(const ValueKey('phonics-next-question')));
    }
    expect(find.text('4 / 14'), findsOneWidget);
    final option = find.byKey(const ValueKey('phonics-answer-cat'));
    expect(tester.widget<ChoiceChip>(option).onSelected, isNull);
    await tap(tester, find.byKey(const ValueKey('phonics-question-listen')));
    expect(find.text('请在“音频设置”中配置、验证并开启 TTS 服务'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(option).onSelected, isNull);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('phonics-submit-answer')),
          )
          .onPressed,
      isNull,
    );
    await tester.pump(const Duration(seconds: 5));
    await tap(tester, find.byKey(const ValueKey('phonics-skip-question')));
    expect(find.text('已跳过，未记错'), findsOneWidget);
    expect(repository.load().reviews, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets('整套课程目录、末课和练习兼容四主题明暗与窄屏大字号', (tester) async {
    resetView(tester);
    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        for (final page in const [
          EnglishPhonicsCoursePage(),
          EnglishPhonicsLessonPage(lessonId: 'u09-l06'),
          EnglishPhonicsPracticePage(lessonId: 'u09-l06'),
          EnglishPhonicsHistoryPage(),
        ]) {
          await show(
            tester,
            page,
            size: const Size(320, 650),
            scale: 2,
            subject: subject,
            brightness: brightness,
          );
          expect(tester.takeException(), isNull);
        }
      }
    }
    await show(
      tester,
      const EnglishPhonicsCoursePage(),
      size: const Size(1200, 900),
    );
    expect(
      find.byKey(const ValueKey('phonics-lesson-u01-l01')),
      findsOneWidget,
    );
    final list = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('phonics-lesson-u09-l06')),
      500,
      scrollable: list,
      maxScrolls: 30,
    );
    expect(find.text('第 52 课 · 把规则用到连续阅读'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
