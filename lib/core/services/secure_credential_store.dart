// lib/core/services/secure_credential_store.dart
//
// 层级：core/services
// 职责：使用平台安全存储（iOS Keychain / Android EncryptedSharedPreferences）
//       管理敏感凭据，替代 Hive 明文存储。

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:poemath/core/services/speech/speech_recognition_models.dart';

/// WebDAV / Tencent ASR / PaddleOCR / Worker & MiMo TTS / 备份口令等敏感凭据，
/// 统一由平台安全存储（iOS Keychain / Android 加密偏好）管理，
/// 替代 Hive 明文存储。
///
/// 密钥格式：`webdav_{configId}_username` / `webdav_{configId}_password`。
class SecureCredentialStore {
  SecureCredentialStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            aOptions: AndroidOptions(encryptedSharedPreferences: true),
          );

  final FlutterSecureStorage _storage;

  // ============ WebDAV 凭据 ============

  /// 保存 WebDAV 凭据。
  Future<void> saveWebDavCredentials({
    required String configId,
    required String username,
    required String password,
  }) async {
    await _storage.write(key: _usernameKey(configId), value: username);
    await _storage.write(key: _passwordKey(configId), value: password);
  }

  /// 读取 WebDAV 凭据，返回 (username, password)。
  /// 若不存在返回 `null`。
  Future<({String username, String password})?> readWebDavCredentials(
    String configId,
  ) async {
    final username = await _storage.read(key: _usernameKey(configId));
    final password = await _storage.read(key: _passwordKey(configId));
    if (username == null || password == null) return null;
    return (username: username, password: password);
  }

  /// 删除 WebDAV 凭据。
  Future<void> deleteWebDavCredentials(String configId) async {
    await _storage.delete(key: _usernameKey(configId));
    await _storage.delete(key: _passwordKey(configId));
  }

  // ============ Tencent ASR 凭据 ============

  Future<void> saveTencentAsrCredentials(
    TencentAsrCredentials credentials,
  ) async {
    await _storage.write(key: _tencentSecretIdKey, value: credentials.secretId);
    await _storage.write(
      key: _tencentSecretKeyKey,
      value: credentials.secretKey,
    );
    if (credentials.appId.trim().isEmpty) {
      await _storage.delete(key: _tencentAppIdKey);
    } else {
      await _storage.write(key: _tencentAppIdKey, value: credentials.appId);
    }
  }

  Future<TencentAsrCredentials?> readTencentAsrCredentials() async {
    final secretId = await _storage.read(key: _tencentSecretIdKey);
    final secretKey = await _storage.read(key: _tencentSecretKeyKey);
    final appId = await _storage.read(key: _tencentAppIdKey) ?? '';
    if (secretId == null || secretKey == null) return null;
    final credentials = TencentAsrCredentials(
      secretId: secretId,
      secretKey: secretKey,
      appId: appId,
    );
    return credentials.isComplete ? credentials : null;
  }

  Future<void> deleteTencentAsrCredentials() async {
    await _storage.delete(key: _tencentSecretIdKey);
    await _storage.delete(key: _tencentSecretKeyKey);
    await _storage.delete(key: _tencentAppIdKey);
  }

  // ============ PaddleOCR 凭据 ============

  Future<void> savePaddleOcrToken(String token) =>
      _storage.write(key: _paddleOcrTokenKey, value: token);

  Future<String?> readPaddleOcrToken() =>
      _storage.read(key: _paddleOcrTokenKey);

  Future<void> deletePaddleOcrToken() =>
      _storage.delete(key: _paddleOcrTokenKey);

  // ============ 自建 Worker TTS API Key ============

  /// 保存自建 Worker 语音合成服务 API Key。
  Future<void> saveWorkerTtsApiKey(String apiKey) async {
    await _storage.write(key: _workerTtsApiKeyKey, value: apiKey);
  }

  /// 读取自建 Worker 语音合成服务 API Key，不存在返回 `null`。
  Future<String?> readWorkerTtsApiKey() async {
    return _storage.read(key: _workerTtsApiKeyKey);
  }

  /// 删除自建 Worker 语音合成服务 API Key。
  Future<void> deleteWorkerTtsApiKey() async {
    await _storage.delete(key: _workerTtsApiKeyKey);
  }

  Future<void> saveFishTtsApiKey(String apiKey) =>
      _storage.write(key: _fishTtsApiKeyKey, value: apiKey);

  Future<String?> readFishTtsApiKey() => _storage.read(key: _fishTtsApiKeyKey);

  Future<void> deleteFishTtsApiKey() => _storage.delete(key: _fishTtsApiKeyKey);

  /// 保存 MiMo TTS API Key。
  Future<void> saveMimoTtsApiKey(String apiKey) async {
    await _storage.write(key: _mimoTtsApiKeyKey, value: apiKey);
  }

  /// 读取 MiMo TTS API Key。
  Future<String?> readMimoTtsApiKey() => _storage.read(key: _mimoTtsApiKeyKey);

  /// 删除 MiMo TTS API Key。
  Future<void> deleteMimoTtsApiKey() async {
    await _storage.delete(key: _mimoTtsApiKeyKey);
  }

  // ============ LLM API Key（应用题生成） ============

  /// 保存 LLM 服务 API Key（旧单配置；只读迁移与兼容读用）。
  Future<void> saveLlmApiKey(String apiKey) async {
    await _storage.write(key: _llmApiKeyKey, value: apiKey);
  }

  /// 读取 LLM 服务 API Key，不存在返回 `null`。
  Future<String?> readLlmApiKey() {
    return _storage.read(key: _llmApiKeyKey);
  }

  /// 删除 LLM 服务 API Key。
  Future<void> deleteLlmApiKey() async {
    await _storage.delete(key: _llmApiKeyKey);
  }

  /// 保存指定 LLM 厂商配置的 API Key（键 `llm_api_key_{configId}`）。
  Future<void> saveLlmApiKeyFor(String configId, String apiKey) async {
    await _storage.write(key: _llmApiKeyKeyFor(configId), value: apiKey);
  }

  /// 读取指定 LLM 厂商配置的 API Key，不存在返回 `null`。
  Future<String?> readLlmApiKeyFor(String configId) {
    return _storage.read(key: _llmApiKeyKeyFor(configId));
  }

  /// 删除指定 LLM 厂商配置的 API Key。
  Future<void> deleteLlmApiKeyFor(String configId) async {
    await _storage.delete(key: _llmApiKeyKeyFor(configId));
  }

  Future<String?> readImageGenerationApiKey() =>
      _storage.read(key: 'image_generation_api_key');
  Future<void> saveImageGenerationApiKey(String apiKey) =>
      _storage.write(key: 'image_generation_api_key', value: apiKey);
  Future<void> deleteImageGenerationApiKey() =>
      _storage.delete(key: 'image_generation_api_key');

  static const legacyImageGenerationProviderId = 'image-legacy';

  Future<String?> readImageGenerationApiKeyFor(String id) =>
      id == legacyImageGenerationProviderId
      ? readImageGenerationApiKey()
      : _storage.read(key: 'image_generation_api_key_$id');

  Future<void> saveImageGenerationApiKeyFor(String id, String apiKey) =>
      id == legacyImageGenerationProviderId
      ? saveImageGenerationApiKey(apiKey)
      : _storage.write(key: 'image_generation_api_key_$id', value: apiKey);

  Future<void> deleteImageGenerationApiKeyFor(String id) =>
      id == legacyImageGenerationProviderId
      ? deleteImageGenerationApiKey()
      : _storage.delete(key: 'image_generation_api_key_$id');

  // ============ 备份加密口令 ============

  /// 保存备份加密口令（本地导出与 WebDAV 上传共用）。
  Future<void> saveBackupPassphrase(String passphrase) async {
    await _storage.write(key: _backupPassphraseKey, value: passphrase);
  }

  /// 读取备份加密口令，未设置返回 `null`。
  Future<String?> readBackupPassphrase() {
    return _storage.read(key: _backupPassphraseKey);
  }

  /// 删除备份加密口令（此后导出不再携带凭据）。
  Future<void> deleteBackupPassphrase() async {
    await _storage.delete(key: _backupPassphraseKey);
  }

  /// 家长验证记录：仅盐、摘要与失败次数，禁止保存 PIN 或恢复码原文。
  static const _parentIosOptions = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  );
  Future<String?> readParentProtection() =>
      _storage.read(key: 'parent_protection', iOptions: _parentIosOptions);
  Future<void> saveParentProtection(String record) => _storage.write(
    key: 'parent_protection',
    value: record,
    iOptions: _parentIosOptions,
  );
  Future<void> deleteParentProtection() =>
      _storage.delete(key: 'parent_protection', iOptions: _parentIosOptions);

  // ============ 通用原始键值 ============
  //
  // 上面每个方法都绑定一种业务语义（WebDAV / ASR / TTS / 备份口令）。
  // 需要存「与应用业务无关的密钥材料」时（如 Hive 加密密钥），不要往上面
  // 那些方法里硬塞，会污染这一层的语义 —— 用下面这组按 key 直读直写的方法。
  //
  // `iOptions` 由调用方给：iOS 上不同用途的可访问性要求不同（例如后台要用的
  // 密钥需 `first_unlock_this_device`，否则设备重启后未解锁时读不到）。

  /// 按 key 读取原始字符串。
  Future<String?> readRawSecret(String key, {IOSOptions? iOptions}) =>
      _storage.read(key: key, iOptions: iOptions);

  /// 按 key 写入原始字符串。
  Future<void> writeRawSecret(
    String key,
    String value, {
    IOSOptions? iOptions,
  }) => _storage.write(key: key, value: value, iOptions: iOptions);

  /// 按 key 删除。
  Future<void> deleteRawSecret(String key, {IOSOptions? iOptions}) =>
      _storage.delete(key: key, iOptions: iOptions);

  // ============ 内部 ============

  static String _usernameKey(String id) => 'webdav_${id}_username';
  static String _passwordKey(String id) => 'webdav_${id}_password';

  static String _llmApiKeyKeyFor(String id) => 'llm_api_key_$id';

  static const String _tencentSecretIdKey = 'tencent_asr_secret_id';
  static const String _tencentSecretKeyKey = 'tencent_asr_secret_key';
  static const String _tencentAppIdKey = 'tencent_asr_app_id';
  static const String _paddleOcrTokenKey = 'paddle_ocr_token';
  static const String _workerTtsApiKeyKey = 'worker_tts_api_key';
  static const String _mimoTtsApiKeyKey = 'mimo_tts_api_key';
  static const String _fishTtsApiKeyKey = 'fish_tts_api_key';
  static const String _llmApiKeyKey = 'llm_api_key';
  static const String _backupPassphraseKey = 'backup_passphrase';
}
