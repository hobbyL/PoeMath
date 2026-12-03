import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

enum PetPurchaseStatus {
  purchased,
  freeClaimed,
  alreadyOwned,
  insufficientStars,
}

class PetPurchaseResult {
  const PetPurchaseResult({
    required this.status,
    required this.price,
    required this.availableStars,
  });

  final PetPurchaseStatus status;
  final int price;
  final int availableStars;

  int get starsNeeded => (price - availableStars).clamp(0, price).toInt();
}

class PetRewardSettlement {
  const PetRewardSettlement({required this.receipt, required this.wasReplayed});

  final PetRewardReceipt receipt;
  final bool wasReplayed;
}

/// Profile-scoped persistence for the active companion, individual growth,
/// purchases, and reward receipts. All mutations share the existing user
/// stats settlement lock and are committed with one UserStats Hive put.
class PetCollectionRepository {
  final PracticeDraftRepository _restoreGuard = PracticeDraftRepository();

  String get _statsKey => ProfileScope.key('stats');

  UserStats _readStats() =>
      HiveBoxes.userStats.get(_statsKey) ??
      UserStats(profileId: ProfileScope.currentId);

  PetCollectionState _readState(UserStats stats) {
    final state = PetCollectionState.fromJsonString(stats.petCollectionJson);
    for (final receipt in state.rewards) {
      if (receipt.intent.profileId != stats.profileId) {
        throw const FormatException('宠物奖励回执与用户档案不匹配');
      }
    }
    return state;
  }

  PetCollectionState getState() => _readState(_readStats());

  int get availableStars {
    final stats = _readStats();
    return _readState(stats).availableStars(stats.totalStars);
  }

  Future<PetPurchaseResult> claimFreeSpecies({
    required String speciesId,
    required PetCatalogSnapshot catalog,
  }) async {
    final product = catalog.speciesById[speciesId];
    if (product == null || !product.isListed) {
      throw ArgumentError.value(speciesId, 'speciesId', '伙伴当前未上架');
    }
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          _assertProfile(profileId, profileRevision);
          final stats = _readStats().copy();
          final state = _readState(stats);
          final existing = state.companions[speciesId];
          if (existing != null) {
            return PetPurchaseResult(
              status: PetPurchaseStatus.alreadyOwned,
              price: 0,
              availableStars: state.availableStars(stats.totalStars),
            );
          }
          if (state.freeClaimedSpeciesId != null) {
            throw StateError('首次免费领取机会已使用');
          }
          final companions = Map<String, PetCompanionState>.of(state.companions)
            ..[speciesId] = PetCompanionState(speciesId: speciesId);
          final updated = state.copyWith(
            activePetId: speciesId,
            freeClaimedSpeciesId: speciesId,
            companions: companions,
          );
          await _save(stats, updated);
          return PetPurchaseResult(
            status: PetPurchaseStatus.freeClaimed,
            price: 0,
            availableStars: updated.availableStars(stats.totalStars),
          );
        },
      ),
    );
  }

  Future<PetPurchaseResult> purchaseSpecies({
    required String speciesId,
    required String operationId,
    required PetCatalogSnapshot catalog,
    DateTime? purchasedAt,
  }) async {
    if (operationId.trim().isEmpty || operationId.length > 128) {
      throw ArgumentError.value(operationId, 'operationId', '无效的兑换操作 ID');
    }
    final product = catalog.speciesById[speciesId];
    if (product == null || !product.isListed) {
      throw ArgumentError.value(speciesId, 'speciesId', '伙伴当前未上架');
    }
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          _assertProfile(profileId, profileRevision);
          final stats = _readStats().copy();
          final state = _readState(stats);
          final byOperation = state.speciesPurchaseByOperationId(operationId);
          if (byOperation != null) {
            if (byOperation.speciesId != speciesId) {
              throw StateError('兑换操作 ID 已用于其他商品');
            }
            return PetPurchaseResult(
              status: PetPurchaseStatus.alreadyOwned,
              price: byOperation.pricePaid,
              availableStars: state.availableStars(stats.totalStars),
            );
          }
          if (state.companions.containsKey(speciesId)) {
            return PetPurchaseResult(
              status: PetPurchaseStatus.alreadyOwned,
              price: 0,
              availableStars: state.availableStars(stats.totalStars),
            );
          }
          final balance = state.availableStars(stats.totalStars);
          if (balance < product.priceInStars) {
            return PetPurchaseResult(
              status: PetPurchaseStatus.insufficientStars,
              price: product.priceInStars,
              availableStars: balance,
            );
          }
          final receipt = PetSpeciesPurchaseReceipt(
            operationId: operationId,
            speciesId: speciesId,
            pricePaid: product.priceInStars,
            purchasedAt: purchasedAt ?? DateTime.now(),
          );
          final companions = Map<String, PetCompanionState>.of(state.companions)
            ..[speciesId] = PetCompanionState(speciesId: speciesId);
          final updated = state.copyWith(
            activePetId: speciesId,
            companions: companions,
            speciesPurchases: [...state.speciesPurchases, receipt],
          );
          await _save(stats, updated);
          return PetPurchaseResult(
            status: PetPurchaseStatus.purchased,
            price: receipt.pricePaid,
            availableStars: updated.availableStars(stats.totalStars),
          );
        },
      ),
    );
  }

  Future<PetCollectionState> selectPet(String speciesId) async {
    if (!PetCatalog.isSafeProductId(speciesId)) {
      throw ArgumentError.value(speciesId, 'speciesId', '伙伴 ID 无效');
    }
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          _assertProfile(profileId, profileRevision);
          final stats = _readStats().copy();
          final state = _readState(stats);
          if (!state.companions.containsKey(speciesId)) {
            throw StateError('伙伴尚未拥有：$speciesId');
          }
          final updated = state.copyWith(activePetId: speciesId);
          await _save(stats, updated);
          return updated;
        },
      ),
    );
  }

  Future<PetCollectionState> renamePet({
    required String speciesId,
    required String nickname,
  }) async {
    final normalized = nickname.trim();
    _validateNickname(normalized);
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          _assertProfile(profileId, profileRevision);
          final stats = _readStats().copy();
          final state = _readState(stats);
          final companion = state.companions[speciesId];
          if (companion == null) {
            throw StateError('尚未选择该伙伴：$speciesId');
          }
          final companions = Map<String, PetCompanionState>.of(state.companions)
            ..[speciesId] = companion.copyWith(nickname: normalized);
          final updated = state.copyWith(companions: companions);
          await _save(stats, updated);
          return updated;
        },
      ),
    );
  }

  Future<PetPurchaseResult> purchaseSkin({
    required String speciesId,
    required String skinId,
    required String operationId,
    PetCatalogSnapshot? catalog,
    DateTime? purchasedAt,
  }) async {
    if (operationId.trim().isEmpty || operationId.length > 128) {
      throw ArgumentError.value(operationId, 'operationId', '无效的兑换操作 ID');
    }
    if (!PetCatalog.isSafeProductId(speciesId)) {
      throw ArgumentError.value(speciesId, 'speciesId', '伙伴 ID 无效');
    }
    if (!PetCatalog.isSafeProductId(skinId)) {
      throw ArgumentError.value(skinId, 'skinId', '皮肤 ID 无效');
    }
    final skinProduct = catalog?.skinsById[skinId];
    final fallbackSkin = PetCatalog.findSkin(skinId);
    final price = skinProduct?.priceInStars ?? fallbackSkin?.priceInStars;
    if (price == null || skinId == PetCatalogSnapshot.freeBaseSkinId) {
      throw ArgumentError.value(skinId, 'skinId', '皮肤当前不可兑换');
    }

    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          _assertProfile(profileId, profileRevision);
          final stats = _readStats().copy();
          final state = _readState(stats);
          final companion = state.companions[speciesId];
          if (companion == null) {
            throw StateError('尚未选择该伙伴：$speciesId');
          }
          if (PetProgress.stageForExperience(companion.experience) ==
              PetStage.egg) {
            throw StateError('宠物孵化后才能兑换皮肤');
          }

          final previousOperation = state.purchaseByOperationId(operationId);
          if (previousOperation != null) {
            if (previousOperation.petId != speciesId ||
                previousOperation.skinId != skinId) {
              throw StateError('兑换操作 ID 已用于其他商品');
            }
            return PetPurchaseResult(
              status: PetPurchaseStatus.alreadyOwned,
              price: previousOperation.pricePaid,
              availableStars: state.availableStars(stats.totalStars),
            );
          }

          if (state.ownsSkin(speciesId, skinId)) {
            return PetPurchaseResult(
              status: PetPurchaseStatus.alreadyOwned,
              price: 0,
              availableStars: state.availableStars(stats.totalStars),
            );
          }
          if (catalog != null &&
              (skinProduct == null || !skinProduct.isListed)) {
            throw ArgumentError.value(skinId, 'skinId', '皮肤当前未上架');
          }
          if (skinId == PetCatalogSnapshot.freeBaseSkinId) {
            // The default skin is implicitly owned and can never consume stars.
            return PetPurchaseResult(
              status: PetPurchaseStatus.alreadyOwned,
              price: 0,
              availableStars: state.availableStars(stats.totalStars),
            );
          }

          final balance = state.availableStars(stats.totalStars);
          if (balance < price) {
            return PetPurchaseResult(
              status: PetPurchaseStatus.insufficientStars,
              price: price,
              availableStars: balance,
            );
          }

          final receipt = PetPurchaseReceipt(
            operationId: operationId,
            petId: speciesId,
            skinId: skinId,
            pricePaid: price,
            purchasedAt: purchasedAt ?? DateTime.now(),
          );
          final updated = state.copyWith(
            purchases: [...state.purchases, receipt],
          );
          await _save(stats, updated);
          return PetPurchaseResult(
            status: PetPurchaseStatus.purchased,
            price: receipt.pricePaid,
            availableStars: updated.availableStars(stats.totalStars),
          );
        },
      ),
    );
  }

  Future<PetCollectionState> equipSkin({
    required String speciesId,
    required String skinId,
  }) async {
    if (!PetCatalog.isSafeProductId(skinId)) {
      throw ArgumentError.value(skinId, 'skinId', '皮肤 ID 无效');
    }
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          _assertProfile(profileId, profileRevision);
          final stats = _readStats().copy();
          final state = _readState(stats);
          final companion = state.companions[speciesId];
          if (companion == null) {
            throw StateError('尚未选择该伙伴：$speciesId');
          }
          if (PetProgress.stageForExperience(companion.experience) ==
              PetStage.egg) {
            throw StateError('宠物孵化后才能换装');
          }
          if (!state.ownsSkin(speciesId, skinId)) {
            throw StateError('尚未拥有该皮肤：$speciesId/$skinId');
          }
          final companions = Map<String, PetCompanionState>.of(state.companions)
            ..[speciesId] = companion.copyWith(equippedSkinId: skinId);
          final updated = state.copyWith(companions: companions);
          await _save(stats, updated);
          return updated;
        },
      ),
    );
  }

  PetRewardIntent captureCompletion({
    required String activityId,
    required LearningActivityType activityType,
    required DateTime completedAt,
    required PetRewardEvidence evidence,
  }) {
    PracticeDraftRepository.assertSnapshotAllowed();
    final state = getState();
    return PetRewardIntent.capture(
      profileId: ProfileScope.currentId,
      activityId: activityId,
      activityType: activityType,
      completedAt: completedAt,
      petId: state.activePetId,
      evidence: evidence,
    );
  }

  /// Settles XP, its daily quota, and the versioned receipt in the same
  /// UserStats write. Current rules do not change learning stars.
  /// Duplicate activity IDs are no-ops.
  Future<PetRewardSettlement?> settleReward(PetRewardIntent intent) async {
    _assertProfile(intent.profileId, ProfileScope.revision);
    if (!intent.evidence.qualifies) return null;
    return _restoreGuard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        () async {
          if (intent.profileId != ProfileScope.currentId) {
            throw StateError('学习活动档案已切换，拒绝跨档案发放宠物奖励');
          }
          final stats = _readStats().copy();
          if (stats.profileId != intent.profileId) {
            throw StateError('宠物奖励档案不匹配');
          }
          final state = _readState(stats);
          final existing = state.rewardForActivity(intent.activityId);
          if (existing != null) {
            if (!existing.intent.hasSameFacts(intent)) {
              throw StateError('活动 ID ${intent.activityId} 已使用不同奖励事实');
            }
            return PetRewardSettlement(receipt: existing, wasReplayed: true);
          }
          if (intent.petId != null &&
              !state.companions.containsKey(intent.petId)) {
            throw StateError('活动完成时的伙伴档案不存在：${intent.petId}');
          }

          final companion = intent.petId == null
              ? null
              : state.companions[intent.petId!];
          final decision = PetRewardPolicy.calculate(
            activityType: intent.activityType,
            evidence: intent.evidence,
            hasActivePet: companion != null,
            activePetExperience: companion?.experience ?? 0,
            experienceQuotaUsedToday: state.experienceQuotaUsed(
              intent.completedDay,
            ),
          );
          final receipt = PetRewardReceipt(
            intent: intent,
            ruleVersion: PetRewardPolicy.currentVersion,
            experienceGranted: decision.experienceGranted,
            experienceQuotaConsumed: decision.experienceQuotaConsumed,
            supplementalStarsGranted: decision.supplementalStarsGranted,
          );
          final rewards = [...state.rewards, receipt];
          var companions = state.companions;
          if (companion != null && decision.experienceGranted > 0) {
            companions = Map<String, PetCompanionState>.of(companions)
              ..[companion.speciesId] = companion.copyWith(
                experience: companion.experience + decision.experienceGranted,
              );
          }
          final updated = state.copyWith(
            companions: companions,
            rewards: rewards,
          );
          await _save(stats, updated);
          return PetRewardSettlement(receipt: receipt, wasReplayed: false);
        },
      ),
    );
  }

  Future<void> _save(UserStats stats, PetCollectionState state) async {
    stats.petCollectionJson = state.toJsonString();
    await HiveBoxes.userStats.put(_statsKey, stats);
  }

  void _assertProfile(String profileId, int revision) {
    if (profileId != ProfileScope.currentId ||
        revision != ProfileScope.revision) {
      throw StateError('档案已切换，拒绝写入宠物数据');
    }
  }

  void _validateNickname(String value) {
    if (value.isEmpty ||
        value.runes.length > 20 ||
        RegExp(r'[\u0000-\u001F\u007F]').hasMatch(value)) {
      throw ArgumentError.value(value, 'nickname', '昵称需为 1–20 个字符');
    }
  }
}
