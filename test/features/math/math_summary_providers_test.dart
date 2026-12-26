import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/math/providers/math_providers.dart';

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

String _dayKey(DateTime date) =>
    '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
  });

  tearDown(() async {
    await tearDownHiveForTesting();
  });

  test('口算首页总题数和正确率读取包含挑战的主统计', () async {
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(
        profileId: 'default',
        mathTotalProblems: 25,
        mathTotalCorrect: 20,
      ),
    );
    await HiveBoxes.mathSessions.put(
      'default_legacy',
      MathSession(
        id: 'legacy',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 10,
        correctCount: 10,
      ),
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(totalProblemsCountProvider), 25);
    expect(container.read(overallAccuracyProvider), 0.8);
  });

  test('今日数学题量包含挑战，但每日口算组数只计口算会话', () async {
    // 记录时间戳取「今天零点 + 1 小时」，仍属今日但不贴近午夜，
    // 避免恰跨午夜时被今日过滤条件排除。
    final now = DateTime.now();
    final stamp = DateTime(now.year, now.month, now.day, 1);
    await HiveBoxes.mathSessions.put(
      'default_session',
      MathSession(
        id: 'session',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 8,
        correctCount: 7,
        finishedAt: stamp,
      ),
    );
    await HiveBoxes.challengeRecords.put(
      'default_challenge',
      ChallengeRecord(
        id: 'challenge',
        profileId: 'default',
        mode: 'fixed',
        score: 50,
        totalAnswered: 6,
        correctCount: 5,
        bestCombo: 3,
        grade: 1,
        semester: '上',
        difficulty: 'medium',
        durationSeconds: 60,
        createdAt: stamp,
      ),
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(todayMathCountProvider), 14);
    expect(container.read(todayMathPracticeGroupsProvider), 1);
  });

  test('普通口算达到 95% 后满足今日资格，之后失败不撤销', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await HiveBoxes.mathSessions.put(
      'default_passed',
      MathSession(
        id: 'passed',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 20,
        correctCount: 19,
        finishedAt: today.add(const Duration(hours: 8)),
      ),
    );
    await HiveBoxes.mathSessions.put(
      'default_failed_later',
      MathSession(
        id: 'failed_later',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 10,
        correctCount: 5,
        finishedAt: today.add(const Duration(hours: 9)),
      ),
    );

    final container = ProviderContainer(
      overrides: [staticDayKeyOverride(_dayKey(today))],
    );
    addTearDown(container.dispose);

    expect(container.read(todayMathCheckInAccuracyMetProvider), isTrue);
  });

  test('今日资格使用练习设置中的口算打卡正确率门槛', () async {
    await SettingsRepository().setMathCheckInAccuracyPercent(90);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await HiveBoxes.mathSessions.put(
      'default_configured_threshold',
      MathSession(
        id: 'configured_threshold',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 10,
        correctCount: 9,
        finishedAt: today.add(const Duration(hours: 8)),
      ),
    );

    final container = ProviderContainer(
      overrides: [staticDayKeyOverride(_dayKey(today))],
    );
    addTearDown(container.dispose);

    expect(container.read(todayMathCheckInAccuracyMetProvider), isTrue);
  });

  test('挑战题量保留统计，但不能满足每日口算资格', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await HiveBoxes.challengeRecords.put(
      'default_challenge_passed',
      ChallengeRecord(
        id: 'challenge_passed',
        profileId: 'default',
        mode: 'fixed',
        score: 50,
        totalAnswered: 20,
        correctCount: 19,
        bestCombo: 10,
        grade: 1,
        semester: '上',
        difficulty: 'medium',
        durationSeconds: 60,
        createdAt: today.add(const Duration(hours: 10)),
      ),
    );

    final container = ProviderContainer(
      overrides: [staticDayKeyOverride(_dayKey(today))],
    );
    addTearDown(container.dispose);

    expect(container.read(todayMathCheckInAccuracyMetProvider), isFalse);
    expect(container.read(todayMathPracticeGroupsProvider), 0);
  });

  test('数学地图题量保留统计，但完整地图会话不满足每日口算目标', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await HiveBoxes.mathSessions.put(
      'default_adventure',
      MathSession(
        id: 'adventure',
        profileId: 'default',
        grade: 1,
        problemType: MathSession.mathAdventureProblemType,
        totalProblems: 10,
        correctCount: 10,
        finishedAt: today.add(const Duration(hours: 8)),
      ),
    );

    final container = ProviderContainer(
      overrides: [staticDayKeyOverride(_dayKey(today))],
    );
    addTearDown(container.dispose);

    expect(container.read(todayMathCountProvider), 10);
    expect(container.read(todayMathPracticeGroupsProvider), 0);
    expect(container.read(todayMathCheckInAccuracyMetProvider), isFalse);
  });

  test('应用题、教材会话和未完成会话只计原题量，不满足门槛', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final finishedAt = today.add(const Duration(hours: 11));
    for (final (id, problemType, count) in [
      ('word', 'llm_word_problem', 6),
      ('textbook', 'textbook', 7),
    ]) {
      await HiveBoxes.mathSessions.put(
        'default_$id',
        MathSession(
          id: id,
          profileId: 'default',
          grade: 1,
          problemType: problemType,
          totalProblems: count,
          correctCount: count,
          finishedAt: finishedAt,
        ),
      );
    }
    await HiveBoxes.mathSessions.put(
      'default_incomplete',
      MathSession(
        id: 'incomplete',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 10,
        correctCount: 10,
        finishedAt: finishedAt,
        isComplete: false,
      ),
    );

    final container = ProviderContainer(
      overrides: [staticDayKeyOverride(_dayKey(today))],
    );
    addTearDown(container.dispose);

    expect(container.read(todayMathCheckInAccuracyMetProvider), isFalse);
    expect(container.read(todayMathCountProvider), 23);
    expect(container.read(todayMathPracticeGroupsProvider), 0);
  });

  test('昨日、明日和其他档案的达标记录不满足今日资格', () async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    await HiveBoxes.mathSessions.put(
      'default_yesterday',
      MathSession(
        id: 'yesterday',
        profileId: 'default',
        grade: 1,
        problemType: 'mixed',
        totalProblems: 20,
        correctCount: 20,
        finishedAt: DateTime(today.year, today.month, today.day - 1, 12),
      ),
    );
    await HiveBoxes.challengeRecords.put(
      'default_tomorrow',
      ChallengeRecord(
        id: 'tomorrow',
        profileId: 'default',
        mode: 'fixed',
        score: 50,
        totalAnswered: 20,
        correctCount: 20,
        bestCombo: 10,
        grade: 1,
        semester: '上',
        difficulty: 'medium',
        durationSeconds: 60,
        createdAt: DateTime(today.year, today.month, today.day + 1, 12),
      ),
    );
    await HiveBoxes.challengeRecords.put(
      'other_today',
      ChallengeRecord(
        id: 'other_today',
        profileId: 'other',
        mode: 'fixed',
        score: 50,
        totalAnswered: 20,
        correctCount: 20,
        bestCombo: 10,
        grade: 1,
        semester: '上',
        difficulty: 'medium',
        durationSeconds: 60,
        createdAt: today.add(const Duration(hours: 12)),
      ),
    );

    final container = ProviderContainer(
      overrides: [staticDayKeyOverride(_dayKey(today))],
    );
    addTearDown(container.dispose);

    expect(container.read(todayMathCheckInAccuracyMetProvider), isFalse);
    expect(container.read(todayMathPracticeGroupsProvider), 0);
  });
}
