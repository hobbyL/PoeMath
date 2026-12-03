import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/pet_collection_test_support.dart';

void main() {
  late LearningActivityRepository repository;

  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    repository = LearningActivityRepository();
  });

  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });

  test('相同活动并发重放只写入一次', () async {
    final completedAt = DateTime(2026, 7, 20, 12);
    final results = await Future.wait([
      _recordMath(repository, id: 'math:1', completedAt: completedAt),
      _recordMath(repository, id: 'math:1', completedAt: completedAt),
    ]);

    expect(results.where((written) => written), hasLength(1));
    expect(HiveBoxes.learningActivities, hasLength(1));
  });

  test('同一 ID 被不同内容复用时拒绝覆盖历史', () async {
    final completedAt = DateTime(2026, 7, 20, 12);
    await _recordMath(repository, id: 'math:1', completedAt: completedAt);

    expect(
      () => repository.record(
        id: 'math:1',
        activityType: LearningActivityType.mathPractice,
        totalItems: 10,
        successfulItems: 8,
        starsEarned: 1,
        durationSeconds: 61,
        completedAt: completedAt,
      ),
      throwsStateError,
    );
    expect(repository.getById('math:1')!.durationSeconds, 60);
  });

  test('按当前 profile 隔离并按完成时间倒序查询', () async {
    final day = DateTime(2026, 7, 20);
    await _recordMath(
      repository,
      id: 'math:early',
      completedAt: day.add(const Duration(hours: 8)),
    );
    await _recordMath(
      repository,
      id: 'math:late',
      completedAt: day.add(const Duration(hours: 20)),
    );
    await HiveBoxes.learningActivities.put(
      'kid2_math:other',
      LearningActivity(
        id: 'math:other',
        profileId: 'kid2',
        activityType: LearningActivityType.mathPractice.name,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 3,
        durationSeconds: 10,
        completedAt: day.add(const Duration(hours: 12)),
      ),
    );

    expect(
      repository
          .completedBetween(day, day.add(const Duration(days: 1)))
          .map((activity) => activity.id),
      ['math:late', 'math:early'],
    );
  });

  test('校验计数、星星、时长和诗词活动 ID', () async {
    final completedAt = DateTime(2026, 7, 20);

    expect(
      () => repository.record(
        id: 'invalid-count',
        activityType: LearningActivityType.mathPractice,
        totalItems: 1,
        successfulItems: 2,
        starsEarned: 0,
        durationSeconds: 1,
        completedAt: completedAt,
      ),
      throwsRangeError,
    );
    expect(
      () => repository.record(
        id: 'invalid-stars',
        activityType: LearningActivityType.mathPractice,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 4,
        durationSeconds: 1,
        completedAt: completedAt,
      ),
      throwsRangeError,
    );
    expect(
      () => repository.record(
        id: 'missing-poem',
        activityType: LearningActivityType.poemQuiz,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 3,
        durationSeconds: 1,
        completedAt: completedAt,
      ),
      throwsArgumentError,
    );
  });

  test('活动回执保存完成时的伙伴，重放不会把经验转给新伙伴', () async {
    final pets = PetCollectionRepository();
    final completedAt = DateTime(2026, 7, 20, 12);
    await selectPetForTest(pets, 'tiger');
    Future<bool> recordPetActivity() => repository.record(
      id: 'math:pet-reward',
      activityType: LearningActivityType.mathPractice,
      totalItems: 10,
      successfulItems: 0,
      starsEarned: 0,
      durationSeconds: 60,
      completedAt: completedAt,
      petRewardEvidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );

    expect(await recordPetActivity(), isTrue);
    final stored = repository.getById('math:pet-reward')!;
    final savedIntent = PetRewardIntent.fromJson(
      jsonDecode(stored.petRewardIntentJson!),
    );
    expect(savedIntent.petId, 'tiger');
    expect(pets.getState().companions['tiger']!.experience, 10);

    await selectPetForTest(pets, 'lion');
    expect(await recordPetActivity(), isFalse);
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(pets.getState().companions['lion']!.experience, 0);
  });

  test('启动补偿只处理已保存的奖励意图，不追溯旧活动', () async {
    final pets = PetCollectionRepository();
    await selectPetForTest(pets, 'fox');
    final intent = pets.captureCompletion(
      activityId: 'math:pending-pet-reward',
      activityType: LearningActivityType.mathPractice,
      completedAt: DateTime(2026, 7, 20, 12),
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );
    await HiveBoxes.learningActivities.put(
      'default_math:pending-pet-reward',
      LearningActivity(
        id: 'math:pending-pet-reward',
        profileId: 'default',
        activityType: LearningActivityType.mathPractice.name,
        totalItems: 3,
        successfulItems: 0,
        starsEarned: 0,
        durationSeconds: 30,
        completedAt: intent.completedAt,
        petRewardIntentJson: jsonEncode(intent.toJson()),
      ),
    );
    await _recordMath(
      repository,
      id: 'math:legacy-no-intent',
      completedAt: intent.completedAt,
    );

    expect(await repository.reconcilePendingPetRewards(), 1);
    expect(await repository.reconcilePendingPetRewards(), 0);
    expect(pets.getState().companions['fox']!.experience, 10);
    expect(
      pets.getState().rewards.map((receipt) => receipt.intent.activityId),
      ['math:pending-pet-reward'],
    );
  });

  test('宠物奖励意图字段关库重开后仍可读取', () async {
    const boxName = 'learning_activity_pet_intent_roundtrip';
    const intentJson = '{"pet":"tiger"}';
    final box = await Hive.openBox<LearningActivity>(boxName);
    await box.put(
      'event',
      LearningActivity(
        id: 'event',
        profileId: 'default',
        activityType: LearningActivityType.mathPractice.name,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 0,
        durationSeconds: 10,
        completedAt: DateTime(2026, 7, 20),
        petRewardIntentJson: intentJson,
      ),
    );
    await box.close();

    final reopened = await Hive.openBox<LearningActivity>(boxName);
    addTearDown(reopened.close);
    expect(reopened.get('event')!.petRewardIntentJson, intentJson);
  });

  test('数据恢复期间不接受新的学习活动及宠物奖励意图', () async {
    await PracticeDraftRepository.whileRestoring(() async {
      await expectLater(
        repository.record(
          id: 'restore-race',
          activityType: LearningActivityType.mathPractice,
          totalItems: 1,
          successfulItems: 1,
          starsEarned: 3,
          durationSeconds: 10,
          completedAt: DateTime(2026, 7, 20),
          petRewardEvidence: const PetRewardEvidence(
            activityCompletedAndSaved: true,
            hasRealParticipation: true,
          ),
        ),
        throwsStateError,
      );
    });
    expect(HiveBoxes.learningActivities, isEmpty);
  });

  test('英语练习宠物奖励不改变星星汇总且活动重放幂等', () async {
    final completedAt = DateTime(2026, 7, 20, 12);
    Future<bool> record() => repository.record(
      id: 'english:practice:bonus-star',
      activityType: LearningActivityType.englishPractice,
      totalItems: 4,
      successfulItems: 0,
      starsEarned: 0,
      durationSeconds: 90,
      completedAt: completedAt,
      petRewardEvidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );

    expect(await record(), isTrue);
    expect(await record(), isFalse);
    expect(HiveBoxes.userStats.get('default_stats')!.totalStars, 0);
    expect(CheckInRepository().getByDate(completedAt), isNull);
    expect(
      PetCollectionState.fromJsonString(
        HiveBoxes.userStats.get('default_stats')!.petCollectionJson,
      ).rewards.single.ruleVersion,
      PetRewardPolicy.currentVersion,
    );
  });

  test('没有实际作答的零星活动不保存奖励意图或奖励回执', () async {
    await repository.record(
      id: 'english:all-skipped',
      activityType: LearningActivityType.englishPractice,
      totalItems: 4,
      successfulItems: 0,
      starsEarned: 0,
      durationSeconds: 10,
      completedAt: DateTime(2026, 7, 20),
      petRewardEvidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: false,
      ),
    );

    expect(
      repository.getById('english:all-skipped')!.petRewardIntentJson,
      isNull,
    );
    expect(HiveBoxes.userStats.get('default_stats'), isNull);
    expect(HiveBoxes.checkIns, isEmpty);
  });
}

Future<bool> _recordMath(
  LearningActivityRepository repository, {
  required String id,
  required DateTime completedAt,
}) {
  return repository.record(
    id: id,
    activityType: LearningActivityType.mathPractice,
    totalItems: 10,
    successfulItems: 8,
    starsEarned: 1,
    durationSeconds: 60,
    completedAt: completedAt,
  );
}
