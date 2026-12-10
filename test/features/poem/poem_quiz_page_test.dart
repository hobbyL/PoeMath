import '../../helpers/immediate_practice_draft_repository.dart';

import 'package:poemath/features/poem/poem_practice_draft.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/recording_sound_service.dart';

import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/models/review_schedule.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/achievement_repository.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/poem_progress_repository.dart';
import 'package:poemath/data/repositories/review_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/poem/poem_practice_result.dart';
import 'package:poemath/features/poem/poem_practice_score.dart';
import 'package:poemath/features/poem/poem_quiz_page.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';
import 'package:poemath/features/poem/quiz/quiz_models.dart';

import '../../helpers/hive_test_helper.dart';

class _BlockingPoemProgressRepository extends PoemProgressRepository {
  final _pending = Completer<PoemProgress>();
  var recordStudyCalls = 0;

  @override
  Future<PoemProgress> recordStudy(
    String poemId, {
    String? activityId,
    DateTime? completedAt,
  }) {
    recordStudyCalls++;
    return _pending.future;
  }

  void release(PoemProgress progress) => _pending.complete(progress);
}

class _ImmediateStatsRepository extends UserStatsRepository {
  var starsAdded = 0;

  @override
  UserStats get() => UserStats(profileId: 'test');

  @override
  Future<void> addStars(int count, {String? activityId}) async {
    starsAdded += count;
  }

  @override
  Future<void> updatePoemStats({int? learned, int? mastered}) async {}
}

class _ImmediateCheckInRepository extends CheckInRepository {
  var starsAdded = 0;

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
    starsAdded += addStars ?? 0;
  }
}

class _ImmediatePoemProgressRepository extends PoemProgressRepository {
  @override
  int get learnedCount => 1;

  @override
  Future<PoemProgress> recordStudy(
    String poemId, {
    String? activityId,
    DateTime? completedAt,
  }) async {
    return PoemProgress(
      poemId: poemId,
      profileId: 'test',
      status: LearningStatus.learning,
    );
  }

  @override
  Future<void> save(PoemProgress progress) async {}
}

class _ImmediateLearningActivityRepository extends LearningActivityRepository {
  LearningActivity? recorded;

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
    recorded = LearningActivity(
      id: id,
      profileId: 'test',
      activityType: activityType.name,
      totalItems: totalItems,
      successfulItems: successfulItems,
      poemId: poemId,
      starsEarned: starsEarned,
      durationSeconds: durationSeconds,
      completedAt: completedAt,
      detailsJson: detailsJson,
    );
    return true;
  }
}

class _ExistingReviewRepository extends ReviewRepository {
  @override
  ReviewSchedule? get(String poemId) {
    return ReviewSchedule(
      poemId: poemId,
      profileId: 'test',
      nextReviewDate: DateTime.now(),
    );
  }
}

class _AlreadyUnlockedAchievementRepository extends AchievementRepository {
  @override
  Achievement? getById(String id) {
    return Achievement(id: id, profileId: 'test', title: id, isUnlocked: true);
  }

  @override
  int get unlockedCount => 0;
}

void main() {
  late RecordingSoundService sound;
  setUp(() async {
    await setUpHiveForTesting();
    sound = RecordingSoundService();
  });

  tearDown(() async {
    await tearDownHiveForTesting();
  });

  for (final exitWhileSaving in [false, true]) {
    testWidgets('最后一题结算防重复，保存中退出=$exitWhileSaving', (tester) async {
      final poem = Poem(
        id: 'quiz_guard',
        title: '测试诗',
        author: '测试作者',
        dynasty: '唐',
        content: '第一句长长',
        pinyin: '',
        layer: 'core',
        grade: 1,
      );
      await tester.runAsync(() async {
        await HiveBoxes.settings.put('sound_enabled', false);
        await HiveBoxes.settings.put('haptic_enabled', false);
      });
      final progressRepo = _BlockingPoemProgressRepository();
      final activityRepo = _ImmediateLearningActivityRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            poemPracticeDraftRepositoryFactoryProvider.overrideWithValue(
              ImmediatePracticeDraftRepository.new,
            ),
            soundServiceProvider.overrideWithValue(sound),
            poemByIdProvider('quiz_guard').overrideWith((ref) => poem),
            poemProgressRepoProvider.overrideWith((ref) => progressRepo),
            checkInRepoProvider.overrideWith(
              (ref) => _ImmediateCheckInRepository(),
            ),
            userStatsRepoProvider.overrideWith(
              (ref) => _ImmediateStatsRepository(),
            ),
            learningActivityRepositoryProvider.overrideWith(
              (ref) => activityRepo,
            ),
            achievementRepoProvider.overrideWith(
              (ref) => _AlreadyUnlockedAchievementRepository(),
            ),
          ],
          child: const MaterialApp(
            home: PoemQuizPage(
              poemId: 'quiz_guard',
              quizType: QuizType.chooseDynasty,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();

      // 朝1 是引擎保证存在的错误干扰项，不触发撒花动画。
      expect(find.text('朝1'), findsOneWidget);
      await tester.tap(find.text('朝1'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      final resultButton = find.text('查看结果');
      expect(resultButton, findsOneWidget);

      // 两次点击之间不重建 UI，模拟用户快速重复点击。
      await tester.tap(resultButton);
      await tester.tap(resultButton);
      expect(progressRepo.recordStudyCalls, 1);
      expect(sound.completions, 0);
      if (exitWhileSaving) await tester.pumpWidget(const SizedBox.shrink());

      progressRepo.release(
        PoemProgress(
          poemId: poem.id,
          profileId: 'test',
          status: LearningStatus.learning,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(sound.completions, exitWhileSaving ? 0 : 1);
      await tester.pump();
    });
  }

  testWidgets('满分诗词测试统一奖励三颗星并写入今日汇总', (tester) async {
    final poem = Poem(
      id: 'quiz_reward',
      title: '奖励测试诗',
      author: '测试作者',
      dynasty: '唐',
      content: '第一句长长',
      pinyin: '',
      layer: 'core',
      grade: 1,
    );
    await tester.runAsync(() async {
      await HiveBoxes.settings.put('sound_enabled', false);
      await HiveBoxes.settings.put('haptic_enabled', false);
    });
    final statsRepo = _ImmediateStatsRepository();
    final checkInRepo = _ImmediateCheckInRepository();
    final activityRepo = _ImmediateLearningActivityRepository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          poemPracticeDraftRepositoryFactoryProvider.overrideWithValue(
            ImmediatePracticeDraftRepository.new,
          ),
          soundServiceProvider.overrideWithValue(sound),
          poemByIdProvider('quiz_reward').overrideWith((ref) => poem),
          poemProgressRepoProvider.overrideWith(
            (ref) => _ImmediatePoemProgressRepository(),
          ),
          reviewRepoProvider.overrideWith((ref) => _ExistingReviewRepository()),
          checkInRepoProvider.overrideWith((ref) => checkInRepo),
          userStatsRepoProvider.overrideWith((ref) => statsRepo),
          learningActivityRepositoryProvider.overrideWith(
            (ref) => activityRepo,
          ),
          achievementRepoProvider.overrideWith(
            (ref) => _AlreadyUnlockedAchievementRepository(),
          ),
        ],
        child: const MaterialApp(
          home: PoemQuizPage(
            poemId: 'quiz_reward',
            quizType: QuizType.chooseDynasty,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    await tester.tap(find.text('唐'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.tap(find.text('查看结果'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(statsRepo.starsAdded, 3);
    expect(checkInRepo.starsAdded, 3);
    final activity = activityRepo.recorded!;
    expect(activity.type, LearningActivityType.poemQuiz);
    expect(activity.poemId, poem.id);
    expect(activity.totalItems, 1);
    expect(activity.successfulItems, 1);
    expect(activity.starsEarned, 3);
    expect(find.text('获得 3 颗星星'), findsOneWidget);
    expect(sound.completions, 1);

    await tester.ensureVisible(find.text('再测一次'));
    await tester.tap(find.text('再测一次'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('唐'));
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(find.text('查看结果'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(sound.completions, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('通过状态保存失败后重试确实再次持久化掌握等级', (tester) async {
    final poem = Poem(
      id: 'quiz_reward',
      title: '奖励测试诗',
      author: '测试作者',
      dynasty: '唐',
      content: '第一句长长',
      pinyin: '',
      layer: 'core',
      grade: 1,
    );
    await tester.runAsync(() async {
      await HiveBoxes.settings.put('sound_enabled', false);
      await HiveBoxes.settings.put('haptic_enabled', false);
    });
    final statsRepo = _ImmediateStatsRepository();
    final checkInRepo = _ImmediateCheckInRepository();
    final activityRepo = _ImmediateLearningActivityRepository();
    final progressRepo = _FailOnceMasteryRepository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          poemPracticeDraftRepositoryFactoryProvider.overrideWithValue(
            ImmediatePracticeDraftRepository.new,
          ),
          soundServiceProvider.overrideWithValue(sound),
          poemByIdProvider('quiz_reward').overrideWith((ref) => poem),
          poemProgressRepoProvider.overrideWith((ref) => progressRepo),
          reviewRepoProvider.overrideWith((ref) => _ExistingReviewRepository()),
          checkInRepoProvider.overrideWith((ref) => checkInRepo),
          userStatsRepoProvider.overrideWith((ref) => statsRepo),
          learningActivityRepositoryProvider.overrideWith(
            (ref) => activityRepo,
          ),
          achievementRepoProvider.overrideWith(
            (ref) => _AlreadyUnlockedAchievementRepository(),
          ),
        ],
        child: const MaterialApp(
          home: PoemQuizPage(
            poemId: 'quiz_reward',
            quizType: QuizType.chooseDynasty,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    await tester.tap(find.text('唐'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.tap(find.text('查看结果'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    expect(find.text('重试保存'), findsOneWidget);
    expect(progressRepo.saveCalls, 1);
    expect(sound.completions, 0);
    expect(progressRepo.saved, isNull);
    await tester.tap(find.text('重试保存'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(progressRepo.saveCalls, 2);
    expect(sound.completions, 1);
    expect(progressRepo.studyCalls, 1);
    expect(progressRepo.saved!.masteryLevel, 5);
    expect(progressRepo.saved!.status, LearningStatus.reviewing);
    expect(find.text('重试保存'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('完成页双击完成：仅 pop 一次且结果为 quizPassed', (tester) async {
    // R3 同步 pop 回归：旧实现经 postFrameCallback 延迟一帧 pop，
    // 双击的第二次 canPop 已恢复，会再 pop(null) 丢结果/误弹上级路由。
    // 本例同时覆盖 ④ 侧信道双端纪律：进入清空陈旧分数、pop 前写入真实得分。
    final poem = Poem(
      id: 'quiz_back_double',
      title: '双击返回测试诗',
      author: '测试作者',
      dynasty: '唐',
      content: '第一句长长',
      pinyin: '',
      layer: 'core',
      grade: 1,
    );
    await tester.runAsync(() async {
      await HiveBoxes.settings.put('sound_enabled', false);
      await HiveBoxes.settings.put('haptic_enabled', false);
    });

    final popResults = <PoemPracticeResult?>[];
    // 受控 container：沿用 fake 仓储覆写，防止 _finishQuiz 的真实 Hive 写
    // 在 fake-async 区挂起；同时验证 ④ 侧信道双端纪律。
    final scoreContainer = ProviderContainer(
      overrides: [
        poemPracticeDraftRepositoryFactoryProvider.overrideWithValue(
          ImmediatePracticeDraftRepository.new,
        ),
        soundServiceProvider.overrideWithValue(sound),
        poemByIdProvider('quiz_back_double').overrideWith((ref) => poem),
        poemByIdProvider('quiz_back_double').overrideWith((ref) => poem),
        poemProgressRepoProvider.overrideWith(
          (ref) => _ImmediatePoemProgressRepository(),
        ),
        reviewRepoProvider.overrideWith((ref) => _ExistingReviewRepository()),
        checkInRepoProvider.overrideWith(
          (ref) => _ImmediateCheckInRepository(),
        ),
        userStatsRepoProvider.overrideWith(
          (ref) => _ImmediateStatsRepository(),
        ),
        learningActivityRepositoryProvider.overrideWith(
          (ref) => _ImmediateLearningActivityRepository(),
        ),
        achievementRepoProvider.overrideWith(
          (ref) => _AlreadyUnlockedAchievementRepository(),
        ),
      ],
    );
    addTearDown(scoreContainer.dispose);
    // 预置一个陈旧分数，验证 quiz 页进入时清空的纪律。
    scoreContainer.read(lastPracticeScoreProvider.notifier).state = 0.7;
    final recorderHome = Builder(
      builder: (context) => TextButton(
        onPressed: () {
          unawaited(
            Navigator.of(context)
                .push<PoemPracticeResult>(
                  MaterialPageRoute(
                    builder: (_) => const PoemQuizPage(
                      poemId: 'quiz_back_double',
                      quizType: QuizType.chooseDynasty,
                    ),
                  ),
                )
                .then((result) => popResults.add(result)),
          );
        },
        child: const Text('开始测验'),
      ),
    );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: scoreContainer,
        child: MaterialApp(home: recorderHome),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('开始测验'));
    await tester.pump();

    // 进入 quiz 页 initState 即清空侧信道，陈旧分数不得残留。
    expect(scoreContainer.read(lastPracticeScoreProvider), isNull);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();

    // 答对唯一一题（朝代选择题正确项为 '唐'）。
    await tester.tap(find.text('唐'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    await tester.tap(find.text('查看结果'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();

    final doneButton = find.text('完成');
    expect(doneButton, findsOneWidget);
    // 双击完成：第一次同步 pop 即刻拆路由（第二击甚至不再命中活动按钮）。
    await tester.tap(doneButton);
    await tester.tap(doneButton, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(popResults, hasLength(1));
    expect(popResults.single, PoemPracticeResult.quizPassed);
    expect(sound.completions, 1);
    final recordedActivity = scoreContainer.read(
      learningActivityRepositoryProvider,
    ) as _ImmediateLearningActivityRepository;
    expect(
      PoemPracticeDetails.decode(recordedActivity.recorded!.detailsJson)
          ?.quizType,
      QuizType.chooseDynasty.name,
    );
    // 侧信道纪律：pop 前写入本次最终得分（单题全对 = 1.0）。
    expect(scoreContainer.read(lastPracticeScoreProvider), 1.0);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}

class _FailOnceMasteryRepository extends _ImmediatePoemProgressRepository {
  int saveCalls = 0;
  int studyCalls = 0;
  PoemProgress? saved;
  @override
  Future<PoemProgress> recordStudy(
    String poemId, {
    String? activityId,
    DateTime? completedAt,
  }) async {
    studyCalls++;
    return super.recordStudy(
      poemId,
      activityId: activityId,
      completedAt: completedAt,
    );
  }

  @override
  Future<void> save(PoemProgress progress) async {
    saveCalls++;
    if (saveCalls == 1) throw StateError('模拟掌握状态保存失败');
    saved = progress;
  }
}
