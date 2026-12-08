import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/achievement_repository.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/math_adventure_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/application/math_practice_mutation.dart';
import 'package:poemath/features/math/application/math_practice_snapshot.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/providers/math_practice_services.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../../helpers/hive_test_helper.dart';

class _FailSecondAttempt extends UserStatsRepository {
  var calls = 0;
  @override
  Future<void> recordMathAttempt({
    required bool isCorrect,
    required int bestStreak,
    String? activityId,
  }) async {
    if (++calls == 2) throw StateError('模拟第二题统计写入失败');
    await super.recordMathAttempt(
      isCorrect: isCorrect,
      bestStreak: bestStreak,
      activityId: activityId,
    );
  }
}

class _FailSummaryOnce extends CheckInRepository {
  var fail = true;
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
    if (fail) {
      fail = false;
      throw StateError('模拟每日汇总写入失败');
    }
    await super.updateForDate(
      date,
      activityId: activityId,
      addPoems: addPoems,
      addMathTotal: addMathTotal,
      addMathCorrect: addMathCorrect,
      addStars: addStars,
      addDuration: addDuration,
    );
  }
}

class _FailAchievementOnce extends AchievementRepository {
  var fail = true;
  @override
  Future<void> updateProgress(String id, double progress) async {
    if (fail) {
      fail = false;
      throw StateError('模拟成就更新失败');
    }
    await super.updateProgress(id, progress);
  }
}

final _problem = MathProblem(
  operands: [NumberValue.fromInt(2), NumberValue.fromInt(3)],
  operators: const [Operator.add],
  result: NumberValue.fromInt(5),
  mode: ProblemMode.findResult,
  grade: 1,
  semester: '上',
  skillId: 'addition',
);
const _node = MathAdventureNode(grade: 1, semester: '上', skillId: 'addition');
final _completedAt = DateTime(2026, 12, 7, 23, 59, 50);

MathPracticeSnapshot _snapshot({
  bool completed = false,
  bool allCorrect = false,
  bool adventure = false,
}) => MathPracticeSnapshot(
  sessionId: 'fixed-session',
  profileId: 'default',
  request: MathPracticeRequest(
    grade: 1,
    semester: '上',
    count: 2,
    difficulty: DifficultyLevel.medium,
    skillId: adventure ? 'addition' : null,
    adventureProfileId: adventure ? 'default' : null,
  ),
  startedAt: _completedAt.subtract(const Duration(seconds: 40)),
  capturedAt: _completedAt,
  completedAt: completed ? _completedAt : null,
  durationSeconds: 40,
  bestStreak: allCorrect ? 2 : 1,
  problems: [_problem, _problem],
  records: [
    for (var i = 0; i < 2; i++)
      ProblemRecord(
        problemText: _problem.problemText,
        answerText: '5',
        userAnswer: allCorrect || i == 1 ? '5' : '4',
        isCorrect: allCorrect || i == 1,
        problem: _problem.toJson(),
      ),
  ],
);

void main() {
  setUp(() async {
    ProfileScope.reset();
    await setUpHiveForTesting();
  });
  tearDown(tearDownHiveForTesting);

  test('部分检查点失败后重放，题数和同一错题的答错次数均只记一次', () async {
    final stats = _FailSecondAttempt();
    final container = ProviderContainer(
      overrides: [userStatsRepositoryProvider.overrideWithValue(stats)],
    );
    addTearDown(container.dispose);
    final writer = container.read(mathPracticeProgressWriterProvider);
    final mutation = MathPracticeMutation(
      drafts: PracticeDraftRepository(),
      ensureCurrent: () {},
    );
    final snapshot = _snapshot();
    await expectLater(
      writer.persist(snapshot, mutation: mutation),
      throwsStateError,
    );
    expect(stats.get().mathTotalProblems, 1);
    expect(HiveBoxes.mathMistakes.values.single.wrongCount, 1);
    await writer.persist(snapshot, mutation: mutation);
    await writer.persist(snapshot, mutation: mutation);
    expect(stats.get().mathTotalProblems, 2);
    expect(stats.get().mathTotalCorrect, 1);
    expect(stats.get().mathBestStreak, 1);
    final mistake = HiveBoxes.mathMistakes.values.single;
    expect(mistake.wrongCount, 1);
    expect(mistake.userAnswer, '4');
    expect(mistake.problemJson, isNotEmpty);
    expect(mistake.solutionStepsJson, isNotEmpty);
    expect(HiveBoxes.mathSessions.values.single.isComplete, isFalse);
    expect(HiveBoxes.learningActivities.values, isEmpty);
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('完成态草稿补逐题统计时不会覆盖已结算会话', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final snapshot = _snapshot(completed: true, allCorrect: true);
    await container
        .read(mathSessionRepositoryProvider)
        .save(snapshot.toSession(isComplete: true, starsEarned: 3));
    await container
        .read(mathPracticeProgressWriterProvider)
        .persist(
          snapshot,
          mutation: MathPracticeMutation(
            drafts: PracticeDraftRepository(),
            ensureCurrent: () {},
          ),
        );
    final session = HiveBoxes.mathSessions.values.single;
    expect(session.isComplete, isTrue);
    expect(session.starsEarned, 3);
    expect(session.finishedAt, _completedAt);
    expect(
      container.read(userStatsRepositoryProvider).get().mathTotalProblems,
      2,
    );
  });

  test('汇总失败后重试沿用完成日期和奖励，成功前保留完成态草稿', () async {
    final summaries = _FailSummaryOnce();
    final container = ProviderContainer(
      overrides: [checkInRepositoryProvider.overrideWithValue(summaries)],
    );
    addTearDown(container.dispose);
    final drafts = PracticeDraftRepository();
    final mutation = MathPracticeMutation(drafts: drafts, ensureCurrent: () {});
    final snapshot = _snapshot(completed: true, allCorrect: true);
    final service = container.read(mathPracticeSettlementServiceProvider);
    final intent = service.capturePetReward(snapshot);
    var removals = 0;
    Future<void> settle() async {
      await service.settle(
        snapshot,
        mutation: mutation,
        petRewardIntentJson: intent,
        saveDraft: () => drafts.save('math', {
          'sessionId': snapshot.sessionId,
          'completedAt': snapshot.completedAt!.toIso8601String(),
          'petRewardIntentJson': intent,
        }),
        removeDraft: () async {
          removals++;
          await drafts.remove('math', sessionId: snapshot.sessionId);
        },
      );
    }

    await expectLater(settle(), throwsStateError);
    expect(removals, 0);
    expect(drafts.get('math')!['completedAt'], _completedAt.toIso8601String());
    expect(drafts.get('math')!['petRewardIntentJson'], intent);
    expect(container.read(userStatsRepositoryProvider).get().totalStars, 3);
    expect(HiveBoxes.checkIns.values, isEmpty);
    await settle();
    expect(removals, 1);
    expect(drafts.get('math'), isNull);
    expect(container.read(userStatsRepositoryProvider).get().totalStars, 3);
    final session = HiveBoxes.mathSessions.values.single;
    final activity = HiveBoxes.learningActivities.values.single;
    final summary = HiveBoxes.checkIns.values.single;
    expect(session.finishedAt, _completedAt);
    expect(session.durationSeconds, 40);
    expect(activity.completedAt, _completedAt);
    expect(activity.starsEarned, 3);
    expect(summary.date, '2026-12-07');
    expect(summary.mathTotalCount, 2);
    expect(summary.mathCorrectCount, 2);
    expect(summary.starsEarned, 3);
    expect(HiveBoxes.achievements.values, isEmpty, reason: '普通口算仍由页面在结算后检查成就');
  });

  test('探险成就失败时不解锁节点或删除草稿，重试不会重复发奖', () async {
    final container = ProviderContainer(
      overrides: [
        achievementRepositoryProvider.overrideWithValue(_FailAchievementOnce()),
      ],
    );
    addTearDown(container.dispose);
    final drafts = PracticeDraftRepository()
      ..claim(MathAdventureNode.draftKind, scope: _node.scope);
    final adventure = MathAdventureRepository();
    final mutation = MathPracticeMutation(
      drafts: drafts,
      ensureCurrent: () {
        adventure.assertCurrent();
        drafts.assertOwner(MathAdventureNode.draftKind, scope: _node.scope);
      },
    );
    final snapshot = _snapshot(
      completed: true,
      allCorrect: true,
      adventure: true,
    );
    final service = container.read(mathPracticeSettlementServiceProvider);
    Future<void> settle() async {
      await service.settle(
        snapshot,
        mutation: mutation,
        petRewardIntentJson: '',
        adventureNode: _node,
        adventure: adventure,
        saveDraft: () => drafts.save(MathAdventureNode.draftKind, {
          'sessionId': snapshot.sessionId,
        }, scope: _node.scope),
        removeDraft: () => drafts.remove(
          MathAdventureNode.draftKind,
          scope: _node.scope,
          sessionId: snapshot.sessionId,
        ),
      );
    }

    await expectLater(settle(), throwsStateError);
    expect(adventure.read(1, '上').completedSkillIds, isEmpty);
    expect(
      drafts.exists(MathAdventureNode.draftKind, scope: _node.scope),
      isTrue,
    );
    expect(container.read(userStatsRepositoryProvider).get().totalStars, 3);
    await settle();
    expect(adventure.read(1, '上').completedSkillIds, contains('addition'));
    expect(
      drafts.exists(MathAdventureNode.draftKind, scope: _node.scope),
      isFalse,
    );
    expect(container.read(userStatsRepositoryProvider).get().totalStars, 3);
    expect(HiveBoxes.learningActivities.values, hasLength(1));
    expect(HiveBoxes.checkIns.values.single.mathTotalCount, 2);
  });

  test('恢复数据后拒绝旧检查点和旧结算，不能用服务的新实例绕过屏障', () async {
    final mutation = MathPracticeMutation(
      drafts: PracticeDraftRepository(),
      ensureCurrent: () {},
    );
    await PracticeDraftRepository.whileRestoring(
      PracticeDraftRepository.clearAll,
    );
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await expectLater(
      container
          .read(mathPracticeProgressWriterProvider)
          .persist(_snapshot(), mutation: mutation),
      throwsStateError,
    );
    var draftWrites = 0;
    await expectLater(
      container
          .read(mathPracticeSettlementServiceProvider)
          .settle(
            _snapshot(completed: true, allCorrect: true),
            mutation: mutation,
            petRewardIntentJson: '',
            saveDraft: () async {
              draftWrites++;
            },
            removeDraft: () async {
              draftWrites++;
            },
          ),
      throwsStateError,
    );
    expect(draftWrites, 0);
    expect(HiveBoxes.mathSessions.values, isEmpty);
    expect(HiveBoxes.mathMistakes.values, isEmpty);
    expect(HiveBoxes.userStats.values, isEmpty);
    expect(HiveBoxes.learningActivities.values, isEmpty);
    expect(HiveBoxes.checkIns.values, isEmpty);
  });
}
