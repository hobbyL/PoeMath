import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/daily_practice_providers.dart';
import 'package:poemath/data/repositories/daily_goal_repository.dart';

final dailyGoalRepositoryProvider = Provider<DailyGoalRepository>((ref) {
  return DailyGoalRepository(
    settings: ref.watch(settingsRepositoryProvider),
    activities: ref.watch(learningActivityRepositoryProvider),
    poems: ref.watch(poemProgressRepositoryProvider),
    sessions: ref.watch(mathSessionRepositoryProvider),
    challenges: ref.watch(challengeRecordRepositoryProvider),
  );
});

/// 日历停留期间的学习、补卡、设置及档案变化均触发重算。
final checkInCalendarRevisionProvider = Provider.autoDispose<Object>((ref) {
  for (final stream in [
    ProfileScope.changes,
    HiveBoxes.checkIns.watch(),
    HiveBoxes.settings.watch(),
    HiveBoxes.poemProgress.watch(),
    HiveBoxes.mathSessions.watch(),
    HiveBoxes.challengeRecords.watch(),
  ]) {
    final subscription = stream.listen((_) => ref.invalidateSelf());
    ref.onDispose(subscription.cancel);
  }
  return Object();
});

final calendarGoalHistoryProvider = Provider.autoDispose<DailyGoalHistory>((
  ref,
) {
  ref.watch(checkInCalendarRevisionProvider);
  ref.watch(learningActivityHistoryProvider);
  return ref.watch(dailyGoalRepositoryProvider).readHistory();
});
