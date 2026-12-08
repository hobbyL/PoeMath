import 'package:poemath/core/services/credential_configuration_access.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';

/// Hive 配置与安全存储的补偿事务；云端朗读、WebDAV 与 LLM 共用访问队列。
///
/// 每次操作读取当前 Box，恢复或重新打开存储后不保留过期句柄。
class CredentialConfigurationTransaction {
  CredentialConfigurationTransaction._();

  static String _credentialPendingKey(String kind, String id) =>
      'credential_configuration_pending_${kind}_$id';

  static void assertReadable(String kind, String id) {
    if (HiveBoxes.meta.get(_credentialPendingKey(kind, id)) == true) {
      throw const FormatException('配置保存未完成，请家长重新填写凭据并保存');
    }
  }

  /// 安全存储没有跨 Hive 事务：先落盘中断标记，再写凭据和配置。
  /// 补偿不完整时保留标记，重启后仍拒绝使用可能错配的凭据。
  static Future<void> run({
    required String kind,
    required String id,
    required List<String> settingsKeys,
    required Future<void> Function(
      List<Future<void> Function()> undo,
      void Function() authorize,
    )
    work,
    bool requireParent = true,
    bool replacesCredentials = true,
  }) {
    final authorize = requireParent
        ? ParentAccessService.instance.captureAuthorization()
        : () {};
    return CredentialConfigurationAccess.exclusive(() async {
      authorize();
      final marker = _credentialPendingKey(kind, id);
      final wasBlocked = HiveBoxes.meta.get(marker) == true;
      if (wasBlocked && !replacesCredentials) {
        assertReadable(kind, id);
      }
      final previous = {
        for (final key in settingsKeys)
          key: (
            exists: HiveBoxes.settings.containsKey(key),
            value: HiveBoxes.settings.get(key),
          ),
      };
      final undo = <Future<void> Function()>[];
      await HiveBoxes.meta.put(marker, true);
      try {
        authorize();
        await work(undo, authorize);
        authorize();
        await HiveBoxes.meta.delete(marker);
      } on Object {
        var rollbackFailed = false;
        for (final restore in undo.reversed) {
          try {
            await restore();
          } on Object {
            rollbackFailed = true;
          }
        }
        for (final entry in previous.entries) {
          try {
            final old = entry.value;
            if (old.exists) {
              if (!HiveBoxes.settings.containsKey(entry.key) ||
                  HiveBoxes.settings.get(entry.key) != old.value) {
                await HiveBoxes.settings.put(entry.key, old.value);
              }
            } else if (HiveBoxes.settings.containsKey(entry.key)) {
              await HiveBoxes.settings.delete(entry.key);
            }
          } on Object {
            rollbackFailed = true;
          }
        }
        if (!rollbackFailed && !wasBlocked) {
          try {
            await HiveBoxes.meta.delete(marker);
          } on Object {
            rollbackFailed = true;
          }
        }
        if (rollbackFailed) {
          throw const FormatException('配置保存与回滚失败，请重新填写凭据并保存');
        }
        rethrow;
      }
    });
  }
}
