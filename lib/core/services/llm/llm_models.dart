// lib/core/services/llm/llm_models.dart
//
// 层级：core/services/llm
// 职责：LLM 生成管线的轻量数据模型（草稿/批次结果）与错误分类。
//       纯 Dart，无 Hive/Flutter 依赖。

/// 预览文本载体；也兼容旧 LLM 自由草稿，不能据此认定题意正确。
class LlmWordProblemDraft {
  const LlmWordProblemDraft({
    required this.index,
    required this.text,
    required this.unit,
    required this.explanation,
  });

  /// 对应 skeleton 的序号（1-based）。
  final int index;

  /// 题面文本（新版由本地模板生成）。
  final String text;

  /// 答案单位（必须与本地所求量一致）。
  final String unit;

  /// 解题讲解（新版由本地数量关系推导）。
  final String explanation;
}

/// 一次批量生成的结果：草稿按 index 与 skeleton 对齐（缺失即丢弃）。
class LlmBatchResult {
  const LlmBatchResult({required this.drafts});

  final List<LlmWordProblemDraft> drafts;
}

/// 模型仅选择本地候选素材，不提供数学内容。
class LlmWordProblemSceneOption {
  const LlmWordProblemSceneOption({
    required this.sceneId,
    required this.variantId,
  });

  final String sceneId;
  final String variantId;
}

/// 模型仅选择本地候选素材，不提供数学内容。
class LlmWordProblemSceneChoice {
  const LlmWordProblemSceneChoice({
    required this.index,
    required this.sceneId,
    required this.variantId,
  });
  final int index;
  final String sceneId;
  final String variantId;
}

class LlmWordProblemSceneResult {
  LlmWordProblemSceneResult({
    required List<LlmWordProblemSceneChoice> choices,
    required this.requestCount,
  }) : choices = List.unmodifiable(choices);
  final List<LlmWordProblemSceneChoice> choices;
  final int requestCount;
}

class LlmGenerationCancelled extends LlmException {
  const LlmGenerationCancelled() : super('操作已取消');
}

/// 自由文本讲解结果（诗词讲解 / 算数题解析共用）。
///
/// 内容为模型原样输出的纯文本（已 trim），不做结构解析：讲解类输出
/// 无需 JSON 校验，直接呈现给用户。
class LlmExplainResult {
  const LlmExplainResult({required this.text});

  /// 讲解正文。保证非空（空输出在客户端抛 [LlmResponseFormatError]）。
  final String text;
}

/// LLM 服务异常基类。所有子类 message 不得包含 apiKey。
sealed class LlmException implements Exception {
  const LlmException(this.message, {this.retryable = false});

  final String message;
  final bool retryable;

  @override
  String toString() => '$runtimeType: $message';
}

/// 网络不可达 / 超时。
class LlmNetworkError extends LlmException {
  const LlmNetworkError(super.message, {super.retryable = true});
}

/// 同一服务地址下切模型不能修复 DNS，调用方可直接尝试其他已配置服务。
class LlmHostLookupError extends LlmNetworkError {
  const LlmHostLookupError() : super('无法解析模型服务地址，请检查网络或 DNS 后重试');
}

/// 鉴权失败（401 / 403）。
class LlmAuthError extends LlmException {
  const LlmAuthError(super.message, {super.retryable = false});
}

/// 服务端错误（5xx）。
class LlmServerError extends LlmException {
  const LlmServerError(super.message, {super.retryable = true});
}

/// 上游额度用尽或限流；可能通过 HTTP 429，也可能被包装为成功文本。
class LlmRateLimitError extends LlmException {
  const LlmRateLimitError()
    : super('模型服务额度已用尽或请求受限，请切换模型或稍后重试', retryable: true);
}

/// 响应格式错误（JSON 解析失败、结构非法）。
class LlmResponseFormatError extends LlmException {
  const LlmResponseFormatError(super.message, {super.retryable = true});
}

/// SSE 传输或协议未完整结束；完整文本调用可选择用普通响应重试。
/// 正常结束后的业务 JSON 校验失败、输出截断与内容过滤不属于此类。
class LlmStreamResponseError extends LlmResponseFormatError {
  const LlmStreamResponseError(super.message);
}

/// `GET /v1/models` 不可用（接口不支持 / 网络错误）。UI 退化手填。
class LlmModelsUnavailable extends LlmException {
  const LlmModelsUnavailable(super.message);
}
