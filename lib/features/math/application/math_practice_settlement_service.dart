import 'package:poemath/core/services/achievement_service.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/math_adventure_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/features/math/application/math_practice_mutation.dart';
import 'package:poemath/features/math/application/math_practice_snapshot.dart';

class MathPracticeSettlementResult {
  const MathPracticeSettlementResult({
    required this.session,
    required this.levelBeforeReward,
    required this.levelAfterReward,
    this.adventureAchievements,
    this.adventureCompletion,
  });

  final MathSession session;
  final int levelBeforeReward;
  final int levelAfterReward;
  final List<Achievement>? adventureAchievements;
  final MathAdventureCompletion? adventureCompletion;
}

/// 只编排持久化；刷新、提示、动画和导航由页面处理。
class MathPracticeSettlementService {
  const MathPracticeSettlementService({
    required this.sessions,
    required this.activities,
    required this.stats,
    required this.checkIns,
    required this.achievements,
  });

  final MathSessionRepository sessions;
  final LearningActivityRepository activities;
  final UserStatsRepository stats;
  final CheckInRepository checkIns;
  final AchievementService achievements;

  /// 返回值须随完成态草稿保存，重试时沿用同一奖励意图。
  String capturePetReward(MathPracticeSnapshot snapshot) =>
      activities.capturePetReward(
        id: snapshot.activityId,
        activityType: LearningActivityType.mathPractice,
        completedAt: snapshot.completedAt!,
        petRewardEvidence: PetRewardEvidence(
          activityCompletedAndSaved: true,
          hasRealParticipation: snapshot.records.isNotEmpty,
        ),
      );

  Future<MathPracticeSettlementResult> settle(
    MathPracticeSnapshot snapshot, {
    required MathPracticeMutation mutation,
    required String petRewardIntentJson,
    required Future<void> Function() saveDraft,
    required Future<void> Function() removeDraft,
    MathAdventureNode? adventureNode,
    MathAdventureRepository? adventure,
  }) async {
    mutation.ensureCurrent();
    if (adventureNode != null &&
        (snapshot.records.length != snapshot.request.count ||
            snapshot.problems.length != snapshot.request.count)) {
      throw StateError('完成整组练习后才能走向下一站');
    }
    final stars = LearningRewardCalculator.calculateStars(
      activityType: LearningActivityType.mathPractice,
      totalItems: snapshot.problems.length,
      successfulItems: snapshot.correctCount,
    );
    final session = snapshot.toSession(isComplete: true, starsEarned: stars);
    return mutation.run(() async {
      await saveDraft();
      mutation.ensureCurrent();
      await sessions.save(session);
      mutation.ensureCurrent();
      await activities.record(
        id: snapshot.activityId,
        activityType: LearningActivityType.mathPractice,
        totalItems: session.totalProblems,
        successfulItems: session.correctCount,
        starsEarned: stars,
        durationSeconds: session.durationSeconds,
        completedAt: snapshot.completedAt!,
        petRewardIntentJson: petRewardIntentJson,
      );
      mutation.ensureCurrent();
      // 做题数和连对数已逐题更新，此处只结算最终奖励。
      final levelBeforeReward = stats.get().level;
      if (stars > 0) {
        await stats.addStars(stars, activityId: snapshot.activityId);
      }
      await checkIns.updateForDate(
        snapshot.completedAt!,
        activityId: snapshot.activityId,
        addMathTotal: session.totalProblems,
        addMathCorrect: session.correctCount,
        addStars: stars,
        addDuration: session.durationSeconds,
      );
      List<Achievement>? adventureAchievements;
      MathAdventureCompletion? adventureCompletion;
      if (adventureNode != null) {
        // 探险成就失败仍须保留完成态草稿，不能先解锁下一站。
        adventureAchievements = await achievements.check(
          latestSession: session,
          mutation: mutation.drafts,
          ensureCurrent: mutation.ensureCurrent,
        );
        if (snapshot.records.every((record) => record.isCorrect)) {
          adventureCompletion = await adventure!.complete(
            node: adventureNode,
            difficulty: snapshot.request.difficulty,
            totalProblems: snapshot.request.count,
            correctCount: snapshot.correctCount,
            ensureCurrent: mutation.ensureCurrent,
          );
        }
      }
      mutation.ensureCurrent();
      await removeDraft();
      return MathPracticeSettlementResult(
        session: session,
        levelBeforeReward: levelBeforeReward,
        levelAfterReward: stats.get().level,
        adventureAchievements: adventureAchievements,
        adventureCompletion: adventureCompletion,
      );
    });
  }
}
