import 'package:poemath/core/services/credential_configuration_access.dart';
import 'package:poemath/core/services/llm/llm_client.dart';
import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/repositories/settings/credential_configuration_transaction.dart';

/// LLM 厂商、场景选择、凭据与迁移；手动写入版本在所有实例间共享。
class LlmSettings {
  LlmSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;
  static final Set<Object> _pendingLlmSaves = {};
  bool get hasPendingLlmSave => _pendingLlmSaves.isNotEmpty;

  /// 同一实例的旧配置迁移共用 Future；跨实例仍由配置队列串行保护。
  Future<void>? _legacyMigrationInFlight;

  // 非敏感元数据按备份白名单与地址确认策略迁移，密钥只进安全存储。
  static const String _keyLlmBaseUrl = 'llm_base_url';
  static const String _keyLlmModel = 'llm_model';
  static const String _keyLlmProviderName = 'llm_provider_name';
  static const String _keyLlmProviders = 'llm_providers';
  static const String _keyLlmActiveProviderId = 'llm_active_provider_id';

  // 跨仓储实例记录本进程内的手动配置写入，覆盖多次凭据复核之间的异步窗口。
  static final Map<String, int> _llmProviderVersions = {};

  static void _markLlmProviderWrite(String id) {
    _llmProviderVersions[id] = (_llmProviderVersions[id] ?? 0) + 1;
  }

  Future<void> _changeLlmKey(
    String id,
    String? key,
    List<Future<void> Function()> undo,
    void Function() authorize,
  ) async {
    final previous = await _credentialStore.readLlmApiKeyFor(id);
    authorize();
    undo.add(
      () => previous == null
          ? _credentialStore.deleteLlmApiKeyFor(id)
          : _credentialStore.saveLlmApiKeyFor(id, previous),
    );
    if (key == null) {
      await _credentialStore.deleteLlmApiKeyFor(id);
    } else {
      await _credentialStore.saveLlmApiKeyFor(id, key);
    }
    authorize();
  }

  /// 读取原始绑定值，避免 active getter 的自愈写回改变快照。
  /// 版本表复制后交给组合入口，不能由外部修改进程内的手动写入记录。
  Map<String, Object?> pictureStorySelectionSignatureFields([
    Map<String, Object?> changes = const {},
  ]) {
    Object? setting(String key) =>
        changes.containsKey(key) ? changes[key] : HiveBoxes.settings.get(key);
    return {
      'llmVersions': Map<String, int>.of(_llmProviderVersions),
      'llm': changes.containsKey(_keyLlmProviders)
          ? changes[_keyLlmProviders]
          : LlmProviderConfig.encodeList(llmProviders),
      'active': setting(_keyLlmActiveProviderId),
      'provider': setting(LlmScenario.pictureStory.settingsKey),
      'model': setting(LlmScenario.pictureStory.modelKey),
    };
  }

  // ============ LLM 应用题生成设置（可选，多厂商配置） ============

  /// 全部 LLM 厂商配置（Hive JSON 解码；无则空列表）。
  List<LlmProviderConfig> get llmProviders {
    final json = HiveBoxes.settings.get(_keyLlmProviders) as String?;
    return LlmProviderConfig.decodeList(json);
  }

  /// 当前生效配置 id；列表为空返回 null。
  ///
  /// getter 内自愈：active id 不在列表中时回落第一条并写回，
  /// 防手工删 Hive key 造成的悬空导致 UI 卡死。
  String? get llmActiveProviderId {
    final providers = llmProviders;
    if (providers.isEmpty) return null;
    final stored = HiveBoxes.settings.get(_keyLlmActiveProviderId) as String?;
    if (providers.any((p) => p.id == stored)) return stored;
    final fallback = providers.first.id;
    HiveBoxes.settings.put(_keyLlmActiveProviderId, fallback);
    return fallback;
  }

  /// 设置生效配置；id 不在列表中抛 [ArgumentError]。
  Future<void> setLlmActiveProvider(String id) async {
    ParentAccessService.instance.assertAllowed();
    final providers = llmProviders;
    if (!providers.any((p) => p.id == id)) {
      throw ArgumentError('LLM 配置不存在：$id');
    }
    await HiveBoxes.settings.put(_keyLlmActiveProviderId, id);
  }

  /// 读取 LLM 完整配置（应用题生成链路入口）：委托
  /// [readLlmConfigForScenario] 的 word_problem 场景，使出题场景
  /// 绑定生效。无绑定（或绑定悬空）时回落默认生效配置，与旧
  /// 「读 active」语义等价（迁移行为亦一致：两者先走
  /// [migrateLegacyLlmConfigIfNeeded]）。生效配置缺失（列表空/
  /// 字段空）返回 null（Key 允许为空，对应 Ollama 等无鉴权服务）。
  Future<LlmConfig?> readLlmConfig() {
    return readLlmConfigForScenario(LlmScenario.wordProblem);
  }

  /// 读取指定场景生效的 LLM 配置：
  /// 场景已绑定且绑定有效 → 用该配置；否则回落默认生效配置。
  ///
  /// 返回 null 的条件与 [readLlmConfig] 一致（无可用配置/字段为空）。
  Future<LlmConfig?> readLlmConfigForScenario(LlmScenario scenario) async {
    if (scenario == LlmScenario.pictureStoryFeedback) {
      await migratePictureStoryFeedbackSelection();
    } else {
      await migrateLegacyLlmConfigIfNeeded();
    }
    return CredentialConfigurationAccess.exclusive(
      () => _readLlmConfigForScenario(scenario),
    );
  }

  Future<LlmConfig?> _readLlmConfigForScenario(LlmScenario scenario) async {
    final scenarioId = providerIdForScenario(scenario);
    final targetId = scenarioId ?? llmActiveProviderId;
    if (targetId == null) return null;
    // 仅当场景确有绑定配置时，场景选中 model 才适用（回落默认配置时忽略）。
    final modelOverride = scenarioId != null
        ? modelForScenario(scenario)
        : null;
    final primary = await _assembleLlmConfig(
      targetId,
      scenario: scenario,
      modelOverride: modelOverride,
    );
    if (primary == null) return null;
    final fallbacks = <LlmConfig>[];
    for (final provider in llmProviders) {
      if (provider.id == targetId) continue;
      try {
        final config = await _assembleLlmConfig(
          provider.id,
          scenario: scenario,
        );
        if (config != null) fallbacks.add(config);
      } on Object {
        // 额外凭据不可读不能阻断原供应商；不泄漏平台异常中的凭据信息。
        AppLogger.e('读取备用 LLM 供应商配置失败', tag: 'LLM');
      }
    }
    return LlmConfig(
      baseUrl: primary.baseUrl,
      apiKey: primary.apiKey,
      model: primary.model,
      models: primary.models,
      selection: primary.selection,
      fallbacks: List.unmodifiable(fallbacks),
    );
  }

  /// 读取场景绑定的配置 id；未绑定或绑定已悬空（配置被删）返回 null。
  ///
  /// 读时不写回 Hive（与 [llmActiveProviderId] 的自愈策略不同）：
  /// 场景绑定缺省语义为「跟随默认」，悬空静默回落即可。
  String? providerIdForScenario(LlmScenario scenario) {
    final stored = HiveBoxes.settings.get(scenario.settingsKey);
    if (stored is! String || stored.isEmpty) return null;
    if (!llmProviders.any((p) => p.id == stored)) return null;
    return stored;
  }

  /// 设置场景绑定的配置 id；[id] 为 null 表示清除绑定（跟随默认）。
  ///
  /// id 不在配置列表中抛 [ArgumentError]（不落盘）。
  Future<void> setProviderIdForScenario(
    LlmScenario scenario,
    String? id,
  ) async {
    ParentAccessService.instance.assertAllowed();
    if (id == null) {
      if (scenario == LlmScenario.pictureStoryFeedback) {
        // 空串标记明确选择跟随默认，不再继承旧助手绑定。
        await HiveBoxes.settings.put(scenario.settingsKey, '');
      } else {
        await HiveBoxes.settings.delete(scenario.settingsKey);
      }
      // 解绑同时清掉该场景选中的 model（旧 model 属于被解绑的配置）。
      await HiveBoxes.settings.delete(scenario.modelKey);
      return;
    }
    if (!llmProviders.any((p) => p.id == id)) {
      throw ArgumentError('LLM 配置不存在：$id');
    }
    await HiveBoxes.settings.put(scenario.settingsKey, id);
  }

  /// 场景选中的模型名；未选 / 空串读作 null（跟随该配置默认 model）。
  ///
  /// 读时不校验是否 ∈ 候选（校验在 [readLlmConfigForScenario] 组装处做，
  /// 悬空静默回落默认），与 [providerIdForScenario] 的读策略一致。
  String? modelForScenario(LlmScenario scenario) {
    final stored = HiveBoxes.settings.get(scenario.modelKey);
    if (stored is! String || stored.trim().isEmpty) return null;
    return stored;
  }

  /// 设置场景选中的模型；[model] 为 null / 空串表示清除（跟随默认）。
  Future<void> setModelForScenario(LlmScenario scenario, String? model) async {
    ParentAccessService.instance.assertAllowed();
    final trimmed = model?.trim() ?? '';
    if (trimmed.isEmpty) {
      await HiveBoxes.settings.delete(scenario.modelKey);
      return;
    }
    await HiveBoxes.settings.put(scenario.modelKey, trimmed);
  }

  /// 一次设定场景的（配置, 模型）绑定（助手切换器 / 场景设置页用）。
  /// [providerId] 为 null 清除绑定（连带清 model）；非 null 时 id 须存在。
  Future<void> setScenarioSelection(
    LlmScenario scenario, {
    required String? providerId,
    required String? model,
  }) async {
    ParentAccessService.instance.assertAllowed();
    await setProviderIdForScenario(scenario, providerId);
    if (providerId != null) {
      await setModelForScenario(scenario, model);
    }
  }

  /// 按配置 id 组装 [LlmConfig]（[readLlmConfig] 与
  /// [readLlmConfigForScenario] 共用尾段）。
  ///
  /// 配置不存在或 baseUrl/model 为空返回 null；Key 允许为空。
  Future<LlmConfig?> _assembleLlmConfig(
    String id, {
    required LlmScenario scenario,
    String? modelOverride,
  }) async {
    CredentialConfigurationTransaction.assertReadable('llm', id);
    final providers = llmProviders;
    if (!providers.any((p) => p.id == id)) return null;
    final target = providers.firstWhere((p) => p.id == id);
    final base = target.baseUrl.trim();
    // 覆盖 model 须 ∈ 该配置候选模型，否则回落默认 model（防删/改名悬空）。
    final model =
        (modelOverride != null && target.models.contains(modelOverride))
        ? modelOverride.trim()
        : target.model.trim();
    if (base.isEmpty || model.isEmpty) return null;
    final snapshot = LlmSelectionSnapshot(
      providerId: id,
      scenario: scenario,
      defaultModel: target.model,
      models: target.models,
      boundProviderId: providerIdForScenario(scenario),
      selectedModel: modelForScenario(scenario),
      providerVersion: _llmProviderVersions[id] ?? 0,
    );
    final apiKey = await _credentialStore.readLlmApiKeyFor(id);
    return LlmConfig(
      baseUrl: base,
      apiKey: apiKey ?? '',
      model: model,
      models: snapshot.models,
      selection: snapshot,
    );
  }

  /// 仅在请求捕获的已配置供应商/候选内恢复，不改地址或凭据。
  /// [captureGenerationSignature] 同步组合待写入的完整快照，不能延迟到落盘后。
  Future<bool> promoteSuccessfulLlmSelection(
    LlmConfig request,
    LlmConfig successful, {
    required bool Function() isActive,
    required String Function(Map<String, Object?> changes)
    captureGenerationSignature,
    void Function(String signature)? onSelectionSaving,
    void Function(String signature)? onSelectionSaved,
    void Function()? onSelectionSaveFailed,
  }) async {
    final source = request.selection;
    final target = successful.selection;
    if (source == null || target == null || !isActive()) return false;
    final approved = [request, ...request.fallbacks].where(
      (candidate) => candidate.selection?.providerId == target.providerId,
    );
    if (approved.isEmpty) return false;
    final candidate = approved.first;
    final model = successful.model;
    final switchedProvider = target.providerId != source.providerId;
    if ((!switchedProvider && model == request.model) ||
        !candidate.candidateModels.contains(model) ||
        successful.baseUrl != candidate.baseUrl ||
        successful.apiKey != candidate.apiKey) {
      return false;
    }
    for (final config in {request, candidate}) {
      final key = await readLlmApiKeyFor(config.selection!.providerId);
      if (!isActive() || (key ?? '') != config.apiKey) return false;
    }
    // 最后一个 await 后重新读全部配置；检查到写入之间没有异步窗口。
    final providers = llmProviders;
    bool unchanged(LlmConfig config) {
      final snapshot = config.selection!;
      if ((_llmProviderVersions[snapshot.providerId] ?? 0) !=
          snapshot.providerVersion) {
        return false;
      }
      final matches = providers.where((p) => p.id == snapshot.providerId);
      if (matches.isEmpty) return false;
      final current = matches.first;
      return current.baseUrl.trim() == config.baseUrl &&
          current.model == snapshot.defaultModel &&
          current.models.length == snapshot.models.length &&
          current.models.indexed.every(
            (entry) => entry.$2 == snapshot.models[entry.$1],
          );
    }

    if (!unchanged(request) ||
        !unchanged(candidate) ||
        providerIdForScenario(source.scenario) != source.boundProviderId ||
        modelForScenario(source.scenario) != source.selectedModel ||
        (source.boundProviderId == null &&
            llmActiveProviderId != source.providerId)) {
      return false;
    }
    final index = providers.indexWhere((p) => p.id == target.providerId);
    final current = providers[index];
    providers[index] = LlmProviderConfig(
      id: current.id,
      name: current.name,
      baseUrl: current.baseUrl,
      model: model,
      models: LlmProviderConfig.normalizeModels(current.models, model),
    );
    final changes = <String, Object?>{
      _keyLlmProviders: LlmProviderConfig.encodeList(providers),
      if (switchedProvider && source.boundProviderId == null)
        _keyLlmActiveProviderId: target.providerId,
      if (switchedProvider && source.boundProviderId != null)
        source.scenario.settingsKey: target.providerId,
      if (source.boundProviderId != null &&
          (switchedProvider || source.selectedModel != null))
        source.scenario.modelKey: model,
    };
    // 捕获这一次回写应产生的签名，不能在异步落盘后接受并发的手动改动。
    final signature = captureGenerationSignature(changes);
    onSelectionSaving?.call(signature);
    try {
      await HiveBoxes.settings.putAll(changes);
    } on Object {
      onSelectionSaveFailed?.call();
      rethrow;
    }
    onSelectionSaved?.call(signature);
    return true;
  }

  /// 保存（新增或更新）一条 LLM 厂商配置。
  ///
  /// - baseUrl 先经 [LlmClient.normalizeBaseUrl] 校验（非法抛
  ///   [FormatException]，不落盘）；
  /// - apiKey 空串 = 保留该配置旧 Key；非空写入 `llm_api_key_{id}`；
  /// - 追加且当前无 active（或 active 已失效）时自动设为生效。
  Future<void> saveLlmProviderConfig({
    required String id,
    required String name,
    required String baseUrl,
    required String model,
    required String apiKey,
    List<String> models = const <String>[],
  }) async {
    ParentAccessService.instance.assertAllowed();
    // 先校验地址合法（非法抛 FormatException，不落盘）。
    final normalized = LlmClient.normalizeBaseUrl(baseUrl);
    _markLlmProviderWrite(id);
    final operation = Object();
    _pendingLlmSaves.add(operation);
    try {
      final key = apiKey.trim();
      await CredentialConfigurationTransaction.run(
        kind: 'llm',
        id: id,
        settingsKeys: [_keyLlmProviders, _keyLlmActiveProviderId],
        replacesCredentials: key.isNotEmpty,
        work: (undo, authorize) async {
          if (key.isNotEmpty) {
            await _changeLlmKey(id, key, undo, authorize);
          }

          final list = llmProviders;
          final config = LlmProviderConfig(
            id: id,
            name: name.trim(),
            baseUrl: normalized.toString(),
            model: model.trim(),
            models: LlmProviderConfig.normalizeModels(models, model.trim()),
          );
          final index = list.indexWhere((c) => c.id == id);
          if (index >= 0) {
            list[index] = config;
          } else {
            list.add(config);
          }
          await HiveBoxes.settings.put(
            _keyLlmProviders,
            LlmProviderConfig.encodeList(list),
          );
          authorize();
          // 追加且无有效 active 时自动设为生效。
          //
          // 读「原始存储值」而非 llmActiveProviderId getter：getter 自带
          // 回落写回的自愈副作用（列表非空时永不返回 null），用它判断会让
          // 本分支语义隐性且条件不可达。
          if (index < 0) {
            final storedActive =
                HiveBoxes.settings.get(_keyLlmActiveProviderId) as String?;
            final hasValidActive =
                storedActive != null && list.any((c) => c.id == storedActive);
            if (!hasValidActive) {
              await HiveBoxes.settings.put(_keyLlmActiveProviderId, id);
            }
          }
        },
      );
    } finally {
      _pendingLlmSaves.remove(operation);
    }
  }

  /// 删除一条 LLM 厂商配置及其安全存储 Key。
  ///
  /// 若删除的是生效配置，active 自动切到剩余第一条；无剩余清空 active。
  /// 指向被删配置的场景绑定一并清理（防悬空残留）。
  Future<void> deleteLlmProviderConfig(String id) async {
    ParentAccessService.instance.assertAllowed();
    _markLlmProviderWrite(id);
    await CredentialConfigurationTransaction.run(
      kind: 'llm',
      id: id,
      settingsKeys: [
        _keyLlmProviders,
        _keyLlmActiveProviderId,
        for (final scenario in LlmScenario.values) ...[
          scenario.settingsKey,
          scenario.modelKey,
        ],
      ],
      work: (undo, authorize) async {
        await _changeLlmKey(id, null, undo, authorize);
        // 先按原始存储值清理场景绑定（列表写回后无法再判断悬空归属）。
        for (final scenario in LlmScenario.values) {
          if (HiveBoxes.settings.get(scenario.settingsKey) == id) {
            if (scenario == LlmScenario.pictureStoryFeedback) {
              await HiveBoxes.settings.put(scenario.settingsKey, '');
            } else {
              await HiveBoxes.settings.delete(scenario.settingsKey);
            }
            // 绑定被删，该场景选中的 model 一并清掉（属于被删配置）。
            await HiveBoxes.settings.delete(scenario.modelKey);
            authorize();
          }
        }
        final list = llmProviders..removeWhere((c) => c.id == id);
        await HiveBoxes.settings.put(
          _keyLlmProviders,
          LlmProviderConfig.encodeList(list),
        );
        authorize();
        if (list.isEmpty) {
          await HiveBoxes.settings.delete(_keyLlmActiveProviderId);
          return;
        }
        final activeId = llmActiveProviderId;
        if (activeId == null ||
            activeId == id ||
            !list.any((c) => c.id == activeId)) {
          await HiveBoxes.settings.put(_keyLlmActiveProviderId, list.first.id);
        }
      },
    );
  }

  /// 读取指定配置的已存 Key（页面回退判断用）。
  Future<String?> readLlmApiKeyFor(String id) {
    return CredentialConfigurationAccess.exclusive(() {
      CredentialConfigurationTransaction.assertReadable('llm', id);
      return _credentialStore.readLlmApiKeyFor(id);
    });
  }

  /// 清除指定配置已保存的 API Key（如从有鉴权服务切到无鉴权服务）；
  /// 不触碰配置本身。无已存 Key 时调用无副作用。
  Future<void> clearLlmApiKey(String id) {
    ParentAccessService.instance.assertAllowed();
    _markLlmProviderWrite(id);
    return CredentialConfigurationTransaction.run(
      kind: 'llm',
      id: id,
      settingsKeys: const [],
      work: (undo, authorize) => _changeLlmKey(id, null, undo, authorize),
    );
  }

  /// 旧单配置（llm_base_url/llm_model/llm_provider_name + llm_api_key）
  /// → 多配置迁移（幂等）：
  ///
  /// llm_providers 为空 && llm_base_url 非空 → 生成 id、复制
  /// llm_api_key → `llm_api_key_{id}`、删旧 llm_api_key、删旧三 key、
  /// active 指向新配置。
  ///
  /// readLlmConfig 与设置页 initState 均调用。并发调用由实例级
  /// in-flight Future 去重（幂等检查存在 await 窗口，两场景并发首启
  /// 若各自完整跑一遍会双写：第二份配置覆盖第一份、第一份的
  /// `llm_api_key_{id}` 泄留安全存储成为孤儿 Key）。
  Future<void> migrateLegacyLlmConfigIfNeeded() {
    final inFlight = _legacyMigrationInFlight;
    if (inFlight != null) return inFlight;
    return _legacyMigrationInFlight = CredentialConfigurationAccess.exclusive(
      _doMigrateLegacyLlmConfig,
    ).whenComplete(() => _legacyMigrationInFlight = null);
  }

  Future<void> _doMigrateLegacyLlmConfig() async {
    final providers = llmProviders;
    final legacyBase =
        HiveBoxes.settings.get(_keyLlmBaseUrl, defaultValue: '') as String;
    if (providers.isNotEmpty || legacyBase.trim().isEmpty) return;

    final id = LlmProviderConfig.generateId();
    await CredentialConfigurationTransaction.run(
      kind: 'llm',
      id: id,
      requireParent: false,
      settingsKeys: [
        _keyLlmProviders,
        _keyLlmActiveProviderId,
        _keyLlmBaseUrl,
        _keyLlmModel,
        _keyLlmProviderName,
      ],
      work: (undo, authorize) async {
        // 旧 Key 复制到新键位；旧单 Key（无 Key 服务）允许为空。
        final legacyKey = await _credentialStore.readLlmApiKey();
        if (legacyKey != null && legacyKey.isNotEmpty) {
          await _changeLlmKey(id, legacyKey, undo, authorize);
        }
        final config = LlmProviderConfig(
          id: id,
          name: HiveBoxes.settings.get(
            _keyLlmProviderName,
            defaultValue: '',
          ) as String,
          baseUrl: legacyBase.trim(),
          model:
              HiveBoxes.settings.get(_keyLlmModel, defaultValue: '') as String,
        );
        await HiveBoxes.settings.put(
          _keyLlmProviders,
          LlmProviderConfig.encodeList([config]),
        );
        await HiveBoxes.settings.put(_keyLlmActiveProviderId, id);
        await HiveBoxes.settings.delete(_keyLlmBaseUrl);
        await HiveBoxes.settings.delete(_keyLlmModel);
        await HiveBoxes.settings.delete(_keyLlmProviderName);
      },
    );
    // 新配置完整落盘后才删除旧 Key；失败时保留副本供下次清理。
    try {
      await _credentialStore.deleteLlmApiKey();
    } on Object {
      AppLogger.e('旧 LLM 密钥清理失败', tag: 'LLM');
    }
  }

  /// 一次性继承升级前实际用于点评的助手选择；后续独立配置。
  Future<void> migratePictureStoryFeedbackSelection() async {
    await migrateLegacyLlmConfigIfNeeded();
    await CredentialConfigurationAccess.exclusive(() async {
      final scenario = LlmScenario.pictureStoryFeedback;
      if (HiveBoxes.settings.containsKey(scenario.settingsKey)) return;
      final bound = providerIdForScenario(LlmScenario.assistant);
      final id = bound ?? llmActiveProviderId;
      final provider = llmProviders.where((p) => p.id == id).firstOrNull;
      final selected = bound == null
          ? null
          : modelForScenario(LlmScenario.assistant);
      await HiveBoxes.settings.putAll({
        scenario.settingsKey: provider?.id ?? '',
        scenario.modelKey: provider == null
            ? ''
            : (provider.models.contains(selected) ? selected! : provider.model),
      });
    });
  }
}
