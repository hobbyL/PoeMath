import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/data/hive/hive_boxes.dart';

/// PaddleOCR 的本机授权状态与安全存储凭据快照。
final class PaddleOcrSettingsSnapshot {
  const PaddleOcrSettingsSnapshot({
    required this.token,
    required this.enabled,
    this.model = PaddleOcrModel.defaultModel,
  });

  final String? token;
  final bool enabled;
  final PaddleOcrModel model;

  bool get hasToken => token != null && token!.trim().isNotEmpty;

  @override
  String toString() =>
      'PaddleOcrSettingsSnapshot(hasToken: $hasToken, enabled: $enabled)';
}

/// PaddleOCR Token 保存在系统安全存储，同意记录为设备本机设置。
class PaddleOcrSettings {
  PaddleOcrSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;

  // 模型和授权跟随本机的 OCR 凭据，不加入普通备份白名单。
  static const String _enabledKey = 'paddle_ocr_consent_version';
  static const String _modelKey = 'paddle_ocr_model';
  static const int _consentVersion = 1;

  bool get enabledPreference =>
      HiveBoxes.settings.get(_enabledKey) == _consentVersion;

  Future<PaddleOcrSettingsSnapshot> loadSnapshot() async {
    final token = await _credentialStore.readPaddleOcrToken();
    final hasToken = token != null && token.trim().isNotEmpty;
    return PaddleOcrSettingsSnapshot(
      token: hasToken ? token : null,
      enabled: hasToken && enabledPreference,
      model: hasToken
          ? PaddleOcrModel.fromId(HiveBoxes.settings.get(_modelKey))
          : PaddleOcrModel.defaultModel,
    );
  }

  Future<void> saveToken(String token, {PaddleOcrModel? model}) async {
    ParentAccessService.instance.assertAllowed();
    final normalized = token.trim();
    if (normalized.isEmpty) throw ArgumentError('Token 不能为空');

    final existing = await _credentialStore.readPaddleOcrToken();
    if (existing != normalized) {
      await HiveBoxes.settings.put(_enabledKey, 0);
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
    }
    await HiveBoxes.settings.put(_enabledKey, enabled ? _consentVersion : 0);
  }

  Future<void> deleteToken() async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.put(_enabledKey, 0);
    await _credentialStore.deletePaddleOcrToken();
    await HiveBoxes.settings.delete(_modelKey);
  }
}
