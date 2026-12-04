import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/english/english_providers.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    ProfileScope.reset();
  });
  tearDown(() async {
    ProfileScope.reset();
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  test('Fish 英文音色立即解析自定义 ID，保存和档案切换后刷新且不使用 Worker 目录', () async {
    final settings = SettingsRepository();
    await HiveBoxes.settings.put('tts_backend', 'fish');
    await settings.setFishTtsVoice('zh-id');
    await settings.setFishTtsVoice('en-a', english: true, name: 'Reader A');
    final container = ProviderContainer(
      overrides: [settingsRepositoryProvider.overrideWithValue(settings)],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(englishVoiceProvider, (_, __) {});
    addTearDown(subscription.close);
    expect(container.read(englishVoiceProvider)?.shortName, 'en-a');
    expect(container.read(englishVoiceProvider)?.localName, 'Reader A');
    final directory = await container.read(
      englishVoiceCatalogProvider(TtsBackend.fish).future,
    );
    expect(directory.single.shortName, 'en-a');
    expect(directory.single.locale, 'en-US');
    await settings.setFishTtsVoice('en-b', english: true);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(englishVoiceProvider)?.shortName, 'en-b');
    ProfileScope.switchTo('second');
    await Future<void>.delayed(Duration.zero);
    expect(container.read(englishVoiceProvider)?.shortName, '');
    expect(container.read(englishVoiceProvider)?.localName, '默认音色');
    expect(settings.fishTtsChineseVoice, 'zh-id');
  });
}
