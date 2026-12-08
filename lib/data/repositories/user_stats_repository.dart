// lib/data/repositories/user_stats_repository.dart
//
// 层级：data/repositories
// 职责：用户统计数据仓储。Profile-scoped。

import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/domain/level_calculator.dart';

class UserStatsRepository {
  /// 获取当前 profile 的统计数据
  ///
  /// 若不存在则返回一个默认值（不立即写入 Hive，
  /// 避免在同步 Provider 中触发 unawaited Future 导致测试挂起）。
  UserStats get() {
    final key = ProfileScope.key('stats');
    return HiveBoxes.userStats.get(key) ??
        UserStats(profileId: ProfileScope.currentId);
  }

  /// 获取当前 profile 的统计数据，若不存在则创建并持久化。
  Future<UserStats> getOrCreate() async {
    final key = ProfileScope.key('stats');
    var stats = HiveBoxes.userStats.get(key);
    if (stats == null) {
      stats = UserStats(profileId: ProfileScope.currentId);
      await HiveBoxes.userStats.put(key, stats);
    }
    return stats;
  }

  /// 保存统计数据
  Future<void> save(UserStats stats) async {
    final key = ProfileScope.key('stats');
    await HiveBoxes.userStats.put(key, stats);
  }

  /// 增加星星，并同步更新由总星星数派生的等级。
  Future<void> addStars(int count, {String? activityId}) async {
    if (count < 0) {
      throw RangeError.range(count, 0, null, 'count');
    }

    Future<void> add() async {
      final stats = get().copy();
      stats.totalStars += count;
      stats.level = LevelCalculator.calculate(stats.totalStars);
      if (activityId != null) {
        stats.appliedActivityIds = [...stats.appliedActivityIds, activityId];
      }
      await save(stats);
    }

    if (activityId == null) {
      await ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        add,
      );
      return;
    }
    await ActivitySettlementLedger.runOnce(
      channel: ActivitySettlementLedger.userStatsChannel,
      activityId: activityId,
      action: add,
      isApplied: () => get().appliedActivityIds.contains(activityId),
    );
  }

  /// 更新连续打卡
  Future<void> updateStreak(int currentStreak) => updateCheckInStreaks(
    currentStreak: currentStreak,
    longestStreak: currentStreak,
  );

  /// 补卡同时校准当前连续天数和历史最长连续天数，不改动学习奖励。
  Future<void> updateCheckInStreaks({
    required int currentStreak,
    required int longestStreak,
  }) async {
    final profileId = ProfileScope.currentId, revision = ProfileScope.revision;
    await ActivitySettlementLedger.serial(
      ActivitySettlementLedger.userStatsChannel,
      () async {
        if (profileId != ProfileScope.currentId ||
            revision != ProfileScope.revision) {
          throw StateError('档案已切换，拒绝更新连续打卡统计');
        }
        final stats = get().copy();
        stats.currentStreak = currentStreak;
        final longest = longestStreak > currentStreak
            ? longestStreak
            : currentStreak;
        if (longest > stats.longestStreak) {
          stats.longestStreak = longest;
        }
        await save(stats);
      },
    );
  }

  /// 更新诗词学习统计
  Future<void> updatePoemStats({int? learned, int? mastered}) async {
    await ActivitySettlementLedger.serial(
      ActivitySettlementLedger.userStatsChannel,
      () async {
        final stats = get().copy();
        if (learned != null) stats.poemsLearned = learned;
        if (mastered != null) stats.poemsMastered = mastered;
        await save(stats);
      },
    );
  }

  /// 更新口算统计
  Future<void> addMathResults({
    required int problems,
    required int correct,
  }) async {
    await ActivitySettlementLedger.serial(
      ActivitySettlementLedger.userStatsChannel,
      () async {
        final stats = get().copy();
        stats.mathTotalProblems += problems;
        stats.mathTotalCorrect += correct;
        await save(stats);
      },
    );
  }

  /// 更新口算最佳连续答对数（仅在新纪录超过旧纪录时更新）
  Future<void> updateMathBestStreak(int streak) async {
    await ActivitySettlementLedger.serial(
      ActivitySettlementLedger.userStatsChannel,
      () async {
        final stats = get().copy();
        if (streak > stats.mathBestStreak) {
          stats.mathBestStreak = streak;
          await save(stats);
        }
      },
    );
  }

  /// 记录一道口算题的作答结果（做题数 +1，答对时正确数 +1，并刷新连对纪录）。
  ///
  /// 单次写入覆盖三处字段，供「逐题持久化」使用——每题一次 Hive `put()`，
  /// 避免拆成 `addMathResults` + `updateMathBestStreak` 的两次写盘。
  Future<void> recordMathAttempt({
    required bool isCorrect,
    required int bestStreak,
    String? activityId,
  }) async {
    Future<void> record() async {
      final stats = get().copy();
      stats.mathTotalProblems += 1;
      if (isCorrect) stats.mathTotalCorrect += 1;
      if (bestStreak > stats.mathBestStreak) stats.mathBestStreak = bestStreak;
      if (activityId != null) {
        stats.appliedActivityIds = [...stats.appliedActivityIds, activityId];
      }
      await save(stats);
    }

    if (activityId == null) {
      await ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        record,
      );
      return;
    }
    await ActivitySettlementLedger.runOnce(
      channel: ActivitySettlementLedger.userStatsChannel,
      activityId: activityId,
      action: record,
      isApplied: () => get().appliedActivityIds.contains(activityId),
    );
  }

  /// 一次性结算限时挑战的口算统计、连击、星星和等级。
  Future<UserStats> settleMathChallenge({
    String? activityId,
    required int problems,
    required int correct,
    required int bestStreak,
    required int stars,
  }) async {
    if (problems < 0) {
      throw RangeError.range(problems, 0, null, 'problems');
    }
    if (correct < 0 || correct > problems) {
      throw RangeError.range(correct, 0, problems, 'correct');
    }
    if (bestStreak < 0) {
      throw RangeError.range(bestStreak, 0, null, 'bestStreak');
    }
    if (stars < 0) {
      throw RangeError.range(stars, 0, null, 'stars');
    }

    Future<void> settle() async {
      final key = ProfileScope.key('stats');
      final stats =
          (HiveBoxes.userStats.get(key) ??
                  UserStats(profileId: ProfileScope.currentId))
              .copy();
      stats.mathTotalProblems += problems;
      stats.mathTotalCorrect += correct;
      if (bestStreak > stats.mathBestStreak) {
        stats.mathBestStreak = bestStreak;
      }
      stats.totalStars += stars;
      stats.level = LevelCalculator.calculate(stats.totalStars);
      if (activityId != null) {
        stats.appliedActivityIds = [...stats.appliedActivityIds, activityId];
      }
      await HiveBoxes.userStats.put(key, stats);
    }

    if (activityId == null) {
      await ActivitySettlementLedger.serial(
        ActivitySettlementLedger.userStatsChannel,
        settle,
      );
    } else {
      await ActivitySettlementLedger.runOnce(
        channel: ActivitySettlementLedger.userStatsChannel,
        activityId: activityId,
        action: settle,
        isApplied: () => get().appliedActivityIds.contains(activityId),
      );
    }
    return get();
  }
}
