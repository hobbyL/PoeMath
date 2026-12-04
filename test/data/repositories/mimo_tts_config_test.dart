import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _Store extends SecureCredentialStore {
  String? key;
  bool fail = false;
  @override
  Future<String?> readMimoTtsApiKey() async => key;
  @override
  Future<void> saveMimoTtsApiKey(String value) async {
    key = value;
    if (fail) {
      fail = false;
      throw StateError('partial key write');
    }
  }

  @override
  Future<void> deleteMimoTtsApiKey() async {
    key = null;
  }
}

void main() {
  late SettingsRepository settings;
  late _Store store;
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    store = _Store();
    settings = SettingsRepository(credentialStore: store);
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });
  Future<void> save(String model, {String key = 'private-key'}) =>
      settings.saveMimoTtsConfig(
        baseUrl: 'https://api.xiaomimimo.com/v1',
        apiKey: key,
        model: model,
      );

  test('模型往返、验证指纹及删除一致，旧模型验证结果不能验证新模型', () async {
    await save('mimo-future-tts');
    final config = (await settings.readMimoTtsConfig())!;
    expect(config.model, 'mimo-future-tts');
    await settings.markMimoTtsVerified(expectedConfig: config);
    expect(await settings.isMimoTtsVerified(), isTrue);
    await save('mimo-custom-tts');
    expect(await settings.isMimoTtsVerified(), isFalse);
    await expectLater(
      settings.markMimoTtsVerified(expectedConfig: config),
      throwsFormatException,
    );
    expect(await settings.isMimoTtsVerified(), isFalse);
    await settings.markMimoTtsVerified(
      expectedConfig: (await settings.readMimoTtsConfig())!,
    );
    expect(await settings.isMimoTtsVerified(), isTrue);
    expect(
      HiveBoxes.settings.toMap().toString(),
      isNot(contains('private-key')),
    );
    final backup = jsonDecode(
      await BackupService().exportToJson(),
    ) as Map<String, dynamic>;
    final exported = backup['settings'] as Map<String, dynamic>;
    expect(exported.containsKey('mimo_tts_model'), isFalse);
    await settings.deleteMimoTtsConfig();
    expect(await settings.readMimoTtsConfig(), isNull);
    expect(HiveBoxes.settings.containsKey('mimo_tts_model'), isFalse);
    expect(settings.mimoTtsModel, 'mimo-v2.5-tts');
  });

  test('旧无模型字段的验证仍可用，显式模型不得沿用旧指纹', () async {
    store.key = 'legacy-key';
    final legacy = sha256
        .convert(
          utf8.encode(
            jsonEncode(['https://api.xiaomimimo.com/v1', 'legacy-key']),
          ),
        )
        .toString();
    await HiveBoxes.settings.put('mimo_tts_verified_fingerprint', legacy);
    expect((await settings.readMimoTtsConfig())!.model, 'mimo-v2.5-tts');
    expect(await settings.isMimoTtsVerified(), isTrue);
    await HiveBoxes.settings.put('mimo_tts_model', 'mimo-future-tts');
    expect(await settings.isMimoTtsVerified(), isFalse);
    await HiveBoxes.settings.put('mimo_tts_model', 'mimo-v2.5-tts');
    expect(await settings.isMimoTtsVerified(), isFalse);
  });

  test('部分写入失败补偿旧模型密钥和指纹，无效模型不写入', () async {
    await save('mimo-future-tts');
    await settings.markMimoTtsVerified();
    store.fail = true;
    await expectLater(
      save('mimo-custom-tts', key: 'changed-key'),
      throwsStateError,
    );
    expect(store.key, 'private-key');
    expect(settings.mimoTtsModel, 'mimo-future-tts');
    expect(await settings.isMimoTtsVerified(), isTrue);
    await expectLater(save('bad model\n'), throwsFormatException);
    expect(settings.mimoTtsModel, 'mimo-future-tts');
    expect(await settings.isMimoTtsVerified(), isTrue);
  });
}
