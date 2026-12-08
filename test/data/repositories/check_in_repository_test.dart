// test/data/repositories/check_in_repository_test.dart

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  late CheckInRepository repo;

  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    repo = CheckInRepository();
  });

  tearDown(() async {
    await tearDownHiveForTesting();
  });

  group('CheckInRepository', () {
    test('getToday 无记录返回 null', () {
      expect(repo.getToday(), isNull);
    });

    test('isCheckedInToday 默认返回 false', () {
      expect(repo.isCheckedInToday(), isFalse);
    });

    test('updateToday 创建活动记录但不自动打卡', () async {
      await repo.updateToday(addPoems: 1, addDuration: 30);

      final record = repo.getToday()!;
      expect(record.hasActivitySummary, isTrue);
      expect(record.isCheckedIn, isFalse);
      expect(repo.isCheckedInToday(), isFalse);
      expect(repo.calculateStreak(), 0);
    });

    test('checkInToday 将已有活动记录标记为已打卡并保留数据', () async {
      await repo.updateToday(addPoems: 2, addStars: 3);

      final record = await repo.checkInToday();

      expect(record.isCheckedIn, isTrue);
      expect(record.poemCount, 2);
      expect(record.starsEarned, 3);
      expect(repo.isCheckedInToday(), isTrue);
    });

    test('checkInToday 创建打卡记录', () async {
      final record = await repo.checkInToday();
      expect(record.profileId, 'default');
      expect(repo.isCheckedInToday(), isTrue);
    });

    test('checkInToday 重复调用返回已有记录', () async {
      final first = await repo.checkInToday();
      first.poemCount = 5;
      await first.save();

      final second = await repo.checkInToday();
      expect(second.poemCount, 5); // 应保留已有数据
    });

    test('checkInToday 拒绝与资格判断不一致的日期，不产生打卡记录', () async {
      repo = CheckInRepository(clock: () => DateTime(2026, 12, 8));

      await expectLater(
        repo.checkInToday(expectedDate: '2026-12-07'),
        throwsA(isA<CheckInDateChangedException>()),
      );

      expect(HiveBoxes.checkIns.values, isEmpty);
    });

    test('checkInToday 排队跨午夜仍写入调用时的日期并保留学习汇总', () async {
      var now = DateTime(2026, 12, 7, 23, 59, 59);
      repo = CheckInRepository(clock: () => now);
      await repo.updateToday(addPoems: 2, addStars: 3);
      final entered = Completer<void>();
      final release = Completer<void>();
      final blocker = ActivitySettlementLedger.serial(
        ActivitySettlementLedger.dailySummaryChannel,
        () async {
          entered.complete();
          await release.future;
        },
      );
      await entered.future;
      final pending = repo.checkInToday(expectedDate: '2026-12-07');
      now = DateTime(2026, 12, 8, 0, 0, 1);
      release.complete();

      await blocker;
      final record = await pending;
      expect(record.date, '2026-12-07');
      expect(record.isCheckedIn, isTrue);
      expect(record.poemCount, 2);
      expect(record.starsEarned, 3);
      expect(HiveBoxes.checkIns.values.single.date, '2026-12-07');
      expect(repo.getToday(), isNull);
      expect(repo.calculateStreak(), 1);
    });

    test('checkInToday 排队期间切换档案不会把旧资格写给新档案', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final blocker = ActivitySettlementLedger.serial(
        ActivitySettlementLedger.dailySummaryChannel,
        () async {
          entered.complete();
          await release.future;
        },
      );
      await entered.future;
      final pending = repo.checkInToday();
      final rejected = expectLater(pending, throwsStateError);
      ProfileScope.switchTo('second');
      release.complete();

      await blocker;
      await rejected;
      expect(HiveBoxes.checkIns.values, isEmpty);
      ProfileScope.reset();
    });

    test('updateToday 增加学习数据', () async {
      await repo.checkInToday();
      await repo.updateToday(
        addPoems: 3,
        addMathTotal: 12,
        addMathCorrect: 10,
        addStars: 5,
        addDuration: 600,
      );

      final record = repo.getToday()!;
      expect(record.poemCount, 3);
      expect(record.mathTotalCount, 12);
      expect(record.mathCorrectCount, 10);
      expect(record.legacyCompatibleMathTotalCount, 12);
      expect(record.starsEarned, 5);
      expect(record.durationSeconds, 600);
      expect(record.hasActivitySummary, isTrue);
    });

    test('旧版记录用 mathCorrectCount 兼容展示总题数', () {
      final record = CheckIn(
        profileId: 'default',
        date: '2026-07-20',
        mathCorrectCount: 10,
      );

      expect(record.hasActivitySummary, isFalse);
      expect(record.legacyCompatibleMathTotalCount, 10);
    });

    test('updateToday 多次累加', () async {
      await repo.updateToday(addPoems: 2);
      await repo.updateToday(addPoems: 3);

      expect(repo.getToday()!.poemCount, 5);
    });

    test('updateToday 同一活动并发重放只汇总一次', () async {
      await Future.wait([
        repo.updateToday(
          activityId: 'challenge-1',
          addMathTotal: 10,
          addMathCorrect: 9,
          addStars: 2,
          addDuration: 60,
        ),
        repo.updateToday(
          activityId: 'challenge-1',
          addMathTotal: 10,
          addMathCorrect: 9,
          addStars: 2,
          addDuration: 60,
        ),
      ]);

      final record = repo.getToday()!;
      expect(record.mathTotalCount, 10);
      expect(record.mathCorrectCount, 9);
      expect(record.starsEarned, 2);
      expect(record.durationSeconds, 60);
    });

    test('排队期间切换档案会拒绝写入旧活动的每日汇总', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final blocker = ActivitySettlementLedger.serial(
        ActivitySettlementLedger.dailySummaryChannel,
        () async {
          entered.complete();
          await release.future;
        },
      );
      await entered.future;

      final pending = repo.updateForDate(
        DateTime(2026, 11, 29),
        activityId: 'old-profile-activity',
        addStars: 1,
      );
      ProfileScope.switchTo('another-profile');
      release.complete();

      await blocker;
      await expectLater(pending, throwsStateError);
      expect(HiveBoxes.checkIns, isEmpty);
    });

    test('数据恢复期间拒绝新增每日汇总写入', () async {
      await PracticeDraftRepository.whileRestoring(() async {
        await expectLater(
          repo.updateForDate(
            DateTime(2026, 11, 29),
            activityId: 'during-restore',
            addStars: 1,
          ),
          throwsStateError,
        );
      });
      expect(HiveBoxes.checkIns, isEmpty);
    });

    test('updateToday 不同活动分别汇总', () async {
      for (final id in ['practice-1', 'practice-2']) {
        await repo.updateToday(activityId: id, addMathTotal: 5, addStars: 1);
      }

      expect(repo.getToday()!.mathTotalCount, 10);
      expect(repo.getToday()!.starsEarned, 2);
    });

    test('calculateStreak 无打卡返回 0', () {
      expect(repo.calculateStreak(), 0);
    });

    test('calculateStreak 今日打卡返回 1', () async {
      await repo.checkInToday();
      expect(repo.calculateStreak(), 1);
    });

    test('calculateStreak 连续打卡计算正确', () async {
      final now = DateTime.now();

      // 手动添加昨天和前天的打卡记录。
      // 用日期字段逐日递减构造，而不是 `subtract(Duration(days: i))`：
      // 后者在 DST 切换日会得到 23/25 小时，日历日期可能不随 i 移动，
      // streak 断言会偶发失败。
      for (var i = 0; i < 3; i++) {
        final date = DateTime(now.year, now.month, now.day - i);
        final dateStr =
            '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
        final key = ProfileScope.key(dateStr);
        await HiveBoxes.checkIns.put(
          key,
          CheckIn(profileId: ProfileScope.currentId, date: dateStr),
        );
      }

      expect(repo.calculateStreak(), 3);
    });

    test('calculateStreak 中断后重新开始', () async {
      final now = DateTime.now();

      // 今天打卡
      final todayStr =
          '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
      await HiveBoxes.checkIns.put(
        ProfileScope.key(todayStr),
        CheckIn(profileId: ProfileScope.currentId, date: todayStr),
      );

      // 前天打卡（跳过昨天）。日期字段递减构造，理由同上（DST 安全）。
      final dayBefore = DateTime(now.year, now.month, now.day - 2);
      final dayBeforeStr =
          '${dayBefore.year}-${dayBefore.month.toString().padLeft(2, '0')}-${dayBefore.day.toString().padLeft(2, '0')}';
      await HiveBoxes.checkIns.put(
        ProfileScope.key(dayBeforeStr),
        CheckIn(profileId: ProfileScope.currentId, date: dayBeforeStr),
      );

      expect(repo.calculateStreak(), 1); // 只有今天
    });

    test('getByMonth 返回指定月份记录', () async {
      final now = DateTime.now();
      await repo.checkInToday();

      final monthly = repo.getByMonth(now.year, now.month);
      expect(monthly.length, 1);
    });

    test('getMonthlyCount 返回正确计数', () async {
      final now = DateTime.now();
      await repo.checkInToday();

      expect(repo.getMonthlyCount(now.year, now.month), 1);
      expect(
        repo.getMonthlyCount(now.year, now.month + 1 > 12 ? 1 : now.month + 1),
        0,
      );
    });

    test('getByMonth 不包含其他 profile 的数据', () async {
      final now = DateTime.now();
      await repo.checkInToday();

      ProfileScope.switchTo('kid2');
      final kid2Repo = CheckInRepository();
      expect(kid2Repo.getByMonth(now.year, now.month).length, 0);

      ProfileScope.reset();
    });
  });
}
