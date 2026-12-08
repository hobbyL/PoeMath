import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:poemath/core/services/credential_configuration_access.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/tts/fish_tts_catalog.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/mimo_tts_catalog.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/worker_tts_client.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings/credential_configuration_transaction.dart';

/// 云端朗读后端、音色和凭据验证；配置键保持设备与档案的原有作用域。
class CloudTtsSettings {
  CloudTtsSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;

  static const String _keyTtsCloudEnabled = 'tts_cloud_enabled';
  static const String _keyTtsCloudBaseUrl = 'tts_cloud_base_url';
  static const String _keyTtsCloudVoice = 'tts_cloud_voice';
  static const String _keyTtsCloudStyle = 'tts_cloud_style';
  static const String _keyTtsBackend = 'tts_backend';
  static const String _keyFishTtsBaseUrl = 'fish_tts_base_url';
  static const String _keyFishTtsModel = 'fish_tts_model';
  static const String _keyFishTtsChineseVoice = 'fish_tts_chinese_voice';
  static const String _keyFishTtsEnglishVoice = 'fish_tts_english_voice_v1';
  static const String _keyFishTtsVerifiedFingerprint =
      'fish_tts_verified_fingerprint';
  static const String _keyMimoTtsBaseUrl = 'mimo_tts_base_url';
  static const String _keyMimoTtsModel = 'mimo_tts_model';
  static const String _keyMimoTtsChineseVoice = 'mimo_tts_chinese_voice';
  static const String _keyMimoTtsEnglishVoice = 'mimo_tts_english_voice_v1';
  static const String _keyWorkerTtsVerifiedFingerprint =
      'worker_tts_verified_fingerprint';
  static const String _keyMimoTtsVerifiedFingerprint =
      'mimo_tts_verified_fingerprint';

  // ============ 自建 Worker 云端朗读（可选） ============

  /// 云端朗读开关，默认关闭；开启需自建服务已验证。
  bool get ttsCloudEnabled =>
      HiveBoxes.settings.get(_keyTtsCloudEnabled, defaultValue: false) as bool;

  Future<void> setTtsCloudEnabled(bool enabled) async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(_keyTtsCloudEnabled, enabled);
  }

  /// 活动云 TTS 后端。旧安装缺失时继续使用 Worker。
  TtsBackend get ttsBackend =>
      switch (HiveBoxes.settings.get(_keyTtsBackend, defaultValue: 'worker')) {
        'mimo' => TtsBackend.mimo,
        'fish' => TtsBackend.fish,
        'none' => TtsBackend.none,
        _ => TtsBackend.worker,
      };

  Future<void> setTtsBackend(TtsBackend backend) async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    authorize();
    if (backend == TtsBackend.mimo && !await isMimoTtsVerified()) {
      throw StateError('请先保存并验证 MiMo 服务');
    }
    if (backend == TtsBackend.fish && !await isFishTtsVerified()) {
      throw StateError('请先保存并验证 Fish Audio 服务');
    }
    authorize();
    await HiveBoxes.settings.put(_keyTtsBackend, backend.name);
  }

  /// 云端朗读服务地址（Hive 非敏感存储），默认自建 Worker 地址。
  String get ttsCloudBaseUrl => HiveBoxes.settings.get(
    _keyTtsCloudBaseUrl,
    defaultValue: kDefaultWorkerBaseUrl,
  ) as String;

  Future<void> setTtsCloudBaseUrl(String baseUrl) async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(_keyTtsCloudBaseUrl, baseUrl);
  }

  /// 云端朗读音色（Worker shortName），默认晓晓。
  String get ttsCloudVoice => HiveBoxes.settings.get(
    _keyTtsCloudVoice,
    defaultValue: kDefaultWorkerVoice,
  ) as String;

  Future<void> setTtsCloudVoice(String voice) async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(_keyTtsCloudVoice, voice);
  }

  /// 云端朗读风格，默认诗词范读。
  String get ttsCloudStyle =>
      HiveBoxes.settings.get(_keyTtsCloudStyle, defaultValue: 'poetry-reading')
          as String;

  Future<void> setTtsCloudStyle(String style) async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(_keyTtsCloudStyle, style);
  }

  String get fishTtsBaseUrl => HiveBoxes.settings.get(
    _keyFishTtsBaseUrl,
    defaultValue: FishTtsClient.defaultBaseUrl,
  ) as String;

  String get fishTtsModel => HiveBoxes.settings.get(
    _keyFishTtsModel,
    defaultValue: kDefaultFishTtsModel,
  ) as String;

  String get fishTtsChineseVoice =>
      HiveBoxes.settings.get(_keyFishTtsChineseVoice, defaultValue: '')
          as String;

  String get fishTtsEnglishVoice => HiveBoxes.settings.get(
    ProfileScope.key(_keyFishTtsEnglishVoice),
    defaultValue: '',
  ) as String;

  String? get fishTtsChineseVoiceName =>
      _fishVoiceName(_keyFishTtsChineseVoice, fishTtsChineseVoice);

  String? get fishTtsEnglishVoiceName => _fishVoiceName(
    ProfileScope.key(_keyFishTtsEnglishVoice),
    fishTtsEnglishVoice,
  );

  String? _fishVoiceName(String key, String id) {
    final value = HiveBoxes.settings.get('${key}_details');
    return value is Map && value['id'] == id && value['name'] is String
        ? value['name'] as String
        : null;
  }

  Future<void> setFishTtsVoice(
    String referenceId, {
    bool english = false,
    String? name,
  }) async {
    ParentAccessService.instance.assertAllowed();
    final key = english
        ? ProfileScope.key(_keyFishTtsEnglishVoice)
        : _keyFishTtsChineseVoice;
    await HiveBoxes.settings.putAll({
      key: referenceId.trim(),
      '${key}_details': {'id': referenceId.trim(), 'name': name?.trim()},
    });
  }

  Future<FishTtsConfig?> readFishTtsConfig() =>
      CredentialConfigurationAccess.exclusive(() async {
        CredentialConfigurationTransaction.assertReadable(
          'fish_tts',
          'default',
        );
        final key = await _credentialStore.readFishTtsApiKey();
        if (key == null || key.isEmpty) return null;
        return FishTtsConfig(
          base: FishTtsClient.normalizeBaseUrl(fishTtsBaseUrl),
          apiKey: key,
          model: fishTtsModel,
        );
      });

  Future<void> _changeFishTtsKey(
    String? key,
    List<Future<void> Function()> undo,
    void Function() authorize,
  ) async {
    final previous = await _credentialStore.readFishTtsApiKey();
    authorize();
    undo.add(
      () => previous == null
          ? _credentialStore.deleteFishTtsApiKey()
          : _credentialStore.saveFishTtsApiKey(previous),
    );
    if (key == null) {
      await _credentialStore.deleteFishTtsApiKey();
    } else {
      await _credentialStore.saveFishTtsApiKey(key);
    }
    authorize();
  }

  Future<void> saveFishTtsConfig({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    final base = FishTtsClient.normalizeBaseUrl(baseUrl);
    final key = apiKey.trim();
    if (key.isEmpty) throw const FormatException('API Key 不能为空');
    if (!isFishTtsModelId(model)) {
      throw const FormatException('请选择有效的语音模型');
    }
    await CredentialConfigurationTransaction.run(
      kind: 'fish_tts',
      id: 'default',
      settingsKeys: [
        _keyFishTtsBaseUrl,
        _keyFishTtsModel,
        _keyFishTtsVerifiedFingerprint,
      ],
      work: (undo, authorize) async {
        await _changeFishTtsKey(key, undo, authorize);
        await HiveBoxes.settings.put(_keyFishTtsBaseUrl, base.toString());
        authorize();
        await HiveBoxes.settings.put(_keyFishTtsModel, model);
        authorize();
        await HiveBoxes.settings.delete(_keyFishTtsVerifiedFingerprint);
      },
    );
  }

  Future<bool> isFishTtsVerified() =>
      CredentialConfigurationAccess.exclusive(() async {
        final config = await readFishTtsConfig();
        return config != null &&
            isFishTtsModelId(config.model) &&
            HiveBoxes.settings.get(_keyFishTtsVerifiedFingerprint) ==
                _fishTtsConfigFingerprint(config);
      });

  Future<void> markFishTtsVerified({required FishTtsConfig expectedConfig}) =>
      CredentialConfigurationTransaction.run(
        kind: 'fish_tts',
        id: 'default',
        replacesCredentials: false,
        settingsKeys: [_keyFishTtsVerifiedFingerprint],
        work: (_, authorize) async {
          final key = await _credentialStore.readFishTtsApiKey();
          final config = key == null
              ? null
              : FishTtsConfig(
                  base: FishTtsClient.normalizeBaseUrl(fishTtsBaseUrl),
                  apiKey: key,
                  model: fishTtsModel,
                );
          authorize();
          if (config == null ||
              _fishTtsConfigFingerprint(config) !=
                  _fishTtsConfigFingerprint(expectedConfig)) {
            throw const FormatException('Fish Audio 配置已改变，请重新验证');
          }
          await HiveBoxes.settings.put(
            _keyFishTtsVerifiedFingerprint,
            _fishTtsConfigFingerprint(config),
          );
        },
      );

  Future<void> deleteFishTtsConfig() => CredentialConfigurationTransaction.run(
    kind: 'fish_tts',
    id: 'default',
    settingsKeys: [
      _keyFishTtsBaseUrl,
      _keyFishTtsModel,
      _keyFishTtsVerifiedFingerprint,
      _keyTtsBackend,
      _keyTtsCloudEnabled,
    ],
    work: (undo, authorize) async {
      await _changeFishTtsKey(null, undo, authorize);
      for (final key in [
        _keyFishTtsBaseUrl,
        _keyFishTtsModel,
        _keyFishTtsVerifiedFingerprint,
      ]) {
        authorize();
        await HiveBoxes.settings.delete(key);
      }
      if (ttsBackend == TtsBackend.fish) {
        authorize();
        await HiveBoxes.settings.put(_keyTtsBackend, 'none');
        authorize();
        await HiveBoxes.settings.put(_keyTtsCloudEnabled, false);
      }
    },
  );

  static String _fishTtsConfigFingerprint(FishTtsConfig config) => sha256
      .convert(
        utf8.encode(
          jsonEncode([config.base.toString(), config.apiKey, config.model]),
        ),
      )
      .toString();

  String get mimoTtsBaseUrl => HiveBoxes.settings.get(
    _keyMimoTtsBaseUrl,
    defaultValue: MimoTtsClient.defaultBaseUrl,
  ) as String;

  String get mimoTtsModel => HiveBoxes.settings.get(
    _keyMimoTtsModel,
    defaultValue: kDefaultMimoTtsModel,
  ) as String;

  String get mimoTtsChineseVoice => HiveBoxes.settings.get(
    _keyMimoTtsChineseVoice,
    defaultValue: kMimoChineseVoices.first.shortName,
  ) as String;

  String get mimoTtsEnglishVoice => HiveBoxes.settings.get(
    ProfileScope.key(_keyMimoTtsEnglishVoice),
    defaultValue: kMimoEnglishVoices.first.shortName,
  ) as String;

  Future<void> setMimoTtsChineseVoice(String voice) async {
    ParentAccessService.instance.assertAllowed();
    if (!kMimoChineseVoices.any((item) => item.shortName == voice)) {
      throw ArgumentError.value(voice, 'voice', '不是 MiMo 中文预置音色');
    }
    await HiveBoxes.settings.put(_keyMimoTtsChineseVoice, voice);
  }

  Future<void> setMimoTtsEnglishVoice(String voice) async {
    ParentAccessService.instance.assertAllowed();
    if (!kMimoEnglishVoices.any((item) => item.shortName == voice)) {
      throw ArgumentError.value(voice, 'voice', '不是 MiMo 英文预置音色');
    }
    await HiveBoxes.settings.put(
      ProfileScope.key(_keyMimoTtsEnglishVoice),
      voice,
    );
  }

  Future<MimoTtsConfig?> readMimoTtsConfig() =>
      CredentialConfigurationAccess.exclusive(() async {
        CredentialConfigurationTransaction.assertReadable(
          'mimo_tts',
          'default',
        );
        final apiKey = await _credentialStore.readMimoTtsApiKey();
        if (apiKey == null || apiKey.isEmpty) return null;
        final base = MimoTtsClient.normalizeBaseUrl(mimoTtsBaseUrl);
        return MimoTtsConfig(base: base, apiKey: apiKey, model: mimoTtsModel);
      });

  Future<void> _changeMimoTtsKey(
    String? key,
    List<Future<void> Function()> undo,
    void Function() authorize,
  ) async {
    final previous = await _credentialStore.readMimoTtsApiKey();
    authorize();
    undo.add(
      () => previous == null
          ? _credentialStore.deleteMimoTtsApiKey()
          : _credentialStore.saveMimoTtsApiKey(previous),
    );
    if (key == null) {
      await _credentialStore.deleteMimoTtsApiKey();
    } else {
      await _credentialStore.saveMimoTtsApiKey(key);
    }
    authorize();
  }

  Future<void> saveMimoTtsConfig({
    required String baseUrl,
    required String apiKey,
    String model = kDefaultMimoTtsModel,
  }) async {
    final normalized = MimoTtsClient.normalizeBaseUrl(baseUrl);
    final key = apiKey.trim();
    if (key.isEmpty) throw ArgumentError('API Key 不能为空');
    if (!isMimoTtsModelId(model)) {
      throw const FormatException('请选择或输入有效的 MiMo 语音模型 ID');
    }
    await CredentialConfigurationTransaction.run(
      kind: 'mimo_tts',
      id: 'default',
      settingsKeys: [
        _keyMimoTtsBaseUrl,
        _keyMimoTtsModel,
        _keyMimoTtsVerifiedFingerprint,
      ],
      work: (undo, authorize) async {
        await _changeMimoTtsKey(key, undo, authorize);
        await HiveBoxes.settings.put(_keyMimoTtsBaseUrl, normalized.toString());
        authorize();
        await HiveBoxes.settings.put(_keyMimoTtsModel, model);
        authorize();
        await HiveBoxes.settings.delete(_keyMimoTtsVerifiedFingerprint);
      },
    );
  }

  Future<bool> isMimoTtsVerified() =>
      CredentialConfigurationAccess.exclusive(() async {
        final config = await readMimoTtsConfig();
        if (config == null) return false;
        final stored =
            HiveBoxes.settings.get(_keyMimoTtsVerifiedFingerprint) as String?;
        if (stored == _mimoTtsConfigFingerprint(config)) return true;
        // Old verification only covered base/key because the model was fixed.
        // Accept it solely when no explicit model has ever been saved.
        return !HiveBoxes.settings.containsKey(_keyMimoTtsModel) &&
            config.model == kDefaultMimoTtsModel &&
            stored == _mimoTtsConfigFingerprint(config, legacy: true);
      });

  Future<void> markMimoTtsVerified({MimoTtsConfig? expectedConfig}) {
    return CredentialConfigurationTransaction.run(
      kind: 'mimo_tts',
      id: 'default',
      settingsKeys: [_keyMimoTtsVerifiedFingerprint],
      replacesCredentials: false,
      work: (_, authorize) async {
        final key = await _credentialStore.readMimoTtsApiKey();
        authorize();
        if (key == null || key.isEmpty) throw StateError('尚未保存 MiMo 服务配置');
        final config = MimoTtsConfig(
          base: MimoTtsClient.normalizeBaseUrl(mimoTtsBaseUrl),
          apiKey: key,
          model: mimoTtsModel,
        );
        final fingerprint = _mimoTtsConfigFingerprint(config);
        if (expectedConfig != null &&
            fingerprint != _mimoTtsConfigFingerprint(expectedConfig)) {
          throw const FormatException('MiMo 配置已改变，请重新验证');
        }
        await HiveBoxes.settings.put(
          _keyMimoTtsVerifiedFingerprint,
          fingerprint,
        );
      },
    );
  }

  Future<void> deleteMimoTtsConfig() => CredentialConfigurationTransaction.run(
    kind: 'mimo_tts',
    id: 'default',
    settingsKeys: [
      _keyMimoTtsVerifiedFingerprint,
      _keyMimoTtsBaseUrl,
      _keyMimoTtsModel,
      _keyMimoTtsChineseVoice,
    ],
    work: (undo, authorize) async {
      await _changeMimoTtsKey(null, undo, authorize);
      for (final key in [
        _keyMimoTtsVerifiedFingerprint,
        _keyMimoTtsBaseUrl,
        _keyMimoTtsModel,
        _keyMimoTtsChineseVoice,
      ]) {
        authorize();
        await HiveBoxes.settings.delete(key);
      }
    },
  );

  /// 读取自建服务完整配置；API Key 缺失时返回 null。
  Future<WorkerTtsConfig?> readWorkerTtsConfig() =>
      CredentialConfigurationAccess.exclusive(() async {
        CredentialConfigurationTransaction.assertReadable(
          'worker_tts',
          'default',
        );
        final apiKey = await _credentialStore.readWorkerTtsApiKey();
        if (apiKey == null || apiKey.isEmpty) return null;
        final base = WorkerTtsClient.normalizeBaseUrl(ttsCloudBaseUrl);
        return WorkerTtsConfig(base: base, apiKey: apiKey);
      });

  Future<void> _changeWorkerTtsKey(
    String? key,
    List<Future<void> Function()> undo,
    void Function() authorize,
  ) async {
    final previous = await _credentialStore.readWorkerTtsApiKey();
    authorize();
    undo.add(
      () => previous == null
          ? _credentialStore.deleteWorkerTtsApiKey()
          : _credentialStore.saveWorkerTtsApiKey(previous),
    );
    if (key == null) {
      await _credentialStore.deleteWorkerTtsApiKey();
    } else {
      await _credentialStore.saveWorkerTtsApiKey(key);
    }
    authorize();
  }

  /// 地址、密钥和验证状态一起保存；失败恢复原配置。
  Future<void> saveWorkerTtsConfig({
    required String baseUrl,
    required String apiKey,
  }) async {
    final normalized = WorkerTtsClient.normalizeBaseUrl(baseUrl);
    final key = apiKey.trim();
    if (key.isEmpty) throw ArgumentError('API Key 不能为空');
    await CredentialConfigurationTransaction.run(
      kind: 'worker_tts',
      id: 'default',
      settingsKeys: [_keyTtsCloudBaseUrl, _keyWorkerTtsVerifiedFingerprint],
      work: (undo, authorize) async {
        await _changeWorkerTtsKey(key, undo, authorize);
        await HiveBoxes.settings.put(
          _keyTtsCloudBaseUrl,
          normalized.toString(),
        );
        authorize();
        await HiveBoxes.settings.delete(_keyWorkerTtsVerifiedFingerprint);
      },
    );
  }

  Future<bool> isWorkerTtsVerified() =>
      CredentialConfigurationAccess.exclusive(() async {
        final config = await readWorkerTtsConfig();
        if (config == null) return false;
        final stored =
            HiveBoxes.settings.get(_keyWorkerTtsVerifiedFingerprint) as String?;
        return stored == _workerTtsConfigFingerprint(config);
      });

  /// 验证结果只能标记实际探测的配置，不能标记等待期间被替换的配置。
  Future<void> markWorkerTtsVerified({WorkerTtsConfig? expectedConfig}) {
    return CredentialConfigurationTransaction.run(
      kind: 'worker_tts',
      id: 'default',
      settingsKeys: [_keyWorkerTtsVerifiedFingerprint],
      replacesCredentials: false,
      work: (_, authorize) async {
        // 此处已在配置事务中，pending 标记由本次标记操作持有。
        final key = await _credentialStore.readWorkerTtsApiKey();
        authorize();
        if (key == null || key.isEmpty) throw StateError('尚未保存自建语音服务配置');
        final config = WorkerTtsConfig(
          base: WorkerTtsClient.normalizeBaseUrl(ttsCloudBaseUrl),
          apiKey: key,
        );
        final fingerprint = _workerTtsConfigFingerprint(config);
        if (expectedConfig != null &&
            fingerprint != _workerTtsConfigFingerprint(expectedConfig)) {
          throw const FormatException('服务配置已改变，请重新验证');
        }
        await HiveBoxes.settings.put(
          _keyWorkerTtsVerifiedFingerprint,
          fingerprint,
        );
      },
    );
  }

  /// 删除失败恢复原配置与云端开关。
  Future<void> deleteWorkerTtsConfig() =>
      CredentialConfigurationTransaction.run(
        kind: 'worker_tts',
        id: 'default',
        settingsKeys: [
          _keyWorkerTtsVerifiedFingerprint,
          _keyTtsCloudBaseUrl,
          _keyTtsCloudVoice,
          _keyTtsCloudStyle,
          _keyTtsCloudEnabled,
        ],
        work: (undo, authorize) async {
          await _changeWorkerTtsKey(null, undo, authorize);
          for (final key in [
            _keyWorkerTtsVerifiedFingerprint,
            _keyTtsCloudBaseUrl,
            _keyTtsCloudVoice,
            _keyTtsCloudStyle,
          ]) {
            authorize();
            await HiveBoxes.settings.delete(key);
          }
          if (ttsBackend == TtsBackend.worker) {
            authorize();
            await HiveBoxes.settings.put(_keyTtsCloudEnabled, false);
          }
        },
      );

  static String _workerTtsConfigFingerprint(WorkerTtsConfig config) {
    final canonical = jsonEncode(<String>[
      config.base.toString(),
      config.apiKey,
    ]);
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  static String _mimoTtsConfigFingerprint(
    MimoTtsConfig config, {
    bool legacy = false,
  }) {
    final canonical = jsonEncode(<String>[
      config.base.toString(),
      config.apiKey,
      if (!legacy) config.model,
    ]);
    return sha256.convert(utf8.encode(canonical)).toString();
  }
}
