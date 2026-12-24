import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/paddle_ocr_token.dart';
import 'package:poemath/data/hive/hive_boxes.dart';

/// PaddleOCR 的本机授权状态与安全存储凭据快照。
final class PaddleOcrSettingsSnapshot {
  const PaddleOcrSettingsSnapshot({
    required this.token,
    required this.enabled,
    this.model = PaddleOcrModel.defaultModel,
    this.expandedConsentConfirmed = false,
  });

  final String? token;
  final bool enabled;
  final PaddleOcrModel model;
  final bool expandedConsentConfirmed;

  bool get hasToken => token != null && token!.trim().isNotEmpty;

  @override
  String toString() =>
      'PaddleOcrSettingsSnapshot(hasToken: $hasToken, enabled: $enabled)';
}

/// PaddleOCR Token 保存在系统安全存储，同意记录为设备本机设置。
class PaddleOcrSettings {
  PaddleOcrSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;

  // 模型、开关和授权跟随本机的 OCR 凭据，不加入普通备份白名单。
  static const String _enabledKey = 'paddle_ocr_enabled';
  static const String _consentKey = 'paddle_ocr_consent_version';
  static const String _modelKey = 'paddle_ocr_model';

  /// 版本 2 扩展了整页数学试卷图片的上传用途。旧设备必须重新确认。
  static const int _consentVersion = 2;

  bool get expandedConsentConfirmed =>
      HiveBoxes.settings.get(_consentKey) == _consentVersion;

  bool get enabledPreference {
    if (HiveBoxes.settings.containsKey(_enabledKey)) {
      return HiveBoxes.settings.get(_enabledKey) == true;
    }
    // 旧版本用 consent_version == 2 同时表示“已确认且已启用”。
    return expandedConsentConfirmed;
  }

  Future<PaddleOcrSettingsSnapshot> loadSnapshot() async {
    final storedToken = await _credentialStore.readPaddleOcrToken();
    final token = storedToken == null
        ? null
        : normalizePaddleOcrToken(storedToken);
    final hasToken = token != null && token.isNotEmpty;
    return PaddleOcrSettingsSnapshot(
      token: hasToken ? token : null,
      enabled: hasToken && enabledPreference,
      model: hasToken
          ? PaddleOcrModel.fromId(HiveBoxes.settings.get(_modelKey))
          : PaddleOcrModel.defaultModel,
      expandedConsentConfirmed: expandedConsentConfirmed,
    );
  }

  Future<void> saveToken(String token, {PaddleOcrModel? model}) async {
    ParentAccessService.instance.assertAllowed();
    final normalized = normalizePaddleOcrToken(token);
    if (normalized.isEmpty) throw ArgumentError('Token 不能为空');

    final existing = await _credentialStore.readPaddleOcrToken();
    if (existing != normalized) {
      await HiveBoxes.settings.put(_enabledKey, false);
      await _credentialStore.savePaddleOcrToken(normalized);
    }
    if (model != null && HiveBoxes.settings.get(_modelKey) != model.id) {
      await HiveBoxes.settings.put(_modelKey, model.id);
    }
  }

  Future<void> setEnabled(bool enabled) async {
    ParentAccessService.instance.assertAllowed();
    if (enabled) {
      final token = await _credentialStore.readPaddleOcrToken();
      if (token == null || token.trim().isEmpty) {
        throw StateError('请先保存 PaddleOCR Token');
      }
      if (!expandedConsentConfirmed) {
        throw StateError('请先确认 PaddleOCR 的整页识别用途');
      }
    }
    await HiveBoxes.settings.put(_enabledKey, enabled);
  }

  Future<void> confirmExpandedConsent() async {
    ParentAccessService.instance.assertAllowed();
    // 写入独立开关，避免旧版 key 的兼容回退把“仅已同意”误读为“已启用”。
    await HiveBoxes.settings.put(_enabledKey, false);
    await HiveBoxes.settings.put(_consentKey, _consentVersion);
  }

  Future<void> deleteToken() async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(_enabledKey, false);
    await _credentialStore.deletePaddleOcrToken();
    await HiveBoxes.settings.delete(_modelKey);
  }
}
