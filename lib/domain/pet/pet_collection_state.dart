import 'dart:convert';

import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/domain/pet/pet_reward_archive.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

/// A completion-time snapshot of the facts needed to settle pet rewards.
///
/// The active pet and local calendar day are frozen when the learning activity
/// is completed. The timestamp is stored as UTC for portable identity while
/// the source device's local day is kept separately for daily quota accounting.
/// Retrying later must not move XP to a newly selected pet or another day.
class PetRewardIntent {
  const PetRewardIntent({
    required this.profileId,
    required this.activityId,
    required this.activityType,
    required this.completedAt,
    required this.completedDay,
    required this.petId,
    required this.evidence,
  });

  final String profileId;
  final String activityId;
  final LearningActivityType activityType;
  final DateTime completedAt;
  final String completedDay;
  final String? petId;
  final PetRewardEvidence evidence;

  factory PetRewardIntent.capture({
    required String profileId,
    required String activityId,
    required LearningActivityType activityType,
    required DateTime completedAt,
    required String? petId,
    required PetRewardEvidence evidence,
  }) {
    if (profileId.trim().isEmpty) {
      throw ArgumentError.value(profileId, 'profileId', '不能为空');
    }
    if (activityId.trim().isEmpty) {
      throw ArgumentError.value(activityId, 'activityId', '不能为空');
    }
    final localDay = dayKey(completedAt);
    return PetRewardIntent(
      profileId: profileId,
      activityId: activityId,
      activityType: activityType,
      completedAt: completedAt.toUtc(),
      completedDay: localDay,
      petId: petId,
      evidence: evidence,
    );
  }

  static String dayKey(DateTime date) =>
      '${date.toLocal().year.toString().padLeft(4, '0')}-'
      '${date.toLocal().month.toString().padLeft(2, '0')}-'
      '${date.toLocal().day.toString().padLeft(2, '0')}';

  Map<String, Object?> toJson() => {
    'profileId': profileId,
    'activityId': activityId,
    'activityType': activityType.name,
    'completedAt': completedAt.toIso8601String(),
    'completedDay': completedDay,
    'petId': petId,
    'activityCompletedAndSaved': evidence.activityCompletedAndSaved,
    'hasRealParticipation': evidence.hasRealParticipation,
  };

  factory PetRewardIntent.fromJson(Object? json) {
    final map = _objectMap(json, 'rewardIntent');
    _requireExactKeys(map, const {
      'profileId',
      'activityId',
      'activityType',
      'completedAt',
      'completedDay',
      'petId',
      'activityCompletedAndSaved',
      'hasRealParticipation',
    }, 'rewardIntent');

    final profileId = _requiredString(map, 'profileId', 'rewardIntent');
    final activityId = _requiredString(map, 'activityId', 'rewardIntent');
    final activityTypeName = _requiredString(
      map,
      'activityType',
      'rewardIntent',
    );
    final activityType = _activityTypeFromName(activityTypeName);
    final completedAt = _dateTime(
      map['completedAt'],
      'rewardIntent.completedAt',
    );
    final completedDay = _requiredString(map, 'completedDay', 'rewardIntent');
    _validateDayKey(completedDay, 'rewardIntent.completedDay');
    final petId = map['petId'];
    if (petId != null && petId is! String) {
      throw const FormatException('rewardIntent.petId 必须是字符串或 null');
    }
    if (petId is String && !PetCatalog.isSafeProductId(petId)) {
      throw FormatException('rewardIntent.petId 未知：$petId');
    }

    return PetRewardIntent(
      profileId: profileId,
      activityId: activityId,
      activityType: activityType,
      completedAt: completedAt,
      completedDay: completedDay,
      petId: petId as String?,
      evidence: PetRewardEvidence(
        activityCompletedAndSaved: _requiredBool(
          map,
          'activityCompletedAndSaved',
          'rewardIntent',
        ),
        hasRealParticipation: _requiredBool(
          map,
          'hasRealParticipation',
          'rewardIntent',
        ),
      ),
    );
  }

  /// Validate snapshots embedded in source records and portable backups.
  static String? validateCompletionJson(
    Object? value, {
    required DateTime? completedAt,
    required LearningActivityType activityType,
    String? activityId,
    String? profileId,
  }) {
    if (value == null) return null;
    if (value is! String) throw const FormatException('完成奖励快照必须是字符串');
    if (value.isEmpty) return value;
    final intent = PetRewardIntent.fromJson(jsonDecode(value));
    if (!intent.evidence.qualifies ||
        completedAt == null ||
        !intent.completedAt.isAtSameMomentAs(completedAt) ||
        intent.activityType != activityType ||
        activityId != null && intent.activityId != activityId ||
        profileId != null && intent.profileId != profileId) {
      throw const FormatException('奖励快照与完成记录不匹配');
    }
    return value;
  }

  bool hasSameFacts(PetRewardIntent other) =>
      profileId == other.profileId &&
      activityId == other.activityId &&
      activityType == other.activityType &&
      completedAt.isAtSameMomentAs(other.completedAt) &&
      completedDay == other.completedDay &&
      petId == other.petId &&
      evidence.activityCompletedAndSaved ==
          other.evidence.activityCompletedAndSaved &&
      evidence.hasRealParticipation == other.evidence.hasRealParticipation;
}

/// Immutable fact recording one activity's exact pet reward outcome.
class PetRewardReceipt {
  const PetRewardReceipt({
    required this.intent,
    required this.ruleVersion,
    required this.experienceGranted,
    required this.experienceQuotaConsumed,
    required this.supplementalStarsGranted,
  });

  final PetRewardIntent intent;
  final int ruleVersion;
  final int experienceGranted;
  final int experienceQuotaConsumed;
  final int supplementalStarsGranted;

  Map<String, Object?> toJson() => {
    ...intent.toJson(),
    'ruleVersion': ruleVersion,
    'experienceGranted': experienceGranted,
    'experienceQuotaConsumed': experienceQuotaConsumed,
    'supplementalStarsGranted': supplementalStarsGranted,
  };

  factory PetRewardReceipt.fromJson(Object? json) {
    final map = _objectMap(json, 'rewardReceipt');
    _requireExactKeys(map, const {
      'profileId',
      'activityId',
      'activityType',
      'completedAt',
      'completedDay',
      'petId',
      'activityCompletedAndSaved',
      'hasRealParticipation',
      'ruleVersion',
      'experienceGranted',
      'experienceQuotaConsumed',
      'supplementalStarsGranted',
    }, 'rewardReceipt');
    final intent = PetRewardIntent.fromJson({
      for (final key in const [
        'profileId',
        'activityId',
        'activityType',
        'completedAt',
        'completedDay',
        'petId',
        'activityCompletedAndSaved',
        'hasRealParticipation',
      ])
        key: map[key],
    });
    final ruleVersion = _nonNegativeInt(
      map['ruleVersion'],
      'rewardReceipt.ruleVersion',
    );
    if (ruleVersion != PetRewardPolicy.legacySupplementalStarRuleVersion &&
        ruleVersion != PetRewardPolicy.currentVersion) {
      throw FormatException('不支持的宠物奖励规则版本：$ruleVersion');
    }
    final experienceGranted = _nonNegativeInt(
      map['experienceGranted'],
      'rewardReceipt.experienceGranted',
    );
    final quotaConsumed = _nonNegativeInt(
      map['experienceQuotaConsumed'],
      'rewardReceipt.experienceQuotaConsumed',
    );
    final starsGranted = _nonNegativeInt(
      map['supplementalStarsGranted'],
      'rewardReceipt.supplementalStarsGranted',
    );
    final maxStars =
        ruleVersion == PetRewardPolicy.legacySupplementalStarRuleVersion
        ? PetRewardPolicy.legacySupplementalStarsPerActivity
        : 0;
    if (experienceGranted > PetRewardPolicy.experiencePerActivity ||
        quotaConsumed > PetRewardPolicy.experiencePerActivity ||
        experienceGranted > quotaConsumed ||
        starsGranted > maxStars) {
      throw const FormatException('rewardReceipt 超出单次奖励范围');
    }
    if (quotaConsumed > 0 && intent.petId == null) {
      throw const FormatException('未绑定宠物的 rewardReceipt 不能消耗经验额度');
    }

    return PetRewardReceipt(
      intent: intent,
      ruleVersion: ruleVersion,
      experienceGranted: experienceGranted,
      experienceQuotaConsumed: quotaConsumed,
      supplementalStarsGranted: starsGranted,
    );
  }
}

/// Per-species growth and current outfit. Paid ownership is derived from the
/// collection's purchase receipts so the receipt and entitlement cannot drift.
class PetCompanionState {
  const PetCompanionState({
    required this.speciesId,
    this.nickname = '',
    this.experience = 0,
    this.equippedSkinId = 'adventure',
  });

  final String speciesId;
  final String nickname;
  final int experience;
  final String equippedSkinId;

  PetCompanionState copyWith({
    String? nickname,
    int? experience,
    String? equippedSkinId,
  }) => PetCompanionState(
    speciesId: speciesId,
    nickname: nickname ?? this.nickname,
    experience: experience ?? this.experience,
    equippedSkinId: equippedSkinId ?? this.equippedSkinId,
  );

  Map<String, Object> toJson() => {
    'speciesId': speciesId,
    'nickname': nickname,
    'experience': experience,
    'equippedSkinId': equippedSkinId,
  };

  factory PetCompanionState.fromJson(Object? json) {
    final map = _objectMap(json, 'companion');
    _requireExactKeys(map, const {
      'speciesId',
      'nickname',
      'experience',
      'equippedSkinId',
    }, 'companion');
    final speciesId = _requiredString(map, 'speciesId', 'companion');
    if (!PetCatalog.isSafeProductId(speciesId)) {
      throw FormatException('companion.speciesId 未知：$speciesId');
    }
    final nickname = map['nickname'];
    if (nickname is! String) {
      throw const FormatException('companion.nickname 必须是字符串');
    }
    _validateNickname(nickname, allowEmpty: true);
    final experience = _nonNegativeInt(
      map['experience'],
      'companion.experience',
    );
    if (experience > PetProgress.maxExperience) {
      throw const FormatException('companion.experience 超出等级上限');
    }
    final equippedSkinId = _requiredString(map, 'equippedSkinId', 'companion');
    if (!PetCatalog.isSafeProductId(equippedSkinId)) {
      throw FormatException('companion.equippedSkinId 未知：$equippedSkinId');
    }
    return PetCompanionState(
      speciesId: speciesId,
      nickname: nickname,
      experience: experience,
      equippedSkinId: equippedSkinId,
    );
  }
}

/// A completed star purchase. Its price is a historical snapshot and is never
/// recalculated from the current catalog.
class PetPurchaseReceipt {
  const PetPurchaseReceipt({
    required this.operationId,
    required this.petId,
    required this.skinId,
    required this.pricePaid,
    required this.purchasedAt,
  });

  final String operationId;
  final String petId;
  final String skinId;
  final int pricePaid;
  final DateTime purchasedAt;

  Map<String, Object> toJson() => {
    'operationId': operationId,
    'petId': petId,
    'skinId': skinId,
    'pricePaid': pricePaid,
    'purchasedAt': purchasedAt.toIso8601String(),
  };

  factory PetPurchaseReceipt.fromJson(Object? json) {
    final map = _objectMap(json, 'purchaseReceipt');
    _requireExactKeys(map, const {
      'operationId',
      'petId',
      'skinId',
      'pricePaid',
      'purchasedAt',
    }, 'purchaseReceipt');
    final operationId = _requiredString(map, 'operationId', 'purchaseReceipt');
    final petId = _requiredString(map, 'petId', 'purchaseReceipt');
    final skinId = _requiredString(map, 'skinId', 'purchaseReceipt');
    if (!PetCatalog.isSafeProductId(petId) ||
        !PetCatalog.isSafeProductId(skinId)) {
      throw const FormatException('purchaseReceipt 商品 ID 无效');
    }
    if (skinId == PetSkin.adventure.id) {
      throw const FormatException('purchaseReceipt.skinId 不是可兑换皮肤');
    }
    final pricePaid = _nonNegativeInt(
      map['pricePaid'],
      'purchaseReceipt.pricePaid',
    );
    if (pricePaid == 0) {
      throw const FormatException('purchaseReceipt.pricePaid 必须大于 0');
    }
    return PetPurchaseReceipt(
      operationId: operationId,
      petId: petId,
      skinId: skinId,
      pricePaid: pricePaid,
      purchasedAt: _dateTime(map['purchasedAt'], 'purchaseReceipt.purchasedAt'),
    );
  }
}

/// Historical receipt for one star purchase of a companion species.
class PetSpeciesPurchaseReceipt {
  const PetSpeciesPurchaseReceipt({
    required this.operationId,
    required this.speciesId,
    required this.pricePaid,
    required this.purchasedAt,
  });

  final String operationId;
  final String speciesId;
  final int pricePaid;
  final DateTime purchasedAt;

  Map<String, Object> toJson() => {
    'operationId': operationId,
    'speciesId': speciesId,
    'pricePaid': pricePaid,
    'purchasedAt': purchasedAt.toIso8601String(),
  };

  factory PetSpeciesPurchaseReceipt.fromJson(Object? json) {
    final map = _objectMap(json, 'speciesPurchaseReceipt');
    _requireExactKeys(map, const {
      'operationId',
      'speciesId',
      'pricePaid',
      'purchasedAt',
    }, 'speciesPurchaseReceipt');
    final operationId = _requiredString(
      map,
      'operationId',
      'speciesPurchaseReceipt',
    );
    final speciesId = _requiredString(
      map,
      'speciesId',
      'speciesPurchaseReceipt',
    );
    if (!PetCatalog.isSafeProductId(speciesId)) {
      throw const FormatException('speciesPurchaseReceipt.speciesId 无效');
    }
    final pricePaid = _nonNegativeInt(
      map['pricePaid'],
      'speciesPurchaseReceipt.pricePaid',
    );
    if (pricePaid == 0) {
      throw const FormatException('speciesPurchaseReceipt.pricePaid 必须大于 0');
    }
    return PetSpeciesPurchaseReceipt(
      operationId: operationId,
      speciesId: speciesId,
      pricePaid: pricePaid,
      purchasedAt: _dateTime(
        map['purchasedAt'],
        'speciesPurchaseReceipt.purchasedAt',
      ),
    );
  }
}

/// Persisted state for one profile's selected and previously selected pets.
/// The stage and level are always derived from experience, never duplicated.
class PetCollectionState {
  PetCollectionState._({
    required this.activePetId,
    required this.freeClaimedSpeciesId,
    required Map<String, PetCompanionState> companions,
    required Set<String> legacyOwnedSpeciesIds,
    required List<PetSpeciesPurchaseReceipt> speciesPurchases,
    required List<PetPurchaseReceipt> purchases,
    required List<PetRewardReceipt> rewards,
  }) : companions = Map.unmodifiable(companions),
       legacyOwnedSpeciesIds = Set.unmodifiable(legacyOwnedSpeciesIds),
       speciesPurchases = List.unmodifiable(speciesPurchases),
       purchases = List.unmodifiable(purchases),
       rewards = List.unmodifiable(rewards);

  static const int currentVersion = 3;
  static const int maxJsonBytes = 16 * 1024 * 1024;
  // Recover legacy payloads already written past the former reader limit.
  static const int maxLegacyJsonBytes = 64 * 1024 * 1024;
  static const int maxRewardReceipts = PetRewardArchive.maxRecords;
  static const int maxCompanions = 4096;
  static const int maxPurchaseReceipts = 100000;

  final String? activePetId;
  final String? freeClaimedSpeciesId;
  final Map<String, PetCompanionState> companions;
  final Set<String> legacyOwnedSpeciesIds;
  final List<PetSpeciesPurchaseReceipt> speciesPurchases;
  final List<PetPurchaseReceipt> purchases;
  final List<PetRewardReceipt> rewards;

  factory PetCollectionState.empty() => PetCollectionState._(
    activePetId: null,
    freeClaimedSpeciesId: null,
    companions: const {},
    legacyOwnedSpeciesIds: const {},
    speciesPurchases: const [],
    purchases: const [],
    rewards: const [],
  );

  factory PetCollectionState.fromJsonString(String json) {
    if (json.isEmpty) return PetCollectionState.empty();
    if (json.length > maxLegacyJsonBytes) {
      throw const FormatException('宠物数据超出允许大小');
    }
    final byteLength = utf8.encode(json).length;
    if (byteLength > maxLegacyJsonBytes) {
      throw const FormatException('宠物数据超出允许大小');
    }
    final decoded = _objectMap(jsonDecode(json), 'petCollection');
    if (decoded['version'] != 1 &&
        decoded['version'] != 2 &&
        byteLength > maxJsonBytes) {
      throw const FormatException('宠物数据超出允许大小');
    }
    return PetCollectionState.fromJson(decoded);
  }

  factory PetCollectionState.fromJson(Object? json) {
    final map = _objectMap(json, 'petCollection');
    final version = _nonNegativeInt(map['version'], 'petCollection.version');
    if (version != 1 && version != 2 && version != currentVersion) {
      throw FormatException('不支持的宠物数据版本：$version');
    }
    _requireExactKeys(
      map,
      version == 1
          ? const {
              'version',
              'activePetId',
              'companions',
              'purchases',
              'rewards',
            }
          : {
              'version',
              'activePetId',
              'freeClaimedSpeciesId',
              'companions',
              'legacyOwnedSpeciesIds',
              'speciesPurchases',
              'purchases',
              'rewards',
              if (version == 3) 'rewardChunks',
            },
      'petCollection',
    );

    final rawActivePetId = map['activePetId'];
    if (rawActivePetId != null && rawActivePetId is! String) {
      throw const FormatException('petCollection.activePetId 必须是字符串或 null');
    }
    final rawFreeClaimedSpeciesId = version == 1
        ? null
        : map['freeClaimedSpeciesId'];
    if (rawFreeClaimedSpeciesId != null && rawFreeClaimedSpeciesId is! String) {
      throw const FormatException(
        'petCollection.freeClaimedSpeciesId 必须是字符串或 null',
      );
    }
    final rawCompanions = map['companions'];
    final rawSpeciesPurchases = version == 1
        ? const <Object?>[]
        : map['speciesPurchases'];
    final rawLegacyOwnedSpeciesIds = version == 1
        ? null
        : map['legacyOwnedSpeciesIds'];
    final rawPurchases = map['purchases'];
    final rawTail = map['rewards'];
    if (rawCompanions is! List ||
        rawSpeciesPurchases is! List ||
        version >= 2 && rawLegacyOwnedSpeciesIds is! List ||
        rawPurchases is! List ||
        rawTail is! List) {
      throw const FormatException('petCollection 的集合字段必须是数组');
    }
    if (rawCompanions.length > maxCompanions ||
        rawSpeciesPurchases.length > maxPurchaseReceipts ||
        rawPurchases.length > maxPurchaseReceipts ||
        rawTail.length > maxRewardReceipts) {
      throw const FormatException('petCollection 的记录数量超出允许范围');
    }
    final rawRewards = version == 3
        ? PetRewardArchive.decode(map['rewardChunks'], rawTail)
        : rawTail;

    final companions = <String, PetCompanionState>{};
    for (final raw in rawCompanions) {
      final companion = PetCompanionState.fromJson(raw);
      if (companions.containsKey(companion.speciesId)) {
        throw FormatException('petCollection 重复伙伴：${companion.speciesId}');
      }
      companions[companion.speciesId] = companion;
    }

    final legacyOwnedSpeciesIds = version == 1
        ? companions.keys.toSet()
        : (rawLegacyOwnedSpeciesIds as List).map((value) {
            if (value is! String || !PetCatalog.isSafeProductId(value)) {
              throw const FormatException('旧版伙伴权益 ID 无效');
            }
            return value;
          }).toSet();
    if (version == currentVersion &&
        legacyOwnedSpeciesIds.length !=
            (rawLegacyOwnedSpeciesIds as List).length) {
      throw const FormatException('旧版伙伴权益包含重复 ID');
    }

    final speciesPurchases = rawSpeciesPurchases
        .map(PetSpeciesPurchaseReceipt.fromJson)
        .toList(growable: false);
    final purchases = rawPurchases
        .map(PetPurchaseReceipt.fromJson)
        .toList(growable: false);
    final operationIds = <String>{};
    final purchasedSpecies = <String>{};
    for (final purchase in speciesPurchases) {
      if (!companions.containsKey(purchase.speciesId)) {
        throw FormatException('伙伴购买记录引用了不存在的伙伴：${purchase.speciesId}');
      }
      if (!operationIds.add(purchase.operationId)) {
        throw FormatException('重复兑换操作 ID：${purchase.operationId}');
      }
      if (!purchasedSpecies.add(purchase.speciesId)) {
        throw FormatException('伙伴存在重复购买记录：${purchase.speciesId}');
      }
    }
    final freeClaimedSpeciesId = version == 1
        ? (companions.isEmpty ? null : companions.keys.first)
        : rawFreeClaimedSpeciesId as String?;
    if (freeClaimedSpeciesId != null &&
        (!PetCatalog.isSafeProductId(freeClaimedSpeciesId) ||
            !companions.containsKey(freeClaimedSpeciesId) ||
            purchasedSpecies.contains(freeClaimedSpeciesId))) {
      throw const FormatException('首次免费领取记录无效');
    }
    if (legacyOwnedSpeciesIds.any((id) => !companions.containsKey(id))) {
      throw const FormatException('旧版伙伴权益引用了不存在的伙伴');
    }
    for (final speciesId in companions.keys) {
      if (speciesId != freeClaimedSpeciesId &&
          !legacyOwnedSpeciesIds.contains(speciesId) &&
          !purchasedSpecies.contains(speciesId)) {
        throw FormatException('伙伴缺少免费领取或购买凭证：$speciesId');
      }
    }
    final entitlements = <String>{};
    for (final purchase in purchases) {
      if (!companions.containsKey(purchase.petId)) {
        throw FormatException('购买记录引用了不存在的伙伴：${purchase.petId}');
      }
      if (!operationIds.add(purchase.operationId)) {
        throw FormatException('重复兑换操作 ID：${purchase.operationId}');
      }
      if (!entitlements.add('${purchase.petId}:${purchase.skinId}')) {
        throw FormatException(
          '同一伙伴皮肤存在重复兑换记录：${purchase.petId}/${purchase.skinId}',
        );
      }
    }
    for (final companion in companions.values) {
      final equipped = companion.equippedSkinId;
      if (equipped != PetSkin.adventure.id &&
          !entitlements.contains('${companion.speciesId}:$equipped')) {
        throw FormatException('伙伴穿戴了未拥有的皮肤：${companion.speciesId}/$equipped');
      }
    }

    final activePetId = rawActivePetId as String?;
    if (activePetId != null && !companions.containsKey(activePetId)) {
      throw const FormatException('当前伙伴不存在于伙伴档案');
    }

    final rewards = rawRewards
        .map(PetRewardReceipt.fromJson)
        .toList(growable: false);
    final rewardIds = <String>{};
    final dailyXpQuota = <String, int>{};
    final dailySupplementalStars = <String, int>{};
    final replayedExperience = <String, int>{
      for (final speciesId in companions.keys) speciesId: 0,
    };
    for (final reward in rewards) {
      final intent = reward.intent;
      if (!rewardIds.add(intent.activityId)) {
        throw FormatException('重复宠物奖励活动 ID：${intent.activityId}');
      }
      if (!intent.evidence.qualifies ||
          intent.petId != null && !companions.containsKey(intent.petId)) {
        throw const FormatException('宠物奖励回执包含无效完成事实或伙伴引用');
      }
      final dayXpUsed = dailyXpQuota[intent.completedDay] ?? 0;
      final dayStarsEarned = dailySupplementalStars[intent.completedDay] ?? 0;
      final petExperience = intent.petId == null
          ? 0
          : replayedExperience[intent.petId]!;
      final expected = PetRewardPolicy.calculateForRuleVersion(
        ruleVersion: reward.ruleVersion,
        activityType: intent.activityType,
        evidence: intent.evidence,
        hasActivePet: intent.petId != null,
        activePetExperience: petExperience,
        experienceQuotaUsedToday: dayXpUsed,
        supplementalStarsEarnedToday: dayStarsEarned,
      );
      if (reward.experienceGranted != expected.experienceGranted ||
          reward.experienceQuotaConsumed != expected.experienceQuotaConsumed ||
          reward.supplementalStarsGranted !=
              expected.supplementalStarsGranted) {
        throw const FormatException('宠物奖励回执与冻结规则计算结果不一致');
      }
      if (intent.petId != null) {
        replayedExperience[intent.petId!] =
            (petExperience + reward.experienceGranted).clamp(
              0,
              PetProgress.maxExperience,
            );
      }
      dailyXpQuota.update(
        intent.completedDay,
        (value) => value + reward.experienceQuotaConsumed,
        ifAbsent: () => reward.experienceQuotaConsumed,
      );
      if (reward.ruleVersion ==
          PetRewardPolicy.legacySupplementalStarRuleVersion) {
        dailySupplementalStars.update(
          intent.completedDay,
          (value) => value + reward.supplementalStarsGranted,
          ifAbsent: () => reward.supplementalStarsGranted,
        );
      }
    }
    if (dailyXpQuota.values.any(
          (value) => value > PetRewardPolicy.dailyExperienceLimit,
        ) ||
        dailySupplementalStars.values.any(
          (value) => value > PetRewardPolicy.legacyDailySupplementalStarLimit,
        )) {
      throw const FormatException('宠物奖励回执超过每日额度');
    }
    for (final companion in companions.values) {
      if (companion.experience != replayedExperience[companion.speciesId]) {
        throw FormatException('伙伴经验与奖励回执不一致：${companion.speciesId}');
      }
    }

    return PetCollectionState._(
      activePetId: activePetId,
      freeClaimedSpeciesId: freeClaimedSpeciesId,
      companions: companions,
      legacyOwnedSpeciesIds: legacyOwnedSpeciesIds,
      speciesPurchases: speciesPurchases,
      purchases: purchases,
      rewards: rewards,
    );
  }

  PetCompanionState? get activePet =>
      activePetId == null ? null : companions[activePetId];

  int get spentStars =>
      speciesPurchases.fold<int>(
        0,
        (total, purchase) => total + purchase.pricePaid,
      ) +
      purchases.fold<int>(0, (total, purchase) => total + purchase.pricePaid);

  int availableStars(int cumulativeStars) =>
      (cumulativeStars - spentStars).clamp(0, 1 << 62).toInt();

  bool ownsSkin(String petId, String skinId) =>
      skinId == PetSkin.adventure.id ||
      purchases.any(
        (purchase) => purchase.petId == petId && purchase.skinId == skinId,
      );

  PetPurchaseReceipt? purchaseByOperationId(String operationId) => purchases
      .where((receipt) => receipt.operationId == operationId)
      .firstOrNull;

  PetSpeciesPurchaseReceipt? speciesPurchaseByOperationId(String operationId) =>
      speciesPurchases
          .where((receipt) => receipt.operationId == operationId)
          .firstOrNull;

  PetSpeciesPurchaseReceipt? speciesPurchaseFor(String speciesId) =>
      speciesPurchases
          .where((receipt) => receipt.speciesId == speciesId)
          .firstOrNull;

  PetPurchaseReceipt? purchaseForSkin(String petId, String skinId) => purchases
      .where((receipt) => receipt.petId == petId && receipt.skinId == skinId)
      .firstOrNull;

  PetRewardReceipt? rewardForActivity(String activityId) => rewards
      .where((receipt) => receipt.intent.activityId == activityId)
      .firstOrNull;

  int experienceQuotaUsed(String day) => rewards
      .where((receipt) => receipt.intent.completedDay == day)
      .fold<int>(
        0,
        (total, receipt) => total + receipt.experienceQuotaConsumed,
      );

  /// Historical v1 pet stars only; current receipts always contribute zero.
  int supplementalStarsEarned(String day) => rewards
      .where((receipt) => receipt.intent.completedDay == day)
      .fold<int>(
        0,
        (total, receipt) => total + receipt.supplementalStarsGranted,
      );

  PetCollectionState copyWith({
    Object? activePetId = _notProvided,
    Object? freeClaimedSpeciesId = _notProvided,
    Map<String, PetCompanionState>? companions,
    Set<String>? legacyOwnedSpeciesIds,
    List<PetSpeciesPurchaseReceipt>? speciesPurchases,
    List<PetPurchaseReceipt>? purchases,
    List<PetRewardReceipt>? rewards,
  }) {
    final nextCompanions = companions ?? this.companions;
    final nextSpeciesPurchases = speciesPurchases ?? this.speciesPurchases;
    final nextFreeClaimed = identical(freeClaimedSpeciesId, _notProvided)
        ? this.freeClaimedSpeciesId
        : freeClaimedSpeciesId as String?;
    final legacyIds =
        legacyOwnedSpeciesIds ??
        {
          ...this.legacyOwnedSpeciesIds,
          if (nextFreeClaimed == null && nextSpeciesPurchases.isEmpty)
            for (final id in nextCompanions.keys)
              if (!this.companions.containsKey(id)) id,
        };
    return PetCollectionState._(
      activePetId: identical(activePetId, _notProvided)
          ? this.activePetId
          : activePetId as String?,
      freeClaimedSpeciesId: nextFreeClaimed,
      companions: nextCompanions,
      legacyOwnedSpeciesIds: legacyIds,
      speciesPurchases: nextSpeciesPurchases,
      purchases: purchases ?? this.purchases,
      rewards: rewards ?? this.rewards,
    );
  }

  Map<String, Object?> toJson() {
    if (companions.length > maxCompanions ||
        speciesPurchases.length > maxPurchaseReceipts ||
        purchases.length > maxPurchaseReceipts ||
        rewards.length > maxRewardReceipts) {
      throw const FormatException('petCollection 的记录数量超出允许范围');
    }
    final archived = rewards.length > PetRewardArchive.recordsPerChunk;
    final archiveCount = archived
        ? rewards.length - PetRewardArchive.recordsPerChunk
        : 0;
    final tail = rewards
        .skip(archiveCount)
        .map((receipt) => receipt.toJson())
        .toList();
    final tailBytes = utf8.encode(jsonEncode(tail)).length;
    if (archived) PetRewardArchive.validateTail(tail.length, tailBytes);
    final orderedSpecies = <PetCompanionState>[
      for (final species in PetCatalog.species)
        if (companions[species.id] case final companion?) companion,
      for (final entry in companions.entries)
        if (PetCatalog.findSpecies(entry.key) == null) entry.value,
    ];
    final sortedPurchases = [...purchases]
      ..sort((a, b) {
        final dateOrder = a.purchasedAt.compareTo(b.purchasedAt);
        return dateOrder != 0
            ? dateOrder
            : a.operationId.compareTo(b.operationId);
      });
    return {
      'version': archived ? currentVersion : 2,
      'activePetId': activePetId,
      'freeClaimedSpeciesId': freeClaimedSpeciesId,
      'legacyOwnedSpeciesIds': legacyOwnedSpeciesIds.toList()..sort(),
      'companions': orderedSpecies
          .map((companion) => companion.toJson())
          .toList(),
      'speciesPurchases': speciesPurchases
          .map((receipt) => receipt.toJson())
          .toList(),
      'purchases': sortedPurchases.map((receipt) => receipt.toJson()).toList(),
      // Receipt order is settlement order. It is needed to validate each
      // reward against the pet's experience and daily quota at that moment.
      'rewards': tail,
      if (archived)
        'rewardChunks': PetRewardArchive.encode(
          rewards.take(archiveCount).map((receipt) => receipt.toJson()),
          tailBytes: tailBytes,
        ),
    };
  }

  String toJsonString() {
    final json = jsonEncode(toJson());
    if (utf8.encode(json).length > maxJsonBytes) {
      throw const FormatException('宠物数据超出允许大小，原数据已保留');
    }
    return json;
  }
}

const Object _notProvided = Object();

Map<String, dynamic> _objectMap(Object? value, String path) {
  if (value is! Map) throw FormatException('$path 必须是 JSON 对象');
  final result = <String, dynamic>{};
  for (final entry in value.entries) {
    if (entry.key is! String) throw FormatException('$path 包含非字符串字段名');
    result[entry.key as String] = entry.value;
  }
  return result;
}

void _requireExactKeys(
  Map<String, dynamic> value,
  Set<String> expected,
  String path,
) {
  final actual = value.keys.toSet();
  if (actual.difference(expected).isNotEmpty ||
      expected.difference(actual).isNotEmpty) {
    throw FormatException('$path 字段不完整或包含未知字段');
  }
}

String _requiredString(Map<String, dynamic> value, String key, String path) {
  final raw = value[key];
  if (raw is! String || raw.trim().isEmpty) {
    throw FormatException('$path.$key 必须是非空字符串');
  }
  return raw;
}

bool _requiredBool(Map<String, dynamic> value, String key, String path) {
  final raw = value[key];
  if (raw is! bool) throw FormatException('$path.$key 必须是布尔值');
  return raw;
}

int _nonNegativeInt(Object? value, String path) {
  if (value is! int || value < 0) {
    throw FormatException('$path 必须是非负整数');
  }
  return value;
}

DateTime _dateTime(Object? value, String path) {
  if (value is! String) throw FormatException('$path 必须是 ISO 日期时间');
  final parsed = DateTime.tryParse(value);
  if (parsed == null) throw FormatException('$path 日期时间无效');
  return parsed;
}

void _validateDayKey(String value, String path) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
    throw FormatException('$path 必须是 YYYY-MM-DD');
  }
  final parsed = DateTime.tryParse('${value}T00:00:00');
  if (parsed == null || PetRewardIntent.dayKey(parsed) != value) {
    throw FormatException('$path 日期无效');
  }
}

LearningActivityType _activityTypeFromName(String name) {
  for (final value in LearningActivityType.values) {
    if (value.name == name) return value;
  }
  throw FormatException('rewardIntent.activityType 未知：$name');
}

void _validateNickname(String nickname, {required bool allowEmpty}) {
  final normalized = nickname.trim();
  if ((!allowEmpty && normalized.isEmpty) ||
      normalized.runes.length > 20 ||
      RegExp(r'[\u0000-\u001F\u007F]').hasMatch(nickname)) {
    throw const FormatException('宠物昵称无效（最多 20 个字符）');
  }
}
