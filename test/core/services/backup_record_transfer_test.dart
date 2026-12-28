import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/hive/hive_value_snapshot.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/models/models.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/domain/poem_review_history.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

final _at = DateTime(2026, 12, 8, 10, 20, 30);

Map<String, Box<dynamic>> _recordBoxes() => {
  'poemProgress': HiveBoxes.poemProgress,
  'poemFavorites': HiveBoxes.poemFavorites,
  'reviewSchedules': HiveBoxes.reviewSchedules,
  'mathMistakes': HiveBoxes.mathMistakes,
  'mathSessions': HiveBoxes.mathSessions,
  'formulaFavorites': HiveBoxes.formulaFavorites,
  'achievements': HiveBoxes.achievements,
  'checkIns': HiveBoxes.checkIns,
  'userStats': HiveBoxes.userStats,
  'challengeRecords': HiveBoxes.challengeRecords,
  'learningActivities': HiveBoxes.learningActivities,
  'llmProblems': HiveBoxes.llmProblems,
};

/// 从真实 Hive adapter 获取全部字段，独立于备份模块的导出/恢复字段表。
Map<String, Map<dynamic, String>> _recordSnapshots() => {
  for (final entry in _recordBoxes().entries)
    entry.key: {
      for (final row in entry.value.toMap().entries)
        row.key: HiveValueSnapshot.encode(row.value),
    },
};

Future<void> _seedRecords({String poemId = 'poem_core_004'}) async {
  for (final profile in ['default', 'other']) {
    final detailed = profile == 'default';
    final facts = detailed ? ['settled-$profile'] : <String>[];
    await HiveBoxes.poemProgress.put(
      '${profile}_$poemId',
      PoemProgress(
        poemId: poemId,
        profileId: profile,
        status: detailed ? LearningStatus.mastered : LearningStatus.learning,
        masteryLevel: detailed ? 5 : 2,
        studyCount: detailed ? 7 : 4,
        stars: detailed ? 12 : 3,
        firstStudiedAt: detailed ? _at : null,
        lastStudiedAt: detailed ? _at.add(const Duration(days: 1)) : null,
        firstMasteredAt: detailed ? _at : null,
        appliedActivityIds: facts,
      ),
    );
    await HiveBoxes.poemFavorites.put(
      '${profile}_$poemId',
      PoemFavorite(poemId: poemId, profileId: profile, createdAt: _at),
    );
    await HiveBoxes.reviewSchedules.put(
      '${profile}_$poemId',
      ReviewSchedule(
        poemId: poemId,
        profileId: profile,
        currentRound: detailed ? 5 : 0,
        nextReviewDate: _at.add(const Duration(days: 30)),
        lastReviewedAt: detailed ? _at : null,
        isCompleted: detailed,
        lastScore: detailed ? 0.9 : null,
        historyJson: detailed
            ? PoemReviewHistory(
                cycleId: 'cycle-1',
                cycleStartedAt: _at,
                reviews: [
                  CompletedPoemReview(
                    id: 'review-1',
                    cycleId: 'cycle-1',
                    poemId: poemId,
                    reviewedAt: _at,
                    roundBefore: 4,
                    roundAfter: 5,
                    score: 0.9,
                  ),
                ],
              ).encode()
            : null,
      ),
    );
    final mistake = MathMistake(
      id: 'mistake',
      profileId: profile,
      problemText: '12 - 4',
      correctAnswer: '8',
      userAnswer: '7',
      problemType: 'arithmetic',
      grade: 2,
      errorType: detailed ? 'borrow' : null,
      solutionStepsJson: detailed ? '[{"text":"12 - 4 = 8"}]' : null,
      createdAt: _at,
      isResolved: detailed,
      retryCount: detailed ? 2 : 0,
      wrongCount: detailed ? 4 : 1,
      lastWrongAt: detailed ? _at : null,
      consolidationRound: detailed ? 2 : 0,
      nextConsolidationDate: detailed ? _at.add(const Duration(days: 3)) : null,
      skillId: detailed ? 'subtraction_borrow' : null,
      semester: detailed ? '下' : null,
      attemptJson: detailed ? '{"ones":"8","borrow":true}' : null,
      appliedActivityIds: facts,
    );
    if (detailed) {
      mistake.appendRepracticeResult(isCorrect: true, completedAt: _at);
    }
    await HiveBoxes.mathMistakes.put('${profile}_mistake', mistake);
    await HiveBoxes.mathSessions.put(
      '${profile}_session',
      MathSession(
        id: 'session',
        profileId: profile,
        grade: 2,
        problemType: 'arithmetic',
        totalProblems: 12,
        correctCount: detailed ? 11 : 0,
        durationSeconds: detailed ? 95 : 0,
        starsEarned: detailed ? 3 : 0,
        startedAt: _at,
        finishedAt: detailed ? _at.add(const Duration(seconds: 95)) : null,
        semester: detailed ? '下' : null,
        difficulty: detailed ? 'hard' : null,
        problemsJson: detailed
            ? jsonEncode([
                {
                  'q': '12-4',
                  'a': '8',
                  'u': '7',
                  'c': false,
                  'scratchpad': {
                    'version': 1,
                    'scale': 1,
                    'translateX': 0,
                    'translateY': 0,
                    'strokes': [
                      {
                        'id': 'backup-stroke',
                        'color': 'ink',
                        'width': 3,
                        'points': [
                          [12, 24],
                          [18, 30],
                        ],
                      },
                    ],
                  },
                },
              ])
            : null,
        isComplete: detailed,
      ),
    );
    await HiveBoxes.formulaFavorites.put(
      '${profile}_formula',
      FormulaFavorite(formulaId: 'formula', profileId: profile, createdAt: _at),
    );
    await HiveBoxes.achievements.put(
      '${profile}_achievement',
      Achievement(
        id: 'achievement',
        profileId: profile,
        title: '学习成就',
        description: detailed ? '已完成' : '',
        iconName: detailed ? 'star' : 'trophy',
        isUnlocked: detailed,
        unlockedAt: detailed ? _at : null,
        progress: detailed ? 1 : 0.25,
      ),
    );
    await HiveBoxes.checkIns.put(
      '${profile}_2026-12-08',
      CheckIn(
        profileId: profile,
        date: '2026-12-08',
        poemCount: detailed ? 2 : 0,
        mathTotalCount: detailed ? 12 : 0,
        mathCorrectCount: detailed ? 11 : 0,
        starsEarned: detailed ? 5 : 0,
        durationSeconds: detailed ? 180 : 0,
        isCheckedIn: true,
        activitySources: detailed ? 3 : 0,
        appliedActivityIds: facts,
        isMakeUp: true,
        isParentMakeUp: detailed,
        usedMakeUpCard: !detailed,
        streakCardRewardGranted: detailed,
      ),
    );
    await HiveBoxes.userStats.put(
      '${profile}_stats',
      UserStats(
        profileId: profile,
        totalStars: detailed ? 120 : 0,
        currentStreak: detailed ? 3 : 0,
        longestStreak: detailed ? 8 : 0,
        poemsLearned: detailed ? 7 : 0,
        poemsMastered: detailed ? 4 : 0,
        mathTotalProblems: detailed ? 80 : 0,
        mathTotalCorrect: detailed ? 65 : 0,
        mathBestStreak: detailed ? 9 : 0,
        level: detailed ? 3 : 0,
        createdAt: _at,
        appliedActivityIds: facts,
      ),
    );
    await HiveBoxes.challengeRecords.put(
      '${profile}_challenge',
      ChallengeRecord(
        id: 'challenge',
        profileId: profile,
        mode: detailed ? 'extending' : 'fixed',
        calculationMode: detailed ? 'vertical' : 'normal',
        score: detailed ? 87 : 0,
        totalAnswered: 12,
        correctCount: detailed ? 11 : 0,
        bestCombo: detailed ? 7 : 0,
        grade: 2,
        semester: '下',
        difficulty: 'medium',
        durationSeconds: 90,
        starsEarned: detailed ? 3 : 0,
        createdAt: _at,
      ),
    );
    final activityId = 'activity-$profile';
    await HiveBoxes.learningActivities.put(
      '${profile}_$activityId',
      LearningActivity(
        id: activityId,
        profileId: profile,
        activityType: LearningActivityType.poemQuiz.name,
        totalItems: 5,
        successfulItems: detailed ? 5 : 0,
        poemId: poemId,
        starsEarned: detailed ? 3 : 0,
        durationSeconds: 45,
        completedAt: _at,
        detailsJson: detailed
            ? const PoemPracticeDetails(
                mode: 'quiz',
                lines: [],
                score: 1,
              ).encode()
            : null,
        petRewardIntentJson: detailed
            ? jsonEncode(
                PetRewardIntent.capture(
                  profileId: profile,
                  activityId: activityId,
                  activityType: LearningActivityType.poemQuiz,
                  completedAt: _at,
                  petId: null,
                  evidence: const PetRewardEvidence(
                    activityCompletedAndSaved: true,
                    hasRealParticipation: true,
                  ),
                ).toJson(),
              )
            : null,
      ),
    );
    await HiveBoxes.llmProblems.put(
      '${profile}_word',
      LlmProblem(
        id: 'word',
        profileId: profile,
        questionText: '12 个苹果吃了 4 个，还剩多少个？',
        unit: '个',
        operands: [12, 4],
        operators: ['-'],
        answer: 8,
        explanation: '12 - 4 = 8',
        batchId: 'batch',
        createdAt: _at,
        grade: 2,
        semester: '下',
        topic: 'subtraction',
        difficulty: 2,
        done: detailed,
        attempts: detailed ? 3 : 0,
        correctCount: detailed ? 2 : 0,
        lastDoneAt: detailed ? _at : null,
        appliedActivityIds: facts,
      ),
    );
  }
}

/// 先写入真实 Hive，再暂停或抛错；回滚仍写回同一个真实 Box。
class _LlmWriteBoundary implements Box<LlmProblem> {
  _LlmWriteBoundary(this.delegate);
  final Box<LlmProblem> delegate;
  Future<void> Function(LlmProblem)? afterWrite;

  @override
  Iterable<LlmProblem> get values => delegate.values;
  @override
  Map<dynamic, LlmProblem> toMap() => delegate.toMap();
  @override
  Future<int> clear() => delegate.clear();
  @override
  Future<void> put(dynamic key, LlmProblem value) async {
    await delegate.put(key, value);
    await afterWrite?.call(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('意外的 Box 调用：${invocation.memberName}');
}

void main() {
  late BackupService backup;
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    backup = BackupService();
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  test('12 类双档案记录通过真实备份往返，所有持久化字段和键在重开后保留', () async {
    await _seedRecords();
    final expected = _recordSnapshots();
    final json = await backup.exportToJson();
    final preview = backup.inspectJson(json);
    expect(preview.counts.values.fold<int>(0, (sum, count) => sum + count), 24);
    for (final box in _recordBoxes().values) {
      await box.clear();
    }
    await HiveBoxes.close();
    await HiveBoxes.init();
    await unlockParentForTesting();
    expect(_recordBoxes().values.every((box) => box.isEmpty), isTrue);

    expect(await backup.restoreFromJson(json), 24);
    expect(_recordSnapshots(), expected);
    expect(
      HiveBoxes.mathSessions
          .get('default_session')!
          .problemRecords
          .single
          .scratchpad!
          .strokes
          .single
          .id,
      'backup-stroke',
    );
    await HiveBoxes.close();
    await HiveBoxes.init();
    expect(_recordSnapshots(), expected);
    expect(
      HiveBoxes.checkIns.get('default_2026-12-08')!.isParentMakeUp,
      isTrue,
    );
  });

  test('旧记录缺失扩展字段时恢复默认值，并清理未提供的传统集合', () async {
    await _seedRecords();
    final data =
        jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
    final removedFields = {
      'poemProgress': ['firstMasteredAt', 'appliedActivityIds'],
      'reviewSchedules': ['lastScore', 'historyJson'],
      'mathMistakes': [
        'wrongCount',
        'repracticeHistoryJson',
        'textbookSourcesJson',
      ],
      'mathSessions': ['isComplete'],
      'challengeRecords': ['calculationMode', 'starsEarned'],
      'checkIns': [
        'isMakeUp',
        'usedMakeUpCard',
        'streakCardRewardGranted',
        'isParentMakeUp',
      ],
      'learningActivities': ['detailsJson', 'petRewardIntentJson'],
      'llmProblems': ['appliedActivityIds', 'generationMetadataJson'],
    };
    for (final entry in removedFields.entries) {
      for (final row in data[entry.key] as List) {
        for (final key in entry.value) {
          (row as Map).remove(key);
        }
      }
    }
    data.remove('achievements');
    data.remove('formulaFavorites');
    expect(await backup.restoreFromJson(jsonEncode(data)), 20);
    expect(HiveBoxes.achievements, isEmpty);
    expect(HiveBoxes.formulaFavorites, isEmpty);
    for (final profile in ['default', 'other']) {
      final progress = HiveBoxes.poemProgress.get('${profile}_poem_core_004')!;
      expect(progress.firstMasteredAt, isNull);
      expect(progress.appliedActivityIds, isEmpty);
      final review = HiveBoxes.reviewSchedules.get('${profile}_poem_core_004')!;
      expect(review.lastScore, isNull);
      expect(review.historyJson, isNull);
      final mistake = HiveBoxes.mathMistakes.get('${profile}_mistake')!;
      expect(mistake.wrongCount, 1);
      expect(mistake.repracticeHistoryJson, '[]');
      expect(mistake.textbookSourcesJson, '[]');
      expect(
        HiveBoxes.mathSessions.get('${profile}_session')!.isComplete,
        isTrue,
      );
      final challenge = HiveBoxes.challengeRecords.get('${profile}_challenge')!;
      expect(challenge.calculationMode, 'normal');
      expect(challenge.starsEarned, 0);
      final checkIn = HiveBoxes.checkIns.get('${profile}_2026-12-08')!;
      expect(checkIn.isMakeUp, isFalse);
      expect(checkIn.isParentMakeUp, isFalse);
      expect(checkIn.usedMakeUpCard, isFalse);
      expect(checkIn.streakCardRewardGranted, isFalse);
      final activity = HiveBoxes.learningActivities.get(
        '${profile}_activity-$profile',
      )!;
      expect(activity.detailsJson, isNull);
      expect(activity.petRewardIntentJson, isNull);
      final problem = HiveBoxes.llmProblems.get('${profile}_word')!;
      expect(problem.appliedActivityIds, isEmpty);
      expect(problem.generationMetadataJson, '');
    }
  });

  test('最后一类记录落盘后仍等待写入，失败精确回滚原别名与全部记录且可重试', () async {
    await _seedRecords(poemId: 'poem_exp_661');
    final before = _recordSnapshots();
    final settingsBefore = HiveValueSnapshot.encode(HiveBoxes.settings.toMap());
    final metaBefore = HiveValueSnapshot.encode(HiveBoxes.meta.toMap());
    final data =
        jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
    for (final row in data['llmProblems'] as List) {
      (row as Map)['explanation'] = '恢复后的解释';
    }
    final json = jsonEncode(data);
    final entered = Completer<void>();
    final release = Completer<void>();
    final failure = HiveError('injected failure after last record write');
    final originalBox = HiveBoxes.llmProblems;
    final boundary = _LlmWriteBoundary(originalBox);
    boundary.afterWrite = (value) async {
      if (value.profileId != 'other') return;
      boundary.afterWrite = null;
      entered.complete();
      await release.future;
      throw failure;
    };
    HiveBoxes.llmProblems = boundary;
    var completed = false;
    final assertion = expectLater(
      backup.restoreFromJson(json).whenComplete(() => completed = true),
      throwsA(same(failure)),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      expect(originalBox.get('other_word')!.explanation, '恢复后的解释');
      expect(
        HiveBoxes.poemProgress.containsKey('default_poem_exp_661'),
        isFalse,
      );
      expect(
        HiveBoxes.poemProgress.get('default_poem_core_004')!.studyCount,
        7,
      );
      expect(
        HiveBoxes.learningActivities.get('default_activity-default')!.poemId,
        'poem_core_004',
      );
    } finally {
      release.complete();
      try {
        await assertion;
      } finally {
        HiveBoxes.llmProblems = originalBox;
      }
    }
    expect(_recordSnapshots(), before);
    expect(
      HiveValueSnapshot.encode(HiveBoxes.settings.toMap()),
      settingsBefore,
    );
    expect(HiveValueSnapshot.encode(HiveBoxes.meta.toMap()), metaBefore);

    expect(await backup.restoreFromJson(json), 24);
    for (final profile in ['default', 'other']) {
      expect(
        HiveBoxes.poemProgress.containsKey('${profile}_poem_exp_661'),
        isFalse,
      );
      expect(
        HiveBoxes.poemProgress.containsKey('${profile}_poem_core_004'),
        isTrue,
      );
      expect(
        HiveBoxes.llmProblems.get('${profile}_word')!.explanation,
        '恢复后的解释',
      );
    }
  });
}
