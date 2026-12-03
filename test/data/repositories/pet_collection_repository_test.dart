import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/level_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/pet_collection_test_support.dart';

void main() {
  late PetCollectionRepository pets;

  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    pets = PetCollectionRepository();
  });

  tearDown(tearDownHiveForTesting);

  PetRewardEvidence evidence() => const PetRewardEvidence(
    activityCompletedAndSaved: true,
    hasRealParticipation: true,
  );

  Future<PetRewardSettlement?> complete({
    required String id,
    required LearningActivityType type,
    DateTime? at,
  }) async {
    final intent = pets.captureCompletion(
      activityId: id,
      activityType: type,
      completedAt: at ?? DateTime(2026, 11, 29, 10),
      evidence: evidence(),
    );
    return pets.settleReward(intent);
  }

  PetCatalogSnapshot catalog() => PetCatalogSnapshot.bootstrap(
    PetAssetManifest.decode(
      File('assets/pets/manifest.json').readAsStringSync(),
    ),
  );

  test('首次免费伙伴永久保留，其余伙伴按100星购买且凭证幂等', () async {
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(profileId: 'default', totalStars: 450),
    );
    final snapshot = catalog();
    final free = await pets.claimFreeSpecies(
      speciesId: 'fox',
      catalog: snapshot,
    );
    expect(free.status, PetPurchaseStatus.freeClaimed);
    expect(pets.getState().freeClaimedSpeciesId, 'fox');
    expect(
      (await pets.claimFreeSpecies(speciesId: 'fox', catalog: snapshot)).status,
      PetPurchaseStatus.alreadyOwned,
    );
    await expectLater(
      pets.claimFreeSpecies(speciesId: 'tiger', catalog: snapshot),
      throwsStateError,
    );

    final purchased = await pets.purchaseSpecies(
      speciesId: 'tiger',
      operationId: 'species-tiger-1',
      catalog: snapshot,
      purchasedAt: DateTime(2026, 12, 2),
    );
    final replay = await pets.purchaseSpecies(
      speciesId: 'tiger',
      operationId: 'species-tiger-1',
      catalog: snapshot,
      purchasedAt: DateTime(2026, 12, 3),
    );
    expect(purchased.status, PetPurchaseStatus.purchased);
    expect(purchased.price, 100);
    expect(replay.status, PetPurchaseStatus.alreadyOwned);
    expect(replay.price, 100);
    expect(pets.availableStars, 350);

    await pets.purchaseSpecies(
      speciesId: 'lion',
      operationId: 'species-lion-1',
      catalog: snapshot,
    );
    await pets.selectPet('tiger');
    await complete(
      id: 'hatch-owned-tiger',
      type: LearningActivityType.poemQuiz,
    );
    final tigerSkin = await pets.purchaseSkin(
      speciesId: 'tiger',
      skinId: 'playful',
      operationId: 'skin-tiger-playful',
      catalog: snapshot,
    );
    await pets.selectPet('lion');
    await complete(id: 'hatch-owned-lion', type: LearningActivityType.poemQuiz);
    final lionSkin = await pets.purchaseSkin(
      speciesId: 'lion',
      skinId: 'playful',
      operationId: 'skin-lion-playful',
      catalog: snapshot,
    );
    expect(tigerSkin.status, PetPurchaseStatus.purchased);
    expect(lionSkin.status, PetPurchaseStatus.purchased);
    expect(pets.getState().purchaseForSkin('tiger', 'playful')!.pricePaid, 100);
    expect(pets.getState().purchaseForSkin('lion', 'playful')!.pricePaid, 100);
    expect(pets.availableStars, 50);
  });

  test('下架伙伴不接受新的领取或购买', () async {
    final manifest = File('assets/pets/manifest.json').readAsStringSync();
    final snapshot = PetCatalogSnapshot.decode(
      catalogJson: jsonEncode({
        'schemaVersion': 1,
        'generation': 1,
        'minimumClientCapability': 1,
        'species': [
          for (final species in PetSpecies.values)
            {
              'id': species.id,
              'displayName': species.displayName,
              'priceInStars': 100,
              'isListed': species.id != 'tiger',
              'movementStyle': 'ground',
              'actionLabels': <String, String>{},
            },
        ],
        'skins': [
          for (final skin in PetSkin.values)
            {
              'id': skin.id,
              'displayName': skin.displayName,
              'priceInStars': skin.priceInStars,
              'isListed': true,
            },
        ],
      }),
      assetManifestJson: manifest,
      expectedGeneration: 1,
    );
    await expectLater(
      pets.claimFreeSpecies(speciesId: 'tiger', catalog: snapshot),
      throwsArgumentError,
    );
    await expectLater(
      pets.purchaseSpecies(
        speciesId: 'tiger',
        operationId: 'unlisted-tiger',
        catalog: snapshot,
      ),
      throwsArgumentError,
    );
  });

  test('旧累计星星立即可兑换，消费不降低累计星星和等级', () async {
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
    await complete(id: 'hatch-tiger', type: LearningActivityType.poemQuiz);

    final outcomes = await Future.wait([
      pets.purchaseSkin(
        speciesId: 'tiger',
        skinId: 'playful',
        operationId: 'purchase-tiger-playful',
      ),
      pets.purchaseSkin(
        speciesId: 'tiger',
        skinId: 'playful',
        operationId: 'purchase-tiger-playful',
      ),
    ]);

    expect(outcomes.map((result) => result.status).toSet(), {
      PetPurchaseStatus.purchased,
      PetPurchaseStatus.alreadyOwned,
    });
    expect(pets.availableStars, 0);
    expect(pets.getState().spentStars, 100);
    expect(pets.getState().ownsSkin('tiger', 'playful'), isTrue);
    expect(pets.getState().companions['tiger']!.experience, 10);

    final stats = UserStatsRepository().get();
    expect(stats.totalStars, totalStars);
    expect(stats.level, LevelCalculator.calculate(totalStars));
  });

  test('切换伙伴保留各自成长和穿戴，完成时冻结的伙伴获得经验', () async {
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(profileId: 'default', totalStars: 150),
    );
    await selectPetForTest(pets, 'tiger');
    final captured = pets.captureCompletion(
      activityId: 'captured-for-tiger',
      activityType: LearningActivityType.poemQuiz,
      completedAt: DateTime(2026, 11, 29, 10),
      evidence: evidence(),
    );
    await selectPetForTest(pets, 'lion');

    final first = await pets.settleReward(captured);
    final replay = await pets.settleReward(captured);

    expect(first!.wasReplayed, isFalse);
    expect(replay!.wasReplayed, isTrue);
    expect(replay.receipt.intent.petId, 'tiger');
    expect(pets.getState().activePetId, 'lion');
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(pets.getState().companions['lion']!.experience, 0);

    await pets.purchaseSkin(
      speciesId: 'tiger',
      skinId: 'playful',
      operationId: 'tiger-playful',
    );
    await pets.equipSkin(speciesId: 'tiger', skinId: 'playful');
    expect(pets.getState().companions['tiger']!.equippedSkinId, 'playful');
    expect(pets.getState().companions['lion']!.equippedSkinId, 'adventure');
  });

  test('同一奖励事实并发结算只增加一次经验和一条回执', () async {
    await selectPetForTest(pets, 'rabbit');
    final intent = pets.captureCompletion(
      activityId: 'parallel-rabbit-reward',
      activityType: LearningActivityType.poemQuiz,
      completedAt: DateTime(2026, 11, 29, 10),
      evidence: evidence(),
    );

    final settlements = await Future.wait([
      pets.settleReward(intent),
      pets.settleReward(intent),
    ]);

    expect(settlements.map((settlement) => settlement!.wasReplayed).toSet(), {
      false,
      true,
    });
    expect(pets.getState().companions['rabbit']!.experience, 10);
    expect(pets.getState().rewards, hasLength(1));
  });

  test('每日经验额度按完成日跨伙伴共用且宠物奖励不改变学习星', () async {
    await selectPetForTest(pets, 'mouse');
    final day = DateTime(2026, 11, 29, 9);
    for (var index = 0; index < 7; index++) {
      await complete(
        id: 'quiz-$index',
        type: LearningActivityType.poemQuiz,
        at: day.add(Duration(minutes: index)),
      );
    }
    expect(pets.getState().companions['mouse']!.experience, 60);
    expect(pets.getState().experienceQuotaUsed('2026-11-29'), 60);

    await selectPetForTest(pets, 'ox');
    for (var index = 0; index < 7; index++) {
      await complete(
        id: 'read-along-$index',
        type: LearningActivityType.readAlong,
        at: day.add(Duration(hours: 1, minutes: index)),
      );
    }
    expect(pets.getState().companions['ox']!.experience, 0);
    expect(pets.getState().experienceQuotaUsed('2026-11-29'), 60);
    expect(pets.getState().supplementalStarsEarned('2026-11-29'), 0);
    expect(UserStatsRepository().get().totalStars, 0);
    expect(
      PetCollectionState.fromJsonString(
        UserStatsRepository().get().petCollectionJson,
      ).rewards.length,
      14,
    );

    await complete(
      id: 'read-along-next-day',
      type: LearningActivityType.readAlong,
      at: day.add(const Duration(days: 1)),
    );
    expect(pets.getState().companions['ox']!.experience, 10);
    expect(pets.getState().experienceQuotaUsed('2026-11-30'), 10);
    expect(pets.getState().supplementalStarsEarned('2026-11-30'), 0);
    expect(UserStatsRepository().get().totalStars, 0);
  });

  test('保留 v1 历史补星、累计余额和皮肤购买，v2 只增加经验', () async {
    final completedAt = DateTime(2026, 11, 29, 9);
    final oldIntent = PetRewardIntent.capture(
      profileId: 'default',
      activityId: 'legacy-english-reward',
      activityType: LearningActivityType.englishPractice,
      completedAt: completedAt,
      petId: 'tiger',
      evidence: evidence(),
    );
    final oldReceipt = PetRewardReceipt(
      intent: oldIntent,
      ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
      experienceGranted: 10,
      experienceQuotaConsumed: 10,
      supplementalStarsGranted: 1,
    );
    final purchase = PetPurchaseReceipt(
      operationId: 'legacy-skin-purchase',
      petId: 'tiger',
      skinId: 'playful',
      pricePaid: 40,
      purchasedAt: completedAt,
    );
    final oldState = PetCollectionState.empty().copyWith(
      activePetId: 'tiger',
      freeClaimedSpeciesId: 'tiger',
      companions: {
        'tiger': const PetCompanionState(speciesId: 'tiger', experience: 10),
      },
      purchases: [purchase],
      rewards: [oldReceipt],
    );
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(
        profileId: 'default',
        totalStars: 41,
        level: LevelCalculator.calculate(41),
        petCollectionJson: oldState.toJsonString(),
      ),
    );

    final loaded = pets.getState();
    expect(loaded.rewards.single.ruleVersion, 1);
    expect(loaded.supplementalStarsEarned('2026-11-29'), 1);
    expect(loaded.ownsSkin('tiger', 'playful'), isTrue);
    expect(pets.availableStars, 1);

    final newSettlement = await complete(
      id: 'v2-english-reward',
      type: LearningActivityType.englishPractice,
      at: completedAt.add(const Duration(minutes: 1)),
    );
    final after = pets.getState();
    final stats = UserStatsRepository().get();

    expect(newSettlement!.receipt.ruleVersion, PetRewardPolicy.currentVersion);
    expect(newSettlement.receipt.supplementalStarsGranted, 0);
    expect(
      () => PetRewardReceipt.fromJson({
        ...newSettlement.receipt.toJson(),
        'supplementalStarsGranted': 1,
      }),
      throwsFormatException,
    );
    expect(after.rewards, hasLength(2));
    expect(after.rewards.first.ruleVersion, 1);
    expect(after.companions['tiger']!.experience, 20);
    expect(after.ownsSkin('tiger', 'playful'), isTrue);
    expect(stats.totalStars, 41);
    expect(stats.level, LevelCalculator.calculate(41));
    expect(pets.availableStars, 1);
  });

  test('UTC时间戳保留完成设备的本地日额度归属', () async {
    await selectPetForTest(pets, 'tiger');
    final localCompletion = DateTime(2026, 11, 29, 23, 30);
    final intent = pets.captureCompletion(
      activityId: 'local-day-tiger',
      activityType: LearningActivityType.readAlong,
      completedAt: localCompletion,
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );

    expect(intent.completedAt.isUtc, isTrue);
    expect(intent.completedDay, '2026-11-29');
    expect(
      PetRewardIntent.fromJson(jsonDecode(jsonEncode(intent.toJson())))
          .completedDay,
      '2026-11-29',
    );
  });

  test('备份恢复期间阻止宠物档案写入', () async {
    await PracticeDraftRepository.whileRestoring(() async {
      await expectLater(pets.selectPet('tiger'), throwsStateError);
    });
    expect(pets.getState().activePetId, isNull);
  });

  test('未领养时不补发宠物经验或星星', () async {
    for (var index = 0; index < 7; index++) {
      final result = await complete(
        id: 'no-pet-read-along-$index',
        type: LearningActivityType.readAlong,
      );
      expect(result!.receipt.experienceQuotaConsumed, 0);
    }

    expect(UserStatsRepository().get().totalStars, 0);
    expect(pets.getState().companions, isEmpty);

    await selectPetForTest(pets, 'fox');
    await complete(
      id: 'first-fox-practice',
      type: LearningActivityType.poemQuiz,
    );
    expect(pets.getState().companions['fox']!.experience, 10);
  });

  test('余额不足不留下购买回执，蛋阶段不能提前兑换或换装', () async {
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(profileId: 'default', totalStars: 30),
    );
    await selectPetForTest(pets, 'rabbit');

    await expectLater(
      pets.purchaseSkin(
        speciesId: 'rabbit',
        skinId: 'mythic',
        operationId: 'too-early',
      ),
      throwsStateError,
    );
    await expectLater(
      pets.equipSkin(speciesId: 'rabbit', skinId: 'playful'),
      throwsStateError,
    );

    await complete(id: 'hatch-rabbit', type: LearningActivityType.poemQuiz);
    final result = await pets.purchaseSkin(
      speciesId: 'rabbit',
      skinId: 'mythic',
      operationId: 'insufficient-stars',
    );
    expect(result.status, PetPurchaseStatus.insufficientStars);
    expect(result.starsNeeded, 70);
    expect(pets.getState().purchases, isEmpty);
    expect(pets.availableStars, 30);
  });

  test('用户统计的其他星星更新保留宠物档案并增加余额', () async {
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(profileId: 'default', totalStars: 120),
    );
    await selectPetForTest(pets, 'dog');
    await complete(id: 'hatch-dog', type: LearningActivityType.poemQuiz);
    await pets.purchaseSkin(
      speciesId: 'dog',
      skinId: 'playful',
      operationId: 'dog-playful',
    );

    await UserStatsRepository().addStars(5, activityId: 'later-stars');

    expect(pets.availableStars, 25);
    expect(pets.getState().ownsSkin('dog', 'playful'), isTrue);
    expect(UserStatsRepository().get().totalStars, 125);
  });

  test('损坏的宠物 JSON 不会被仓储静默覆盖', () async {
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(profileId: 'default', petCollectionJson: '{bad'),
    );

    expect(() => pets.getState(), throwsFormatException);
    await expectLater(pets.selectPet('cat'), throwsFormatException);
    expect(HiveBoxes.userStats.get('default_stats')!.petCollectionJson, '{bad');
  });
}
