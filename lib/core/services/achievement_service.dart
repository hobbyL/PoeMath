import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/repositories/achievement_repository.dart';
import 'package:poemath/data/repositories/challenge_record_repository.dart';
import 'package:poemath/data/repositories/formula_favorite_repository.dart';
import 'package:poemath/data/repositories/math_mistake_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/review_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/achievement_checker.dart';

/// 聚合仓储数据并持久化成就；判定规则保留在 domain。
/// 不持有页面或 Ref，写入屏障由调用方显式传入。
class AchievementService {
  const AchievementService({
    required this.achievements,
    required this.stats,
    required this.mistakes,
    required this.sessions,
    required this.challenges,
    required this.formulaFavorites,
    required this.reviews,
  });

  final AchievementRepository achievements;
  final UserStatsRepository stats;
  final MathMistakeRepository mistakes;
  final MathSessionRepository sessions;
  final ChallengeRecordRepository challenges;
  final FormulaFavoriteRepository formulaFavorites;
  final ReviewRepository reviews;

  /// 练习必须传入开始时捕获的 [mutation]，不能在恢复数据后重建屏障。
  Future<List<Achievement>> check({
    required PracticeDraftRepository mutation,
    MathSession? latestSession,
    void Function()? ensureCurrent,
  }) => mutation.guard(() async {
    ensureCurrent?.call();
    final context = AchievementCheckContext(
      stats: stats.get(),
      latestSession: latestSession,
      resolvedMistakes: mistakes.getAll().where((m) => m.isResolved).length,
      completedReviewRounds: reviews.getAll().fold<int>(
        0,
        (sum, schedule) => sum + schedule.currentRound,
      ),
      formulaFavorites: formulaFavorites.count,
      hardModeTotalProblems:
          sessions
              .getAll()
              .where((session) => session.difficulty == 'hard')
              .fold<int>(0, (sum, session) => sum + session.totalProblems) +
          challenges.hardModeTotalProblems,
    );
    final newlyUnlocked = <Achievement>[];
    for (final definition in AchievementDefinitions.all) {
      ensureCurrent?.call();
      final progress = definition.progressFn(context);
      var achievement = achievements.getById(definition.id);
      if (achievement == null) {
        achievement = Achievement(
          id: definition.id,
          profileId: ProfileScope.currentId,
          title: definition.title,
          description: definition.description,
          iconName: definition.iconName,
          progress: progress,
        );
        await achievements.save(achievement);
        ensureCurrent?.call();
      }
      if (achievement.isUnlocked) continue;
      await achievements.updateProgress(definition.id, progress);
      ensureCurrent?.call();
      final updated = achievements.getById(definition.id);
      if (updated != null && updated.isUnlocked) newlyUnlocked.add(updated);
    }
    return newlyUnlocked;
  });
}
