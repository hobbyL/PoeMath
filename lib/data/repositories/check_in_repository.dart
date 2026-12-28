// lib/data/repositories/check_in_repository.dart
//
// 层级：data/repositories
// 职责：每日打卡仓储。Profile-scoped。

import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/utils/calendar_dates.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';

class CheckInDateChangedException implements Exception {
  const CheckInDateChangedException();

  @override
  String toString() => '打卡日期已变更，请重新确认当天目标';
}

class CheckInNotEligibleException implements Exception {
  const CheckInNotEligibleException();

  @override
  String toString() => '当日目标未完成且没有可用补签卡';
}

enum _MakeUpKind { free, card, parent }

class CheckInRepository {
  static const int streakCardRewardInterval = 30;

  CheckInRepository({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  PracticeDraftRepository? _restoreGuard;

  PracticeDraftRepository get _guard =>
      _restoreGuard ??= PracticeDraftRepository();

  /// 与打卡落库共用时钟，供调用方刷新目标的自然日。
  DateTime get today => localDayBounds(_clock()).start;

  /// 日期格式化辅助
  static String _dateKey(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  }

  /// 获取指定日期的打卡记录
  CheckIn? getByDate(DateTime date) {
    return HiveBoxes.checkIns.get(ProfileScope.key(_dateKey(date)));
  }

  /// 获取今日打卡记录
  CheckIn? getToday() => getByDate(today);

  /// 校验资格日期，并在进入写队列前固定日期；排队跨午夜不改写次日。
  Future<CheckIn> checkInToday({String? expectedDate}) async {
    final dateStr = _dateKey(today);
    if (expectedDate != null && expectedDate != dateStr) {
      throw const CheckInDateChangedException();
    }
    return _checkIn(dateStr);
  }

  /// 仅补过去的日期。资格在取得写入队列后重新读取，不能信任页面旧状态。
  /// [isEligible] 只能读取仓储，不能持有页面 Ref 或执行新的写入。
  Future<CheckIn> makeUpForDate(
    DateTime date, {
    required bool Function() isEligible,
    ParentActionAuthorization? parentAuthorization,
  }) async {
    final day = localDayBounds(date).start;
    void validateDate() {
      if (!day.isBefore(today)) {
        throw ArgumentError.value(date, 'date', '只能补卡今天以前的日期');
      }
    }

    validateDate();
    return _checkIn(
      _dateKey(day),
      resolveMakeUp: () {
        validateDate();
        parentAuthorization?.consume();
        if (isEligible()) return _MakeUpKind.free;
        if (parentAuthorization != null) return _MakeUpKind.parent;
        if (availableMakeUpCardCount == 0) {
          throw const CheckInNotEligibleException();
        }
        return _MakeUpKind.card;
      },
    );
  }

  Future<CheckIn> _checkIn(
    String dateStr, {
    _MakeUpKind Function()? resolveMakeUp,
  }) {
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    final key = ProfileScope.key(dateStr);
    return _guard.guard(
      () => ActivitySettlementLedger.serial(
        ActivitySettlementLedger.dailySummaryChannel,
        () async {
          if (profileId != ProfileScope.currentId ||
              profileRevision != ProfileScope.revision) {
            throw StateError('档案已切换，拒绝写入打卡记录');
          }
          final record = HiveBoxes.checkIns.get(key);
          if (record?.isCheckedIn == true) return record!;
          final kind = resolveMakeUp?.call();
          final next =
              record?.copy() ?? CheckIn(profileId: profileId, date: dateStr);
          next.isCheckedIn = true;
          next.isMakeUp = kind != null;
          next.isParentMakeUp = kind == _MakeUpKind.parent;
          next.usedMakeUpCard = kind == _MakeUpKind.card;
          next.streakCardRewardGranted =
              next.countsTowardStreakReward &&
              _earnsNewCard(DateTime.parse(dateStr), isMakeUp: next.isMakeUp);
          await HiveBoxes.checkIns.put(key, next);
          return next;
        },
      ),
    );
  }

  /// 更新今日数据
  Future<void> updateToday({
    String? activityId,
    int? addPoems,
    int? addMathTotal,
    int? addMathCorrect,
    int? addStars,
    int? addDuration,
  }) async {
    await updateForDate(
      _clock(),
      activityId: activityId,
      addPoems: addPoems,
      addMathTotal: addMathTotal,
      addMathCorrect: addMathCorrect,
      addStars: addStars,
      addDuration: addDuration,
    );
  }

  Future<void> updateForDate(
    DateTime date, {
    String? activityId,
    int? addPoems,
    int? addMathTotal,
    int? addMathCorrect,
    int? addStars,
    int? addDuration,
  }) async {
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    final localDate = date.toLocal();
    final dateStr = _dateKey(localDate);
    final key = ProfileScope.key(dateStr);
    void assertProfile() {
      if (profileId != ProfileScope.currentId ||
          profileRevision != ProfileScope.revision) {
        throw StateError('档案已切换，拒绝写入每日学习汇总');
      }
    }

    Future<void> update() async {
      assertProfile();
      final record =
          HiveBoxes.checkIns.get(key)?.copy() ??
          CheckIn(profileId: profileId, date: dateStr, isCheckedIn: false);
      if (addPoems != null) {
        record.poemCount += addPoems;
        record.activitySources |= CheckIn.poemActivitySource;
      }
      if (addMathTotal != null) {
        record.mathTotalCount += addMathTotal;
        record.activitySources |= CheckIn.mathActivitySource;
      }
      if (addMathCorrect != null) record.mathCorrectCount += addMathCorrect;
      if (addStars != null) record.starsEarned += addStars;
      if (addDuration != null) record.durationSeconds += addDuration;
      if (activityId != null) {
        record.appliedActivityIds = [...record.appliedActivityIds, activityId];
      }
      assertProfile();
      await HiveBoxes.checkIns.put(key, record);
    }

    await _guard.guard(
      () => ActivitySettlementLedger.withGuard(assertProfile, () async {
        if (activityId == null) {
          await ActivitySettlementLedger.serial(
            ActivitySettlementLedger.dailySummaryChannel,
            update,
          );
          return;
        }
        await ActivitySettlementLedger.runOnce(
          channel: ActivitySettlementLedger.dailySummaryChannel,
          activityId: activityId,
          action: update,
          isApplied: () =>
              HiveBoxes.checkIns
                  .get(key)
                  ?.appliedActivityIds
                  .contains(activityId) ??
              false,
        );
      }),
    );
  }

  /// 判断今日是否已打卡
  bool isCheckedInToday() => getToday()?.isCheckedIn ?? false;

  /// 当前档案剩余补签卡。历史连续里程碑从打卡日期推导，补签消费保存在对应记录中。
  int get availableMakeUpCardCount {
    final checkedInDates = <DateTime, CheckIn>{};
    for (final record in HiveBoxes.checkIns.values) {
      if (record.profileId != ProfileScope.currentId) continue;
      if (!record.isCheckedIn) continue;
      final parsed = DateTime.tryParse(record.date);
      if (parsed == null) continue;
      final date = DateTime(parsed.year, parsed.month, parsed.day);
      if (!date.isAfter(today)) checkedInDates[date] = record;
    }

    final consumed = checkedInDates.values
        .where((record) => record.isMakeUp && record.usedMakeUpCard)
        .length;
    final orderedDates = checkedInDates.keys.toList()..sort();
    var earned = 0;
    var rewardDaysInStreak = 0;
    DateTime? previous;
    for (final date in orderedDates) {
      if (previous == null || calendarDaysBetween(previous, date) != 1) {
        rewardDaysInStreak = 0;
      }
      if (checkedInDates[date]!.countsTowardStreakReward) {
        rewardDaysInStreak++;
        if (rewardDaysInStreak % streakCardRewardInterval == 0) earned++;
      }
      previous = date;
    }

    return earned > consumed ? earned - consumed : 0;
  }

  bool _earnsNewCard(DateTime day, {required bool isMakeUp}) {
    // 免费补签和家长补卡都可能接通前后两段，只合并两侧尚未发卡的天数。
    final before = _adjacentRewardDays(day, -1) % streakCardRewardInterval;
    final after = isMakeUp
        ? _adjacentRewardDays(day, 1) % streakCardRewardInterval
        : 0;
    return before + 1 + after >= streakCardRewardInterval;
  }

  int _adjacentRewardDays(DateTime day, int step) {
    var count = 0;
    final end = step > 0 ? today : day;
    var cursor = addCalendarDays(day, step);
    while (!cursor.isAfter(end)) {
      final record = getByDate(cursor);
      if (record == null || !record.isCheckedIn) break;
      if (record.countsTowardStreakReward) count++;
      cursor = addCalendarDays(cursor, step);
    }
    return count;
  }

  bool _isCheckedIn(DateTime date) => getByDate(date)?.isCheckedIn == true;

  /// 计算连续打卡天数（往回数）
  int calculateStreak() {
    int streak = 0;
    var date = today;

    // 今天没打卡的话，从昨天开始数
    if (!_isCheckedIn(date)) {
      date = DateTime(date.year, date.month, date.day - 1);
    }

    while (_isCheckedIn(date)) {
      streak++;
      date = DateTime(date.year, date.month, date.day - 1);
    }
    return streak;
  }

  /// 最长连续天数按已打卡日期计算，补签可以填补历史缺口。
  int calculateLongestStreak() {
    final dates = <DateTime>{};
    final latest = today;
    for (final record in HiveBoxes.checkIns.values) {
      if (record.profileId != ProfileScope.currentId || !record.isCheckedIn) {
        continue;
      }
      final date = DateTime.tryParse(record.date);
      if (date != null && !date.isAfter(latest)) dates.add(date);
    }
    final ordered = dates.toList()..sort();
    var longest = 0, current = 0;
    DateTime? previous;
    for (final date in ordered) {
      current = previous != null && calendarDaysBetween(previous, date) == 1
          ? current + 1
          : 1;
      if (current > longest) longest = current;
      previous = date;
    }
    return longest;
  }

  /// 获取某月的打卡记录（用于日历显示）
  List<CheckIn> getByMonth(int year, int month) {
    return HiveBoxes.checkIns.values.where((c) {
      if (c.profileId != ProfileScope.currentId) return false;
      final parts = c.date.split('-');
      if (parts.length != 3) return false;
      return int.parse(parts[0]) == year && int.parse(parts[1]) == month;
    }).toList();
  }

  /// 当月打卡天数
  int getMonthlyCount(int year, int month) {
    return getByMonth(year, month).where((c) => c.isCheckedIn).length;
  }
}
