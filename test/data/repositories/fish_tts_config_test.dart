import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _Store extends SecureCredentialStore {
  String? value;
  bool fail = false;
  @override
  Future<String?> readFishTtsApiKey() async => value;
  @override
  Future<void> saveFishTtsApiKey(String key) async {
    value = key;
    if (fail) {
      fail = false;
      throw StateError('partial write');
    }
  }

  @override
  Future<void> deleteFishTtsApiKey() async {
    value = null;
  }
}

void main() {
  late _Store store;
  late SettingsRepository settings;
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    ProfileScope.reset();
    store = _Store();
    settings = SettingsRepository(credentialStore: store);
  });
  tearDown(() async {
    ProfileScope.reset();
    lockParentForTesting();
    await tearDownHiveForTesting();
  });
  Future<void> save([
    String model = 's3-pro-free',
    String key = 'secret-key',
  ]) => settings.saveFishTtsConfig(
    baseUrl: 'https://api.fish.audio',
    apiKey: key,
    model: model,
  );

  test('老安装维持 Worker，验证覆盖模型且密钥只进安全存储', () async {
    expect(settings.ttsBackend, TtsBackend.worker);
    expect(settings.fishTtsModel, 's3-pro-free');
    await save();
    expect(await settings.isFishTtsVerified(), isFalse);
    await expectLater(
      settings.setTtsBackend(TtsBackend.fish),
      throwsStateError,
    );
    final first = (await settings.readFishTtsConfig())!;
    expect(first.base.toString(), 'https://api.fish.audio/v1');
    await settings.markFishTtsVerified(expectedConfig: first);
    await settings.setTtsBackend(TtsBackend.fish);
    expect(await settings.isFishTtsVerified(), isTrue);
    expect(
      HiveBoxes.settings.toMap().toString(),
      isNot(contains('secret-key')),
    );
    await save('s2.1-pro-free');
    expect(await settings.isFishTtsVerified(), isFalse);
    await expectLater(
      settings.markFishTtsVerified(expectedConfig: first),
      throwsFormatException,
    );
    await settings.markFishTtsVerified(
      expectedConfig: (await settings.readFishTtsConfig())!,
    );
    expect(await settings.isFishTtsVerified(), isTrue);
    await save('future-tts');
    expect(await settings.isFishTtsVerified(), isFalse);
    await settings.markFishTtsVerified(
      expectedConfig: (await settings.readFishTtsConfig())!,
    );
    expect(settings.fishTtsModel, 'future-tts');
    expect(await settings.isFishTtsVerified(), isTrue);
  });

  test('部分安全存储失败补偿旧密钥、模型和验证状态', () async {
    await save();
    await settings.markFishTtsVerified(
      expectedConfig: (await settings.readFishTtsConfig())!,
    );
    store.fail = true;
    await expectLater(
      save('s2.1-pro-free', 'replacement-key'),
      throwsStateError,
    );
    expect(store.value, 'secret-key');
    expect(settings.fishTtsModel, 's3-pro-free');
    expect(await settings.isFishTtsVerified(), isTrue);
  });

  test('英文音色按档案隔离，默认留空，中文不被覆盖', () async {
    await settings.setFishTtsVoice('中文音色');
    await settings.setFishTtsVoice(
      ' english-a ',
      english: true,
      name: 'Reader A',
    );
    expect(settings.fishTtsEnglishVoiceName, 'Reader A');
    ProfileScope.switchTo('second');
    expect(settings.fishTtsEnglishVoice, '');
    expect(settings.fishTtsEnglishVoiceName, isNull);
    await settings.setFishTtsVoice('english-b', english: true);
    ProfileScope.reset();
    expect(settings.fishTtsEnglishVoice, 'english-a');
    expect(settings.fishTtsEnglishVoiceName, 'Reader A');
    expect(settings.fishTtsChineseVoice, '中文音色');
    await settings.setFishTtsVoice('', english: true);
    expect(settings.fishTtsEnglishVoice, '');
    expect(settings.fishTtsEnglishVoiceName, isNull);
  });

  test('删除当前 Fish 服务关闭朗读，删除闲置配置不影响其他服务', () async {
    await save();
    await settings.markFishTtsVerified(
      expectedConfig: (await settings.readFishTtsConfig())!,
    );
    await settings.setTtsBackend(TtsBackend.fish);
    await settings.setTtsCloudEnabled(true);
    await settings.deleteFishTtsConfig();
    expect(await settings.readFishTtsConfig(), isNull);
    expect(settings.ttsBackend, TtsBackend.none);
    expect(settings.ttsCloudEnabled, isFalse);
    await save();
    await settings.setTtsBackend(TtsBackend.worker);
    await settings.setTtsCloudEnabled(true);
    await settings.deleteFishTtsConfig();
    expect(settings.ttsBackend, TtsBackend.worker);
    expect(settings.ttsCloudEnabled, isTrue);
  });
}
