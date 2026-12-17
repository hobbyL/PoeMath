// lib/features/home/providers/home_providers.dart
//
// 首页 / 游戏化 Riverpod providers。

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/daily_practice_providers.dart';
import 'package:poemath/data/repositories/achievement_repository.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/daily_goal_progress.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';

export 'package:poemath/data/providers/daily_practice_providers.dart'
    show
        ActivePoemPracticeIdNotifier,
        activePoemPracticeIdProvider,
        DayKeyNotifier,
        dayKeyProvider;

// ============ Repositories ============
//
// 这三个仓库的 Provider 归 `data/providers/repository_providers.dart` 统一管理。
// 本文件曾各自再定义一份同类型 Provider，导致 test 里覆写其中一个、实际读取
// 另一个（obvious 的类型相同但实例不同）。此处只做转发，保持既有引用可编译，
// 但**所有实例只有一个来源**，覆写任一名即生效。
//
// 新代码请直接用 `repository_providers.dart` 的 `xxxRepositoryProvider`。

final Provider<CheckInRepository> checkInRepoProvider =
    checkInRepositoryProvider;

final Provider<UserStatsRepository> userStatsRepoProvider =
    userStatsRepositoryProvider;

final Provider<AchievementRepository> achievementRepoProvider =
    achievementRepositoryProvider;

// ============ 打卡 ============

/// 今日打卡记录
final todayCheckInProvider = Provider<CheckIn?>((ref) {
  ref.watch(dayKeyProvider); // 跨天失效：dayKey 变化时重建
  final repo = ref.watch(checkInRepoProvider);
  return repo.getToday();
});

/// 是否已打卡
final isCheckedInProvider = Provider<bool>((ref) {
  ref.watch(dayKeyProvider); // 跨天失效：dayKey 变化时重建
  final repo = ref.watch(checkInRepoProvider);
  return repo.isCheckedInToday();
});

/// 连续打卡天数
final streakProvider = Provider<int>((ref) {
  ref.watch(dayKeyProvider); // 跨天失效：dayKey 变化时重建
  final repo = ref.watch(checkInRepoProvider);
  return repo.calculateStreak();
});

// ============ 用户统计 ============

/// 用户统计数据
final userStatsProvider = Provider<UserStats>((ref) {
  final repo = ref.watch(userStatsRepoProvider);
  return repo.get();
});

// ============ 今日活动统计 ============
//
// 目标计数监听完成活动、进度和档案变化，并通过 dayKeyProvider 跨天重算。
// 口算等未监听 box 的统计仍需在结算点显式失效；诗词结算保留原有失效，
// 确保回首页时立即读取已保存的结果。

/// 今日可计入目标的诗词数：同一首诗五个自然日内只计入一天。
final todayPoemCountProvider = Provider<int>((ref) {
  return ref.watch(poemDailyPracticeSpacingProvider).countedToday;
});

/// Today's four saved poem-mode states, shared with the goal-count projection.
final todayPoemModeProgressProvider = Provider<List<PoemDailyModeProgress>>(
  (ref) => ref.watch(poemDailyPracticeSummaryProvider).today,
);

/// 今日口算做题数
final todayMathCountProvider = Provider<int>((ref) {
  ref.watch(dayKeyProvider); // 跨天失效：dayKey 变化时重建
  final sessionRepo = ref.watch(mathSessionRepositoryProvider);
  final challengeRepo = ref.watch(challengeRecordRepositoryProvider);
  return sessionRepo.todayProblems + challengeRepo.todayProblems;
});

/// 今日已完成的口算组数；一次有作答的挑战也计 1 组。
/// 按结算记录计数，不用当前每组题数反推历史组数。
final todayMathPracticeGroupsProvider = Provider<int>((ref) {
  return mathPracticeProgress(
    sessions: ref.watch(mathSessionRepositoryProvider).getAll(),
    challenges: ref.watch(challengeRecordRepositoryProvider).getAll(),
    day: DateTime.parse(ref.watch(dayKeyProvider)),
    minimumAccuracyPercent: 0,
  ).groups;
});

final mathCheckInAccuracyPercentProvider = Provider<int>((ref) {
  return ref.watch(settingsRepositoryProvider).mathCheckInAccuracyPercent;
});

/// 今日是否完成过一组可满足口算打卡正确率要求的练习。
/// 普通练习与挑战可达标；应用题和数学教材练习只计入原题量。
final todayMathCheckInAccuracyMetProvider = Provider<bool>((ref) {
  return mathPracticeProgress(
    sessions: ref.watch(mathSessionRepositoryProvider).getAll(),
    challenges: ref.watch(challengeRecordRepositoryProvider).getAll(),
    day: DateTime.parse(ref.watch(dayKeyProvider)),
    minimumAccuracyPercent: ref.watch(mathCheckInAccuracyPercentProvider),
  ).accuracyMet;
});

typedef TodayLearningActivityCounts = DailyLearningActivityCounts;

final todayLearningActivityCountsProvider =
    Provider<TodayLearningActivityCounts>((ref) {
      return learningActivityCountsForDay(
        activities: ref.watch(learningActivityHistoryProvider),
        day: DateTime.parse(ref.watch(dayKeyProvider)),
        pictureStoryCount: ref
            .watch(pictureStoryDailyPracticeSpacingProvider)
            .countedToday,
      );
    });

// ============ 每日目标 ============

/// 每日诗词目标
final dailyPoemGoalProvider = Provider<int>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  return settings.dailyPoemGoal;
});

/// 每日完整口算练习组数目标
final dailyMathGroupGoalProvider = Provider<int>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  return settings.dailyMathGroupGoal;
});

/// 每日应用题完整练习轮数目标
final dailyWordProblemGoalProvider = Provider<int>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  return settings.dailyWordProblemGoal;
});

/// 每日看图表达次数目标
final dailyPictureStoryGoalProvider = Provider<int>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  return settings.dailyPictureStoryGoal;
});

final dailyGoalTypesProvider = Provider<Set<DailyGoalActivity>>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  return settings.dailyGoalTypes;
});

// ============ 成就 ============

/// 已解锁成就数
final unlockedAchievementsCountProvider = Provider<int>((ref) {
  final repo = ref.watch(achievementRepoProvider);
  return repo.unlockedCount;
});

// ============ 今日推荐 ============

/// 今日推荐诗词 — 优先推荐未学习的诗词，基于日期做伪随机选择。
final dailyRecommendedPoemProvider = Provider<Poem?>((ref) {
  ref.watch(dayKeyProvider); // 跨天失效：跨午夜后自然换诗
  final poemRepo = ref.watch(poemRepositoryProvider);
  final progressRepo = ref.watch(poemProgressRepositoryProvider);
  final settings = ref.watch(settingsRepositoryProvider);
  final hidden = ref.watch(poemDailyPracticeSpacingProvider).hiddenContentIds;
  final allPoems = poemRepo
      .getAll()
      .where((poem) => !hidden.contains(PoemIdentity.canonical(poem.id)))
      .toList();
  if (allPoems.isEmpty) return null;
  final textbookPoems = allPoems
      .where(
        (p) =>
            p.grade == settings.selectedGrade &&
            p.semester == settings.selectedSemester &&
            p.isRequired,
      )
      .toList();
  final candidates = textbookPoems.isEmpty ? allPoems : textbookPoems;

  // 筛选未学习的诗词
  final unlearned = candidates.where((p) {
    final progress = progressRepo.get(p.id);
    return progress == null;
  }).toList();

  // 基于日期做伪随机，确保同一天推荐同一首
  final daysSinceEpoch = DateTime.now().difference(DateTime(2024)).inDays;

  if (unlearned.isNotEmpty) {
    return unlearned[daysSinceEpoch % unlearned.length];
  }
  // 全部学过 → 从全部诗词中推荐
  return candidates[daysSinceEpoch % candidates.length];
});
