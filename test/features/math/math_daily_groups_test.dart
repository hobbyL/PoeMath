import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/repositories/challenge_record_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/home/providers/home_providers.dart';

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

void main() {
  final day = DateTime(2026, 12, 6);
  late MathSessionRepository sessions;
  late ChallengeRecordRepository challenges;
  late ProviderContainer container;

  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    sessions = MathSessionRepository();
    challenges = ChallengeRecordRepository();
    container = ProviderContainer(
      overrides: [staticDayKeyOverride('2026-12-06')],
    );
  });
  tearDown(() async {
    container.dispose();
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });

  MathSession session(
    String id, {
    int total = 10,
    bool complete = true,
    String type = 'mixed',
    DateTime? finishedAt,
  }) => MathSession(
    id: id,
    profileId: ProfileScope.currentId,
    grade: 2,
    problemType: type,
    totalProblems: total,
    correctCount: total,
    isComplete: complete,
    finishedAt: finishedAt ?? day.add(const Duration(hours: 12)),
  );

  ChallengeRecord challenge(String id, {int answered = 8, DateTime? date}) =>
      ChallengeRecord(
        id: id,
        profileId: ProfileScope.currentId,
        mode: 'fixed',
        score: 10,
        totalAnswered: answered,
        correctCount: answered,
        bestCombo: answered,
        grade: 2,
        semester: '上',
        difficulty: 'medium',
        durationSeconds: 60,
        createdAt: date ?? day.add(const Duration(hours: 13)),
      );

  int groups() {
    container.invalidate(todayMathPracticeGroupsProvider);
    return container.read(todayMathPracticeGroupsProvider);
  }

  test('每组10题、每天2组时，中途退出不计，完成及重复结算只计一组', () async {
    final settings = SettingsRepository();
    await settings.setMathBatchSize(10);
    await settings.setDailyMathGroupGoal(2);
    await sessions.save(session('first', total: 9, complete: false));
    expect(groups(), 0);
    await sessions.save(session('first'));
    expect(groups(), 1);
    expect(container.read(dailyMathGroupGoalProvider), 2);
    await sessions.save(session('first'));
    expect(groups(), 1);
    await sessions.save(session('second'));
    expect(groups(), 2);
    expect(container.read(todayMathCheckInAccuracyMetProvider), isTrue);
    await settings.setMathBatchSize(5);
    expect(groups(), 2);
    expect(settings.dailyMathGroupGoal, 2);
  });

  test('不同题数组各计一组，应用题、教材、空记录及未结束会话不计', () async {
    await sessions.save(session('ten'));
    await sessions.save(session('fifteen', total: 15));
    await sessions.save(session('vertical', type: 'vertical', total: 5));
    await sessions.save(session('empty', total: 0));
    await sessions.save(session('word', type: 'llm_word_problem'));
    await sessions.save(session('textbook', type: 'textbook'));
    final unfinished = session('unfinished')..finishedAt = null;
    await sessions.save(unfinished);
    expect(groups(), 3);
  });

  test('挑战不计入口算组数，零作答也不计', () async {
    await challenges.save(challenge('answered'));
    await challenges.save(challenge('empty', answered: 0));
    expect(groups(), 0);
    await challenges.save(challenge('answered', answered: 20));
    expect(groups(), 0);
  });

  test('数学地图完整会话不计入口算组数', () async {
    await sessions.save(
      session('adventure', type: MathSession.mathAdventureProblemType),
    );
    expect(groups(), 0);
  });

  test('按完成的本地自然日和当前档案计数，跨天边界不串组', () async {
    await sessions.save(session('midnight', finishedAt: day));
    await sessions.save(
      session(
        'previous',
        finishedAt: day.subtract(const Duration(microseconds: 1)),
      ),
    );
    await sessions.save(session('next', finishedAt: DateTime(2026, 12, 7)));
    await challenges.save(challenge('today', date: day));
    await challenges.save(challenge('tomorrow', date: DateTime(2026, 12, 7)));
    ProfileScope.switchTo('second');
    await sessions.save(session('other'));
    await challenges.save(challenge('other'));
    expect(groups(), 1);
    ProfileScope.reset();
    expect(groups(), 1);
    final tomorrow = ProviderContainer(
      overrides: [staticDayKeyOverride('2026-12-07')],
    );
    addTearDown(tomorrow.dispose);
    expect(tomorrow.read(todayMathPracticeGroupsProvider), 1);
  });
}
