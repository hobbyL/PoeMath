import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

final class _MemoryCredentialStore extends SecureCredentialStore {
  String? token;
  bool failSave = false;

  @override
  Future<String?> readPaddleOcrToken() async => token;

  @override
  Future<void> savePaddleOcrToken(String value) async {
    if (failSave) throw StateError('secure storage unavailable');
    token = value;
  }

  @override
  Future<void> deletePaddleOcrToken() async => token = null;
}

void main() {
  late _MemoryCredentialStore secureStore;
  late SettingsRepository repository;

  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    secureStore = _MemoryCredentialStore();
    repository = SettingsRepository(credentialStore: secureStore);
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  test('默认关闭，必须保存 Token 并由家长明确启用', () async {
    var snapshot = await repository.loadPaddleOcrSettings();
    expect(snapshot.hasToken, isFalse);
    expect(snapshot.model, PaddleOcrModel.vl18);
    expect(snapshot.enabled, isFalse);
    expect(repository.paddleOcrEnabledPreference, isFalse);
    await expectLater(
      repository.setPaddleOcrEnabled(true),
      throwsA(isA<StateError>()),
    );

    await repository.savePaddleOcrToken('  family-token  ');
    expect(secureStore.token, 'family-token');
    snapshot = await repository.loadPaddleOcrSettings();
    expect(snapshot.hasToken, isTrue);
    expect(snapshot.enabled, isFalse);
    expect(HiveBoxes.settings.values, isNot(contains('family-token')));

    await repository.setPaddleOcrEnabled(true);
    snapshot = await repository.loadPaddleOcrSettings();
    expect(snapshot.enabled, isTrue);
    expect(repository.paddleOcrEnabledPreference, isTrue);
  });

  test('无模型的老配置和未知模型均回退到 1.8，保留原凭据和启用状态', () async {
    secureStore.token = 'legacy-token';
    await repository.setPaddleOcrEnabled(true);
    for (final id in [null, 'unsupported-model', 42]) {
      if (id != null) await HiveBoxes.settings.put('paddle_ocr_model', id);
      final snapshot = await repository.loadPaddleOcrSettings();
      expect(snapshot.model, PaddleOcrModel.vl18);
      expect(snapshot.enabled, isTrue);
      expect(snapshot.token, 'legacy-token');
    }
  });

  test('只改模型保留密钥和启用状态，删除配置后恢复默认模型', () async {
    await repository.savePaddleOcrToken('first-token');
    await repository.setPaddleOcrEnabled(true);
    secureStore.failSave = true;
    await repository.savePaddleOcrToken(
      'first-token',
      model: PaddleOcrModel.ppOcrV5,
    );
    final reloaded = SettingsRepository(credentialStore: secureStore);
    final snapshot = await reloaded.loadPaddleOcrSettings();
    expect(snapshot.model, PaddleOcrModel.ppOcrV5);
    expect(snapshot.enabled, isTrue);
    expect(snapshot.token, 'first-token');

    await reloaded.deletePaddleOcrToken();
    expect((await reloaded.loadPaddleOcrSettings()).model, PaddleOcrModel.vl18);
    expect(HiveBoxes.settings.containsKey('paddle_ocr_model'), isFalse);
  });

  test('更换或删除 Token 会重新请求同意并关闭识别', () async {
    await repository.savePaddleOcrToken('first-token');
    await repository.setPaddleOcrEnabled(true);

    await repository.savePaddleOcrToken('second-token');
    expect(repository.paddleOcrEnabledPreference, isFalse);
    expect((await repository.loadPaddleOcrSettings()).enabled, isFalse);

    await repository.setPaddleOcrEnabled(true);
    await repository.deletePaddleOcrToken();
    final snapshot = await repository.loadPaddleOcrSettings();
    expect(snapshot.hasToken, isFalse);
    expect(snapshot.enabled, isFalse);
    expect(repository.paddleOcrEnabledPreference, isFalse);
  });

  test('更换凭据保存失败时也先关闭既有云端授权', () async {
    await repository.savePaddleOcrToken(
      'first-token',
      model: PaddleOcrModel.vl15,
    );
    await repository.setPaddleOcrEnabled(true);
    secureStore.failSave = true;

    await expectLater(
      repository.savePaddleOcrToken('second-token', model: PaddleOcrModel.vl16),
      throwsStateError,
    );
    expect(secureStore.token, 'first-token');
    expect(
      (await repository.loadPaddleOcrSettings()).model,
      PaddleOcrModel.vl15,
    );
    expect(repository.paddleOcrEnabledPreference, isFalse);
  });

  test('Token、OCR 模型和本机同意标记不进入普通设置备份', () async {
    await repository.savePaddleOcrToken(
      'private-token',
      model: PaddleOcrModel.vl16,
    );
    await repository.setPaddleOcrEnabled(true);
    final backup = await BackupService().exportToJson();

    expect(backup, isNot(contains('private-token')));
    expect(backup, isNot(contains('paddle_ocr_token')));
    expect(backup, isNot(contains('paddle_ocr_model')));
    expect(backup, isNot(contains('paddle_ocr_consent_version')));
  });

  test('家长保护锁定时禁止改动 Token 与启用状态', () async {
    lockParentForTesting();

    await expectLater(
      repository.savePaddleOcrToken('private-token'),
      throwsA(isA<ParentAccessDenied>()),
    );
    await expectLater(
      repository.setPaddleOcrEnabled(true),
      throwsA(isA<ParentAccessDenied>()),
    );
    expect(secureStore.token, isNull);
    expect(repository.paddleOcrEnabledPreference, isFalse);
  });
}
