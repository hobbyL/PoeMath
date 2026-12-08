// lib/data/repositories/check_in_repository.dart
//
// 层级：data/repositories
// 职责：每日打卡仓储。Profile-scoped。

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
  String toString() => '这一天尚未完成当前打卡目标';
}

class CheckInRepository {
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
      validate: () {
        validateDate();
        if (!isEligible()) throw const CheckInNotEligibleException();
      },
    );
  }

  Future<CheckIn> _checkIn(String dateStr, {void Function()? validate}) {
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
          validate?.call();
          final next =
              record?.copy() ?? CheckIn(profileId: profileId, date: dateStr);
          next.isCheckedIn = true;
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

  /// 计算连续打卡天数（往回数）
  int calculateStreak() {
    int streak = 0;
    var date = today;

    // 今天没打卡的话，从昨天开始数
    if (getByDate(date)?.isCheckedIn != true) {
      date = DateTime(date.year, date.month, date.day - 1);
    }

    while (getByDate(date)?.isCheckedIn == true) {
      streak++;
      date = DateTime(date.year, date.month, date.day - 1);
    }
    return streak;
  }

  /// 补卡可能连起已经结束的一段历史，最长连续天数须遍历真实打卡日。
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
