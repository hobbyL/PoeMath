import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_reward_archive.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

import '../../helpers/hive_test_helper.dart';

PetRewardIntent _intent(int index, {String? activityId}) =>
    PetRewardIntent.capture(
      profileId: 'default',
      activityId: activityId ?? 'audit-${index.toString().padLeft(6, '0')}',
      activityType: LearningActivityType.poemQuiz,
      completedAt: DateTime.utc(2026, 12, 4, 4),
      petId: null,
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );

PetRewardReceipt _receipt(int index) => PetRewardReceipt(
  intent: _intent(index),
  ruleVersion: PetRewardPolicy.currentVersion,
  experienceGranted: 0,
  experienceQuotaConsumed: 0,
  supplementalStarsGranted: 0,
);

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
  });
  tearDown(tearDownHiveForTesting);

  for (final alreadyOversized in [false, true]) {
    test('旧 16 MiB 边界归档后仍可结算和幂等重试（已越界=$alreadyOversized）', () async {
      final base = PetCollectionState.empty().toJson();
      final baseBytes = utf8.encode(jsonEncode(base)).length;
      final receiptBytes = utf8.encode(jsonEncode(_receipt(0).toJson())).length;
      final count =
          (PetCollectionState.maxJsonBytes - baseBytes + 1) ~/
              (receiptBytes + 1) +
          (alreadyOversized ? 1 : 0);
      final seed = jsonEncode({
        ...base,
        'rewards': List.generate(count, (index) => _receipt(index).toJson()),
      });
      expect(
        utf8.encode(seed).length > PetCollectionState.maxJsonBytes,
        alreadyOversized,
      );
      await HiveBoxes.userStats.put(
        'default_stats',
        UserStats(
          profileId: 'default',
          totalStars: 50,
          petCollectionJson: seed,
        ),
      );
      final pets = PetCollectionRepository();
      expect(pets.getState().rewards.length, count);
      expect((await pets.settleReward(_intent(count)))!.wasReplayed, isFalse);
      final stored = HiveBoxes.userStats
          .get('default_stats')!
          .petCollectionJson;
      expect(
        utf8.encode(stored).length,
        lessThan(PetCollectionState.maxJsonBytes),
      );
      expect(jsonDecode(stored)['version'], 3);
      final restored = pets.getState();
      expect(restored.rewards.length, count + 1);
      expect(restored.rewards.first.intent.hasSameFacts(_intent(0)), isTrue);
      expect(restored.rewards.last.intent.hasSameFacts(_intent(count)), isTrue);
      expect((await pets.settleReward(_intent(0)))!.wasReplayed, isTrue);
      expect((await pets.settleReward(_intent(count)))!.wasReplayed, isTrue);
      expect(HiveBoxes.userStats.get('default_stats')!.totalStars, 50);
      expect(
        HiveBoxes.userStats.get('default_stats')!.petCollectionJson,
        stored,
      );
    });
  }

  test('超过旧十万条上限仍保留全部事实和顺序，新上限拒绝写入', () {
    final state = PetCollectionState.empty().copyWith(
      rewards: List.generate(100001, _receipt),
    );
    final restored = PetCollectionState.fromJsonString(state.toJsonString());
    expect(restored.rewards.length, 100001);
    for (var index = 0; index < restored.rewards.length; index++) {
      expect(
        restored.rewards[index].intent.hasSameFacts(_intent(index)),
        isTrue,
      );
    }
    final oversized = state.copyWith(
      rewards: List.filled(
        PetCollectionState.maxRewardReceipts + 1,
        _receipt(0),
      ),
    );
    expect(oversized.toJsonString, throwsFormatException);
  });

  test('归档跨块重复和伪造奖励仍由原有规则拒绝', () {
    final state = PetCollectionState.empty().copyWith(
      rewards: List.generate(513, _receipt),
    );
    final json = state.toJson();
    final tail = json['rewards'] as List;
    (tail.last as Map)['activityId'] = _intent(0).activityId;
    expect(() => PetCollectionState.fromJson(json), throwsFormatException);

    final forged = state.toJson();
    (forged['rewardChunks'] as List)[0] = base64Encode(
      gzip.encode(
        utf8.encode(
          jsonEncode([
            {..._receipt(0).toJson(), 'experienceGranted': 10},
          ]),
        ),
      ),
    );
    expect(() => PetCollectionState.fromJson(forged), throwsFormatException);
  });

  test('满级伙伴归档后继续计日额度，重放早期和最新回执不再发奖', () async {
    PetRewardIntent completed(int index) => PetRewardIntent.capture(
      profileId: 'default',
      activityId: 'max-level-$index',
      activityType: LearningActivityType.poemQuiz,
      completedAt: DateTime.utc(2026, 1, 1, 4).add(Duration(days: index ~/ 6)),
      petId: 'tiger',
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );
    final state = PetCollectionState.empty().copyWith(
      activePetId: 'tiger',
      companions: {
        'tiger': const PetCompanionState(speciesId: 'tiger', experience: 2000),
      },
      rewards: List.generate(
        700,
        (index) => PetRewardReceipt(
          intent: completed(index),
          ruleVersion: PetRewardPolicy.currentVersion,
          experienceGranted: index < 200 ? 10 : 0,
          experienceQuotaConsumed: 10,
          supplementalStarsGranted: 0,
        ),
      ),
    );
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(
        profileId: 'default',
        totalStars: 100,
        petCollectionJson: state.toJsonString(),
      ),
    );
    final pets = PetCollectionRepository();
    final settled = await pets.settleReward(completed(700));
    expect(settled!.wasReplayed, isFalse);
    expect(settled.receipt.experienceGranted, 0);
    expect(settled.receipt.experienceQuotaConsumed, 10);
    expect(pets.getState().companions['tiger']!.experience, 2000);
    expect(
      pets.getState().experienceQuotaUsed(completed(700).completedDay),
      50,
    );
    expect((await pets.settleReward(completed(0)))!.wasReplayed, isTrue);
    expect((await pets.settleReward(completed(700)))!.wasReplayed, isTrue);
    expect(pets.getState().rewards.length, 701);
    expect(HiveBoxes.userStats.get('default_stats')!.totalStars, 100);
  });

  test('损坏压缩流和解压炸弹在展开归档时被拒绝', () {
    final state = PetCollectionState.empty().copyWith(
      rewards: List.generate(513, _receipt),
    );
    final json = state.toJson();
    final chunks = json['rewardChunks'] as List;
    final corrupted = base64Decode(chunks.first as String);
    corrupted[corrupted.length - 8] ^= 0xff;
    chunks[0] = base64Encode(corrupted);
    expect(() => PetCollectionState.fromJson(json), throwsFormatException);
    chunks[0] = 'not-base64';
    expect(() => PetCollectionState.fromJson(json), throwsFormatException);
    chunks[0] = base64Encode(
      gzip.encode(List.filled(PetRewardArchive.maxChunkBytes + 1, 32)),
    );
    expect(
      () => PetCollectionState.fromJson(json),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'bounded decode',
          contains('解压后超出'),
        ),
      ),
    );
  });

  test('无法编码的新记录不会改变已保存的星星或回执', () async {
    final state = PetCollectionState.empty().copyWith(
      rewards: List.generate(512, _receipt),
    );
    final seed = state.toJsonString();
    final stats = UserStats(
      profileId: 'default',
      totalStars: 50,
      petCollectionJson: seed,
    );
    await HiveBoxes.userStats.put('default_stats', stats);
    final pets = PetCollectionRepository();
    await expectLater(
      pets.settleReward(
        _intent(512, activityId: 'x' * (PetRewardArchive.maxChunkBytes + 1)),
      ),
      throwsFormatException,
    );
    expect(HiveBoxes.userStats.get('default_stats')!.petCollectionJson, seed);
    expect(stats.petCollectionJson, seed);
    expect(HiveBoxes.userStats.get('default_stats')!.totalStars, 50);
    expect(pets.getState().rewards.length, 512);
  });
}
