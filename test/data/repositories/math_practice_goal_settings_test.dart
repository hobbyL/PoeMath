import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/domain/math_practice_goal.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  test('首次安装每日默认一组，读取不改盘，每组题数可独立调整', () async {
    final settings = SettingsRepository();
    expect(settings.dailyMathGroupGoal, 1);
    expect(
      HiveBoxes.settings.containsKey(MathPracticeGoal.settingsKey),
      isFalse,
    );
    await settings.setMathBatchSize(5);
    expect(settings.dailyMathGroupGoal, 1);
    await settings.setDailyMathGroupGoal(2);
    await settings.setMathBatchSize(20);
    expect(settings.dailyMathGroupGoal, 2);
  });

  for (final (questions, batch, expected) in [
    (15, 10, 2),
    (20, 10, 2),
    (5, 10, 1),
    (100, 1, 100),
  ]) {
    test('旧目标 $questions 题、每组 $batch 题折算为 $expected 组', () async {
      await HiveBoxes.settings.putAll({
        'daily_math_goal': questions,
        'math_batch_size': batch,
      });
      final settings = SettingsRepository();
      expect(settings.dailyMathGroupGoal, expected);
      expect(
        HiveBoxes.settings.containsKey(MathPracticeGoal.settingsKey),
        isFalse,
      );
      await settings.migrateDailyMathGroupGoal();
      expect(HiveBoxes.settings.get(MathPracticeGoal.settingsKey), expected);
      await settings.setMathBatchSize(50);
      await settings.migrateDailyMathGroupGoal();
      expect(settings.dailyMathGroupGoal, expected);
      await HiveBoxes.close();
      await HiveBoxes.init();
      expect(SettingsRepository().dailyMathGroupGoal, expected);
    });
  }

  test('旧设置首次改变每组题数前固定原有组数，新目标优先', () async {
    await HiveBoxes.settings.putAll({
      'daily_math_goal': 15,
      'math_batch_size': 10,
    });
    final settings = SettingsRepository();
    await settings.setMathBatchSize(20);
    expect(settings.dailyMathGroupGoal, 2);
    await settings.setDailyMathGroupGoal(3);
    await settings.migrateDailyMathGroupGoal();
    expect(settings.dailyMathGroupGoal, 3);
  });

  test('组数范围为 1 至 100，坏值回落且读取不改写', () async {
    final settings = SettingsRepository();
    for (final value in [1, 100]) {
      await settings.setDailyMathGroupGoal(value);
      expect(settings.dailyMathGroupGoal, value);
    }
    for (final value in [0, -1, 101]) {
      await expectLater(
        settings.setDailyMathGroupGoal(value),
        throwsArgumentError,
      );
      expect(settings.dailyMathGroupGoal, 100);
    }
    for (final bad in <Object>['2', 0, 101, true]) {
      await HiveBoxes.settings.put(MathPracticeGoal.settingsKey, bad);
      expect(settings.dailyMathGroupGoal, 1);
      expect(HiveBoxes.settings.get(MathPracticeGoal.settingsKey), bad);
    }
  });
}
