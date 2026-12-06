import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/settings_constraints.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  test('缺省沿用综合，旧单选可读且不强制迁移，旧竖式保持独立', () async {
    final settings = SettingsRepository();
    expect(settings.mathPracticeModes, isNull);
    await settings.setMathPracticeMode('compare');
    expect(settings.mathPracticeModes!.values, [ProblemMode.compare]);
    expect(HiveBoxes.settings.get('math_practice_mode'), 'compare');
    await settings.setMathPracticeMode('vertical');
    expect(settings.mathPracticeModes, isNull);
    expect(settings.mathPracticeMode, 'vertical');
  });

  test('多选按稳定顺序持久化，清除恢复综合', () async {
    final settings = SettingsRepository();
    final modes = PracticeModes([
      ProblemMode.tableFill,
      ProblemMode.mixedArithmetic,
    ]);
    await settings.setMathPracticeModes(modes);
    expect(settings.mathPracticeModes, modes);
    expect(
      HiveBoxes.settings.get('math_practice_mode'),
      'mixedArithmetic,tableFill',
    );
    await settings.setMathPracticeModes(null);
    expect(settings.mathPracticeModes, isNull);
    expect(HiveBoxes.settings.containsKey('math_practice_mode'), isFalse);
  });

  test('备份或设置刷新后，旧单选缓存不能覆盖新的多选组合', () async {
    final settings = SettingsRepository();
    await settings.setMathPracticeMode('compare');
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(mathPracticeModesProvider)!.values, [
      ProblemMode.compare,
    ]);
    final modes = PracticeModes([
      ProblemMode.tableFill,
      ProblemMode.mixedArithmetic,
    ]);
    await settings.setMathPracticeModes(modes);
    container.invalidate(settingsRepositoryProvider);
    expect(container.read(mathPracticeModesProvider), modes);
    await settings.setMathPracticeModes(null);
    container.invalidate(settingsRepositoryProvider);
    expect(container.read(mathPracticeModesProvider), isNull);
  });

  test('写入和历史读取都拒绝空项、重复项、未知题型及竖式混选', () async {
    final settings = SettingsRepository();
    for (final raw in [
      '',
      'compare,',
      ',compare',
      'compare,,tableFill',
      'compare,compare',
      'compare,vertical',
      'unknown',
    ]) {
      expect(SettingsConstraints.accepts('math_practice_mode', raw), isFalse);
      await expectLater(settings.setMathPracticeMode(raw), throwsArgumentError);
      await HiveBoxes.settings.put('math_practice_mode', raw);
      expect(settings.mathPracticeModes, isNull);
    }
  });
}
