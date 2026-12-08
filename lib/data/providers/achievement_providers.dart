import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/achievement_service.dart';
import 'package:poemath/data/providers/repository_providers.dart';

final achievementServiceProvider = Provider<AchievementService>((ref) {
  return AchievementService(
    achievements: ref.watch(achievementRepositoryProvider),
    stats: ref.watch(userStatsRepositoryProvider),
    mistakes: ref.watch(mathMistakeRepositoryProvider),
    sessions: ref.watch(mathSessionRepositoryProvider),
    challenges: ref.watch(challengeRecordRepositoryProvider),
    formulaFavorites: ref.watch(formulaFavoriteRepositoryProvider),
    reviews: ref.watch(reviewRepositoryProvider),
  );
});
