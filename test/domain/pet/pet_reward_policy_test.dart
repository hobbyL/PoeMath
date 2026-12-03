import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';

void main() {
  group('PetRewardPolicy', () {
    test('current rule grants pet experience and never grants stars', () {
      for (final type in [
        LearningActivityType.englishPractice,
        LearningActivityType.mathPractice,
      ]) {
        final decision = _calculate(type);
        expect(decision.experienceGranted, 10);
        expect(decision.experienceQuotaConsumed, 10);
        expect(decision.supplementalStarsGranted, 0);
      }
    });

    test('version 1 replay preserves its original star and XP rules', () {
      final first = _calculate(
        LearningActivityType.englishPractice,
        ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
      );
      final lastDailyStar = _calculate(
        LearningActivityType.englishPractice,
        ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
        supplementalStarsEarnedToday: 5,
      );
      final capped = _calculate(
        LearningActivityType.englishPractice,
        ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
        supplementalStarsEarnedToday: 6,
      );
      final withoutPet = _calculate(
        LearningActivityType.readAlong,
        ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
        hasActivePet: false,
      );

      expect(first.experienceGranted, 10);
      expect(first.supplementalStarsGranted, 1);
      expect(lastDailyStar.supplementalStarsGranted, 1);
      expect(capped.supplementalStarsGranted, 0);
      expect(withoutPet.experienceGranted, 0);
      expect(withoutPet.supplementalStarsGranted, 1);
    });

    test('incomplete, all-skipped, or unsaved activity grants nothing', () {
      final incomplete = _calculate(
        LearningActivityType.englishPractice,
        evidence: const PetRewardEvidence(
          activityCompletedAndSaved: false,
          hasRealParticipation: true,
        ),
      );
      final allSkipped = _calculate(
        LearningActivityType.englishPractice,
        evidence: const PetRewardEvidence(
          activityCompletedAndSaved: true,
          hasRealParticipation: false,
        ),
      );

      expect(incomplete.experienceGranted, 0);
      expect(incomplete.supplementalStarsGranted, 0);
      expect(allSkipped.experienceGranted, 0);
      expect(allSkipped.supplementalStarsGranted, 0);
    });

    test('manual check-in and mistake review are excluded', () {
      for (final type in [
        LearningActivityType.manualCheckIn,
        LearningActivityType.mistakeReview,
      ]) {
        final decision = _calculate(type);
        expect(decision.experienceGranted, 0);
        expect(decision.supplementalStarsGranted, 0);
      }
    });

    test(
      'daily XP limit is shared and independent of historical star caps',
      () {
        final xpCapped = _calculate(
          LearningActivityType.englishPractice,
          experienceQuotaUsedToday: 60,
        );
        final legacyStarCapped = _calculate(
          LearningActivityType.englishPractice,
          ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
          experienceQuotaUsedToday: 50,
          supplementalStarsEarnedToday: 6,
        );

        expect(xpCapped.experienceGranted, 0);
        expect(xpCapped.supplementalStarsGranted, 0);
        expect(legacyStarCapped.experienceGranted, 10);
        expect(legacyStarCapped.supplementalStarsGranted, 0);
      },
    );

    test('without an active pet current rules grant neither XP nor stars', () {
      final decision = _calculate(
        LearningActivityType.readAlong,
        hasActivePet: false,
      );

      expect(decision.experienceGranted, 0);
      expect(decision.experienceQuotaConsumed, 0);
      expect(decision.supplementalStarsGranted, 0);
    });

    test('at max level the XP slot is consumed but cumulative experience stays capped', () {
      final decision = _calculate(
        LearningActivityType.mathPractice,
        activePetExperience: 2000,
      );

      expect(decision.experienceGranted, 0);
      expect(decision.experienceQuotaConsumed, 10);
    });

    test('experience is capped at the max-level boundary', () {
      final decision = _calculate(
        LearningActivityType.mathPractice,
        activePetExperience: 1995,
      );

      expect(decision.experienceGranted, 5);
      expect(decision.experienceQuotaConsumed, 10);
    });

    test(
      'invalid daily counters, legacy star count, and experience are rejected',
      () {
        expect(
          () => _calculate(
            LearningActivityType.mathPractice,
            experienceQuotaUsedToday: 61,
          ),
          throwsRangeError,
        );
        expect(
          () => _calculate(
            LearningActivityType.englishPractice,
            ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
            supplementalStarsEarnedToday: 7,
          ),
          throwsRangeError,
        );
        expect(
          () => _calculate(
            LearningActivityType.mathPractice,
            activePetExperience: -1,
          ),
          throwsRangeError,
        );
      },
    );

    test('every activity enum is classified by the current policy', () {
      for (final type in LearningActivityType.values) {
        final decision = _calculate(type);
        if (type == LearningActivityType.manualCheckIn ||
            type == LearningActivityType.mistakeReview) {
          expect(decision.experienceGranted, 0, reason: type.name);
        } else {
          expect(decision.experienceGranted, 10, reason: type.name);
        }
        expect(decision.supplementalStarsGranted, 0, reason: type.name);
      }
    });
  });
}

PetRewardDecision _calculate(
  LearningActivityType type, {
  int ruleVersion = PetRewardPolicy.currentVersion,
  PetRewardEvidence evidence = const PetRewardEvidence(
    activityCompletedAndSaved: true,
    hasRealParticipation: true,
  ),
  bool hasActivePet = true,
  int activePetExperience = 0,
  int experienceQuotaUsedToday = 0,
  int supplementalStarsEarnedToday = 0,
}) {
  return PetRewardPolicy.calculateForRuleVersion(
    ruleVersion: ruleVersion,
    activityType: type,
    evidence: evidence,
    hasActivePet: hasActivePet,
    activePetExperience: activePetExperience,
    experienceQuotaUsedToday: experienceQuotaUsedToday,
    supplementalStarsEarnedToday: supplementalStarsEarnedToday,
  );
}
