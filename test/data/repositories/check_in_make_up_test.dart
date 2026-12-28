import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/daily_goal_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/features/home/providers/check_in_calendar_providers.dart';
import 'package:poemath/features/home/providers/home_providers.dart';

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

void main() {
  final today = DateTime(2026, 12, 8);
  final day = DateTime(2026, 12, 7);
  late CheckInRepository checkIns;
  late DailyGoalRepository goals;
  late SettingsRepository settings;
  late ProviderContainer container;

  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    container = ProviderContainer(
      overrides: [staticDayKeyOverride('2026-12-08')],
    );
    checkIns = CheckInRepository(clock: () => today);
    goals = container.read(dailyGoalRepositoryProvider);
    settings = goals.settings;
    await settings.setDailyGoalTypes({DailyGoalActivity.math});
  });
  tearDown(() async {
    container.dispose();
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });

  Future<void> math(
    String id,
    DateTime date, {
    int correct = 20,
    int total = 20,
    String type = 'mixed',
    bool complete = true,
  }) => MathSessionRepository().save(
    MathSession(
      id: id,
      profileId: ProfileScope.currentId,
      grade: 1,
      problemType: type,
      totalProblems: total,
      correctCount: correct,
      startedAt: date,
      finishedAt: date,
      isComplete: complete,
    ),
  );

  Future<void> activity(
    String id,
    DateTime date,
    LearningActivityType type, {
    String? poemId,
    String? detailsJson,
  }) => HiveBoxes.learningActivities.put(
    ProfileScope.key(id),
    LearningActivity(
      id: id,
      profileId: ProfileScope.currentId,
      activityType: type.name,
      totalItems: 1,
      successfulItems: 1,
      starsEarned: 0,
      durationSeconds: 60,
      completedAt: date,
      poemId: poemId,
      detailsJson: detailsJson,
    ),
  );

  Future<void> poemCycle(String id, String poemId, DateTime date) async {
    String details(String mode, {String? quizType}) => PoemPracticeDetails(
      mode: mode,
      quizType: quizType,
      lines: const [],
    ).encode();

    await activity(
      '$id:recite',
      date,
      LearningActivityType.poemRecitation,
      poemId: poemId,
      detailsJson: details('recite'),
    );
    await activity(
      '$id:quiz',
      date.add(const Duration(minutes: 1)),
      LearningActivityType.poemQuiz,
      poemId: poemId,
      detailsJson: details(
        'quiz',
        quizType: PoemPracticeDetails.choiceQuizType,
      ),
    );
    await activity(
      '$id:dictation',
      date.add(const Duration(minutes: 2)),
      LearningActivityType.poemDictation,
      poemId: poemId,
      detailsJson: details('dictation'),
    );
    await activity(
      '$id:read-along',
      date.add(const Duration(minutes: 3)),
      LearningActivityType.readAlong,
      poemId: poemId,
    );
  }

  Future<void> picture(String id, DateTime date) =>
      HiveBoxes.pictureStoryPractice.put(
        ProfileScope.key('picture_story:$id'),
        PictureStoryPracticeRecord(
          id: id,
          profileId: ProfileScope.currentId,
          promptId: 'same-prompt',
          promptVersion: 1,
          startedAt: date,
          completedAt: date,
          status: 'completed',
          segmentsJson: '[]',
          answerText: '完成表达',
          totalDurationSeconds: 60,
        ),
      );

  Future<CheckIn> makeUp(DateTime date) =>
      checkIns.makeUpForDate(date, isEligible: () => goals.canCheckIn(date));

  test('历史资格使用当前目标与真实日期，不改变首页日键或提前创建打卡', () async {
    await math('yesterday', day, correct: 19);
    expect(goals.canCheckIn(day), isTrue);
    expect(goals.canCheckIn(today), isFalse);
    expect(container.read(dayKeyProvider), '2026-12-08');
    expect(HiveBoxes.checkIns.values, isEmpty);

    await settings.setDailyMathGroupGoal(2);
    expect(goals.canCheckIn(day), isFalse);
    await settings.setDailyMathGroupGoal(1);
    await settings.setMathCheckInAccuracyPercent(100);
    expect(goals.canCheckIn(day), isFalse);
    await settings.setMathCheckInAccuracyPercent(95);
    expect(goals.canCheckIn(day), isTrue);
  });

  test('四类目标逐项核对，看图活动漏写仍能使用已完成记录', () async {
    await settings.setDailyGoalTypes(DailyGoalActivity.values);
    await math('math', day);
    await poemCycle('poem', 'poem-a', day);
    await activity('word-problem', day, LearningActivityType.wordProblem);
    await activity(
      'recognition',
      day,
      LearningActivityType.textbookRecognition,
    );
    await activity('writing', day, LearningActivityType.textbookWriting);
    await activity('english', day, LearningActivityType.englishSpeaking);
    expect(goals.canCheckIn(day), isFalse);
    await picture('expression', day);
    expect(goals.forDay(day).map((goal) => goal.count), [1, 1, 1, 1]);
    expect(
      goals.forDay(day).map((goal) => goal.isComplete),
      everyElement(isTrue),
    );
    expect(goals.canCheckIn(day), isTrue);
    expect(HiveBoxes.learningActivities.length, 8);
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('应用题目标按每轮一次累计并参与补卡资格', () async {
    await settings.setDailyGoalTypes({DailyGoalActivity.wordProblem});
    await settings.setDailyWordProblemGoal(2);
    await activity('word-problem-1', day, LearningActivityType.wordProblem);

    var progress = goals.forDay(day).single;
    expect(progress.type, DailyGoalActivity.wordProblem);
    expect(progress.count, 1);
    expect(progress.goal, 2);
    expect(progress.unit, '次');
    expect(goals.canCheckIn(day), isFalse);

    await activity('word-problem-2', day, LearningActivityType.wordProblem);
    progress = goals.forDay(day).single;
    expect(progress.count, 2);
    expect(progress.isComplete, isTrue);
    expect(goals.canCheckIn(day), isTrue);
  });

  test('历史补卡仍遵守诗词和看图五天间隔，不用之后的完成记录补足之前', () async {
    await settings.setDailyGoalTypes({
      DailyGoalActivity.poem,
      DailyGoalActivity.pictureStoryExpression,
    });
    for (var offset = 0; offset <= 5; offset++) {
      final date = DateTime(2026, 12, 1 + offset);
      await poemCycle('poem-$offset', 'same-poem', date);
      await picture('picture-$offset', date);
    }
    expect(goals.forDay(DateTime(2026, 12, 1)).map((goal) => goal.count), [
      1,
      1,
    ]);
    expect(goals.forDay(DateTime(2026, 12, 2)).map((goal) => goal.count), [
      0,
      0,
    ]);
    expect(goals.forDay(DateTime(2026, 12, 6)).map((goal) => goal.count), [
      1,
      1,
    ]);
    expect(goals.canCheckIn(DateTime(2026, 11, 30)), isFalse);
    await expectLater(
      makeUp(DateTime(2026, 12, 2)),
      throwsA(isA<CheckInNotEligibleException>()),
    );
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('低正确率、未完成、应用题和教材不能替代普通口算补卡', () async {
    await math('low', day, correct: 18, total: 19);
    await math('partial', day, complete: false);
    await math('word', day, type: 'llm_word_problem');
    await math('textbook', day, type: 'textbook');
    await math('next-day', today);
    expect(goals.forDay(day).single.count, 1);
    expect(goals.forDay(day).single.additionalRequirementMet, isFalse);
    await expectLater(makeUp(day), throwsA(isA<CheckInNotEligibleException>()));
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('补卡只改变打卡标记，保留当日汇总、学习记录和奖励，并发重复也只有一份', () async {
    await math('completed', day);
    await checkIns.updateForDate(
      day,
      activityId: 'earned',
      addStars: 4,
      addMathTotal: 20,
      addMathCorrect: 20,
      addDuration: 90,
    );
    final original = checkIns.getByDate(day)!;
    expect(original.isCheckedIn, isFalse);
    final results = await Future.wait([makeUp(day), makeUp(day)]);
    expect(results.map((record) => record.date), ['2026-12-07', '2026-12-07']);
    final saved = HiveBoxes.checkIns.values.single;
    expect(saved.isCheckedIn, isTrue);
    expect(saved.starsEarned, 4);
    expect(saved.mathTotalCount, 20);
    expect(saved.mathCorrectCount, 20);
    expect(saved.durationSeconds, 90);
    expect(saved.appliedActivityIds, ['earned']);
    expect(saved.isMakeUp, isTrue);
    expect(saved.usedMakeUpCard, isFalse);
    expect(checkIns.availableMakeUpCardCount, 0);
    expect(HiveBoxes.mathSessions.length, 1);
    expect(HiveBoxes.learningActivities.values, isEmpty);
    expect(HiveBoxes.userStats.values, isEmpty);
    expect(checkIns.isCheckedInToday(), isFalse);
    expect(checkIns.getMonthlyCount(2026, 12), 1);
  });

  test('连续正常打卡第 30 天发一张卡，60 天发第二张', () async {
    var now = DateTime(2026, 1, 1);
    checkIns = CheckInRepository(clock: () => now);

    for (var dayIndex = 1; dayIndex <= 60; dayIndex++) {
      final record = await checkIns.checkInToday();
      expect(record.streakCardRewardGranted, dayIndex == 30 || dayIndex == 60);
      now = DateTime(now.year, now.month, now.day + 1);
    }

    expect(checkIns.availableMakeUpCardCount, 2);
    expect(checkIns.calculateStreak(), 60);
  });

  test('追溯历史的连续 30/60 日并按旧版打卡记录计入奖励库存', () async {
    checkIns = CheckInRepository(clock: () => DateTime(2026, 5, 1));
    for (var offset = 0; offset < 60; offset++) {
      final date = DateTime(2026, 1, 1 + offset);
      final dateKey =
          '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
      await HiveBoxes.checkIns.put(
        ProfileScope.key(dateKey),
        CheckIn(profileId: 'default', date: dateKey),
      );
    }

    expect(checkIns.availableMakeUpCardCount, 2);
    final day61 = await checkIns.checkInToday();
    expect(day61.streakCardRewardGranted, isFalse);
    expect(checkIns.availableMakeUpCardCount, 2);
  });

  test('目标已完成时免费补签优先，现有补签卡库存不变', () async {
    var now = DateTime(2026, 1, 1);
    checkIns = CheckInRepository(clock: () => now);
    for (var dayIndex = 1; dayIndex <= 30; dayIndex++) {
      await checkIns.checkInToday();
      now = DateTime(now.year, now.month, now.day + 1);
    }
    expect(checkIns.availableMakeUpCardCount, 1);

    now = DateTime(2026, 2, 1);
    final record = await checkIns.makeUpForDate(
      DateTime(2026, 1, 31),
      isEligible: () => true,
    );

    expect(record.isMakeUp, isTrue);
    expect(record.usedMakeUpCard, isFalse);
    expect(checkIns.availableMakeUpCardCount, 1);
    expect(checkIns.calculateStreak(), 31);
  });

  test('第 30 天免费补签立即发卡，重复补签不会多发，第 60 天正常打卡再发卡', () async {
    var now = DateTime(2026, 1, 1);
    checkIns = CheckInRepository(clock: () => now);
    for (var i = 1; i <= 29; i++) {
      now = DateTime(2026, 1, i);
      await checkIns.checkInToday();
    }
    final missed = DateTime(2026, 1, 30);
    now = DateTime(2026, 1, 31);
    await math('completed', missed);
    final record = await makeUp(missed);
    expect(record.usedMakeUpCard, isFalse);
    expect(record.streakCardRewardGranted, isTrue);
    await makeUp(missed);
    expect(checkIns.availableMakeUpCardCount, 1);

    for (var i = 31; i <= 60; i++) {
      now = DateTime(2026, 1, i);
      final next = await checkIns.checkInToday();
      expect(next.streakCardRewardGranted, i == 60);
    }
    expect(checkIns.availableMakeUpCardCount, 2);
  });

  test('历史免费补签即使没有发卡标记也计入进度，接上已有 30 天不会重复发卡', () async {
    for (var i = 1; i <= 30; i++) {
      final date = DateTime(2026, 1, i).toIso8601String().split('T').first;
      await HiveBoxes.checkIns.put(
        ProfileScope.key(date),
        CheckIn(profileId: 'default', date: date, isMakeUp: i == 15),
      );
    }
    expect(checkIns.availableMakeUpCardCount, 1);
    final missed = DateTime(2025, 12, 31);
    await math('earlier', missed);
    expect((await makeUp(missed)).streakCardRewardGranted, isFalse);
    expect(checkIns.availableMakeUpCardCount, 1);
  });

  test('用卡补签计入首页连续天数，但不会推进补签卡奖励进度', () async {
    var now = DateTime(2026, 1, 1);
    checkIns = CheckInRepository(clock: () => now);
    for (var dayIndex = 1; dayIndex <= 30; dayIndex++) {
      await checkIns.checkInToday();
      now = DateTime(now.year, now.month, now.day + 1);
    }
    expect(checkIns.availableMakeUpCardCount, 1);

    now = DateTime(2026, 2, 1);
    final makeupDate = DateTime(2026, 1, 31);
    final makeup = await checkIns.makeUpForDate(
      makeupDate,
      isEligible: () => false,
    );
    expect(makeup.isMakeUp, isTrue);
    expect(makeup.usedMakeUpCard, isTrue);
    expect(makeup.streakCardRewardGranted, isFalse);
    expect(checkIns.availableMakeUpCardCount, 0);
    expect(checkIns.calculateStreak(), 31);

    final nextManualDay = await checkIns.checkInToday();
    expect(nextManualDay.streakCardRewardGranted, isFalse);
    expect(checkIns.calculateStreak(), 32);
    expect(checkIns.availableMakeUpCardCount, 0);
    for (var i = 2; i <= 30; i++) {
      now = DateTime(2026, 2, i);
      final next = await checkIns.checkInToday();
      expect(next.streakCardRewardGranted, i == 30);
      expect(checkIns.availableMakeUpCardCount, i == 30 ? 1 : 0);
    }
  });

  test('并发补签卡写入最多消费现有库存，重复补同一天不重复扣卡', () async {
    var now = DateTime(2026, 1, 1);
    checkIns = CheckInRepository(clock: () => now);
    for (var dayIndex = 1; dayIndex <= 30; dayIndex++) {
      await checkIns.checkInToday();
      now = DateTime(now.year, now.month, now.day + 1);
    }
    final dates = [DateTime(2025, 12, 30), DateTime(2025, 12, 31)];

    Future<CheckIn?> attempt(DateTime date) async {
      try {
        return await checkIns.makeUpForDate(date, isEligible: () => false);
      } on CheckInNotEligibleException {
        return null;
      }
    }

    final results = await Future.wait(dates.map(attempt));
    expect(results.whereType<CheckIn>(), hasLength(1));
    expect(checkIns.availableMakeUpCardCount, 0);
    final used = results.whereType<CheckIn>().single;
    final repeated = await checkIns.makeUpForDate(
      DateTime.parse(used.date),
      isEligible: () => false,
    );
    expect(repeated.usedMakeUpCard, isTrue);
    expect(checkIns.availableMakeUpCardCount, 0);
  });

  test('家长补卡接通第 60 天，保留原有卡和学习汇总，同一次验证不可补第二天', () async {
    await unlockParentForTesting();
    addTearDown(lockParentForTesting);
    final access = ParentAccessService.instance;
    access.lock();
    for (var offset = 0; offset < 60; offset++) {
      if (offset == 1) continue;
      final date = DateTime(today.year, today.month, today.day - offset);
      await CheckInRepository(clock: () => date).checkInToday();
    }
    expect(checkIns.availableMakeUpCardCount, 1);
    await checkIns.updateForDate(day, addMathTotal: 3, addStars: 1);
    final authorization = await access.authorizeOnce(
      testParentPin,
      isCurrent: () => true,
    );
    expect(authorization, isNotNull);
    expect(access.isUnlocked, isFalse);
    Future<CheckIn> parent(DateTime date) => checkIns.makeUpForDate(
      date,
      isEligible: () => goals.canCheckIn(date),
      parentAuthorization: authorization,
    );
    final record = await parent(day);
    expect(record.isParentMakeUp, isTrue);
    expect(record.isMakeUp, isTrue);
    expect(record.usedMakeUpCard, isFalse);
    expect(record.streakCardRewardGranted, isTrue);
    expect(record.mathTotalCount, 3);
    expect(record.starsEarned, 1);
    expect(goals.canCheckIn(day), isFalse);
    expect(checkIns.calculateStreak(), 60);
    expect(checkIns.calculateLongestStreak(), 60);
    expect(checkIns.availableMakeUpCardCount, 2);
    await makeUp(day);
    await expectLater(
      parent(DateTime(2026, 1, 1)),
      throwsA(isA<ParentAccessDenied>()),
    );
    expect(checkIns.availableMakeUpCardCount, 2);
    await checkIns.updateForDate(day, addDuration: 1);
    expect(checkIns.getByDate(day)!.isParentMakeUp, isTrue);
  });

  test('家长补卡在队列中重新校验授权，锁定后拒绝写入', () async {
    await unlockParentForTesting();
    addTearDown(lockParentForTesting);
    final access = ParentAccessService.instance;
    final authorization = await access.authorizeOnce(
      testParentPin,
      isCurrent: () => true,
    );
    final entered = Completer<void>(), release = Completer<void>();
    final blocker = ActivitySettlementLedger.serial(
      ActivitySettlementLedger.dailySummaryChannel,
      () async {
        entered.complete();
        await release.future;
      },
    );
    await entered.future;
    final pending = checkIns.makeUpForDate(
      day,
      isEligible: () => false,
      parentAuthorization: authorization,
    );
    final rejected = expectLater(pending, throwsA(isA<ParentAccessDenied>()));
    access.lock();
    release.complete();
    await blocker;
    await rejected;
    expect(checkIns.getByDate(day), isNull);
  });

  test('有活动汇总但没有可核对的完成证据时不能补卡', () async {
    await checkIns.updateForDate(day, addMathTotal: 100, addMathCorrect: 100);
    await expectLater(makeUp(day), throwsA(isA<CheckInNotEligibleException>()));
    expect(checkIns.getByDate(day)!.isCheckedIn, isFalse);
    expect(checkIns.getByDate(day)!.mathTotalCount, 100);
  });

  test('今天和未来日期禁止补卡，空记录也不能补卡', () async {
    await math('today', today);
    for (final date in [today, DateTime(2026, 12, 9)]) {
      await expectLater(makeUp(date), throwsArgumentError);
    }
    await expectLater(makeUp(day), throwsA(isA<CheckInNotEligibleException>()));
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('排队时目标变更，落库前重新核对资格', () async {
    await math('completed', day);
    final entered = Completer<void>(), release = Completer<void>();
    final blocker = ActivitySettlementLedger.serial(
      ActivitySettlementLedger.dailySummaryChannel,
      () async {
        entered.complete();
        await release.future;
      },
    );
    await entered.future;
    final pending = makeUp(day);
    final rejected = expectLater(
      pending,
      throwsA(isA<CheckInNotEligibleException>()),
    );
    await settings.setDailyMathGroupGoal(2);
    release.complete();
    await blocker;
    await rejected;
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('档案隔离且排队时切换档案不把旧资格写给新档案', () async {
    await math('completed', day);
    ProfileScope.switchTo('other');
    expect(goals.canCheckIn(day), isFalse);
    ProfileScope.reset();
    final entered = Completer<void>(), release = Completer<void>();
    final blocker = ActivitySettlementLedger.serial(
      ActivitySettlementLedger.dailySummaryChannel,
      () async {
        entered.complete();
        await release.future;
      },
    );
    await entered.future;
    final pending = makeUp(day);
    final rejected = expectLater(pending, throwsStateError);
    ProfileScope.switchTo('other');
    release.complete();
    await blocker;
    await rejected;
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('补上中间漏卡能接续首页当前与历史最长连续天数', () async {
    for (final date in ['2026-12-06', '2026-12-08']) {
      await HiveBoxes.checkIns.put(
        ProfileScope.key(date),
        CheckIn(profileId: 'default', date: date),
      );
    }
    await checkIns.updateForDate(DateTime(2026, 12, 5), addStars: 1);
    await HiveBoxes.checkIns.put(
      'other_2026-12-05',
      CheckIn(profileId: 'other', date: '2026-12-05'),
    );
    await math('completed', day);
    expect(checkIns.calculateStreak(), 1);
    await makeUp(day);
    expect(checkIns.calculateStreak(), 3);
    expect(checkIns.calculateLongestStreak(), 3);
    expect(checkIns.availableMakeUpCardCount, 0);
  });

  test('补历史跨年缺口连起历史最长连续天数，不改变当前连续天数或星星', () async {
    for (final date in ['2025-12-30', '2026-01-01']) {
      await HiveBoxes.checkIns.put(
        ProfileScope.key(date),
        CheckIn(profileId: 'default', date: date),
      );
    }
    final target = DateTime(2025, 12, 31);
    await math('completed', target);
    await makeUp(target);
    expect(checkIns.calculateStreak(), 0);
    expect(checkIns.calculateLongestStreak(), 3);
    final stats = UserStatsRepository();
    await stats.save(UserStats(profileId: 'default', totalStars: 9));
    await stats.updateCheckInStreaks(
      currentStreak: checkIns.calculateStreak(),
      longestStreak: checkIns.calculateLongestStreak(),
    );
    expect(stats.get().currentStreak, 0);
    expect(stats.get().longestStreak, 3);
    expect(stats.get().totalStars, 9);
    await stats.updateCheckInStreaks(currentStreak: 1, longestStreak: 1);
    expect(stats.get().longestStreak, 3);
  });

  test('已打卡日期在目标提高后重复补卡仍保持原记录', () async {
    await math('completed', day);
    await makeUp(day);
    await settings.setDailyMathGroupGoal(5);
    expect(goals.canCheckIn(day), isFalse);
    await makeUp(day);
    expect(HiveBoxes.checkIns.values.single.isCheckedIn, isTrue);
  });
}
