import '../../helpers/immediate_practice_draft_repository.dart';

import 'package:poemath/features/poem/poem_practice_draft.dart';
// test/features/poem/poem_dictation_page_test.dart
//
// ⑧ 诗词听写页 Widget 测试：
// 点选完整流程（拼对/拼错）、打字模式、模式切换、
// 得分两分支的 pop 值与侧信道分数、退出停播。

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/repositories/poem_progress_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/domain/writing_stroke_data.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/recording_sound_service.dart';

import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/poem/poem_dictation_page.dart';
import 'package:poemath/features/poem/poem_handwriting_image.dart';
import 'package:poemath/features/poem/widgets/poem_sentence_writing_sheet.dart';
import 'package:poemath/features/textbook/writing/writing_canvas.dart';
import 'package:poemath/features/textbook/writing/stroke_data_provider.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/poem/poem_practice_result.dart';
import 'package:poemath/features/poem/poem_practice_score.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';

class _MockTtsService extends Mock implements TtsService {}

final class _EnabledPaddleOcrSettings extends SettingsRepository {
  @override
  bool get paddleOcrEnabledPreference => true;

  @override
  Future<PaddleOcrSettingsSnapshot> loadPaddleOcrSettings() async =>
      const PaddleOcrSettingsSnapshot(
        token: 'test-token',
        enabled: true,
        model: PaddleOcrModel.ppOcrV5,
      );
}

PaddleOcrSentenceRecognizer _recognizedText(String text) =>
    ({
      required imageBytes,
      required token,
      required model,
      required cancelToken,
    }) async => text;

Future<void> _tapAction(WidgetTester tester, String label) async {
  final action = find.text(label);
  await tester.ensureVisible(action);
  await tester.pump();
  await tester.tap(action);
  await tester.pump();
}

Future<void> _writeCharacter(WidgetTester tester) async {
  final canvas = find.byType(WritingCanvas).last;
  await tester.ensureVisible(canvas);
  await tester.drag(canvas, const Offset(20, 20));
  await tester.pump();
}

Future<void> _enterHandwriting(WidgetTester tester) async {
  await _tapAction(tester, '默写');
  await tester.pump(const Duration(milliseconds: 100));
  await _writeCharacter(tester);
}

class _Progress extends PoemProgressRepository {
  int studies = 0;
  @override
  int get learnedCount => 1;
  @override
  Future<PoemProgress> recordStudy(
    String poemId, {
    String? activityId,
    DateTime? completedAt,
  }) async {
    studies++;
    return PoemProgress(
      poemId: poemId,
      profileId: 'default',
      studyCount: studies,
    );
  }
}

class _Activities extends LearningActivityRepository {
  final types = <LearningActivityType>[];
  String? details;
  int? stars;
  @override
  Future<bool> record({
    required String id,
    required LearningActivityType activityType,
    required int totalItems,
    required int successfulItems,
    required int starsEarned,
    required int durationSeconds,
    required DateTime completedAt,
    String? poemId,
    String? detailsJson,
    PetRewardEvidence? petRewardEvidence,
    String? petRewardIntentJson,
  }) async {
    types.add(activityType);
    details = detailsJson;
    stars = starsEarned;
    return true;
  }
}

class _Stats extends UserStatsRepository {
  @override
  Future<void> updatePoemStats({int? learned, int? mastered}) async {}
  @override
  Future<void> addStars(int count, {String? activityId}) async {}
}

class _CheckIn extends CheckInRepository {
  bool failNext = false;
  Completer<void>? pending;
  int calls = 0;
  @override
  Future<void> updateForDate(
    DateTime date, {
    String? activityId,
    int? addPoems,
    int? addMathTotal,
    int? addMathCorrect,
    int? addStars,
    int? addDuration,
  }) async {
    if (failNext) {
      failNext = false;
      throw StateError('模拟汇总保存失败');
    }
    if (pending != null) await pending!.future;
    calls++;
  }
}

const _poemId = 'dictation-test-poem';

Poem _makePoem({String content = '床前明月光，\n疑是地上霜。'}) {
  return Poem(
    id: _poemId,
    title: '静夜思',
    author: '李白',
    dynasty: '唐',
    content: content,
    pinyin: '',
    layer: 'core',
    grade: 1,
  );
}

const _singleStrokeData = CharacterStrokeData(
  character: '床',
  strokes: ['M 256 512 L 768 512'],
  medians: [
    [math.Point<double>(256, 512), math.Point<double>(768, 512)],
  ],
);

void main() {
  late RecordingSoundService sound;
  late _MockTtsService tts;
  late _Progress progress;
  late _Activities activities;
  late _CheckIn checkIn;

  setUp(() async {
    await setUpHiveForTesting();
    sound = RecordingSoundService();
    progress = _Progress();
    activities = _Activities();
    checkIn = _CheckIn();
    tts = _MockTtsService();
    // 朗读立即完成、无回调（onReady 不触发 → 遮罩不出现）。
    when(
      () => tts.speakLines(
        any(),
        onLineStart: any(named: 'onLineStart'),
        onReady: any(named: 'onReady'),
        onComplete: any(named: 'onComplete'),
      ),
    ).thenAnswer((_) async {});
    when(() => tts.stop()).thenAnswer((_) async {});
    when(() => tts.currentSessionId).thenReturn(1);
  });

  tearDown(tearDownHiveForTesting);

  Future<ProviderContainer> pumpPage(
    WidgetTester tester, {
    Poem? poem,
    List<int>? targetLineIndices,
    WritingStrokeAsset? strokeAsset,
    bool enablePaddleOcr = false,
    PaddleOcrSentenceRecognizer? ocrRecognizer,
    PoemHandwritingImageRenderer? renderInk,
    bool pushPage = false,
    List<PoemPracticeResult?>? popResults,
  }) async {
    final container = ProviderContainer(
      overrides: [
        poemPracticeDraftRepositoryFactoryProvider.overrideWithValue(
          ImmediatePracticeDraftRepository.new,
        ),
        soundServiceProvider.overrideWithValue(sound),
        ttsServiceProvider.overrideWithValue(tts),
        if (enablePaddleOcr)
          settingsRepositoryProvider.overrideWithValue(
            _EnabledPaddleOcrSettings(),
          ),
        if (ocrRecognizer != null)
          paddleOcrCharacterRecognizerProvider.overrideWithValue(ocrRecognizer),
        if (enablePaddleOcr)
          poemHandwritingImageRendererProvider.overrideWithValue(
            renderInk ?? (_) async => Uint8List.fromList([137, 80, 78, 71]),
          ),
        poemProgressRepoProvider.overrideWithValue(progress),
        learningActivityRepositoryProvider.overrideWithValue(activities),
        userStatsRepoProvider.overrideWithValue(_Stats()),
        checkInRepoProvider.overrideWithValue(checkIn),
        poemByIdProvider(_poemId).overrideWith((ref) => poem ?? _makePoem()),
        // 手写默写用空笔顺资产：允许自由书写继续，但不会核验得分。
        writingStrokeDataProvider.overrideWith(
          (ref) => strokeAsset ?? const WritingStrokeAsset({}),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: pushPage
              ? Builder(
                  builder: (context) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () {
                          unawaited(
                            Navigator.of(context)
                                .push<PoemPracticeResult>(
                                  MaterialPageRoute(
                                    builder: (_) => PoemDictationPage(
                                      poemId: _poemId,
                                      targetLineIndices: targetLineIndices,
                                    ),
                                  ),
                                )
                                .then((result) => popResults?.add(result)),
                          );
                        },
                        child: const Text('开始听写'),
                      ),
                    ),
                  ),
                )
              : PoemDictationPage(
                  poemId: _poemId,
                  targetLineIndices: targetLineIndices,
                ),
        ),
      ),
    );
    await tester.pump();
    if (pushPage) {
      await tester.tap(find.text('开始听写'));
      await tester.pump();
    }
    // postFrameCallback 触发 _initPoem 与首句朗读。
    await tester.pump(const Duration(milliseconds: 100));
    return container;
  }

  /// 按顺序点选候选格拼出 [text]（按字符匹配第一个未用尽的格）。
  Future<void> pickChars(WidgetTester tester, String text) async {
    for (final ch in text.characters) {
      final tiles = find.ancestor(
        of: find.text(ch),
        matching: find.byType(InkWell),
      );
      // 同字可能有多个候选格（本句字 + 干扰字），取第一个可点的。
      var tapped = false;
      for (var i = 0; i < tiles.evaluate().length; i++) {
        final one = tiles.at(i);
        if (tester.widget<InkWell>(one).onTap != null) {
          await tester.tap(one);
          tapped = true;
          break;
        }
      }
      if (!tapped) {
        fail('没有找到字符「$ch」的可点候选格');
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('错句专项只练目标句，保存实际作答且无全诗奖励或复习结果', (tester) async {
    final container = await pumpPage(tester, targetLineIndices: [1]);
    await pickChars(tester, '疑是地上霜');
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();
    expect(activities.stars, 0);
    final details = PoemPracticeDetails.decode(activities.details)!;
    expect(details.targeted, isTrue);
    expect(details.lines.single.lineIndex, 1);
    expect(details.lines.single.answer, '疑是地上霜');
    expect(details.lines.single.passed, isTrue);
    expect(find.textContaining('全诗掌握和复习轮次保持原值'), findsOneWidget);
    await tester.ensureVisible(find.text('完成'));
    await tester.tap(find.text('完成'));
    await tester.pump();
    expect(container.read(lastPracticeScoreProvider), isNull);
    expect(
      PoemPracticeResult.targetedPracticeCompleted.completesReview,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('听写保存失败不播放，成功重试播放一次', (tester) async {
    checkIn.failNext = true;
    await pumpPage(tester, targetLineIndices: [0]);
    await pickChars(tester, '床前明月光');
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();
    expect(sound.completions, 0);
    await tester.ensureVisible(find.text('重试保存'));
    await tester.tap(find.text('重试保存'));
    await tester.pump();
    expect(sound.completions, 1);
    expect(checkIn.calls, 1);
    expect(progress.studies, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('听写保存途中退出，保存完成后不播放', (tester) async {
    checkIn.pending = Completer<void>();
    await pumpPage(tester, targetLineIndices: [0]);
    await pickChars(tester, '床前明月光');
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    checkIn.pending!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(sound.completions, 0);
    expect(checkIn.calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入页面清空侧信道陈旧分数', (tester) async {
    // 先预置陈旧分数，再挂载页面（_initPoem 在 postFrame 内清空）。
    final container = ProviderContainer(
      overrides: [
        poemPracticeDraftRepositoryFactoryProvider.overrideWithValue(
          ImmediatePracticeDraftRepository.new,
        ),
        ttsServiceProvider.overrideWithValue(tts),
        poemByIdProvider(_poemId).overrideWith((ref) => _makePoem()),
      ],
    );
    addTearDown(container.dispose);
    container.read(lastPracticeScoreProvider.notifier).state = 0.5;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: PoemDictationPage(poemId: _poemId)),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(container.read(lastPracticeScoreProvider), isNull);
  });

  testWidgets('两句全部拼对：得分 100%，pop quizPassed 且侧信道 1.0', (tester) async {
    final container = await pumpPage(tester);

    final popResults = <PoemPracticeResult?>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                unawaited(
                  Navigator.of(context)
                      .push<PoemPracticeResult>(
                        MaterialPageRoute(
                          builder: (_) =>
                              const PoemDictationPage(poemId: _poemId),
                        ),
                      )
                      .then((r) => popResults.add(r)),
                );
              },
              child: const Text('开始听写'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('开始听写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 第 1 句：床前明月光（候选格打乱，按目标字逐个点选）
    await pickChars(tester, '床前明月光');
    // 判定反馈期 900ms
    await tester.pump(const Duration(milliseconds: 950));
    // 第 2 句：疑是地上霜
    await pickChars(tester, '疑是地上霜');
    await tester.pump(const Duration(milliseconds: 950));

    await tester.pump();
    expect(activities.types, [LearningActivityType.poemDictation]);
    expect(progress.studies, 1);
    expect(find.text('听写完成！'), findsOneWidget);
    expect(sound.completions, 1);

    await tester.pump();
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(popResults.single, PoemPracticeResult.quizPassed);
    expect(sound.completions, 1);
    expect(container.read(lastPracticeScoreProvider), 1.0);
  });

  /// 从候选格中找一个不在 [exclude] 字集内的干扰字并点选。
  /// 干扰字按构造必然不属于本句目标字（候选池 = 目标字 + 非目标干扰字）。
  Future<void> pickDistractor(WidgetTester tester, Set<String> exclude) async {
    final tiles = find.ancestor(
      of: find.byType(Text),
      matching: find.byType(InkWell),
    );
    for (var i = 0; i < tiles.evaluate().length; i++) {
      final one = tiles.at(i);
      final text = tester.widget<Text>(
        find.descendant(of: one, matching: find.byType(Text)),
      );
      final char = text.data;
      if (char != null &&
          char.characters.length == 1 &&
          !exclude.contains(char)) {
        await tester.tap(one);
        await tester.pump(const Duration(milliseconds: 50));
        return;
      }
    }
    fail('没有找到干扰字候选格');
  }

  testWidgets('拼错一句：得分 50%，pop quizFailed 且侧信道 0.5', (tester) async {
    final container = await pumpPage(tester);

    // 第 1 句故意拼错：首字点一个干扰字（必然不属于「床前明月光」），
    // 其余 4 字接正确的目标字，凑满 5 格触发判定。
    await pickDistractor(tester, {'床', '前', '明', '月', '光'});
    await pickChars(tester, '前明月光');
    await tester.pump(const Duration(milliseconds: 950));
    // 第 2 句拼对
    await pickChars(tester, '疑是地上霜');
    await tester.pump(const Duration(milliseconds: 950));

    expect(find.text('再听一遍，会更好！'), findsOneWidget);
    expect(sound.completions, 1);
    // 错句展示原文
    expect(find.textContaining('床前明月光'), findsWidgets);

    await tester.pump();
    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(container.read(lastPracticeScoreProvider), 0.5);
  });

  testWidgets('默写模式无笔顺数据时仍可逐字完成并推进下一句', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await pumpPage(tester);

    // 切到手写默写。
    await tester.tap(find.text('默写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 整句「床前明月光」为一排田字格；活跃格书写板是最后一个 WritingCanvas
    // （格位行的已写格不可交互、活跃格只是容器）。笔顺资产为空 →
    // 自由书写「下一个」直通。
    final target = '床前明月光';
    for (var i = 0; i < target.length; i++) {
      final pads = find.descendant(
        of: find.byType(PoemSentenceWritingSheet),
        matching: find.byType(WritingCanvas),
      );
      // 末位是书写板（已写格数 = i，活跃格无笔迹不可交互）。
      final board = pads.at(pads.evaluate().length - 1);
      await tester.ensureVisible(board);
      await tester.drag(board, const Offset(20, 20));
      await tester.pump();
      final next = find.text('下一个');
      await tester.ensureVisible(next);
      await tester.tap(next);
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 整句判定反馈期 900ms 后进入第 2 句（进度 1/2）。
    await tester.pump(const Duration(milliseconds: 950));
    expect(find.text('1/2'), findsOneWidget);
  });

  testWidgets('无笔顺数据仍可完成书写，但整句不计正确且不伪报作答', (tester) async {
    final container = await pumpPage(tester, targetLineIndices: [1]);
    await tester.tap(find.text('默写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    for (var i = 0; i < '疑是地上霜'.length; i++) {
      final boards = find.descendant(
        of: find.byType(PoemSentenceWritingSheet),
        matching: find.byType(WritingCanvas),
      );
      final board = boards.at(boards.evaluate().length - 1);
      await tester.ensureVisible(board);
      await tester.drag(board, const Offset(20, 20));
      await tester.pump();
      final next = find.text('下一个');
      await tester.ensureVisible(next);
      await tester.tap(next);
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();

    expect(find.text('总得分 0%（0/1 句）'), findsOneWidget);
    expect(find.textContaining('手写字形未获系统确认'), findsOneWidget);
    expect(find.textContaining('我的作答'), findsNothing);
    final details = PoemPracticeDetails.decode(activities.details)!;
    expect(details.lines.single.passed, isFalse);
    expect(details.lines.single.answer, isEmpty);
    expect(details.lines.single.unverifiedCharacterIndices, [0, 1, 2, 3, 4]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
    expect(container.read(lastPracticeScoreProvider), isNull);
  });

  testWidgets('笔顺失败选择就这样时，即使 OCR 与目标相同也不计正确', (tester) async {
    final container = await pumpPage(
      tester,
      poem: _makePoem(content: '床'),
      targetLineIndices: [0],
      strokeAsset: const WritingStrokeAsset({'床': _singleStrokeData}),
      enablePaddleOcr: true,
      ocrRecognizer: _recognizedText('床'),
    );
    await tester.tap(find.text('默写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final boards = find.descendant(
      of: find.byType(PoemSentenceWritingSheet),
      matching: find.byType(WritingCanvas),
    );
    final board = boards.last;
    await tester.ensureVisible(board);
    await tester.drag(board, const Offset(20, 20));
    await tester.drag(board, const Offset(20, 20));
    await tester.pump();
    await tester.ensureVisible(find.text('核对'));
    await tester.tap(find.text('核对'));
    await tester.pump();
    expect(find.textContaining('识别的字与原文一致'), findsOneWidget);
    expect(find.text('就这样'), findsOneWidget);
    await tester.ensureVisible(find.text('就这样'));
    await tester.pump();
    await tester.tap(find.text('就这样'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();

    expect(find.text('总得分 0%（0/1 句）'), findsOneWidget);
    final details = PoemPracticeDetails.decode(activities.details)!;
    expect(details.lines.single.passed, isFalse);
    expect(details.lines.single.answer, '床');
    expect(details.lines.single.unverifiedCharacterIndices, isEmpty);
    expect(details.lines.single.manuallyContinuedCharacterIndices, [0]);
    expect(container.read(lastPracticeScoreProvider), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('无笔顺字符仍可完成，成绩和返回结果均按未通过处理', (tester) async {
    final results = <PoemPracticeResult?>[];
    final container = await pumpPage(
      tester,
      poem: _makePoem(content: '疑'),
      pushPage: true,
      popResults: results,
    );
    await tester.tap(find.text('默写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final board = find.descendant(
      of: find.byType(PoemSentenceWritingSheet),
      matching: find.byType(WritingCanvas),
    );
    await tester.drag(board, const Offset(20, 20));
    await tester.pump();
    await tester.ensureVisible(find.text('下一个'));
    await tester.tap(find.text('下一个'));
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();

    expect(find.text('总得分 0%（0/1 句）'), findsOneWidget);
    final details = PoemPracticeDetails.decode(activities.details)!;
    expect(details.targeted, isFalse);
    expect(details.lines.single.passed, isFalse);
    expect(details.lines.single.unverifiedCharacterIndices, [0]);

    await tester.tap(find.text('完成'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(results, [PoemPracticeResult.quizFailed]);
    expect(container.read(lastPracticeScoreProvider), 0.0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('核对时单独提交当前字，错字可带错继续，句末不再识别', (tester) async {
    final rendered = <String>[];
    final requests = <int>[];
    await pumpPage(
      tester,
      poem: _makePoem(content: '床前。'),
      targetLineIndices: [0],
      enablePaddleOcr: true,
      renderInk: (ink) async {
        rendered.add(ink.character);
        return Uint8List.fromList([rendered.length]);
      },
      ocrRecognizer:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async {
            requests.add(imageBytes.single);
            return requests.length == 1 ? '疑' : '前';
          },
    );
    await _enterHandwriting(tester);
    expect(rendered, isEmpty);
    expect(requests, isEmpty);
    await _tapAction(tester, '核对');
    expect(rendered, ['床']);
    expect(requests, [1]);
    expect(find.textContaining('识别为「疑」'), findsOneWidget);
    expect(find.textContaining('床'), findsNothing);
    expect(activities.details, isNull);
    await _tapAction(tester, '就这样');
    await tester.pump();
    expect(requests, [1]);
    await _writeCharacter(tester);
    await _tapAction(tester, '核对');
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();

    expect(rendered, ['床', '前']);
    expect(requests, [1, 2]);
    expect(find.text('总得分 0%（0/1 句）'), findsOneWidget);
    final details = PoemPracticeDetails.decode(activities.details)!;
    expect(details.lines.single.answer, '疑前');
    expect(details.lines.single.unverifiedCharacterIndices, isEmpty);
    expect(details.lines.single.manuallyContinuedCharacterIndices, [0]);
    expect(details.lines.single.passed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('没有笔顺数据也能核对，写错后重写正确可计分', (tester) async {
    final models = <PaddleOcrModel>[];
    await pumpPage(
      tester,
      poem: _makePoem(content: '疑'),
      targetLineIndices: [0],
      enablePaddleOcr: true,
      ocrRecognizer:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async {
            models.add(model);
            return models.length == 1 ? '日' : ' 疑。';
          },
    );
    await _enterHandwriting(tester);
    expect(find.text('下一个'), findsNothing);
    await _tapAction(tester, '核对');
    await _tapAction(tester, '重写');
    expect(
      tester.widget<WritingCanvas>(find.byType(WritingCanvas)).strokes,
      isEmpty,
    );
    await _writeCharacter(tester);
    await _tapAction(tester, '核对');
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();

    expect(models, [PaddleOcrModel.ppOcrV5, PaddleOcrModel.ppOcrV5]);
    expect(find.text('总得分 100%（1/1 句）'), findsOneWidget);
    final details = PoemPracticeDetails.decode(activities.details)!;
    expect(details.lines.single.answer, '疑');
    expect(details.lines.single.passed, isTrue);
    expect(details.lines.single.unverifiedCharacterIndices, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('单字识别失败可原笔迹重试，跳过只标记当前字未核验', (tester) async {
    var attempts = 0;
    await pumpPage(
      tester,
      poem: _makePoem(content: '疑是'),
      targetLineIndices: [0],
      enablePaddleOcr: true,
      ocrRecognizer:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async => switch (++attempts) {
            1 => throw const PaddleOcrException(
              'request failed',
              PaddleOcrFailure.network,
            ),
            2 => '疑',
            3 => '疑是',
            _ => ' 。 ',
          },
    );
    await _enterHandwriting(tester);
    await _tapAction(tester, '核对');
    expect(find.textContaining('请检查网络'), findsOneWidget);
    expect(find.textContaining('request failed'), findsNothing);
    expect(
      tester.widget<WritingCanvas>(find.byType(WritingCanvas)).strokes,
      hasLength(1),
    );
    await _tapAction(tester, '重试');
    await tester.pump();
    await _writeCharacter(tester);
    await _tapAction(tester, '核对');
    expect(find.textContaining('包含多个字符'), findsOneWidget);
    await _tapAction(tester, '重试');
    expect(find.textContaining('没有识别出文字'), findsOneWidget);
    await _tapAction(tester, '就这样');
    await tester.pump(const Duration(milliseconds: 950));
    await tester.pump();

    expect(attempts, 4);
    expect(find.text('总得分 0%（0/1 句）'), findsOneWidget);
    final line = PoemPracticeDetails.decode(activities.details)!.lines.single;
    expect(line.answer, isEmpty);
    expect(line.unverifiedCharacterIndices, [1]);
    expect(line.manuallyContinuedCharacterIndices, [1]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('识别时防重入，取消或退出后忽略迟到的识别结果', (tester) async {
    final pending = <Completer<String>>[];
    final tokens = <PaddleOcrCancelToken>[];
    await pumpPage(
      tester,
      poem: _makePoem(content: '月'),
      enablePaddleOcr: true,
      ocrRecognizer:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) {
            tokens.add(cancelToken);
            pending.add(Completer<String>());
            return pending.last.future;
          },
    );
    await _enterHandwriting(tester);
    final check = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '核对'),
    );
    check.onPressed!();
    check.onPressed!();
    await tester.pump();
    expect(pending, hasLength(1));
    expect(find.text('正在识别这个字…'), findsOneWidget);
    expect(
      tester.widget<WritingCanvas>(find.byType(WritingCanvas)).enabled,
      isFalse,
    );
    expect(
      tester
          .widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>))
          .onSelectionChanged,
      isNull,
    );
    await _tapAction(tester, '取消');
    await tester.pump();
    expect(tokens.single.isCancelled, isTrue);
    expect(find.textContaining('已取消识别'), findsOneWidget);
    await _tapAction(tester, '重试');
    pending.first.complete('月');
    await tester.pump();
    expect(find.text('正在识别这个字…'), findsOneWidget);
    expect(pending, hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tokens.last.isCancelled, isTrue);
    pending.last.complete('月');
    await tester.pump(const Duration(seconds: 2));
    expect(activities.details, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出页面调用 TTS 停播', (tester) async {
    await pumpPage(tester);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    verify(() => tts.stop()).called(greaterThanOrEqualTo(1));
    expect(sound.completions, 0);
  });
}
