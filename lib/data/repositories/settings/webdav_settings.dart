import 'package:poemath/core/services/credential_configuration_access.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/webdav_config.dart';
import 'package:poemath/data/repositories/settings/credential_configuration_transaction.dart';

/// WebDAV 配置与旧凭据迁移；Hive 元数据和安全存储共同提交或补偿。
class WebDavSettings {
  WebDavSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;

  static const String _keyWebDavConfigs = 'webdav_configs';

  /// 所有 WebDAV 同步配置（不含凭据，仅用于列表展示）。
  List<WebDavConfig> get webDavConfigs => webDavConfigsDetailed.configs;

  /// 所有 WebDAV 同步配置 + 因不合法被忽略的条数（供列表页提示）。
  ///
  /// `skipped` 只统计逐条非法的条目；整串 JSON 损坏时记 0（按「无配置」
  /// 处理，那是存储项损坏而非「有 N 条不合法」）。凭据为空**不**算非法，
  /// 详见 `WebDavConfig.tryCreate`。
  ({List<WebDavConfig> configs, int skipped}) get webDavConfigsDetailed {
    final json = HiveBoxes.settings.get(_keyWebDavConfigs) as String?;
    final result = WebDavConfig.decodeListDetailed(json);
    return (configs: result.configs, skipped: result.skipped);
  }

  /// 配置列表的**可变副本**，供 `saveWebDavConfig` / `deleteWebDavConfig`
  /// 就地增删改。
  ///
  /// 不能直接改 [webDavConfigs] 的返回值：那来自 `decodeListDetailed` 内部的
  /// 累加列表，且 `const WebDavConfigDecodeResult([], 0)` 在「无配置」时返回的
  /// 是**编译期常量空列表**，对它 `add` 会抛
  /// `Unsupported operation: Cannot add to an unmodifiable list`。
  /// 也就是说，「保存第一条配置」这条路径此前必然崩溃。
  List<WebDavConfig> _mutableConfigs() => List<WebDavConfig>.of(webDavConfigs);

  /// 一次性迁移：把 Hive 中仍带明文凭据的配置搬进安全存储并置空。
  ///
  /// 启动时对所有配置跑一遍（`saveWebDavConfig` 只覆盖此后写入的配置，
  /// 历史版本留下的明文凭据需要这里兜底）。
  ///
  /// **顺序必须是「先写安全存储成功，再清 Hive」**：任一条写失败就保留该条
  /// 原值（明文留在 Hive 里仍可被读取，比直接丢失凭据安全），并只记日志、
  /// 不中断整批迁移。每条独立提交，空凭据配置无需写入。
  Future<void> migratePlaintextWebDavCredentials() =>
      CredentialConfigurationAccess.exclusive(
        _migratePlaintextWebDavCredentials,
      );

  Future<void> _migratePlaintextWebDavCredentials() async {
    final raw = HiveBoxes.settings.get(_keyWebDavConfigs) as String?;
    final result = WebDavConfig.decodeListDetailed(raw);
    if (result.configs.isEmpty) return;

    for (final config in result.configs) {
      if (config.username.isEmpty && config.password.isEmpty) {
        continue;
      }
      try {
        await _migrateWebDavConfig(config);
      } on Object {
        AppLogger.e('WebDAV 凭据迁移失败，保留 Hive 原值', tag: 'Startup');
      }
    }
  }

  Future<void> _migrateWebDavConfig(WebDavConfig config) =>
      CredentialConfigurationTransaction.run(
        kind: 'webdav',
        id: config.id,
        requireParent: false,
        settingsKeys: [_keyWebDavConfigs],
        work: (undo, authorize) async {
          await _changeWebDavCredentials(
            config.id,
            (username: config.username, password: config.password),
            undo,
            authorize,
          );
          await _saveConfigsToHive(
            webDavConfigs.map((c) {
              if (c.id != config.id) return c;
              return WebDavConfig(
                id: c.id,
                name: c.name,
                url: c.url,
                username: '',
                password: '',
                remotePath: c.remotePath,
              );
            }).toList(),
          );
        },
      );

  /// 加载完整的 WebDAV 配置（含凭据）。
  ///
  /// 若安全存储中无凭据，尝试从 Hive 迁移旧明文凭据。
  Future<WebDavConfig> loadWebDavConfigWithCredentials(WebDavConfig config) =>
      CredentialConfigurationAccess.exclusive(
        () => _loadWebDavConfigWithCredentials(config),
      );

  Future<WebDavConfig> _loadWebDavConfigWithCredentials(
    WebDavConfig requested,
  ) async {
    CredentialConfigurationTransaction.assertReadable('webdav', requested.id);
    final config = webDavConfigs.where((c) => c.id == requested.id).firstOrNull;
    if (config == null) throw const FormatException('网盘配置已删除，请重新选择');
    // 先尝试从安全存储读取
    final creds = await _credentialStore.readWebDavCredentials(config.id);
    if (creds != null) {
      return WebDavConfig(
        id: config.id,
        name: config.name,
        url: config.url,
        username: creds.username,
        password: creds.password,
        remotePath: config.remotePath,
      );
    }

    // 安全存储无数据，检查 Hive 中是否有旧明文凭据（迁移）
    if (config.username.isNotEmpty && config.password.isNotEmpty) {
      await _migrateWebDavConfig(config);
      return config; // 原始 config 已含凭据
    }

    return config;
  }

  /// 保存（新增或更新）一条 WebDAV 配置。
  ///
  /// 凭据存入安全存储，非敏感信息存入 Hive。
  Future<void> saveWebDavConfig(WebDavConfig config) async {
    ParentAccessService.instance.assertAllowed();
    await CredentialConfigurationTransaction.run(
      kind: 'webdav',
      id: config.id,
      settingsKeys: [_keyWebDavConfigs],
      work: (undo, authorize) async {
        // 凭据 → 安全存储
        await _changeWebDavCredentials(
          config.id,
          (username: config.username, password: config.password),
          undo,
          authorize,
        );

        // 非敏感信息 → Hive（凭据字段**刻意**置空）。
        //
        // 凭据不落盘是本模块的设计不变量：Hive 中的配置形状永远不含凭据，读取
        // 时由 loadWebDavConfigWithCredentials 从安全存储重新注入。不要「优化」
        // 成把 config 原样写入（例如复用同一个对象、或补上 username/password），
        // 那会让明文密码永久留在未加密的 settings box 里。
        final stripped = WebDavConfig(
          id: config.id,
          name: config.name,
          url: config.url,
          username: '',
          password: '',
          remotePath: config.remotePath,
        );
        final list = _mutableConfigs();
        final index = list.indexWhere((c) => c.id == config.id);
        if (index >= 0) {
          list[index] = stripped;
        } else {
          list.add(stripped);
        }
        await _saveConfigsToHive(list);
      },
    );
  }

  /// 删除一条 WebDAV 配置。
  Future<void> deleteWebDavConfig(String id) async {
    ParentAccessService.instance.assertAllowed();
    await CredentialConfigurationTransaction.run(
      kind: 'webdav',
      id: id,
      settingsKeys: [_keyWebDavConfigs],
      work: (undo, authorize) async {
        await _changeWebDavCredentials(id, null, undo, authorize);
        final list = _mutableConfigs()..removeWhere((c) => c.id == id);
        await _saveConfigsToHive(list);
      },
    );
  }

  Future<void> _saveConfigsToHive(List<WebDavConfig> configs) async {
    await HiveBoxes.settings.put(
      _keyWebDavConfigs,
      WebDavConfig.encodeList(configs),
    );
  }

  Future<void> _changeWebDavCredentials(
    String id,
    ({String username, String password})? credentials,
    List<Future<void> Function()> undo,
    void Function() authorize,
  ) async {
    final previous = await _credentialStore.readWebDavCredentials(id);
    authorize();
    Future<void> write(({String username, String password})? value) =>
        value == null
        ? _credentialStore.deleteWebDavCredentials(id)
        : _credentialStore.saveWebDavCredentials(
            configId: id,
            username: value.username,
            password: value.password,
          );
    undo.add(() => write(previous));
    await write(credentials);
    authorize();
  }
}
