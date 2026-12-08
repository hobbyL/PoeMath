import 'dart:convert';

import 'package:poemath/core/services/backup/backup_settings_policy.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

/// 恢复前只读比较普通模型、旧配置和图片生成服务地址。
///
/// 每次检查读取当前本机配置，不缓存 Box，不迁移设置。这里只提供差异摘要；
/// 完整备份校验、用户确认及实际恢复仍分别由原入口负责。
class BackupEndpointInspector {
  BackupEndpointInspector._();

  /// 返回与当前本机配置的差异；无法判断时返回 null。
  ///
  /// 备份缺少可用厂商列表时仍检查旧版 llm_base_url，防止恢复后的旧配置迁移
  /// 激活未经确认的地址。新增或变更必须经调用方确认后才能进入恢复。
  static LlmEndpointChangeSet? detectChanges(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;

    final settings = decoded['settings'];
    if (settings is! Map<String, Object?>) return null;

    // 本机侧：数据可信，坏数据退化为空列表即「无本地端点」，语义正确。
    final local = LlmProviderConfig.decodeList(
      HiveBoxes.settings.get('llm_providers') as String?,
    );
    final localById = <String, LlmProviderConfig>{
      for (final config in local) config.id: config,
    };

    final added = <String>[];
    final changed = <LlmEndpointChange>[];

    // ---- 来源一：备份的 llm_providers ----
    final rawProviders = settings['llm_providers'];
    List<LlmProviderConfig>? incoming;
    if (rawProviders is String && rawProviders.isNotEmpty) {
      // 备份侧：结构损坏返回 null（区分「坏结构」与「合法空列表」，见
      // BackupSettingsPolicy.tryParseProviderList 注释）。
      incoming = BackupSettingsPolicy.tryParseProviderList(rawProviders);
      if (incoming != null) {
        for (var index = 0; index < incoming.length; index++) {
          final config = incoming[index];
          final host = _endpointOf(config.baseUrl);
          final existing = localById[config.id];
          if (existing == null) {
            added.add(host);
            continue;
          }
          final localHost = _endpointOf(existing.baseUrl);
          if (localHost != host) {
            changed.add(
              LlmEndpointChange(
                label: config.name.trim().isEmpty
                    ? '配置 ${index + 1}'
                    : config.name.trim(),
                from: localHost,
                to: host,
              ),
            );
          }
        }
      }
    }

    // ---- 来源二：备份的 legacy llm_base_url（绕过面，见方法注释）----
    // 仅当备份未给出可解析的厂商列表时才纳入：厂商列表存在时它是权威端点
    // 来源，且 `_doMigrateLegacyLlmConfig` 不会在 providers 非空时升格
    // legacy 值，此时 legacy 字段不构成独立端点。
    final backupProvidersUsable = incoming != null && incoming.isNotEmpty;
    if (!backupProvidersUsable) {
      final legacy = settings['llm_base_url'];
      if (legacy is String && legacy.trim().isNotEmpty) {
        final localLegacy =
            (HiveBoxes.settings.get('llm_base_url') as String?) ?? '';
        final host = _endpointOf(legacy);
        // 本机 legacy 值可能是「已被升格过」= providers 非空，此时本机
        // 真正生效的是 providers，legacy 残留不作为对比基准（避免误报）。
        if (local.isEmpty) {
          if (localLegacy.trim().isEmpty) {
            added.add(host);
          } else {
            final localHost = _endpointOf(localLegacy);
            if (localHost != host) {
              changed.add(
                LlmEndpointChange(label: '默认服务地址', from: localHost, to: host),
              );
            }
          }
        } else {
          // 本机已有厂商列表 → legacy 注入会被升格为新配置，仍属端点新增。
          added.add(host);
        }
      }
    }

    List<LlmProviderConfig>? incomingImages;
    final localImages = SettingsRepository().imageGenerationProviders;
    try {
      incomingImages = SettingsRepository.imageProvidersFromSettings(settings);
      for (final config in incomingImages ?? const <LlmProviderConfig>[]) {
        final host = _endpointOf(config.baseUrl);
        final previous = localImages
            .where((provider) => provider.id == config.id)
            .firstOrNull;
        if (previous == null) {
          added.add(host);
        } else {
          final previousHost = _endpointOf(previous.baseUrl);
          if (previousHost != host) {
            changed.add(
              LlmEndpointChange(
                label: config.name.isEmpty ? '图片生成' : config.name,
                from: previousHost,
                to: host,
              ),
            );
          }
        }
      }
    } on FormatException {
      /* 非法备份配置由恢复过滤器丢弃。 */
    }

    // 没有普通供应商列表，也没有新增或变更端点 → 不弹框。
    if (incoming == null && added.isEmpty && changed.isEmpty) {
      return null;
    }

    final incomingIds = incoming?.map((c) => c.id).toSet() ?? const <String>{};
    final removed = <String>[
      for (final config in local)
        if (!incomingIds.contains(config.id)) _endpointOf(config.baseUrl),
      if (incomingImages != null)
        for (final config in localImages)
          if (!incomingImages.any((provider) => provider.id == config.id))
            _endpointOf(config.baseUrl),
    ];

    return LlmEndpointChangeSet(
      added: added,
      changed: changed,
      removed: removed,
    );
  }

  /// 端点比对键：host + 显式端口。
  ///
  /// 凭据归属标记由 BackupCredentialTransfer 保留原有 host|model 格式，
  /// 属跨版本兼容字段；端点比对必须把「同 host 换了
  /// 端口」视为变更 —— 不同端口可能是完全不同的服务，Key 一样会被发过去。
  /// 未显式写端口时不含冒号，避免 `host` 与 `host:443` 误判为不同端点。
  static String _endpointOf(String baseUrl) {
    final trimmed = baseUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return trimmed;
    }
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }
}

/// 单条 LLM 端点变更（同 id 配置的 host 变化）。
class LlmEndpointChange {
  const LlmEndpointChange({
    required this.label,
    required this.from,
    required this.to,
  });

  /// 配置显示名（name 为空时回落「配置 N」）。
  final String label;

  /// 本机 host。
  final String from;

  /// 备份 host。
  final String to;

  @override
  String toString() => 'LlmEndpointChange($label: $from → $to)';
}

/// 备份与本机的 LLM 端点差异摘要（恢复前确认框的数据源）。
///
/// 只含 host，不含完整 URL —— 降低无谓的信息暴露，也避免长串撑爆弹框。
class LlmEndpointChangeSet {
  const LlmEndpointChangeSet({
    required this.added,
    required this.changed,
    required this.removed,
  });

  /// 备份有、本机无的 host。
  final List<String> added;

  /// 同 id 但 host 变了的配置。
  final List<LlmEndpointChange> changed;

  /// 本机有、备份无的 host（信息性，不触发确认框）。
  final List<String> removed;

  /// 是否需要用户确认 —— 只有新增与变更构成外泄风险；移除不打扰用户。
  bool get isEmpty => added.isEmpty && changed.isEmpty;

  @override
  String toString() =>
      'LlmEndpointChangeSet(added: $added, changed: $changed, '
      'removed: $removed)';
}
