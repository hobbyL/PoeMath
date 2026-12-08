import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/data/hive/hive_boxes.dart';

/// 语音识别选择、在线服务同意记录和腾讯凭据验证。
class SpeechRecognitionSettings {
  SpeechRecognitionSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;

  // 在线后端同意记录仅保留本机，不进入普通设置备份。
  static const String speechRecognitionModeKey = 'speech_recognition_mode';
  static const String speechRecognitionConsentPrefix =
      'speech_recognition_consent_';
  static const int speechRecognitionConsentVersion = 1;
  static const String _keyTencentAsrCredentialFingerprint =
      'tencent_asr_credential_fingerprint';
  static const String _keyTencentAsrVerifiedAt = 'tencent_asr_verified_at';
  static const String _keyTencentAsrPreferRealtime =
      'tencent_asr_prefer_realtime';

  // ============ 语音识别设置 ============

  SpeechRecognitionMode get speechRecognitionMode {
    return switch (HiveBoxes.settings.get(speechRecognitionModeKey)) {
      'offline' => SpeechRecognitionMode.offline,
      'doubao' => SpeechRecognitionMode.doubao,
      'wetype' => SpeechRecognitionMode.wetype,
      'tencent' => SpeechRecognitionMode.tencent,
      null => SpeechRecognitionMode.doubao,
      _ => SpeechRecognitionMode.doubao,
    };
  }

  Future<void> setSpeechRecognitionMode(SpeechRecognitionMode mode) async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(speechRecognitionModeKey, mode.name);
  }

  bool hasSpeechRecognitionConsent(SpeechRecognitionMode mode) {
    if (mode == SpeechRecognitionMode.offline) return true;
    final value = HiveBoxes.settings.get(
      '$speechRecognitionConsentPrefix${mode.name}',
    );
    return value is int && value == speechRecognitionConsentVersion;
  }

  Future<void> approveSpeechRecognition(SpeechRecognitionMode mode) async {
    ParentAccessService.instance.assertAllowed();
    if (mode == SpeechRecognitionMode.offline) return;
    await HiveBoxes.settings.put(
      '$speechRecognitionConsentPrefix${mode.name}',
      speechRecognitionConsentVersion,
    );
  }

  DateTime? get tencentAsrVerifiedAt {
    final value = HiveBoxes.settings.get(_keyTencentAsrVerifiedAt);
    if (value is! int) return null;
    return DateTime.fromMillisecondsSinceEpoch(value);
  }

  Future<TencentAsrCredentials?> readTencentAsrCredentials() {
    return _credentialStore.readTencentAsrCredentials();
  }

  Future<SpeechRecognitionSettingsSnapshot>
  loadSpeechRecognitionSettingsSnapshot() async {
    final credentials = await readTencentAsrCredentials();
    final settings = await _resolveSpeechRecognitionSettings(credentials);
    return SpeechRecognitionSettingsSnapshot(
      credentials: credentials,
      settings: settings,
    );
  }

  Future<SpeechRecognitionSettingsState> loadSpeechRecognitionSettings() async {
    final snapshot = await loadSpeechRecognitionSettingsSnapshot();
    return snapshot.settings;
  }

  Future<SpeechRecognitionSettingsState> _resolveSpeechRecognitionSettings(
    TencentAsrCredentials? credentials,
  ) async {
    final storedFingerprint =
        HiveBoxes.settings.get(_keyTencentAsrCredentialFingerprint) as String?;
    final verifiedAt = tencentAsrVerifiedAt;
    final isVerified =
        credentials != null &&
        storedFingerprint == _credentialFingerprint(credentials) &&
        verifiedAt != null;

    return SpeechRecognitionSettingsState(
      hasCredentials: credentials != null,
      isVerified: isVerified,
      verifiedAt: isVerified ? verifiedAt : null,
      mode: speechRecognitionMode,
      // 已配置 APPID 的旧用户保留实时优先；未配置时始终使用一句话。
      preferRealtime:
          credentials?.hasRealtimeCredentials == true &&
          HiveBoxes.settings.get(
                _keyTencentAsrPreferRealtime,
                defaultValue: true,
              ) ==
              true,
    );
  }

  Future<void> setTencentAsrPreferRealtime(bool value) async {
    ParentAccessService.instance.assertAllowed();
    final credentials = await readTencentAsrCredentials();
    await HiveBoxes.settings.put(
      _keyTencentAsrPreferRealtime,
      value && credentials?.hasRealtimeCredentials == true,
    );
  }

  Future<void> saveTencentAsrCredentials({
    required String secretId,
    required String secretKey,
  }) async {
    ParentAccessService.instance.assertAllowed();
    final normalizedId = secretId.trim();
    final normalizedKey = secretKey.trim();
    if (normalizedId.isEmpty || normalizedKey.isEmpty) {
      throw ArgumentError('SecretId 和 SecretKey 不能为空');
    }
    final existing = await readTencentAsrCredentials();
    final keysUnchanged =
        existing?.secretId == normalizedId &&
        existing?.secretKey == normalizedKey;
    final credentials = TencentAsrCredentials(
      secretId: normalizedId,
      secretKey: normalizedKey,
      appId: keysUnchanged ? existing!.appId : '',
    );
    final changed =
        existing == null ||
        _credentialFingerprint(existing) != _credentialFingerprint(credentials);
    if (changed) {
      await invalidateTencentAsrVerification();
    }
    if (!keysUnchanged) {
      await HiveBoxes.settings.put(_keyTencentAsrPreferRealtime, false);
    }
    await _credentialStore.saveTencentAsrCredentials(credentials);
  }

  Future<void> saveTencentAsrAppId(String appId) async {
    ParentAccessService.instance.assertAllowed();
    final current = await readTencentAsrCredentials();
    if (current == null) {
      throw StateError('请先保存 SecretId 和 SecretKey');
    }
    final updated = TencentAsrCredentials(
      secretId: current.secretId,
      secretKey: current.secretKey,
      appId: appId.trim(),
    );
    if (_credentialFingerprint(current) != _credentialFingerprint(updated)) {
      await invalidateTencentAsrVerification();
    }
    if (!updated.hasRealtimeCredentials) {
      await HiveBoxes.settings.put(_keyTencentAsrPreferRealtime, false);
    }
    await _credentialStore.saveTencentAsrCredentials(updated);
  }

  Future<void> markTencentAsrCredentialsVerified({
    required TencentAsrCredentials testedCredentials,
    DateTime? verifiedAt,
  }) async {
    ParentAccessService.instance.assertAllowed();
    final current = await readTencentAsrCredentials();
    if (current == null ||
        _credentialFingerprint(current) !=
            _credentialFingerprint(testedCredentials)) {
      await invalidateTencentAsrVerification();
      throw StateError('腾讯云密钥已发生变化，请重新测试');
    }

    await HiveBoxes.settings.put(
      _keyTencentAsrCredentialFingerprint,
      _credentialFingerprint(current),
    );
    await HiveBoxes.settings.put(
      _keyTencentAsrVerifiedAt,
      (verifiedAt ?? DateTime.now()).millisecondsSinceEpoch,
    );
  }

  Future<void> invalidateTencentAsrVerification() async {
    await HiveBoxes.settings.delete(_keyTencentAsrCredentialFingerprint);
    await HiveBoxes.settings.delete(_keyTencentAsrVerifiedAt);
  }

  Future<void> deleteTencentAsrCredentials() async {
    ParentAccessService.instance.assertAllowed();
    await invalidateTencentAsrVerification();
    await HiveBoxes.settings.put(_keyTencentAsrPreferRealtime, false);
    await _credentialStore.deleteTencentAsrCredentials();
  }

  static String _credentialFingerprint(TencentAsrCredentials credentials) {
    // 保留旧版本未配置 APPID 时的指纹格式，避免升级后让既有用户重新测试。
    final canonical = jsonEncode(<String>[
      credentials.secretId,
      credentials.secretKey,
      if (credentials.appId.trim().isNotEmpty) credentials.appId,
    ]);
    return sha256.convert(utf8.encode(canonical)).toString();
  }
}
