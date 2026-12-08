import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup/backup_credential_transfer.dart'
    show BackupCredentialTransfer;
import 'package:poemath/core/services/backup_credentials_cipher.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/llm_provider_config.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

/// 使用真实 SecureCredentialStore 的键映射，只替换平台存储与故障点。
class _MemoryStorage implements FlutterSecureStorage {
  final values = <String, String>{};
  final writes = <(String, String?)>[];
  int reads = 0;
  Object? readError;
  void Function(String, String?)? afterWrite;
  void Function(String)? beforeDelete;

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    reads++;
    if (readError case final error?) throw error;
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writes.add((key, value));
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    afterWrite?.call(key, value);
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writes.add((key, null));
    beforeDelete?.call(key);
    values.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('意外的平台存储调用：${invocation.memberName}');
}

const _passphrase = 'credential-transfer-test';
const _incomingValues = {
  'image_generation_api_key_i1': 'incoming-image-one',
  'image_generation_api_key_i2': 'incoming-image-two',
  'tencent_asr_secret_id': 'incoming-tencent-id',
  'tencent_asr_secret_key': 'incoming-tencent-secret',
  'tencent_asr_app_id': 'incoming-tencent-app',
  'worker_tts_api_key': 'incoming-worker',
  'mimo_tts_api_key': 'incoming-mimo',
  'fish_tts_api_key': 'incoming-fish',
  'llm_api_key_p1': 'incoming-llm-one',
  'llm_api_key_p2': 'incoming-llm-two',
};

Future<void> _seedProviders({
  String activeLlm = 'p1',
  String activeImage = 'i1',
}) async {
  LlmProviderConfig provider(String id) => LlmProviderConfig(
    id: id,
    name: id,
    baseUrl: 'https://$id.example.com/v1',
    model: 'model-$id',
    models: ['model-$id'],
  );
  await HiveBoxes.settings.putAll({
    'llm_providers': LlmProviderConfig.encodeList([
      provider('p1'),
      provider('p2'),
    ]),
    'llm_active_provider_id': activeLlm,
    ImageGenerationProviderConfig.providersSettingsKey:
        ImageGenerationProviderConfig.encodeProviders([
          provider('i1'),
          provider('i2'),
        ]),
    ImageGenerationProviderConfig.activeProviderSettingsKey: activeImage,
  });
}

BackupPreview _preview(Map<String, dynamic> credentials) => BackupPreview(
  json: jsonEncode({'version': 1, 'credentials': credentials}),
  exportedAt: null,
  counts: const {},
  hasCredentials: true,
  endpointChanges: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Hive 未初始化时可构造服务；空口令不读安全存储或 Hive', () async {
    final storage = _MemoryStorage();
    final store = SecureCredentialStore(storage: storage);
    BackupService(secureStore: store);
    final transfer = BackupCredentialTransfer(store);
    for (final passphrase in [null, '', ' \t\n ']) {
      expect(await transfer.exportCredentials(passphrase), isNull);
    }
    expect(storage.reads, 0);
    expect(storage.writes, isEmpty);
  });

  for (final (field, invalid) in [
    (kCredKeyLlmProviderKeys, '[]'),
    (kCredKeyImageGenerationProviderKeys, '{"i1":42}'),
    (kCredKeyImageGenerationProviderHints, '{"":"hint"}'),
  ]) {
    test('无 Hive 预览拒绝无效的 $field，不访问安全存储', () async {
      final storage = _MemoryStorage();
      final backup = BackupService(
        secureStore: SecureCredentialStore(storage: storage),
      );
      final node = await encryptCredentials({field: invalid}, _passphrase);
      await expectLater(
        BackupCredentialTransfer.decodeAndValidate(node, _passphrase),
        throwsFormatException,
      );
      await expectLater(
        backup.validateRestoreCredentials(
          _preview(node),
          passphrase: '  $_passphrase  ',
        ),
        throwsFormatException,
      );
      expect(storage.reads, 0);
      expect(storage.writes, isEmpty);
    });
  }

  test('旧版凭据预览只校验结构，尚不读取本机厂商来判断归属', () async {
    final payload = {
      kCredKeyLlmApiKey: 'legacy-api-key',
      kCredKeyLlmApiKeyHint: 'legacy.example.com|model',
    };
    final node = await encryptCredentials(payload, _passphrase);
    expect(
      await BackupCredentialTransfer.decodeAndValidate(node, _passphrase),
      payload,
    );
    await BackupService().validateRestoreCredentials(
      _preview(node),
      passphrase: _passphrase,
    );
  });

  group('真实备份协调流程', () {
    setUp(() async {
      await setUpHiveForTesting();
      await unlockParentForTesting();
    });
    tearDown(() async {
      lockParentForTesting();
      await tearDownHiveForTesting();
    });

    test('导出读取失败保留旧入口的异常类型与原始原因', () async {
      final cause = StateError('injected storage read failure');
      final storage = _MemoryStorage()..readError = cause;
      final backup = BackupService(
        secureStore: SecureCredentialStore(storage: storage),
      );
      await expectLater(
        backup.exportToJson(passphrase: _passphrase),
        throwsA(
          isA<BackupCredentialExportException>().having(
            (e) => e.cause,
            'cause',
            same(cause),
          ),
        ),
      );
      final reads = storage.reads;
      final json = await backup.exportToJson();
      expect(BackupService.jsonHasCredentials(json), isFalse);
      expect(storage.reads, reads);
      expect(storage.writes, isEmpty);
    });

    test('独立存储与 Hive 重开后，多厂商、语音凭据完整迁移且不泄露明文', () async {
      await _seedProviders();
      final source = _MemoryStorage()
        ..values.addAll({
          ..._incomingValues,
          'webdav_keep_password': 'source-webdav-secret',
        });
      final target = _MemoryStorage()
        ..values['webdav_keep_password'] = 'target-webdav-secret';
      final exporter = BackupService(
        secureStore: SecureCredentialStore(storage: source),
      );
      final importer = BackupService(
        secureStore: SecureCredentialStore(storage: target),
      );
      final json = await exporter.exportToJson(passphrase: '  $_passphrase  ');
      expect(BackupService.jsonHasCredentials(json), isTrue);
      for (final secret in source.values.values) {
        expect(json, isNot(contains(secret)));
      }

      await HiveBoxes.close();
      await HiveBoxes.init();
      await HiveBoxes.settings.clear();
      await unlockParentForTesting();
      await _seedProviders(activeLlm: 'p2', activeImage: 'i2');
      await importer.restoreFromJson(json, passphrase: _passphrase);

      expect(target.values, {
        ..._incomingValues,
        'webdav_keep_password': 'target-webdav-secret',
      });
      expect(source.writes, isEmpty);
      expect(HiveBoxes.settings.get('llm_active_provider_id'), 'p1');
      expect(
        HiveBoxes.settings.get(
          ImageGenerationProviderConfig.activeProviderSettingsKey,
        ),
        'i1',
      );
    });

    for (final failUndo in [false, true]) {
      test('跨类别凭据先写后失败，逆序补偿且可重试（补偿失败=$failUndo）', () async {
        await _seedProviders();
        final source = _MemoryStorage()..values.addAll(_incomingValues);
        final data = jsonDecode(
          await BackupService(
            secureStore: SecureCredentialStore(storage: source),
          ).exportToJson(passphrase: _passphrase),
        ) as Map<String, dynamic>;
        (data['settings'] as Map)['theme_mode'] = 'dark';
        final json = jsonEncode(data);
        const original = {
          'image_generation_api_key_i1': 'old-image-one',
          'tencent_asr_secret_id': 'old-tencent-id',
          'tencent_asr_secret_key': 'old-tencent-secret',
          'tencent_asr_app_id': 'old-tencent-app',
          'worker_tts_api_key': 'old-worker',
          'mimo_tts_api_key': 'old-mimo',
          'llm_api_key_p1': 'old-llm-one',
          'webdav_keep_password': 'untouched-webdav',
        };
        final storage = _MemoryStorage()..values.addAll(original);
        final backup = BackupService(
          secureStore: SecureCredentialStore(storage: storage),
        );
        final writeError = StateError('write failed after mutation');
        final undoError = StateError('undo failed before mutation');
        storage.afterWrite = (key, value) {
          if (key == 'llm_api_key_p2') {
            storage.afterWrite = null;
            throw writeError;
          }
        };
        storage.beforeDelete = (key) {
          if (failUndo && key == 'llm_api_key_p2') throw undoError;
        };
        final settingsBefore = HiveBoxes.settings.toMap();
        final metaBefore = HiveBoxes.meta.toMap();

        await expectLater(
          backup.restoreFromJson(json, passphrase: _passphrase),
          throwsA(
            failUndo
                ? isA<BackupRestoreException>()
                      .having((e) => e.cause, 'cause', same(writeError))
                      .having((e) => e.rollbackFailed, 'rollbackFailed', true)
                      .having(
                        (e) => e.rollbackError,
                        'rollbackError',
                        contains(same(undoError)),
                      )
                : same(writeError),
          ),
        );
        expect(storage.values, {
          ...original,
          if (failUndo) 'llm_api_key_p2': _incomingValues['llm_api_key_p2'],
        });
        expect(HiveBoxes.settings.toMap(), settingsBefore);
        expect(HiveBoxes.meta.toMap(), metaBefore);
        // 一个 Tencent 凭据由三键组成；整体按相反顺序补偿，内部仍完整写回。
        expect(storage.writes, [
          for (final entry in _incomingValues.entries) (entry.key, entry.value),
          ('llm_api_key_p2', null),
          ('llm_api_key_p1', 'old-llm-one'),
          ('fish_tts_api_key', null),
          ('mimo_tts_api_key', 'old-mimo'),
          ('worker_tts_api_key', 'old-worker'),
          ('tencent_asr_secret_id', 'old-tencent-id'),
          ('tencent_asr_secret_key', 'old-tencent-secret'),
          ('tencent_asr_app_id', 'old-tencent-app'),
          ('image_generation_api_key_i2', null),
          ('image_generation_api_key_i1', 'old-image-one'),
        ]);

        storage.beforeDelete = null;
        await backup.restoreFromJson(json, passphrase: _passphrase);
        expect(storage.values, {
          ..._incomingValues,
          'webdav_keep_password': 'untouched-webdav',
        });
        expect(HiveBoxes.settings.get('theme_mode'), 'dark');
      });
    }
  });
}
