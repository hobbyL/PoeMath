import 'dart:convert';

import 'package:poemath/core/services/backup_credentials_cipher.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

/// 导出口令非空、但安全存储读取失败时抛出。
///
/// 旧实现把读取失败静默降级成「不含凭据的备份」：用户以为备份完整，
/// 换机恢复后才发现 Key 全丢了，且拿不到任何线索。这里改为显式抛错，
/// 由 UI 让用户决定「仍然导出（不含密钥）」还是「取消」。
class BackupCredentialExportException implements Exception {
  const BackupCredentialExportException(this.cause);

  /// 原始错误（安全存储 / 平台通道异常），仅供日志，不得展示给用户。
  final Object cause;

  @override
  String toString() => 'BackupCredentialExportException: $cause';
}

/// 备份凭据的导出、归属校验与迁移；只持有调用方传入的安全存储。
///
/// 构造时不读取 Hive。导出和写入由 BackupService 在既有队列内调用，
/// 家长授权、主体恢复及逆序执行全部补偿仍由主服务负责。
class BackupCredentialTransfer {
  BackupCredentialTransfer(this._secureStore);

  final SecureCredentialStore _secureStore;

  /// 解密并检查厂商映射结构；预览和恢复共用，尚不检查本机归属或写入。
  static Future<Map<String, String>> decodeAndValidate(
    Map<String, dynamic> node,
    String passphrase,
  ) async {
    final credentials = await decryptCredentials(node, passphrase);
    for (final key in const [
      kCredKeyLlmProviderKeys,
      kCredKeyImageGenerationProviderKeys,
      kCredKeyImageGenerationProviderHints,
    ]) {
      if (credentials.containsKey(key)) _decodeProviderKeys(credentials[key]!);
    }
    return credentials;
  }

  /// 读取安全存储凭据并加密。
  ///
  /// 两种「没有凭据」是合法的，返回 `null` 让调用方省略 `credentials` 节：
  /// ① 没填口令（用户本来就没打算带走密钥）；② 各项凭据都为空。
  ///
  /// 读取**失败**不是合法状态：抛 [BackupCredentialExportException]，
  /// 由 UI 决定降级导出还是取消。
  Future<Map<String, dynamic>?> exportCredentials(String? passphrase) async {
    final normalized = passphrase?.trim() ?? '';
    if (normalized.isEmpty) return null;
    try {
      final payload = <String, String>{};
      final imageSettings = SettingsRepository(credentialStore: _secureStore);
      final imageKeys = <String, String>{};
      final imageHints = <String, String>{};
      for (final config in imageSettings.imageGenerationProviders) {
        final key = await _secureStore.readImageGenerationApiKeyFor(config.id);
        if (key == null || key.isEmpty) continue;
        final hint = ImageGenerationProviderConfig.fromProvider(config)
            .credentialHint;
        imageKeys[config.id] = key;
        imageHints[config.id] = hint;
        if (config.id == imageSettings.imageGenerationActiveProviderId) {
          payload[kCredKeyImageGenerationApiKey] = key;
          payload[kCredKeyImageGenerationHint] = hint;
        }
      }
      if (imageKeys.isNotEmpty) {
        payload[kCredKeyImageGenerationProviderKeys] = jsonEncode(imageKeys);
        payload[kCredKeyImageGenerationProviderHints] = jsonEncode(imageHints);
      }
      final tencent = await _secureStore.readTencentAsrCredentials();
      if (tencent != null) {
        payload[kCredKeyTencentSecretId] = tencent.secretId;
        payload[kCredKeyTencentSecretKey] = tencent.secretKey;
        if (tencent.appId.trim().isNotEmpty) {
          payload[kCredKeyTencentAppId] = tencent.appId;
        }
      }
      final workerApiKey = await _secureStore.readWorkerTtsApiKey();
      if (workerApiKey != null && workerApiKey.isNotEmpty) {
        payload[kCredKeyWorkerTtsApiKey] = workerApiKey;
      }
      final mimoApiKey = await _secureStore.readMimoTtsApiKey();
      if (mimoApiKey != null && mimoApiKey.isNotEmpty) {
        payload[kCredKeyMimoTtsApiKey] = mimoApiKey;
      }
      final fishApiKey = await _secureStore.readFishTtsApiKey();
      if (fishApiKey != null && fishApiKey.isNotEmpty) {
        payload[kCredKeyFishTtsApiKey] = fishApiKey;
      }
      final llmApiKey = await _readActiveLlmApiKey();
      if (llmApiKey != null && llmApiKey.isNotEmpty) {
        payload[kCredKeyLlmApiKey] = llmApiKey;
        // 归属提示（host|model，非敏感）：恢复端凭它在本机 llm_providers
        // 中找回 key 的归属配置，防止导出后本机切换 active 导致 key 写
        // 进错误槽位。只进加密凭据节，明文备份任何位置不得出现。
        payload[kCredKeyLlmApiKeyHint] = _activeLlmKeyHint();
      }
      final providerKeys = <String, String>{};
      for (final config in LlmProviderConfig.decodeList(
        HiveBoxes.settings.get('llm_providers') as String?,
      )) {
        final key = await SettingsRepository(credentialStore: _secureStore)
            .readLlmApiKeyFor(config.id);
        if (key != null && key.isNotEmpty) providerKeys[config.id] = key;
      }
      if (providerKeys.isNotEmpty) {
        payload[kCredKeyLlmProviderKeys] = jsonEncode(providerKeys);
      }
      if (payload.isEmpty) return null;
      return await encryptCredentials(payload, normalized);
    } on Object catch (error, stackTrace) {
      // 不得记录 payload：只记异常本身。
      AppLogger.e(
        '导出凭据失败',
        tag: 'Backup',
        error: error,
        stackTrace: stackTrace,
      );
      throw BackupCredentialExportException(error);
    }
  }

  Future<void> _restoreImageGenerationCredentials(
    Map<String, String> credentials,
    List<Future<void> Function()> undo,
  ) async {
    final providers = SettingsRepository(credentialStore: _secureStore)
        .imageGenerationProviders;
    final rawKeys = credentials[kCredKeyImageGenerationProviderKeys];
    if (rawKeys != null) {
      final keys = _decodeProviderKeys(rawKeys);
      final rawHints = credentials[kCredKeyImageGenerationProviderHints];
      final hints = rawHints == null
          ? const <String, String>{}
          : _decodeProviderKeys(rawHints);
      for (final config in providers) {
        final key = keys[config.id];
        if (key != null &&
            key.isNotEmpty &&
            hints[config.id] ==
                ImageGenerationProviderConfig.fromProvider(config)
                    .credentialHint) {
          await _writeImageGenerationKey(config.id, key, undo);
        }
      }
      return;
    }
    final key = credentials[kCredKeyImageGenerationApiKey];
    final hint = credentials[kCredKeyImageGenerationHint];
    final matches = providers.where(
      (config) =>
          ImageGenerationProviderConfig.fromProvider(config).credentialHint ==
          hint,
    );
    if (key != null && key.isNotEmpty && matches.length == 1) {
      await _writeImageGenerationKey(matches.single.id, key, undo);
    }
  }

  Future<void> _writeImageGenerationKey(
    String id,
    String key,
    List<Future<void> Function()> undo,
  ) async {
    if (key.length > 8192) throw const FormatException('备份生图密钥过长');
    final old = await _secureStore.readImageGenerationApiKeyFor(id);
    undo.add(
      () => old == null
          ? _secureStore.deleteImageGenerationApiKeyFor(id)
          : _secureStore.saveImageGenerationApiKeyFor(id, old),
    );
    await _secureStore.saveImageGenerationApiKeyFor(id, key);
  }

  /// 把解密后的凭据写入安全存储（覆盖式）。
  Future<void> restoreCredentials(
    Map<String, String> credentials, {
    required List<Future<void> Function()> undo,
  }) async {
    await _restoreImageGenerationCredentials(credentials, undo);
    final secretId = credentials[kCredKeyTencentSecretId];
    final secretKey = credentials[kCredKeyTencentSecretKey];
    if (secretId != null && secretKey != null) {
      final old = await _secureStore.readTencentAsrCredentials();
      var appId = credentials[kCredKeyTencentAppId];
      // 旧备份未携带 APPID，只能在两项密钥都一致时沿用本机同账户的值。
      if (appId == null &&
          old != null &&
          old.secretId == secretId &&
          old.secretKey == secretKey) {
        appId = old.appId;
      }
      undo.add(
        () => old == null
            ? _secureStore.deleteTencentAsrCredentials()
            : _secureStore.saveTencentAsrCredentials(old),
      );
      await _secureStore.saveTencentAsrCredentials(
        TencentAsrCredentials(
          secretId: secretId,
          secretKey: secretKey,
          appId: appId ?? '',
        ),
      );
    }
    final apiKey = credentials[kCredKeyWorkerTtsApiKey];
    if (apiKey != null && apiKey.isNotEmpty) {
      final old = await _secureStore.readWorkerTtsApiKey();
      undo.add(
        () => old == null
            ? _secureStore.deleteWorkerTtsApiKey()
            : _secureStore.saveWorkerTtsApiKey(old),
      );
      await _secureStore.saveWorkerTtsApiKey(apiKey);
    }
    final mimoApiKey = credentials[kCredKeyMimoTtsApiKey];
    if (mimoApiKey != null && mimoApiKey.isNotEmpty) {
      final old = await _secureStore.readMimoTtsApiKey();
      undo.add(
        () => old == null
            ? _secureStore.deleteMimoTtsApiKey()
            : _secureStore.saveMimoTtsApiKey(old),
      );
      await _secureStore.saveMimoTtsApiKey(mimoApiKey);
    }
    final fishApiKey = credentials[kCredKeyFishTtsApiKey];
    if (fishApiKey != null && fishApiKey.isNotEmpty) {
      final old = await _secureStore.readFishTtsApiKey();
      undo.add(
        () => old == null
            ? _secureStore.deleteFishTtsApiKey()
            : _secureStore.saveFishTtsApiKey(old),
      );
      await _secureStore.saveFishTtsApiKey(fishApiKey);
    }
    final providerPayload = credentials[kCredKeyLlmProviderKeys];
    if (providerPayload != null) {
      final keys = _decodeProviderKeys(providerPayload);
      final ids = LlmProviderConfig.decodeList(
        HiveBoxes.settings.get('llm_providers') as String?,
      ).map((c) => c.id).toSet();
      for (final entry in keys.entries) {
        if (ids.contains(entry.key)) {
          await _writeLlmKey(entry.key, entry.value, undo);
        }
      }
      return;
    }
    // legacy 备份无 llm_api_key 字段 → null，跳过（不覆盖现有值）。
    // 配置已在主体恢复中落盘，key 必须找到恢复后配置的
    // 归属配置才能落到正确槽位（llm_api_key_{configId}）：
    // - 有 llm_api_key_hint（新备份）：按 host|model 在本机 llm_providers
    //   中匹配，key 写回**匹配配置**的槽位——防止导出后本机切换 active
    //   造成「A 的 key 写进 B 槽位」；本机无匹配配置则丢弃。
    // - 无 hint（旧备份）：维持现行为——写本机当前生效配置的键位；
    //   本机无生效配置则丢弃（兼容不倒退）。
    final llmApiKey = credentials[kCredKeyLlmApiKey];
    if (llmApiKey != null && llmApiKey.isNotEmpty) {
      final hint = credentials[kCredKeyLlmApiKeyHint];
      if (hint != null && hint.isNotEmpty) {
        final matchedId = _matchLlmProviderByHint(hint);
        if (matchedId != null) {
          await _writeLlmKey(matchedId, llmApiKey, undo);
        }
      } else {
        final activeId =
            HiveBoxes.settings.get('llm_active_provider_id') as String?;
        if (activeId != null && activeId.isNotEmpty) {
          await _writeLlmKey(activeId, llmApiKey, undo);
        }
      }
    }
  }

  Future<void> _writeLlmKey(
    String id,
    String value,
    List<Future<void> Function()> undo,
  ) async {
    final old = await _secureStore.readLlmApiKeyFor(id);
    undo.add(
      () => old == null
          ? _secureStore.deleteLlmApiKeyFor(id)
          : _secureStore.saveLlmApiKeyFor(id, old),
    );
    await _secureStore.saveLlmApiKeyFor(id, value);
  }

  static Map<String, String> _decodeProviderKeys(String raw) {
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value.entries.any((e) => e.key.isEmpty || e.value is! String)) {
      throw const FormatException('备份厂商凭据格式无效');
    }
    return value.cast<String, String>();
  }

  void validateLegacyLlmAssociation(
    Map<String, dynamic> data,
    Map<String, String> credentials, {
    required Map<String, Object> Function(Map<String, dynamic>)
    acceptedSettings,
  }) {
    if (credentials.containsKey(kCredKeyLlmProviderKeys) ||
        (credentials[kCredKeyLlmApiKey]?.isEmpty ?? true)) {
      return;
    }
    final hint = credentials[kCredKeyLlmApiKeyHint];
    if (hint == null || hint.isEmpty) return;
    final settings = data['settings'] as Map<String, dynamic>?;
    final incoming = settings == null
        ? null
        : acceptedSettings(settings)['llm_providers'];
    _matchLlmProviderByHint(
      hint,
      providers: LlmProviderConfig.decodeList(
        incoming as String? ??
            HiveBoxes.settings.get('llm_providers') as String?,
      ),
    );
  }

  /// 旧 hint 不含端口和账号信息，只接受唯一候选；不能猜测密钥归属。
  String? _matchLlmProviderByHint(
    String hint, {
    List<LlmProviderConfig>? providers,
  }) {
    final candidates =
        (providers ??
                LlmProviderConfig.decodeList(
                  HiveBoxes.settings.get('llm_providers') as String?,
                ))
            .where(
              (config) => _llmKeyHintOf(config.baseUrl, config.model) == hint,
            )
            .toList();
    if (candidates.length > 1) {
      throw const FormatException('旧备份无法确定 AI 密钥对应的配置，请跳过凭据恢复并重新填写密钥');
    }
    return candidates.firstOrNull?.id;
  }

  /// 当前生效 LLM 配置的 key 归属提示（host|model）；无生效配置返回
  /// 空串（导出端与 active key 同时判断，空串不会写入凭据节）。
  String _activeLlmKeyHint() {
    final activeId =
        HiveBoxes.settings.get('llm_active_provider_id') as String?;
    if (activeId == null || activeId.isEmpty) return '';
    final providers = LlmProviderConfig.decodeList(
      HiveBoxes.settings.get('llm_providers') as String?,
    );
    for (final config in providers) {
      if (config.id == activeId) {
        return _llmKeyHintOf(config.baseUrl, config.model);
      }
    }
    return '';
  }

  /// 配置的归属提示：host 取 baseUrl 解析出的 host（解析失败回退原串），
  /// 与 model 以「|」连接。非敏感（加密节内已含各 API key，host|model
  /// 不新增暴露面）。
  static String _llmKeyHintOf(String baseUrl, String model) =>
      '${_hostOf(baseUrl)}|$model';

  /// 从 baseUrl 解析 host；解析失败回退原串（保持 [_llmKeyHintOf] 的既有
  /// 语义逐字符不变 —— hint 是跨版本兼容字段）。
  static String _hostOf(String baseUrl) {
    final trimmed = baseUrl.trim();
    final host = Uri.tryParse(trimmed)?.host ?? '';
    return host.isEmpty ? trimmed : host;
  }

  /// 读取当前生效 LLM 配置的 API Key（llm_api_key_{activeId}）；
  /// 无生效配置返回 null。
  Future<String?> _readActiveLlmApiKey() async {
    final activeId =
        HiveBoxes.settings.get('llm_active_provider_id') as String?;
    if (activeId == null || activeId.isEmpty) return null;
    return SettingsRepository(credentialStore: _secureStore)
        .readLlmApiKeyFor(activeId);
  }
}
