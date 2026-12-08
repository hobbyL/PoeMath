import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/constants/hive_keys.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/webdav_config.dart';
import 'package:poemath/data/repositories/settings/cloud_tts_settings.dart';
import 'package:poemath/data/repositories/settings/speech_recognition_settings.dart';
import 'package:poemath/data/repositories/settings/webdav_settings.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _Credentials extends SecureCredentialStore {
  String? workerKey;
  TencentAsrCredentials? tencent;
  final llm = <String, String>{};
  final webdav = <String, ({String username, String password})>{};
  Completer<void>? workerEntered;
  Completer<void>? workerProceed;

  @override
  Future<String?> readWorkerTtsApiKey() async => workerKey;
  @override
  Future<void> saveWorkerTtsApiKey(String value) async {
    workerKey = value;
    final gate = workerProceed;
    if (gate != null) {
      workerProceed = null;
      workerEntered!.complete();
      await gate.future;
    }
  }

  @override
  Future<void> deleteWorkerTtsApiKey() async => workerKey = null;
  @override
  Future<TencentAsrCredentials?> readTencentAsrCredentials() async => tencent;
  @override
  Future<void> saveTencentAsrCredentials(TencentAsrCredentials value) async =>
      tencent = value;
  @override
  Future<String?> readLlmApiKeyFor(String id) async => llm[id];
  @override
  Future<void> saveLlmApiKeyFor(String id, String value) async =>
      llm[id] = value;
  @override
  Future<void> deleteLlmApiKeyFor(String id) async => llm.remove(id);
  @override
  Future<({String username, String password})?> readWebDavCredentials(
    String id,
  ) async => webdav[id];
  @override
  Future<void> saveWebDavCredentials({
    required String configId,
    required String username,
    required String password,
  }) async {
    webdav[configId] = (username: username, password: password);
  }

  @override
  Future<void> deleteWebDavCredentials(String id) async => webdav.remove(id);
}

WebDavConfig _dav(String server) => WebDavConfig(
  id: 'family',
  name: server,
  url: 'https://$server.example.com',
  username: 'user-$server',
  password: 'fixture-password-$server',
  remotePath: '/poemath',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Credentials credentials;
  late SettingsRepository settings;
  late CloudTtsSettings cloud;
  late SpeechRecognitionSettings speech;
  late WebDavSettings webdav;

  setUp(() async {
    credentials = _Credentials();
    // 构造不读取 Box；模块应在实际操作时使用当前存储。
    settings = SettingsRepository(credentialStore: credentials);
    cloud = CloudTtsSettings(credentials);
    speech = SpeechRecognitionSettings(credentials);
    webdav = WebDavSettings(credentials);
    await setUpHiveForTesting();
    await unlockParentForTesting();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<void> saveLlm() => settings.saveLlmProviderConfig(
    id: 'language',
    name: '语言模型',
    baseUrl: 'https://llm.example.com/v1',
    model: 'fixture-model',
    apiKey: 'fixture-llm-key',
  );

  test('兼容入口和独立模块使用同一凭据存储，验证与元数据双向可见', () async {
    await settings.saveWorkerTtsConfig(
      baseUrl: 'https://tts.example.com/',
      apiKey: 'fixture-worker-key',
    );
    final worker = (await cloud.readWorkerTtsConfig())!;
    expect(worker.base.toString(), 'https://tts.example.com');
    expect(worker.apiKey, 'fixture-worker-key');
    await cloud.markWorkerTtsVerified(expectedConfig: worker);
    expect(await settings.isWorkerTtsVerified(), isTrue);

    await settings.saveTencentAsrCredentials(
      secretId: 'fixture-id',
      secretKey: 'fixture-secret',
    );
    await speech.setSpeechRecognitionMode(SpeechRecognitionMode.tencent);
    await speech.saveTencentAsrAppId('1250000000');
    await speech.setTencentAsrPreferRealtime(true);
    final verifiedAt = DateTime(2026, 12, 8, 12);
    await speech.markTencentAsrCredentialsVerified(
      testedCredentials: (await speech.readTencentAsrCredentials())!,
      verifiedAt: verifiedAt,
    );
    final snapshot = await settings.loadSpeechRecognitionSettingsSnapshot();
    expect(snapshot.credentials!.secretId, 'fixture-id');
    expect(snapshot.credentials!.secretKey, 'fixture-secret');
    expect(snapshot.credentials!.appId, '1250000000');
    expect(snapshot.settings.mode, SpeechRecognitionMode.tencent);
    expect(snapshot.settings.isVerified, isTrue);
    expect(snapshot.settings.verifiedAt, verifiedAt);
    expect(snapshot.settings.preferRealtime, isTrue);

    await webdav.saveWebDavConfig(_dav('backup'));
    final stored = settings.webDavConfigs.single;
    expect(stored.username, isEmpty);
    expect(stored.password, isEmpty);
    final loaded = await settings.loadWebDavConfigWithCredentials(stored);
    expect(loaded.toJson(), _dav('backup').toJson());
  });

  test('已有模块在 Box 重开后读取当前配置并继续遵守持久中断标记', () async {
    await settings.saveWorkerTtsConfig(
      baseUrl: 'https://old.example.com',
      apiKey: 'fixture-old-key',
    );
    await settings.setSpeechRecognitionMode(SpeechRecognitionMode.tencent);
    await settings.saveWebDavConfig(_dav('old'));
    await HiveBoxes.meta.put(
      'credential_configuration_pending_worker_tts_default',
      true,
    );

    await HiveBoxes.settings.close();
    await HiveBoxes.meta.close();
    HiveBoxes.settings = await Hive.openBox<dynamic>(HiveKeys.settingsBox);
    HiveBoxes.meta = await Hive.openBox<dynamic>(HiveKeys.metaBox);

    await expectLater(settings.readWorkerTtsConfig(), throwsFormatException);
    await expectLater(cloud.readWorkerTtsConfig(), throwsFormatException);
    await cloud.saveWorkerTtsConfig(
      baseUrl: 'https://new.example.com',
      apiKey: 'fixture-new-key',
    );
    await speech.setSpeechRecognitionMode(SpeechRecognitionMode.wetype);
    await webdav.saveWebDavConfig(_dav('new'));

    final worker = (await settings.readWorkerTtsConfig())!;
    expect(worker.base.toString(), 'https://new.example.com');
    expect(worker.apiKey, 'fixture-new-key');
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.wetype);
    // 页面旧对象仅提供 ID；必须使用重开后保存的新地址配对新凭据。
    final loaded = await settings.loadWebDavConfigWithCredentials(_dav('old'));
    expect(loaded.toJson(), _dav('new').toJson());
    expect(
      HiveBoxes.meta.containsKey(
        'credential_configuration_pending_worker_tts_default',
      ),
      isFalse,
    );
  });

  test('朗读、WebDAV 与 LLM 共用队列，重新解锁不能批准已排队的旧写入', () async {
    await cloud.saveWorkerTtsConfig(
      baseUrl: 'https://old.example.com',
      apiKey: 'fixture-old-key',
    );
    await cloud.markWorkerTtsVerified();
    credentials.workerEntered = Completer<void>();
    final release = credentials.workerProceed = Completer<void>();
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    final savingWorker = cloud.saveWorkerTtsConfig(
      baseUrl: 'https://new.example.com',
      apiKey: 'fixture-new-key',
    );
    final workerRejected = expectLater(
      savingWorker,
      throwsA(isA<ParentAccessDenied>()),
    );
    await credentials.workerEntered!.future;
    final davRejected = expectLater(
      webdav.saveWebDavConfig(_dav('queued')),
      throwsA(isA<ParentAccessDenied>()),
    );
    final llmRejected = expectLater(
      saveLlm(),
      throwsA(isA<ParentAccessDenied>()),
    );
    await Future<void>.delayed(Duration.zero);
    expect(credentials.webdav, isEmpty);
    expect(credentials.llm, isEmpty);
    expect(settings.hasPendingLlmSave, isTrue);

    lockParentForTesting();
    await unlockParentForTesting();
    release.complete();
    await Future.wait([workerRejected, davRejected, llmRejected]);

    expect(settings.ttsCloudBaseUrl, 'https://old.example.com');
    expect(credentials.workerKey, 'fixture-old-key');
    expect(await settings.isWorkerTtsVerified(), isTrue);
    expect(credentials.webdav, isEmpty);
    expect(credentials.llm, isEmpty);
    expect(HiveBoxes.settings.containsKey('webdav_configs'), isFalse);
    expect(HiveBoxes.settings.containsKey('llm_providers'), isFalse);
    expect(settings.hasPendingLlmSave, isFalse);
    expect(
      HiveBoxes.meta.keys.where(
        (key) => '$key'.startsWith('credential_configuration_pending_'),
      ),
      isEmpty,
    );

    await settings.saveWebDavConfig(_dav('retry'));
    await saveLlm();
    expect(
      (await webdav.loadWebDavConfigWithCredentials(_dav('retry'))).toJson(),
      _dav('retry').toJson(),
    );
    expect(await settings.readLlmApiKeyFor('language'), 'fixture-llm-key');
    expect(settings.llmProviders.single.baseUrl, 'https://llm.example.com/v1');
  });
}
