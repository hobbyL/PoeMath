import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:mocktail/mocktail.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/level_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/pet_collection_test_support.dart';
import '../../helpers/parent_access_test_helper.dart';

class _FailOnceChallengeRecordBox extends Mock
    implements Box<ChallengeRecord> {}

void main() {
  late PetCollectionRepository pets;
  late BackupService backup;

  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    ProfileScope.reset();
    pets = PetCollectionRepository();
    backup = BackupService();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<void> createPurchasedPet() async {
    const totalStars = 100;
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(
        profileId: 'default',
        totalStars: totalStars,
        level: LevelCalculator.calculate(totalStars),
      ),
    );
    await selectPetForTest(pets, 'tiger');
    final intent = pets.captureCompletion(
      activityId: 'backup-hatch-tiger',
      activityType: LearningActivityType.poemQuiz,
      completedAt: DateTime(2026, 11, 29, 10),
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );
    await pets.settleReward(intent);
    await pets.purchaseSkin(
      speciesId: 'tiger',
      skinId: 'playful',
      operationId: 'backup-tiger-playful',
    );
  }

  test('新备份往返保留宠物、经验、消费和皮肤所有权', () async {
    await createPurchasedPet();
    final raw = await backup.exportToJson();
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final stats = (decoded['userStats'] as List).single as Map;
    expect(stats['petCollectionJson'], isA<String>());

    await HiveBoxes.userStats.clear();
    await backup.restoreFromJson(raw);

    expect(pets.getState().activePetId, 'tiger');
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(pets.getState().ownsSkin('tiger', 'playful'), isTrue);
    expect(
      pets.getState().rewards.single.intent.activityId,
      'backup-hatch-tiger',
    );
    expect(
      pets.getState().rewards.single.ruleVersion,
      PetRewardPolicy.currentVersion,
    );
    expect(pets.getState().rewards.single.supplementalStarsGranted, 0);
    expect(pets.availableStars, 0);
    expect(UserStatsRepository().get().totalStars, 100);
    expect(UserStatsRepository().get().level, LevelCalculator.calculate(100));
  });

  test('新备份往返保留 v1 历史补星回执且不重复增加累计星星', () async {
    await createPurchasedPet();
    final stats = UserStatsRepository().get().copy();
    final collection =
        jsonDecode(stats.petCollectionJson) as Map<String, dynamic>;
    final reward =
        (collection['rewards'] as List).single as Map<String, dynamic>;
    reward
      ..['activityType'] = LearningActivityType.englishPractice.name
      ..['ruleVersion'] = PetRewardPolicy.legacySupplementalStarRuleVersion
      ..['supplementalStarsGranted'] = 1;
    stats
      ..totalStars = 101
      ..level = LevelCalculator.calculate(101)
      ..petCollectionJson = jsonEncode(collection);
    await HiveBoxes.userStats.put('default_stats', stats);

    final raw = await backup.exportToJson();
    await HiveBoxes.userStats.clear();
    await backup.restoreFromJson(raw);

    expect(pets.getState().rewards.single.ruleVersion, 1);
    expect(pets.getState().supplementalStarsEarned('2026-11-29'), 1);
    expect(UserStatsRepository().get().totalStars, 101);
    expect(pets.getState().ownsSkin('tiger', 'playful'), isTrue);
    expect(pets.availableStars, 1);
  });

  test('归档奖励可随备份恢复，损坏归档在任何覆盖前拒绝', () async {
    await createPurchasedPet();
    for (var index = 0; index < 513; index++) {
      await pets.settleReward(
        pets.captureCompletion(
          activityId: 'archived-$index',
          activityType: LearningActivityType.poemQuiz,
          completedAt: DateTime(2026, 11, 29, 10),
          evidence: const PetRewardEvidence(
            activityCompletedAndSaved: true,
            hasRealParticipation: true,
          ),
        ),
      );
    }
    final raw = await backup.exportToJson();
    final original = pets.getState();
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final stats = (decoded['userStats'] as List).single as Map;
    final collection = jsonDecode(stats['petCollectionJson'] as String) as Map;
    expect(collection['version'], 3);
    await HiveBoxes.userStats.clear();
    await backup.restoreFromJson(raw);
    final restored = PetCollectionRepository().getState();
    expect(
      restored.rewards.map((r) => r.toJson()),
      original.rewards.map((r) => r.toJson()),
    );
    expect(restored.companions['tiger']!.experience, 60);
    expect(restored.ownsSkin('tiger', 'playful'), isTrue);
    final before = UserStatsRepository().get().petCollectionJson;
    collection['rewardChunks'] = ['broken'];
    stats['petCollectionJson'] = jsonEncode(collection);
    await expectLater(
      backup.restoreFromJson(jsonEncode(decoded)),
      throwsFormatException,
    );
    expect(UserStatsRepository().get().petCollectionJson, before);
    expect(UserStatsRepository().get().totalStars, 100);
  });

  test('旧备份缺宠物字段时保留本机宠物并按恢复星星重算余额', () async {
    await createPurchasedPet();
    final decoded =
        jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
    final stats = (decoded['userStats'] as List).single as Map<String, dynamic>;
    stats
      ..remove('petCollectionJson')
      ..['totalStars'] = 30
      ..['level'] = 0;

    await backup.restoreFromJson(jsonEncode(decoded));

    expect(pets.getState().activePetId, 'tiger');
    expect(pets.getState().ownsSkin('tiger', 'playful'), isTrue);
    expect(UserStatsRepository().get().totalStars, 30);
    expect(pets.availableStars, 0, reason: '历史消费超过恢复后的累计星星时不补造余额');
  });

  test('陪伴和省电偏好可恢复，停靠位置仍保留当前设备值', () async {
    final settings = PetSettingsRepository();
    await settings.setVisible(false);
    await settings.setMotion(PetMotionMode.saving);
    await settings.setPosition(width: .65, height: .4);
    final raw = await backup.exportToJson();
    final exported = (jsonDecode(raw) as Map)['settings'] as Map;
    expect(exported[PetSettingsRepository.visibleKey], false);
    expect(exported[PetSettingsRepository.motionKey], 'saving');
    expect(exported.containsKey(PetSettingsRepository.positionKey), false);

    await settings.setVisible(true);
    await settings.setMotion(PetMotionMode.automatic);
    await settings.setPosition(width: .35, height: .8);
    await backup.restoreFromJson(raw);
    expect(settings.get().visible, false);
    expect(settings.get().motion, PetMotionMode.saving);
    expect(settings.get().widthFraction, .35);
    expect(settings.get().heightFraction, .8);
  });

  test('非法宠物状态在备份写入前被拒绝', () async {
    await createPurchasedPet();
    final before = UserStatsRepository().get();
    final decoded =
        jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
    final stats = (decoded['userStats'] as List).single as Map<String, dynamic>;
    stats['petCollectionJson'] = '{"version":1,"activePetId":"unknown"}';

    await expectLater(
      backup.restoreFromJson(jsonEncode(decoded)),
      throwsFormatException,
    );
    expect(UserStatsRepository().get().totalStars, before.totalStars);
    expect(
      UserStatsRepository().get().petCollectionJson,
      before.petCollectionJson,
    );
  });

  test('后续记录写入失败时恢复原宠物经验、消费和皮肤所有权', () async {
    await createPurchasedPet();
    final decoded =
        jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
    final stats = (decoded['userStats'] as List).single as Map<String, dynamic>;
    stats['petCollectionJson'] = '';

    final originalBox = HiveBoxes.challengeRecords;
    final failingBox = _FailOnceChallengeRecordBox();
    var clearCalls = 0;
    when(() => failingBox.values).thenReturn(const <ChallengeRecord>[]);
    when(() => failingBox.clear()).thenAnswer((_) async {
      if (clearCalls++ == 0) throw StateError('restore write failure');
      return 0;
    });
    HiveBoxes.challengeRecords = failingBox;

    try {
      await expectLater(
        backup.restoreFromJson(jsonEncode(decoded)),
        throwsA(isA<StateError>()),
      );

      expect(clearCalls, 2, reason: '首次失败后必须执行一次完整回滚');
      expect(pets.getState().activePetId, 'tiger');
      expect(pets.getState().companions['tiger']!.experience, 10);
      expect(pets.getState().ownsSkin('tiger', 'playful'), isTrue);
      expect(pets.availableStars, 0);
      expect(UserStatsRepository().get().totalStars, 100);
    } finally {
      HiveBoxes.challengeRecords = originalBox;
    }
  });
}
