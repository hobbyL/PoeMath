import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  test('旧版左右停靠位置可读取，新版保存任意横纵比例', () async {
    final settings = PetSettingsRepository();
    for (final right in [false, true]) {
      await HiveBoxes.settings.put(PetSettingsRepository.positionKey, {
        'right': right,
        'height': .4,
      });
      expect(settings.get().widthFraction, right ? 1 : 0);
      expect(settings.get().heightFraction, .4);
    }
    await settings.setPosition(width: .37, height: .62);
    expect(HiveBoxes.settings.get(PetSettingsRepository.positionKey), {
      'width': .37,
      'height': .62,
    });
    final reopened = PetSettingsRepository();
    expect(reopened.get().widthFraction, .37);
    expect(reopened.get().heightFraction, .62);
  });

  test('位置约束到屏内，拒绝写入非有限坐标且保留原值', () async {
    final settings = PetSettingsRepository();
    await settings.setPosition(width: -.2, height: 1.5);
    expect(settings.get().widthFraction, 0);
    expect(settings.get().heightFraction, 1);
    expect(
      () => settings.setPosition(width: double.nan, height: .5),
      throwsArgumentError,
    );
    expect(settings.get().widthFraction, 0);
    expect(settings.get().heightFraction, 1);
  });
}
