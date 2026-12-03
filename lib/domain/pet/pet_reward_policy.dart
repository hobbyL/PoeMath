import 'dart:math' as math;

import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

/// Evidence captured by the learning flow before pet rewards are considered.
///
/// Callers must derive participation from actual submitted answers or saved
/// work/recordings. Item totals, page views, drafts, and generated content alone
/// do not constitute qualifying evidence.
class PetRewardEvidence {
  const PetRewardEvidence({
    required this.activityCompletedAndSaved,
    required this.hasRealParticipation,
  });

  final bool activityCompletedAndSaved;
  final bool hasRealParticipation;

  bool get qualifies => activityCompletedAndSaved && hasRealParticipation;
}

class PetRewardDecision {
  const PetRewardDecision({
    required this.experienceGranted,
    required this.experienceQuotaConsumed,
    required this.supplementalStarsGranted,
  });

  final int experienceGranted;

  /// Daily XP limit consumed by this event. This remains non-zero at max level
  /// so changing pets cannot bypass the shared daily limit.
  final int experienceQuotaConsumed;

  /// Kept for version 1 receipt replay. Version 2 and later grant zero stars.
  final int supplementalStarsGranted;
}

/// Pure reward policy. Persistence, idempotency, and pet ownership are handled
/// by the coordinator/repository layer, not by this calculator.
class PetRewardPolicy {
  const PetRewardPolicy._();

  /// Increment only when reward semantics change; receipts keep this version.
  static const int currentVersion = 2;
  static const int legacySupplementalStarRuleVersion = 1;
  static const int experiencePerActivity = 10;
  static const int dailyExperienceLimit = 60;
  static const int legacySupplementalStarsPerActivity = 1;
  static const int legacyDailySupplementalStarLimit = 6;

  static const Set<LearningActivityType> _eligibleTypes = {
    LearningActivityType.poemRecitation,
    LearningActivityType.poemQuiz,
    LearningActivityType.poemDictation,
    LearningActivityType.readAlong,
    LearningActivityType.mathPractice,
    LearningActivityType.mathChallenge,
    LearningActivityType.wordProblem,
    LearningActivityType.textbookRecognition,
    LearningActivityType.textbookWriting,
    LearningActivityType.pictureStoryExpression,
    LearningActivityType.englishPractice,
    LearningActivityType.englishSpeaking,
  };

  static const Set<LearningActivityType> _legacySupplementalStarTypes = {
    LearningActivityType.readAlong,
    LearningActivityType.textbookRecognition,
    LearningActivityType.textbookWriting,
    LearningActivityType.pictureStoryExpression,
    LearningActivityType.englishPractice,
    LearningActivityType.englishSpeaking,
  };

  /// Calculates the current rule. New receipts only grant pet experience.
  static PetRewardDecision calculate({
    required LearningActivityType activityType,
    required PetRewardEvidence evidence,
    required bool hasActivePet,
    required int activePetExperience,
    required int experienceQuotaUsedToday,
  }) {
    _validateCounter(
      experienceQuotaUsedToday,
      dailyExperienceLimit,
      'experienceQuotaUsedToday',
    );
    if (activePetExperience < 0) {
      throw RangeError.range(
        activePetExperience,
        0,
        null,
        'activePetExperience',
      );
    }

    if (!evidence.qualifies || !_eligibleTypes.contains(activityType)) {
      return const PetRewardDecision(
        experienceGranted: 0,
        experienceQuotaConsumed: 0,
        supplementalStarsGranted: 0,
      );
    }

    if (!hasActivePet || experienceQuotaUsedToday >= dailyExperienceLimit) {
      return const PetRewardDecision(
        experienceGranted: 0,
        experienceQuotaConsumed: 0,
        supplementalStarsGranted: 0,
      );
    }

    final quotaConsumed = math.min(
      experiencePerActivity,
      dailyExperienceLimit - experienceQuotaUsedToday,
    );
    final remainingPetExperience =
        PetProgress.maxExperience -
        PetProgress.boundedExperience(activePetExperience);

    return PetRewardDecision(
      experienceGranted: math.min(quotaConsumed, remainingPetExperience),
      experienceQuotaConsumed: quotaConsumed,
      supplementalStarsGranted: 0,
    );
  }

  /// Replays a frozen receipt using the exact rule version that created it.
  /// Version 1 is read-only compatibility; all new settlements use [calculate].
  static PetRewardDecision calculateForRuleVersion({
    required int ruleVersion,
    required LearningActivityType activityType,
    required PetRewardEvidence evidence,
    required bool hasActivePet,
    required int activePetExperience,
    required int experienceQuotaUsedToday,
    int supplementalStarsEarnedToday = 0,
  }) {
    if (ruleVersion == currentVersion) {
      return calculate(
        activityType: activityType,
        evidence: evidence,
        hasActivePet: hasActivePet,
        activePetExperience: activePetExperience,
        experienceQuotaUsedToday: experienceQuotaUsedToday,
      );
    }
    if (ruleVersion != legacySupplementalStarRuleVersion) {
      throw FormatException('不支持的宠物奖励规则版本：$ruleVersion');
    }
    return _calculateVersion1(
      activityType: activityType,
      evidence: evidence,
      hasActivePet: hasActivePet,
      activePetExperience: activePetExperience,
      experienceQuotaUsedToday: experienceQuotaUsedToday,
      supplementalStarsEarnedToday: supplementalStarsEarnedToday,
    );
  }

  static PetRewardDecision _calculateVersion1({
    required LearningActivityType activityType,
    required PetRewardEvidence evidence,
    required bool hasActivePet,
    required int activePetExperience,
    required int experienceQuotaUsedToday,
    required int supplementalStarsEarnedToday,
  }) {
    _validateCounter(
      experienceQuotaUsedToday,
      dailyExperienceLimit,
      'experienceQuotaUsedToday',
    );
    _validateCounter(
      supplementalStarsEarnedToday,
      legacyDailySupplementalStarLimit,
      'supplementalStarsEarnedToday',
    );
    if (activePetExperience < 0) {
      throw RangeError.range(
        activePetExperience,
        0,
        null,
        'activePetExperience',
      );
    }
    if (!evidence.qualifies || !_eligibleTypes.contains(activityType)) {
      return const PetRewardDecision(
        experienceGranted: 0,
        experienceQuotaConsumed: 0,
        supplementalStarsGranted: 0,
      );
    }

    final remainingStars =
        legacyDailySupplementalStarLimit - supplementalStarsEarnedToday;
    final supplementalStars =
        _legacySupplementalStarTypes.contains(activityType) &&
            remainingStars > 0
        ? math.min(legacySupplementalStarsPerActivity, remainingStars)
        : 0;
    if (!hasActivePet || experienceQuotaUsedToday >= dailyExperienceLimit) {
      return PetRewardDecision(
        experienceGranted: 0,
        experienceQuotaConsumed: 0,
        supplementalStarsGranted: supplementalStars,
      );
    }

    final quotaConsumed = math.min(
      experiencePerActivity,
      dailyExperienceLimit - experienceQuotaUsedToday,
    );
    final remainingPetExperience =
        PetProgress.maxExperience -
        PetProgress.boundedExperience(activePetExperience);
    return PetRewardDecision(
      experienceGranted: math.min(quotaConsumed, remainingPetExperience),
      experienceQuotaConsumed: quotaConsumed,
      supplementalStarsGranted: supplementalStars,
    );
  }

  static void _validateCounter(int value, int max, String name) {
    if (value < 0 || value > max) {
      throw RangeError.range(value, 0, max, name);
    }
  }
}
