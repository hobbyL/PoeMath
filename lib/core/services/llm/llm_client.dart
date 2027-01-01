// lib/core/services/llm/llm_client.dart
//
// OpenAI 兼容 Chat Completions 客户端：应用题素材选择 / 讲解 / 助手。
// 端点契约：POST {base}/chat/completions、GET {base}/models。
//
// 安全边界：API Key 仅出现在 `Authorization: Bearer` 请求头；
// 异常 message、toString、日志均不得包含 API Key。
// 新版应用题仅选择本地候选素材；数学内容、题面和讲解由本地计划生成。
// 自由草稿接口仅供旧格式兼容测试，生产入口不再调用。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:poemath/core/prompts/generation_prompt_defaults.dart';
import 'package:poemath/core/services/bounded_http_client.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/network_errors.dart';

import 'package:poemath/core/services/llm/chat_completion.dart';
import 'package:poemath/core/services/llm/chat_message.dart';
import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_models.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';

const _jsonContentType = 'application/json; charset=utf-8';

/// OpenAI 兼容 LLM 客户端。
final class LlmClient {
  LlmClient({
    http.Client? httpClient,
    CloudUsageService? usage,
    this._generateTimeout = const Duration(seconds: 60),
    this._probeTimeout = const Duration(seconds: 15),
    this._explainTimeout = const Duration(seconds: 60),
    Duration chatTimeout = const Duration(seconds: 90),
    this._isActive,
    this._onModelSucceeded,
    this._onSelectionSucceeded,
    this._onCompletionAccepted,
  }) : _usage = usage ?? CloudUsageService.instance,
       _httpClient = BoundedHttpClient(
         httpClient ?? http.Client(),
         timeout: chatTimeout,
         maxResponseBytes: _maxResponseBytes,
       ),
       _ownsHttpClient = httpClient == null,
       _chatTimeout = chatTimeout;

  final BoundedHttpClient _httpClient;
  final CloudUsageService _usage;
  final bool _ownsHttpClient;
  final Duration _generateTimeout;
  final Duration _probeTimeout;
  final Duration _explainTimeout;
  final bool Function()? _isActive;
  final Future<void> Function(LlmConfig config, String model)?
  _onModelSucceeded;
  final Future<void> Function(LlmConfig request, LlmConfig successful)?
  _onSelectionSucceeded;
  final Future<void> Function(
    LlmConfig request,
    LlmConfig successful, {
    void Function(String signature)? onSelectionSaving,
    void Function(String signature)? onSelectionSaved,
    void Function()? onSelectionSaveFailed,
  })?
  _onCompletionAccepted;
  final _completions =
      Expando<({LlmConfig request, LlmConfig provider, String model})>();
  bool _closed = false;
  final Map<LlmConfig, String> _preferredModels = {};
  final Map<LlmConfig, Set<String>> _failedModels = {};
  final Map<LlmConfig, LlmException> _lastErrors = {};
  final Map<LlmConfig, LlmConfig> _preferredProviders = {};
  final Set<LlmConfig> _unavailableProviders = {};
  final Set<({String baseUrl, String model})> _nonStreamingModels = {};

  void _checkActive() {
    if (_closed || !(_isActive?.call() ?? true)) {
      throw const LlmGenerationCancelled();
    }
  }

  /// 将工具循环或有界修复合并成一次成功操作；失败、取消和探测不扣次数。
  /// 嵌套客户端继承同一操作范围，最终结果成功后才落盘。
  Future<T> trackSuccessfulOperation<T>(
    Future<T> Function() action, {
    bool Function(T result)? isSuccessful,
  }) async {
    try {
      return await _usage.trackLlmSuccess(
        action,
        check: _checkActive,
        isSuccessful: isSuccessful,
      );
    } on CloudQuotaExceededException catch (error) {
      throw LlmNetworkError(error.message, retryable: false);
    }
  }

  List<String> _modelsFor(LlmConfig config) {
    final preferred = _preferredModels[config];
    final failed = _failedModels[config] ?? const <String>{};
    final models = <String>{
      if (preferred != null) preferred,
      ...config.candidateModels,
    }.where((model) => !failed.contains(model)).toList();
    return models;
  }

  List<({LlmConfig provider, String model})> _attemptsFor(
    LlmConfig config, {
    bool requiresVision = false,
  }) {
    final preferred = _preferredProviders[config];
    final providers = <LlmConfig>{
      if (preferred != null) preferred,
      config,
      ...config.fallbacks,
    };
    final attempts = [
      for (final provider in providers)
        if (!_unavailableProviders.contains(provider))
          for (final model in _modelsFor(provider))
            if (!requiresVision || LlmConfig.isVisionModelName(model))
              (provider: provider, model: model),
    ];
    if (attempts.isEmpty) _throwExhausted(config);
    return attempts;
  }

  Never _throwExhausted(LlmConfig config) =>
      throw _lastErrors[config] ?? const LlmResponseFormatError('没有可用的模型');

  void _recordFailure(LlmConfig config, String model, LlmException error) {
    (_failedModels[config] ??= {}).add(model);
    _lastErrors[config] = error;
    if (_preferredModels[config] == model) _preferredModels.remove(config);
  }

  void _recordAttemptFailure(
    LlmConfig request,
    LlmConfig provider,
    String model,
    LlmException error,
  ) {
    if (!error.retryable && error is! LlmAuthError) throw error;
    AppLogger.w('模型请求未通过：${error.runtimeType}，${error.message}', tag: 'LLM');
    _recordFailure(provider, model, error);
    _lastErrors[request] = error;
    // DNS 和 401 属于整个服务；403 仍可能只限制当前模型。
    if (error is LlmHostLookupError ||
        (error is LlmAuthError && !error.retryable)) {
      _unavailableProviders.add(provider);
    }
  }

  void _rememberSuccess(LlmConfig request, LlmConfig provider, String model) {
    _preferredProviders[request] = provider;
    _preferredModels[provider] = model;
  }

  Future<void> _reportSuccess(
    LlmConfig request,
    LlmConfig provider,
    String model,
  ) async {
    _checkActive();
    _rememberSuccess(request, provider, model);
    if (identical(provider, request) && model == request.model) return;
    try {
      if (_onSelectionSucceeded != null) {
        await _onSelectionSucceeded(request, provider.withModel(model));
      } else {
        await _onModelSucceeded?.call(provider, model);
      }
    } on Object {
      // 自动保存是附加效果，不得丢弃已经取得的回答或泄漏存储异常内容。
      AppLogger.e('自动保存可用模型失败', tag: 'LLM');
    }
    _checkActive();
  }

  Future<T> _withModels<T>(
    LlmConfig config,
    Future<T> Function(LlmConfig candidate) request, {
    bool reportSuccess = true,
    bool requiresVision = false,
    void Function(int attempt)? onAttempt,
    void Function(T result)? validate,
    bool countSuccess = true,
  }) => trackSuccessfulOperation(
    () => _requestWithModels(
      config,
      request,
      reportSuccess: reportSuccess,
      requiresVision: requiresVision,
      onAttempt: onAttempt,
      validate: validate,
    ),
    isSuccessful: (result) =>
        countSuccess && (result is! ChatCompletion || result.toolCalls.isEmpty),
  );

  Future<T> _requestWithModels<T>(
    LlmConfig config,
    Future<T> Function(LlmConfig candidate) request, {
    required bool reportSuccess,
    required bool requiresVision,
    void Function(int attempt)? onAttempt,
    void Function(T result)? validate,
  }) async {
    final attempts = _attemptsFor(config, requiresVision: requiresVision);
    var attempt = 0;
    for (final (:provider, :model) in attempts) {
      _checkActive();
      if (_unavailableProviders.contains(provider)) continue;
      onAttempt?.call(++attempt);
      _checkActive();
      try {
        final result = await request(provider.withModel(model));
        _checkActive();
        try {
          validate?.call(result);
        } on FormatException {
          // 业务格式失败只属于这次题目；下一道题仍可重新尝试该模型。
          // JSON 异常可能携带原始响应，只记录固定分类。
          _lastErrors[config] = const LlmResponseFormatError('模型内容未通过格式校验');
          if (_preferredModels[provider] == model) {
            _preferredModels.remove(provider);
          }
          AppLogger.w('模型内容未通过格式校验', tag: 'LLM');
          continue;
        }
        _rememberSuccess(config, provider, model);
        if (result is ChatCompletion) {
          _completions[result] = (
            request: config,
            provider: provider,
            model: model,
          );
        }
        if (reportSuccess) await _reportSuccess(config, provider, model);
        return result;
      } on LlmException catch (error) {
        _checkActive();
        _recordAttemptFailure(config, provider, model, error);
      }
    }
    _throwExhausted(config);
  }

  /// 完整响应通过业务校验后，才将其实际成功供应商/模型保存为默认。
  /// 工具探测、无效场景和不完整题目不得调用此方法。
  Future<void> acceptCompletion(
    ChatCompletion completion, {
    void Function(String signature)? onSelectionSaving,
    void Function(String signature)? onSelectionSaved,
    void Function()? onSelectionSaveFailed,
  }) async {
    _checkActive();
    final selection = _completions[completion];
    if (selection == null) return;
    _completions[completion] = null;
    if (_unavailableProviders.contains(selection.provider) ||
        (_failedModels[selection.provider]?.contains(selection.model) ??
            false)) {
      return;
    }
    try {
      if (_onCompletionAccepted != null) {
        await _onCompletionAccepted(
          selection.request,
          selection.provider.withModel(selection.model),
          onSelectionSaving: onSelectionSaving,
          onSelectionSaved: onSelectionSaved,
          onSelectionSaveFailed: onSelectionSaveFailed,
        );
      } else {
        await _reportSuccess(
          selection.request,
          selection.provider,
          selection.model,
        );
      }
    } on LlmGenerationCancelled {
      rethrow;
    } on Object {
      AppLogger.e('自动保存可用模型失败', tag: 'LLM');
    }
    _checkActive();
  }

  Stream<String> _streamWithModels(
    LlmConfig config,
    Stream<String> Function(LlmConfig candidate) request,
  ) async* {
    try {
      await for (final chunk in _usage.trackLlmStream(
        () => _streamFromModels(config, request),
        check: _checkActive,
      )) {
        yield chunk;
      }
    } on CloudQuotaExceededException catch (error) {
      throw LlmNetworkError(error.message, retryable: false);
    }
  }

  Stream<String> _streamFromModels(
    LlmConfig config,
    Stream<String> Function(LlmConfig candidate) request,
  ) async* {
    final attempts = _attemptsFor(config);
    for (final (:provider, :model) in attempts) {
      _checkActive();
      if (_unavailableProviders.contains(provider)) continue;
      var visible = false;
      final pending = StringBuffer();
      try {
        await for (final chunk in request(provider.withModel(model))) {
          _checkActive();
          if (!visible) {
            pending.write(chunk);
            final text = pending.toString();
            final normalized = _normalizeLimitNotice(text);
            // 限额通知可能逐字返回；确认不是完整通知前不展示或保存其前缀。
            if (_dailyChatLimitNotices.any(
              (notice) => notice.startsWith(normalized),
            )) {
              continue;
            }
            visible = true;
            pending.clear();
            yield text;
          } else {
            yield chunk;
          }
        }
        if (!visible) {
          final text = pending.toString();
          _checkContentLimit(text);
          if (text.trim().isEmpty) {
            throw const LlmResponseFormatError('模型输出内容为空');
          }
          // 与通知相同开头的普通短回答，正常结束后仍须原样展示。
          visible = true;
          yield text;
        }
        await _reportSuccess(config, provider, model);
        return;
      } on LlmException catch (error) {
        _checkActive();
        if (visible) rethrow;
        _recordAttemptFailure(config, provider, model, error);
      }
    }
    _throwExhausted(config);
  }

  /// 对话档位超时：略长于 [_explainTimeout]，容忍多轮上下文下更长的
  /// 首字节等待与整体生成时间。作用于 SSE 字节流的「两事件间隔」。
  final Duration _chatTimeout;

  static const String _chatPath = '/chat/completions';
  static const String _modelsPath = '/models';
  static const int _maxResponseBytes = 2 * 1024 * 1024;

  /// 拼接端点路径。不用 `Uri.resolve`：它对以 `/` 开头的路径做根相对
  /// 解析，会丢弃 base 中的 `/v1` 前缀。
  static Uri _join(Uri base, String path) =>
      base.replace(path: '${base.path}$path');

  /// 整批共享的额外格式修复机会；应用题总预算为供应商/模型组合数 + 此值。
  static const int _maxFormatRetries = 2;

  /// 合法 host 字符（域名 / IPv4 / localhost）。
  ///
  /// `Uri.tryParse` 会把空格等非法字符百分号编码进 host，因此需要显式
  /// 字符集校验拦截此类输入。
  static final RegExp _validHostPattern = RegExp(r'^[a-zA-Z0-9.-]+$');

  /// 回环 IPv4 段（127.0.0.0/8）。必须四段点分数字：
  /// 简单的 `startsWith('127.')` 会放行 `127.evil.com` 这类公网子域名。
  /// 段值合法性（0-255）由 socket 层兜底。
  static final RegExp _loopbackIpv4Pattern = RegExp(
    r'^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$',
  );

  /// 本地回环 host：http 明文 Bearer 仅放行这些地址（Ollama 等本地服务）。
  ///
  /// IPv6 字面量在 `uri.host` 中不带方括号（`[::1]` → `::1`），
  /// 两种形式都接受以防万一。
  static bool _isLoopbackHost(String host) =>
      host == 'localhost' ||
      _loopbackIpv4Pattern.hasMatch(host) ||
      host == '::1' ||
      host == '[::1]';

  /// 规范化服务地址：补 `https://` 前缀、去尾斜杠、末尾无 `/v1` 则补、
  /// 校验 scheme 与 host。非法输入抛 [FormatException]。
  static Uri normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('服务地址不能为空');
    }
    if (!trimmed.contains('://')) {
      trimmed = 'https://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        uri.host.isEmpty ||
        !(_validHostPattern.hasMatch(uri.host) || _isLoopbackHost(uri.host))) {
      throw const FormatException('服务地址格式无效');
    }
    if (uri.scheme == 'http') {
      // 公网 host 走 http 会导致 API Key 明文传输，强制 https。
      if (!_isLoopbackHost(uri.host)) {
        throw const FormatException('公网地址必须使用 https，请检查服务地址');
      }
    } else if (uri.scheme != 'https') {
      throw const FormatException('服务地址仅支持 http/https');
    }
    // 末尾无 /v1 则补（OpenAI 兼容服务约定路径前缀）。
    if (!uri.path.endsWith('/v1')) {
      return uri.replace(path: '${uri.path == '/' ? '' : uri.path}/v1');
    }
    return uri;
  }

  /// 一批骨架生成应用题草稿（一批一请求；草稿按 index 与 skeleton 对齐，
  /// 缺失/多余即丢弃该题）。
  ///
  /// JSON 解析失败时同 prompt 整批重试，累计 [_maxFormatRetries] 次仍失败
  /// 抛 [LlmResponseFormatError]。
  Future<LlmBatchResult> generateWordProblems({
    required LlmConfig config,
    required List<ProblemSkeleton> skeletons,
    required int grade,
    required String semester,
    required String topic,
  }) => trackSuccessfulOperation(
    () => _generateWordProblems(
      config: config,
      skeletons: skeletons,
      grade: grade,
      semester: semester,
      topic: topic,
    ),
    isSuccessful: (result) => result.drafts.isNotEmpty,
  );

  Future<LlmBatchResult> _generateWordProblems({
    required LlmConfig config,
    required List<ProblemSkeleton> skeletons,
    required int grade,
    required String semester,
    required String topic,
  }) async {
    if (skeletons.isEmpty) {
      return const LlmBatchResult(drafts: <LlmWordProblemDraft>[]);
    }
    final base = normalizeBaseUrl(config.baseUrl);
    final body = _buildGenerationBody(
      config,
      skeletons,
      grade,
      semester,
      topic,
    );

    Object? lastFormatError;
    for (var attempt = 0; attempt <= _maxFormatRetries; attempt++) {
      final http.Response response;
      try {
        response = await _send(
          uri: _join(base, _chatPath),
          body: body,
          apiKey: config.apiKey,
          timeout: _generateTimeout,
          timeoutMessage: '生成应用题请求超时',
        );
      } on LlmException {
        rethrow; // 网络/鉴权/服务端错误不重试
      }

      try {
        final content = _extractAssistantContent(response);
        final drafts = _parseDrafts(content, skeletons);
        return LlmBatchResult(drafts: drafts);
      } on LlmResponseFormatError catch (error) {
        lastFormatError = error;
        // 同 prompt 重试
      }
    }
    throw LlmResponseFormatError(
      '模型输出格式无效（已重试 $_maxFormatRetries 次）：'
      '${(lastFormatError as LlmException?)?.message ?? '未知原因'}',
    );
  }

  /// 只选择候选情境；N 个供应商/模型组合共享 N + 2 次请求，保留有效结果。
  Future<LlmWordProblemSceneResult> chooseWordProblemScenes({
    required LlmConfig config,
    required List<WordProblemPlan> plans,
    List<List<LlmWordProblemSceneOption>>? candidateOptions,
    required int grade,
    required String semester,
    required String topic,
    required bool Function() isActive,
    String? promptOverride,
  }) => trackSuccessfulOperation(
    () => _chooseWordProblemScenes(
      config: config,
      plans: plans,
      candidateOptions: candidateOptions,
      grade: grade,
      semester: semester,
      topic: topic,
      isActive: isActive,
      promptOverride: promptOverride,
    ),
    isSuccessful: (result) => result.choices.isNotEmpty,
  );

  Future<LlmWordProblemSceneResult> _chooseWordProblemScenes({
    required LlmConfig config,
    required List<WordProblemPlan> plans,
    List<List<LlmWordProblemSceneOption>>? candidateOptions,
    required int grade,
    required String semester,
    required String topic,
    required bool Function() isActive,
    String? promptOverride,
  }) async {
    if (plans.isEmpty) {
      return LlmWordProblemSceneResult(choices: [], requestCount: 0);
    }
    if (candidateOptions != null && candidateOptions.length != plans.length) {
      throw ArgumentError.value(
        candidateOptions.length,
        'candidateOptions.length',
        'Must match plans.length',
      );
    }
    final optionsByIndex =
        candidateOptions ??
        [
          for (final plan in plans)
            [
              for (final scene in WordProblemCatalog.forRelation(plan.relation))
                for (final variantId in WordProblemCatalog.variantIds)
                  LlmWordProblemSceneOption(
                    sceneId: scene.id,
                    variantId: variantId,
                  ),
            ],
        ];
    for (var index = 0; index < plans.length; index++) {
      final options = optionsByIndex[index];
      final allowedScenes = WordProblemCatalog.forRelation(
        plans[index].relation,
      ).map((scene) => scene.id).toSet();
      final seen = <String>{};
      if (options.isEmpty ||
          options.any(
            (option) =>
                !allowedScenes.contains(option.sceneId) ||
                !WordProblemCatalog.variantIds.contains(option.variantId) ||
                !seen.add('${option.sceneId}\u0000${option.variantId}'),
          )) {
        throw ArgumentError.value(
          options,
          'candidateOptions[$index]',
          'Must contain unique, supported scene and variant pairs',
        );
      }
    }
    final accepted = <int, LlmWordProblemSceneChoice>{};
    final systemPrompt = buildWordProblemGenerationPrompt(promptOverride);
    final attempts = _attemptsFor(config);
    final pending = [...attempts];
    ({LlmConfig provider, String model})? repair;
    ({LlmConfig provider, String model})? contributing;
    var requestCount = 0;
    void checkActive() {
      _checkActive();
      if (!isActive()) throw const LlmGenerationCancelled();
    }

    Map<String, Object?> candidateJson(
      WordProblemRelation relation,
      LlmWordProblemSceneOption option,
    ) {
      final scene = WordProblemCatalog.forRelation(relation)
          .firstWhere((candidate) => candidate.id == option.sceneId);
      return {
        'sceneId': option.sceneId,
        'object': scene.object,
        'unit': scene.unit,
        'variantId': option.variantId,
      };
    }

    while (requestCount < attempts.length + _maxFormatRetries) {
      checkActive();
      final attempt = pending.isNotEmpty ? pending.removeAt(0) : repair;
      if (attempt == null) break;
      final (:provider, :model) = attempt;
      if (_unavailableProviders.contains(provider)) continue;
      final base = normalizeBaseUrl(provider.baseUrl);
      final acceptedPairs = {
        for (final choice in accepted.values)
          '${choice.sceneId}\u0000${choice.variantId}',
      };
      final remaining = <Map<String, Object?>>[
        for (var i = 0; i < plans.length; i++)
          if (!accepted.containsKey(i + 1))
            if (optionsByIndex[i].any(
              (option) => !acceptedPairs.contains(
                '${option.sceneId}\u0000${option.variantId}',
              ),
            ))
              {
                'index': i + 1,
                'relation': plans[i].relation.name,
                'choiceCandidates': [
                  for (final option in optionsByIndex[i])
                    if (!acceptedPairs.contains(
                      '${option.sceneId}\u0000${option.variantId}',
                    ))
                      candidateJson(plans[i].relation, option),
                ],
              },
      ];
      if (remaining.isEmpty) break;
      final body = jsonEncode({
        'model': model,
        'temperature': 0.8,
        'max_tokens': remaining.length * 100 + 400,
        'messages': [
          {'role': 'system', 'content': systemPrompt},
          {
            'role': 'user',
            'content':
                '小学$grade年级$semester学期，$topic。'
                '请逐题选择素材：${jsonEncode(remaining)}',
          },
        ],
      });
      requestCount++;
      final http.Response response;
      try {
        response = await _send(
          uri: _join(base, _chatPath),
          body: body,
          apiKey: provider.apiKey,
          timeout: _generateTimeout,
          timeoutMessage: '生成应用题请求超时',
        );
      } on LlmException catch (error) {
        checkActive();
        _recordAttemptFailure(config, provider, model, error);
        if (repair == attempt ||
            (repair != null &&
                _unavailableProviders.contains(repair.provider))) {
          repair = null;
        }
        if (!pending.any(
              (next) => !_unavailableProviders.contains(next.provider),
            ) &&
            repair == null) {
          if (accepted.isEmpty) rethrow;
          break;
        }
        continue;
      }
      checkActive();
      repair = attempt;
      try {
        final decoded = jsonDecode(
          _extractJsonArray(_extractAssistantContent(response)),
        );
        if (decoded is! List<Object?>) throw const FormatException('素材不是数组');
        final choices = <int, LlmWordProblemSceneChoice>{};
        final seen = <int>{};
        final duplicated = <int>{};
        for (final item in decoded) {
          if (item is! Map<String, dynamic>) continue;
          final rawIndex = item['index'];
          final index = rawIndex is int
              ? rawIndex
              : rawIndex is String
              ? int.tryParse(rawIndex)
              : null;
          if (index == null ||
              index < 1 ||
              index > plans.length ||
              accepted.containsKey(index)) {
            continue;
          }
          if (!seen.add(index)) duplicated.add(index);
          final sceneId = item['sceneId'];
          final variantId = item['variantId'];
          if (item.length != 3 ||
              sceneId is! String ||
              variantId is! String ||
              !WordProblemCatalog.forRelation(plans[index - 1].relation)
                  .any((s) => s.id == sceneId) ||
              !WordProblemCatalog.variantIds.contains(variantId) ||
              !optionsByIndex[index - 1].any(
                (option) =>
                    option.sceneId == sceneId && option.variantId == variantId,
              )) {
            continue;
          }
          choices[index] = LlmWordProblemSceneChoice(
            index: index,
            sceneId: sceneId,
            variantId: variantId,
          );
        }
        for (final index in duplicated) {
          choices.remove(index);
        }
        final acceptedPairs = {
          for (final choice in accepted.values)
            '${choice.sceneId}\u0000${choice.variantId}',
        };
        var addedChoice = false;
        for (final index in choices.keys.toList()..sort()) {
          final choice = choices[index]!;
          if (!acceptedPairs.add(
            '${choice.sceneId}\u0000${choice.variantId}',
          )) {
            continue;
          }
          accepted[index] = choice;
          addedChoice = true;
        }
        if (addedChoice) contributing = attempt;
      } on FormatException {
        // 只消耗本批格式预算，不再套服务层重试。
      } on LlmResponseFormatError {
        // 预算耗尽后生成服务本地补齐并标注来源。
      }
      if (accepted.length == plans.length) break;
    }
    checkActive();
    if (contributing != null &&
        !_unavailableProviders.contains(contributing.provider) &&
        !(_failedModels[contributing.provider]?.contains(contributing.model) ??
            false)) {
      // 正常结束且有 AI 素材才提升；完全本地补齐不算模型成功。
      await _reportSuccess(config, contributing.provider, contributing.model);
      checkActive();
    }
    return LlmWordProblemSceneResult(
      choices: [
        for (var i = 1; i <= plans.length; i++)
          if (accepted.containsKey(i)) accepted[i]!,
      ],
      requestCount: requestCount,
    );
  }

  /// 拉取模型列表；接口不支持时调用方可退化为手填模型名。
  Future<List<String>> listModels(LlmConfig config) async {
    final base = normalizeBaseUrl(config.baseUrl);
    http.Response response;
    try {
      response = await _httpClient.request(
        'GET',
        _join(base, _modelsPath),
        deadline: _probeTimeout,
        headers: _headersFor(config.apiKey, acceptOnly: true),
      );
    } on TimeoutException {
      throw const LlmModelsUnavailable('获取模型列表超时');
    } on SocketException {
      throw const LlmModelsUnavailable('网络不可用，无法获取模型列表');
    } on http.ClientException {
      throw const LlmModelsUnavailable('获取模型列表网络请求失败');
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const LlmModelsUnavailable('API Key 无效或未授权');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw LlmModelsUnavailable('模型列表接口不可用（HTTP ${response.statusCode}）');
    }

    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) {
        final data = decoded['data'];
        if (data is List<Object?>) {
          final models =
              data
                  .map(
                    (item) => item is Map<Object?, Object?>
                        ? item['id']?.toString()
                        : null,
                  )
                  .whereType<String>()
                  .where((id) => id.isNotEmpty)
                  .toList()
                ..sort();
          return models;
        }
      } else if (decoded is List<Object?>) {
        // 少数实现直接返回数组（如某些代理）。
        // 仅保留 Map 的 id 与 String 元素；数字/布尔等垃圾条目丢弃。
        final models =
            decoded
                .map(
                  (item) => item is Map<Object?, Object?>
                      ? item['id']?.toString()
                      : item is String
                      ? item
                      : null,
                )
                .whereType<String>()
                .where((id) => id.isNotEmpty)
                .toList()
              ..sort();
        return models;
      }
      throw const LlmResponseFormatError('模型列表返回数据格式无效');
    } on LlmResponseFormatError {
      rethrow;
    } on FormatException {
      throw const LlmResponseFormatError('模型列表返回数据格式无效');
    }
  }

  /// 连通性测试：真实发送一次 `max_tokens: 1` 的小请求。
  ///
  /// 收到合法响应即通过（地址可达 + Key 有效 + 模型可用，完整链路）。
  Future<void> testConnection(LlmConfig config) async {
    final base = normalizeBaseUrl(config.baseUrl);
    final body = jsonEncode(<String, Object>{
      'model': config.model,
      'messages': <Map<String, String>>[
        {'role': 'user', 'content': '你好'},
      ],
      'max_tokens': 1,
    });
    await _send(
      uri: _join(base, _chatPath),
      body: body,
      apiKey: config.apiKey,
      timeout: _probeTimeout,
      timeoutMessage: '连接测试超时',
    );
  }

  /// 自由文本讲解：失败后依次尝试同服务商候选，每个模型至多一次。
  ///
  /// 模型输出为空（trim 后）抛 [LlmResponseFormatError]；网络/鉴权/
  /// 服务端错误沿用 [LlmException] 家族分类。
  Future<LlmExplainResult> explain({
    required LlmConfig config,
    required String systemPrompt,
    required String userPrompt,
    int maxTokens = 800,
  }) => _withModels(
    config,
    (candidate) => _explain(
      config: candidate,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      maxTokens: maxTokens,
    ),
  );

  Future<LlmExplainResult> _explain({
    required LlmConfig config,
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
  }) async {
    final base = normalizeBaseUrl(config.baseUrl);
    final body = jsonEncode(<String, Object>{
      'model': config.model,
      'messages': <Map<String, String>>[
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': userPrompt},
      ],
      'max_tokens': maxTokens,
    });
    final response = await _send(
      uri: _join(base, _chatPath),
      body: body,
      apiKey: config.apiKey,
      timeout: _explainTimeout,
      timeoutMessage: 'AI 讲解生成超时，请稍后重试',
    );
    final content = _extractAssistantContent(response).trim();
    if (content.isEmpty) {
      throw const LlmResponseFormatError('模型输出内容为空');
    }
    _checkContentLimit(content);
    return LlmExplainResult(text: content);
  }

  /// 流式讲解：OpenAI 兼容 SSE（`stream: true`），逐片 yield 增量文本。
  ///
  /// 与 [explain]（非流式、保留作 fallback / 契约测试）同契约、同错误分类：
  /// 端点 `/chat/completions`、Bearer 头（空 Key 省略）、401/403 →
  /// [LlmAuthError]、5xx → [LlmServerError]、网络/超时 → [LlmNetworkError]。
  ///
  /// 全程无 content（流结束仍未产出）抛 [LlmResponseFormatError]。
  /// 容错：keep-alive 注释行 / 空行 / 单行 parse 失败均跳过。
  Stream<String> explainStream({
    required LlmConfig config,
    required String systemPrompt,
    required String userPrompt,
    int maxTokens = 800,
  }) => _streamWithModels(
    config,
    (candidate) => _explainStream(
      config: candidate,
      systemPrompt: systemPrompt,
      userPrompt: userPrompt,
      maxTokens: maxTokens,
    ),
  );

  Stream<String> _explainStream({
    required LlmConfig config,
    required String systemPrompt,
    required String userPrompt,
    required int maxTokens,
  }) async* {
    final base = normalizeBaseUrl(config.baseUrl);
    final body = jsonEncode(<String, Object>{
      'model': config.model,
      'messages': <Map<String, String>>[
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': userPrompt},
      ],
      'max_tokens': maxTokens,
      'stream': true,
    });
    final response = await _sendStream(
      uri: _join(base, _chatPath),
      body: body,
      apiKey: config.apiKey,
      timeout: _explainTimeout,
      timeoutMessage: 'AI 讲解生成超时，请稍后重试',
    );

    var emitted = false;
    var finished = false;
    // stream.transform(utf8.decoder) 在 chunk 边界保留不完整多字节尾字节，
    // 中文跨分片不乱码；逐 chunk utf8.decode 则会乱码。
    // .timeout 作用于字节流：两事件间隔超 timeout → TimeoutException。
    final lines = boundedLines(
      response.stream
          .timeout(
            _explainTimeout,
            onTimeout: (sink) =>
                sink.addError(TimeoutException('AI 讲解生成超时，请稍后重试')),
          )
          .transform(utf8.decoder),
    );

    try {
      await for (final line in lines) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue; // 注释/空行跳过
        final payload = trimmed.substring(5).trim();
        if (payload == '[DONE]') {
          finished = true;
          break;
        }
        if (payload.isEmpty) continue;
        final delta = _extractTextStreamDelta(payload);
        final content = delta?.content;
        if (content != null && content.isNotEmpty) {
          emitted = true;
          yield content;
        }
        if (delta?.finishReason != null) {
          if (delta!.finishReason != 'stop') {
            throw const LlmResponseFormatError('模型输出未完整结束，请重试');
          }
          finished = true;
          break;
        }
      }
    } on TimeoutException {
      throw const LlmNetworkError('AI 讲解生成超时，请稍后重试');
    } on SocketException {
      throw const LlmNetworkError('网络不可用，请检查网络后重试');
    } on http.ClientException {
      throw const LlmNetworkError('网络请求失败');
    }

    if (!emitted) {
      throw const LlmResponseFormatError('模型输出内容为空');
    }
    if (!finished) {
      throw const LlmStreamResponseError('模型流式响应未完成，请重试');
    }
  }

  /// 多轮流式对话：OpenAI 兼容 SSE（`stream: true`），逐片 yield 增量文本。
  ///
  /// 与 [explainStream] 同传输层、同错误分类，差别仅在消息组装——这里把
  /// [messages]（仅会话轮次 user/assistant/tool，不含 system）接在 system
  /// 之后，支持多轮上下文。端点 `/chat/completions`、Bearer 头（空 Key
  /// 省略）、401/403 → [LlmAuthError]、5xx → [LlmServerError]、网络/超时 →
  /// [LlmNetworkError]。
  ///
  /// 全程无 content（流结束仍未产出）抛 [LlmResponseFormatError]。
  /// 容错：keep-alive 注释行 / 空行 / 单行 parse 失败均跳过。
  ///
  /// 超时用对话档位 [_chatTimeout]（略长于讲解档）。
  Stream<String> chatStream({
    required LlmConfig config,
    required String systemPrompt,
    required List<ChatMessage> messages,
    int maxTokens = 1024,
  }) => _streamWithModels(
    config,
    (candidate) => _chatStream(
      config: candidate,
      systemPrompt: systemPrompt,
      messages: messages,
      maxTokens: maxTokens,
    ),
  );

  Stream<String> _chatStream({
    required LlmConfig config,
    required String systemPrompt,
    required List<ChatMessage> messages,
    required int maxTokens,
  }) async* {
    final base = normalizeBaseUrl(config.baseUrl);
    final body = jsonEncode(<String, Object>{
      'model': config.model,
      'messages': <Map<String, Object?>>[
        {'role': 'system', 'content': systemPrompt},
        for (final message in boundedChatContext(messages)) message.toJson(),
      ],
      'max_tokens': maxTokens,
      'stream': true,
    });
    final response = await _sendStream(
      uri: _join(base, _chatPath),
      body: body,
      apiKey: config.apiKey,
      timeout: _chatTimeout,
      timeoutMessage: 'AI 助手响应超时，请稍后重试',
    );

    var emitted = false;
    var finished = false;
    // 同 explainStream：transform(utf8.decoder) 保留跨 chunk 的多字节尾
    // 字节，中文不乱码；.timeout 作用于字节流，两事件间隔超时即报错。
    final lines = boundedLines(
      response.stream
          .timeout(
            _chatTimeout,
            onTimeout: (sink) =>
                sink.addError(TimeoutException('AI 助手响应超时，请稍后重试')),
          )
          .transform(utf8.decoder),
    );

    try {
      await for (final line in lines) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue; // 注释/空行跳过
        final payload = trimmed.substring(5).trim();
        if (payload == '[DONE]') {
          finished = true;
          break;
        }
        if (payload.isEmpty) continue;
        final delta = _extractTextStreamDelta(payload);
        final content = delta?.content;
        if (content != null && content.isNotEmpty) {
          emitted = true;
          yield content;
        }
        if (delta?.finishReason != null) {
          if (delta!.finishReason != 'stop') {
            throw const LlmResponseFormatError('模型输出未完整结束，请重试');
          }
          finished = true;
          break;
        }
      }
    } on TimeoutException {
      throw const LlmNetworkError('AI 助手响应超时，请稍后重试');
    } on SocketException {
      throw const LlmNetworkError('网络不可用，请检查网络后重试');
    } on http.ClientException {
      throw const LlmNetworkError('网络请求失败');
    }

    if (!emitted) {
      throw const LlmResponseFormatError('模型输出内容为空');
    }
    if (!finished) {
      throw const LlmStreamResponseError('模型流式响应未完成，请重试');
    }
  }

  void close() {
    _closed = true;
    _httpClient.close();
    if (_ownsHttpClient) _httpClient.inner.close();
  }

  /// 非流式工具调用（function calling）：一次性取回 `choices[0].message` 的
  /// `content` 与 `tool_calls`，供控制器判定是否进入工具循环（见 design §2）。
  ///
  /// 工具判定刻意走非流式——流式增量里拼接 `tool_calls.arguments` 片段既
  /// 复杂又易错，一次性拿完整结构最稳；最终自然语言回答仍走 [chatStream]。
  ///
  /// [tools] 是已序列化的 OpenAI tools schema 列表（`{type:function,
  /// function:{...}}`），由上层 `AssistantTool.toSchema()` 构造后传入——
  /// core 层不反向依赖 features 的工具类型。空列表时请求不带 `tools` 字段，
  /// 模型退化为纯聊天。
  ///
  /// 端点 `/chat/completions`、Bearer 头（空 Key 省略）、错误分类同 [explain]：
  /// 401/403 → [LlmAuthError]、5xx → [LlmServerError]、网络/超时 →
  /// [LlmNetworkError]、响应结构无效 → [LlmResponseFormatError]。
  ///
  /// [stream] 用于完整文本生成：汇总 SSE 后返回完整结果，也接受普通 JSON
  /// 响应。流式文本没有对外逐片展示，可在失败时丢弃片段并尝试下一模型。
  /// 工具探测保留默认非流式方式；流式模式不接受 [tools]。
  /// [retryWithoutStreaming] 只用于尚未展示正文的完整文本生成。SSE 协议
  /// 错误时，同一模型改用普通响应重试一次；成功后本客户端记住该传输方式。
  /// [validate] 在当前模型被记为成功前检查业务结构；格式错误会尝试下一候选。
  /// 校验只应解析响应，不应保存数据或修改设置。
  Future<ChatCompletion> chatComplete({
    required LlmConfig config,
    required String systemPrompt,
    required List<ChatMessage> messages,
    List<Map<String, Object?>> tools = const <Map<String, Object?>>[],
    String toolChoice = 'auto',
    int maxTokens = 1024,
    bool requiresVision = false,
    bool stream = false,
    bool retryWithoutStreaming = false,
    void Function(int attempt)? onAttempt,
    void Function(ChatCompletion completion)? validate,
  }) {
    var attempt = 0;
    void started() => onAttempt?.call(++attempt);
    return _withModels(
      config,
      (candidate) async {
        if (stream && tools.isNotEmpty) {
          throw ArgumentError('流式文本生成不能同时配置工具调用');
        }
        final selection = (
          baseUrl: normalizeBaseUrl(candidate.baseUrl).toString(),
          model: candidate.model,
        );
        final useStream =
            stream &&
            !(retryWithoutStreaming && _nonStreamingModels.contains(selection));
        Future<ChatCompletion> complete(bool streaming) => _chatComplete(
          config: candidate,
          systemPrompt: systemPrompt,
          messages: messages,
          tools: tools,
          toolChoice: toolChoice,
          maxTokens: maxTokens,
          requiresVision: requiresVision,
          stream: streaming,
        );
        late final ChatCompletion completion;
        try {
          completion = await complete(useStream);
        } on LlmStreamResponseError {
          _checkActive();
          if (!useStream || !retryWithoutStreaming) rethrow;
          AppLogger.w('流式响应未完成，改用普通响应重试', tag: 'LLM');
          started();
          _checkActive();
          completion = await complete(false);
          _checkActive();
          _nonStreamingModels.add(selection);
        }
        _checkActive();
        _checkCompletionLimit(completion);
        return completion;
      },
      // 工具探测并非最终回答，只有后续流完整成功才持久化。
      reportSuccess: false,
      countSuccess: tools.isEmpty,
      requiresVision: requiresVision,
      onAttempt: (_) => started(),
      validate: validate,
    );
  }

  static void _checkCompletionLimit(ChatCompletion completion) {
    if (completion.toolCalls.isNotEmpty) return;
    _checkContentLimit(completion.content ?? '');
  }

  static const _dailyChatLimitNotices = [
    "you've used your daily chat limit.",
    "you've used your daily chat limit. please try again later.",
  ];

  static String _normalizeLimitNotice(String text) => text
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll('’', "'")
      .toLowerCase();

  static void _checkContentLimit(String text) {
    // 实测兼容服务会用 HTTP 200 + stop 返回这段限额通知。
    // 只匹配整段通知，题目或聊天中引用该句不应被误判。
    if (_dailyChatLimitNotices.contains(_normalizeLimitNotice(text))) {
      throw const LlmRateLimitError();
    }
  }

  Future<ChatCompletion> _chatComplete({
    required LlmConfig config,
    required String systemPrompt,
    required List<ChatMessage> messages,
    required List<Map<String, Object?>> tools,
    required String toolChoice,
    required int maxTokens,
    required bool requiresVision,
    required bool stream,
  }) async {
    final base = normalizeBaseUrl(config.baseUrl);
    final body = jsonEncode(<String, Object?>{
      'model': config.model,
      'messages': <Map<String, Object?>>[
        {'role': 'system', 'content': systemPrompt},
        for (final message in boundedChatContext(
          messages,
          requiresVision: requiresVision,
        ))
          message.toJson(),
      ],
      'max_tokens': maxTokens,
      if (stream) 'stream': true,
      if (tools.isNotEmpty) ...<String, Object?>{
        'tools': tools,
        'tool_choice': toolChoice,
      },
    });
    if (stream) {
      final response = await _sendStream(
        uri: _join(base, _chatPath),
        body: body,
        apiKey: config.apiKey,
        timeout: _chatTimeout,
        timeoutMessage: 'AI 助手响应超时，请稍后重试',
      );
      return _readChatCompletionStream(response);
    }
    final response = await _send(
      uri: _join(base, _chatPath),
      body: body,
      apiKey: config.apiKey,
      timeout: _chatTimeout,
      timeoutMessage: 'AI 助手响应超时，请稍后重试',
    );
    return _parseChatCompletion(response);
  }

  Future<ChatCompletion> _readChatCompletionStream(
    http.StreamedResponse response,
  ) async {
    final json = StringBuffer();
    final content = StringBuffer();
    final eventData = <String>[];
    bool? isSse;
    var finished = false;

    bool consumeEvent() {
      final payload = eventData.join('\n').trim();
      eventData.clear();
      if (payload.isEmpty) return false;
      if (payload == '[DONE]') {
        finished = true;
        return true;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(payload);
      } on FormatException {
        throw const LlmStreamResponseError('模型流式响应不是有效 JSON');
      }
      if (decoded is! Map<String, dynamic>) {
        throw const LlmStreamResponseError('模型流式响应结构无效');
      }
      if (decoded['error'] != null) {
        throw const LlmStreamResponseError('模型服务返回错误，请稍后重试或请家长检查配置');
      }
      final choices = decoded['choices'];
      // include_usage 的末尾统计帧没有文本。
      if (choices is List && choices.isEmpty) return false;
      final delta = _extractStreamDelta(decoded);
      if (delta == null) {
        throw const LlmStreamResponseError('模型流式响应缺少 delta');
      }
      final text = delta.content;
      if (text != null && text.isNotEmpty) {
        content.write(text);
      }
      if (delta.finishReason != null) {
        if (delta.finishReason != 'stop') {
          throw const LlmResponseFormatError('模型输出未完整结束，请重试');
        }
        finished = true;
        return true;
      }
      return false;
    }

    try {
      // 以实际内容识别响应格式，兼容省略或误标 Content-Type 的服务。
      // 与传输层共享响应预算，普通 JSON 的整行响应也受同一有限上限保护。
      await for (var line in boundedLines(
        response.stream.transform(utf8.decoder),
        maxChars: _maxResponseBytes,
      )) {
        _checkActive();
        if (isSse == null) {
          if (line.startsWith('\uFEFF')) line = line.substring(1);
          final start = line.trimLeft();
          if (start.isEmpty) continue;
          isSse = !start.startsWith('{') && !start.startsWith('[');
        }
        if (!isSse) {
          json.writeln(line);
          continue;
        }
        if (line.isEmpty) {
          if (consumeEvent()) break;
        } else if (line.startsWith('data:')) {
          var data = line.substring(5);
          if (data.startsWith(' ')) data = data.substring(1);
          eventData.add(data);
        }
      }
    } on TimeoutException {
      _checkActive();
      throw const LlmNetworkError('AI 助手响应超时，请稍后重试');
    } on SocketException catch (error) {
      _checkActive();
      if (isHostLookupFailure(error)) throw const LlmHostLookupError();
      throw const LlmNetworkError('网络不可用，请检查网络后重试');
    } on http.ClientException {
      _checkActive();
      throw const LlmNetworkError('网络请求失败');
    }
    _checkActive();
    if (isSse == false) return _parseChatCompletionJson(json.toString());
    // 兼容末帧后直接 EOF 的服务；缺少任何结束信号的流不能返回部分题目。
    if (eventData.isNotEmpty) consumeEvent();
    if (!finished) {
      throw const LlmStreamResponseError('模型流式响应未完成，请重试');
    }
    if (content.toString().trim().isEmpty) {
      throw const LlmResponseFormatError('模型输出内容为空');
    }
    return ChatCompletion(content: content.toString());
  }

  // ============ Prompt 构造（design §3.2） ============

  String _buildGenerationBody(
    LlmConfig config,
    List<ProblemSkeleton> skeletons,
    int grade,
    String semester,
    String topic,
  ) {
    final topicLabel = WordProblemTopic.tryParse(topic)?.label ?? topic;
    final systemPrompt = StringBuffer()
      ..writeln('你是一名小学数学应用题作者。')
      ..writeln('我给你一组题目的结构骨架（数字、运算、答案、单位都已确定），')
      ..writeln('你只为每道题编写生活化的题面、单位与解题讲解。')
      ..writeln()
      ..writeln('铁律（违反任何一条该题作废）：')
      ..writeln('1. 题面必须使用给定骨架中的全部数字，每个数字的出现次数与骨架一致，不得增加、删减或改动；')
      ..writeln('2. 题面中不得出现答案本身；')
      ..writeln('3. 题面中不得出现任何运算符号（+ - × ÷ =）和算式；')
      ..writeln('4. 不得出现"第几个"这类序数表述；')
      ..writeln('5. 讲解分 2-3 步，用“第一步、第二步、第三步”标记步骤；')
      ..writeln('   讲解只引用题目数字、给定答案和给定的正确中间结果，不得增加其他数量或计算；')
      ..writeln('6. 题面用词必须与运算语义一致：加法/乘法用"一共/共有"，')
      ..writeln('   减法用"还剩/找回/少了"，除法用"平均/每份"；')
      ..writeln('7. 所有数字用阿拉伯数字表示。')
      ..writeln()
      ..writeln('只输出严格 JSON 数组，不要输出任何其他文字：')
      ..writeln('[{"index":1,"text":"题面","unit":"单位","explanation":"讲解"}]');

    final userPrompt = StringBuffer()
      ..writeln('年级：小学$grade年级$semester学期')
      ..writeln('知识点：$topicLabel')
      ..writeln('请为以下 $topicLabel 应用题骨架编写题面：');
    for (var i = 0; i < skeletons.length; i++) {
      final s = skeletons[i];
      final trace = ExpressionEvaluator.evaluateWithSteps(
        s.operands.map(NumberValue.fromInt).toList(),
        s.operators,
      );
      final intermediateResults = <int>{
        if (trace != null && trace.steps.isNotEmpty)
          for (final step in trace.steps.take(trace.steps.length - 1))
            if (step.value.isInteger) step.value.asInteger,
      }.toList();
      userPrompt.writeln(
        '${i + 1}. 数字 ${jsonEncode(s.operands)}，'
        '运算 ${jsonEncode(s.operators.map((o) => o.symbol).toList())}，'
        '答案 ${s.answer}（仅供讲解使用），'
        '正确中间结果 ${jsonEncode(intermediateResults)}，'
        '答案单位提示：${s.unitHint}',
      );
    }

    return jsonEncode(<String, Object>{
      'model': config.model,
      'messages': <Map<String, String>>[
        {'role': 'system', 'content': systemPrompt.toString()},
        {'role': 'user', 'content': userPrompt.toString()},
      ],
      'temperature': 0.8,
      // 按题数线性放大输出上限，防止大批次（20 题）被服务端默认
      // 输出上限截断 → JSON 不完整 → 整批重试再截断。
      'max_tokens': skeletons.length * 220 + 400,
    });
  }

  // ============ HTTP 与解析 ============

  Map<String, String> _headersFor(String apiKey, {bool acceptOnly = false}) {
    final headers = <String, String>{'Accept': _jsonContentType};
    if (acceptOnly) {
      // 空 Key（Ollama 等无鉴权服务）省略 Authorization 头。
      if (apiKey.trim().isNotEmpty) {
        headers['Authorization'] = 'Bearer ${apiKey.trim()}';
      }
      return headers;
    }
    headers['Content-Type'] = _jsonContentType;
    if (apiKey.trim().isNotEmpty) {
      headers['Authorization'] = 'Bearer ${apiKey.trim()}';
    }
    return headers;
  }

  Future<http.Response> _send({
    required Uri uri,
    required String body,
    required String apiKey,
    required Duration timeout,
    required String timeoutMessage,
  }) async {
    _checkActive();
    if (body.length > 1024 * 1024 || utf8.encode(body).length > 1024 * 1024) {
      throw const LlmResponseFormatError('请求内容过长，请缩短后重试', retryable: false);
    }
    http.Response response;
    try {
      response = await _httpClient.request(
        'POST',
        uri,
        headers: _headersFor(apiKey),
        body: body,
        deadline: timeout,
      );
    } on TimeoutException {
      throw LlmNetworkError(timeoutMessage);
    } on SocketException catch (error) {
      if (isHostLookupFailure(error)) throw const LlmHostLookupError();
      throw const LlmNetworkError('网络不可用，请检查网络后重试');
    } on http.ClientException {
      throw const LlmNetworkError('网络请求失败');
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      throw LlmAuthError(
        'API Key 无效或未授权（HTTP ${response.statusCode}）',
        retryable: response.statusCode == 403,
      );
    }
    if (response.statusCode == 429) throw const LlmRateLimitError();
    if (response.statusCode >= 500) {
      throw LlmServerError('LLM 服务暂时不可用（HTTP ${response.statusCode}）');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw LlmServerError('LLM 服务请求失败（HTTP ${response.statusCode}）');
    }
    return response;
  }

  /// 流式 POST：返回 [http.StreamedResponse] 供调用方消费 `.stream`。
  /// 状态码 / 异常分类与 [_send] 对齐，且在消费 body 前即校验状态码。
  Future<http.StreamedResponse> _sendStream({
    required Uri uri,
    required String body,
    required String apiKey,
    required Duration timeout,
    required String timeoutMessage,
  }) async {
    _checkActive();
    if (body.length > 1024 * 1024 || utf8.encode(body).length > 1024 * 1024) {
      throw const LlmResponseFormatError('请求内容过长，请缩短后重试', retryable: false);
    }
    http.StreamedResponse response;
    try {
      final request = http.Request('POST', uri)
        ..headers.addAll(_headersFor(apiKey))
        ..body = body;
      response = await _httpClient.sendBounded(request, deadline: timeout);
    } on TimeoutException {
      throw LlmNetworkError(timeoutMessage);
    } on SocketException catch (error) {
      if (isHostLookupFailure(error)) throw const LlmHostLookupError();
      throw const LlmNetworkError('网络不可用，请检查网络后重试');
    } on http.ClientException {
      throw const LlmNetworkError('网络请求失败');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.stream.listen((_) {}).cancel();
    }
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw LlmAuthError(
        'API Key 无效或未授权（HTTP ${response.statusCode}）',
        retryable: response.statusCode == 403,
      );
    }
    if (response.statusCode == 429) throw const LlmRateLimitError();
    if (response.statusCode >= 500) {
      throw LlmServerError('LLM 服务暂时不可用（HTTP ${response.statusCode}）');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw LlmServerError('LLM 服务请求失败（HTTP ${response.statusCode}）');
    }
    return response;
  }

  /// Keep whole user turns, including their tool calls/results, within a finite budget.
  /// 视觉上下文需容纳 512 KiB 图片的 Base64 数据，完整请求仍限制为 1 MiB。
  static List<ChatMessage> boundedChatContext(
    List<ChatMessage> messages, {
    bool requiresVision = false,
  }) {
    const maxTextBytes = 256 * 1024;
    const maxVisionBytes = 768 * 1024;
    final maxBytes = requiresVision ? maxVisionBytes : maxTextBytes;
    const maxMessages = 100;
    if (messages.isEmpty) return const [];
    final starts = <int>[
      0,
      for (var i = 1; i < messages.length; i++)
        if (messages[i].role == ChatRole.user) i,
    ];
    var start = messages.length;
    var bytes = 0;
    for (var i = starts.length - 1; i >= 0; i--) {
      final group = messages.sublist(starts[i], start);
      final size = utf8
          .encode(jsonEncode(group.map((m) => m.toJson()).toList()))
          .length;
      if (bytes + size > maxBytes ||
          messages.length - starts[i] > maxMessages) {
        if (start == messages.length) {
          throw const LlmResponseFormatError(
            '本轮内容过长，请缩短问题或新建会话',
            retryable: false,
          );
        }
        break;
      }
      bytes += size;
      start = starts[i];
    }
    return messages.sublist(start);
  }

  /// 提取 `choices[0].message.content`；缺失或非 200 结构抛格式错误。
  String _extractAssistantContent(http.Response response) {
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const LlmResponseFormatError('模型响应不是有效 JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const LlmResponseFormatError('模型响应结构无效');
    }
    final choices = decoded['choices'];
    if (choices is! List<Object?> || choices.isEmpty) {
      final error = decoded['error'];
      if (error is Map<String, dynamic> && error['message'] is String) {
        throw const LlmResponseFormatError('模型服务返回错误，请稍后重试或请家长检查配置');
      }
      throw const LlmResponseFormatError('模型响应缺少 choices');
    }
    final choice = choices.first;
    if (choice is! Map<Object?, Object?>) {
      throw const LlmResponseFormatError('模型响应 choices 结构无效');
    }
    final finishReason = choice['finish_reason'];
    if (finishReason != null && finishReason != 'stop') {
      throw const LlmResponseFormatError('模型输出未完整结束，请重试');
    }
    final message = choice['message'];
    if (message is! Map<Object?, Object?>) {
      throw const LlmResponseFormatError('模型响应缺少 message');
    }
    final content = message['content']?.toString();
    if (content == null || content.trim().isEmpty) {
      throw const LlmResponseFormatError('模型输出内容为空');
    }
    return content;
  }

  /// 解析非流式工具调用响应：取 `choices[0].message` 的 `content`（可空）
  /// 与 `tool_calls`（可空数组）。与 [_extractAssistantContent] 的差别：
  /// 这里 content 允许为空（模型只发起工具调用时常如此），但 content 与
  /// tool_calls 不能同时为空（视为空回复，抛格式错误）。
  ChatCompletion _parseChatCompletion(http.Response response) {
    try {
      return _parseChatCompletionJson(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const LlmResponseFormatError('模型响应不是有效 JSON');
    }
  }

  ChatCompletion _parseChatCompletionJson(String text) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw const LlmResponseFormatError('模型响应不是有效 JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const LlmResponseFormatError('模型响应结构无效');
    }
    final choices = decoded['choices'];
    if (choices is! List<Object?> || choices.isEmpty) {
      final error = decoded['error'];
      if (error is Map<String, dynamic> && error['message'] is String) {
        throw const LlmResponseFormatError('模型服务返回错误，请稍后重试或请家长检查配置');
      }
      throw const LlmResponseFormatError('模型响应缺少 choices');
    }
    final choice = choices.first;
    if (choice is! Map<Object?, Object?>) {
      throw const LlmResponseFormatError('模型响应 choices 结构无效');
    }
    final message = choice['message'];
    if (message is! Map<Object?, Object?>) {
      throw const LlmResponseFormatError('模型响应缺少 message');
    }
    final rawContent = message['content'];
    final content = rawContent is String ? rawContent : null;
    final toolCalls = <ToolCall>[];
    final rawToolCalls = message['tool_calls'];
    if (rawToolCalls is List<Object?>) {
      for (final item in rawToolCalls) {
        final call = ToolCall.fromWire(item);
        if (call != null) toolCalls.add(call);
      }
    }
    if ((content == null || content.trim().isEmpty) && toolCalls.isEmpty) {
      throw const LlmResponseFormatError('模型输出内容为空');
    }
    final finishReason = choice['finish_reason'];
    if (toolCalls.isEmpty && finishReason != null && finishReason != 'stop') {
      throw const LlmResponseFormatError('模型输出未完整结束，请重试');
    }
    return ChatCompletion(content: content, toolCalls: toolCalls);
  }

  /// 从单条 SSE data payload 提取正文及结束原因。
  /// 跳过非 JSON、结构不符的心跳帧；明确的服务错误必须中止当前回答。
  static ({String? content, String? finishReason})? _extractTextStreamDelta(
    String payload,
  ) {
    Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    if (decoded['error'] != null) {
      throw const LlmStreamResponseError('模型服务返回错误，请稍后重试或请家长检查配置');
    }
    return _extractStreamDelta(decoded);
  }

  static ({String? content, String? finishReason})? _extractStreamDelta(
    Map<String, dynamic> decoded,
  ) {
    final choices = decoded['choices'];
    if (choices is! List<Object?> || choices.isEmpty) return null;
    final choice = choices.first;
    if (choice is! Map<Object?, Object?>) return null;
    final delta = choice['delta'];
    final finishReason = choice['finish_reason'];
    if (delta is! Map<Object?, Object?>) {
      return delta == null && finishReason is String
          ? (content: null, finishReason: finishReason)
          : null;
    }
    final content = delta['content'];
    if (content != null && content is! String) return null;
    return (
      content: content as String?,
      finishReason: finishReason is String ? finishReason : null,
    );
  }

  /// 容错解析草稿：剥 markdown code fence、截取首个 `[` 到末个 `]`，
  /// 按 index（1-based）与 skeleton 对齐；缺失/多余/字段非法即丢弃该题。
  List<LlmWordProblemDraft> _parseDrafts(
    String content,
    List<ProblemSkeleton> skeletons,
  ) {
    final jsonText = _extractJsonArray(content);
    Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException {
      throw const LlmResponseFormatError('模型输出不是有效 JSON 数组');
    }
    if (decoded is! List<Object?>) {
      throw const LlmResponseFormatError('模型输出不是 JSON 数组');
    }

    final draftsByIndex = <int, LlmWordProblemDraft>{};
    for (final item in decoded) {
      if (item is! Map<Object?, Object?>) continue;
      final index = item['index'];
      final text = item['text']?.toString();
      final unit = item['unit']?.toString();
      final explanation = item['explanation']?.toString();
      // index 兼容 int 与数字字符串（LLM 常见瑕疵 "index":"1"）；
      // 越界（含 < 1）的条目由下方与 skeleton 对齐时自然丢弃。
      final int parsedIndex;
      if (index is int) {
        parsedIndex = index;
      } else if (index is String && int.tryParse(index) != null) {
        parsedIndex = int.parse(index);
      } else {
        continue;
      }
      if (text == null || text.trim().isEmpty) continue;
      draftsByIndex[parsedIndex] = LlmWordProblemDraft(
        index: parsedIndex,
        text: text.trim(),
        unit: unit?.trim() ?? '',
        explanation: explanation?.trim() ?? '',
      );
    }

    final drafts = <LlmWordProblemDraft>[];
    for (var i = 0; i < skeletons.length; i++) {
      final draft = draftsByIndex[i + 1];
      if (draft != null) drafts.add(draft);
    }
    return drafts;
  }

  /// 剥 markdown code fence（```json ... ```）并截取首个 `[` 到末个 `]`。
  static String _extractJsonArray(String content) {
    var text = content.trim();
    // 剥 code fence：``` 或 ```json 开头、``` 结尾。
    final fencePattern = RegExp(r'^```[a-zA-Z]*\s*([\s\S]*?)\s*```$');
    final fenced = fencePattern.firstMatch(text);
    if (fenced != null) {
      text = fenced.group(1)!.trim();
    }
    final start = text.indexOf('[');
    final end = text.lastIndexOf(']');
    if (start < 0 || end <= start) {
      throw const LlmResponseFormatError('模型输出中未找到 JSON 数组');
    }
    return text.substring(start, end + 1);
  }
}
