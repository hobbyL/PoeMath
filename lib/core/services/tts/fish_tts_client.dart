import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:poemath/core/services/bounded_http_client.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/tts/fish_tts_catalog.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/worker_tts_client.dart';

const kDefaultFishTtsModel = 's3-pro-free';

final class FishTtsConfig {
  const FishTtsConfig({
    required this.base,
    required this.apiKey,
    this.model = kDefaultFishTtsModel,
  });

  final Uri base;
  final String apiKey;
  final String model;
}

enum FishTtsErrorKind { authentication, request, quota, response, network }

final class FishTtsException implements Exception {
  const FishTtsException(this.message, {required this.kind, this.statusCode});

  final String message;
  final FishTtsErrorKind kind;
  final int? statusCode;

  @override
  String toString() => 'FishTtsException: $message';
}

/// Fish uses a voice ID rather than a fixed language-specific voice catalog.
WorkerTtsVoice fishTtsVoice(
  String referenceId, {
  bool english = false,
  String? name,
}) => WorkerTtsVoice(
  shortName: referenceId.trim(),
  localName: referenceId.trim().isEmpty
      ? '默认音色'
      : (name?.trim().isNotEmpty ?? false)
      ? name!.trim()
      : referenceId.trim(),
  gender: '',
  locale: english ? 'en-US' : 'zh-CN',
  styleList: const ['general'],
);

/// The shared slider uses 0.5 for normal; Fish accepts a 0.5–2.0 multiplier.
double fishSpeedFor(double speed) {
  final value = speed.clamp(0.1, 1.0);
  return value <= 0.5 ? 0.5 + (value - 0.1) / 0.8 : 1 + (value - 0.5) * 2;
}

/// Bounded, cancellable MP3 synthesis. No credentials or response bodies log.
final class FishTtsClient {
  FishTtsClient({
    http.Client? httpClient,
    CloudUsageService? usage,
    this.requestTimeout = const Duration(seconds: 90),
    int maxResponseBytes = 32 * 1024 * 1024,
  }) : _usage = usage ?? CloudUsageService.instance,
       _ownsHttpClient = httpClient == null,
       _http = BoundedHttpClient(
         httpClient ?? http.Client(),
         timeout: requestTimeout,
         maxResponseBytes: maxResponseBytes,
       );

  static const defaultBaseUrl = 'https://api.fish.audio/v1';
  final BoundedHttpClient _http;
  // Catalog cancellation is independent from audio stop/preview operations.
  late final _catalogHttp = BoundedHttpClient(
    _http.inner,
    timeout: const Duration(seconds: 20),
    maxResponseBytes: 2 * 1024 * 1024,
  );
  final CloudUsageService _usage;
  final bool _ownsHttpClient;
  final Duration requestTimeout;
  int _generation = 0;

  static Uri normalizeBaseUrl(String raw) {
    final base = WorkerTtsClient.normalizeBaseUrl(raw);
    if (base.userInfo.isNotEmpty || base.hasQuery || base.hasFragment) {
      throw const FormatException('Fish Audio 地址不能包含用户名、查询参数或片段');
    }
    // Accept the official root as well as its /v1 API base.
    return base.path.isEmpty ? base.replace(path: '/v1') : base;
  }

  static Uri _catalogUri(Uri base, String path, Map<String, String> query) {
    final normalized = normalizeBaseUrl(base.toString());
    final prefix = normalized.path.replaceFirst(RegExp(r'/v1$'), '');
    return normalized.replace(path: '$prefix/$path', queryParameters: query);
  }

  /// Public catalog: fetching it does not validate or transmit an API key.
  Future<List<FishTtsModel>> listModels(
    Uri base, {
    Future<void>? abortTrigger,
  }) async {
    final json = await _catalogJson(
      _catalogUri(base, 'compat/api/v1/models', {
        'output_modalities': 'speech',
      }),
      abortTrigger: abortTrigger,
    );
    try {
      return FishTtsModel.parseCatalog(json);
    } on FormatException {
      throw const FishTtsException(
        'Fish Audio 模型目录格式无效，请重试',
        kind: FishTtsErrorKind.response,
      );
    }
  }

  Future<FishTtsVoicePage> listVoices({
    required FishTtsConfig config,
    String language = 'zh',
    String query = '',
    int page = 1,
    int pageSize = 20,
    bool owned = false,
    Future<void>? abortTrigger,
  }) async {
    if (config.apiKey.trim().isEmpty) {
      throw const FishTtsException(
        '请先保存 Fish Audio API Key，再获取音色',
        kind: FishTtsErrorKind.authentication,
      );
    }
    if (page < 1 || pageSize < 1 || pageSize > 100) {
      throw const FormatException('音色分页参数无效');
    }
    final json = await _catalogJson(
      _catalogUri(config.base, 'model', {
        'page_number': '$page',
        'page_size': '$pageSize',
        'language': language,
        'self': '$owned',
        'sort_by': 'score',
        if (query.trim().isNotEmpty) 'title': query.trim(),
      }),
      apiKey: config.apiKey,
      abortTrigger: abortTrigger,
    );
    try {
      return FishTtsVoicePage.fromJson(
        json,
        language: language,
        page: page,
        pageSize: pageSize,
      );
    } on FormatException {
      throw const FishTtsException(
        'Fish Audio 音色目录格式无效，请重试',
        kind: FishTtsErrorKind.response,
      );
    }
  }

  Future<Map<String, dynamic>> _catalogJson(
    Uri uri, {
    String? apiKey,
    Future<void>? abortTrigger,
  }) async {
    try {
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: abortTrigger)
            ..followRedirects = false
            ..headers['Accept'] = 'application/json';
      if (apiKey != null) request.headers['Authorization'] = 'Bearer $apiKey';
      final response = await http.Response.fromStream(
        await _catalogHttp.send(request),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _statusError(response.statusCode);
      }
      final json = jsonDecode(utf8.decode(response.bodyBytes));
      if (json is! Map<String, dynamic>) throw const FormatException('目录无效');
      return json;
    } on TimeoutException {
      throw const FishTtsException(
        'Fish Audio 目录请求超时，请重试',
        kind: FishTtsErrorKind.network,
      );
    } on SocketException {
      throw const FishTtsException(
        '网络不可用，请检查网络后重试',
        kind: FishTtsErrorKind.network,
      );
    } on http.ClientException {
      throw const FishTtsException(
        'Fish Audio 目录请求已中断，请重试',
        kind: FishTtsErrorKind.network,
      );
    } on FormatException {
      throw const FishTtsException(
        'Fish Audio 目录响应无效或超过大小限制',
        kind: FishTtsErrorKind.response,
      );
    }
  }

  Future<Uint8List> synthesize({
    required FishTtsConfig config,
    required String text,
    String referenceId = '',
    double speed = 0.5,
  }) async {
    final base = normalizeBaseUrl(config.base.toString());
    if (config.apiKey.trim().isEmpty) {
      throw const FishTtsException(
        '请先填写 Fish Audio API Key',
        kind: FishTtsErrorKind.authentication,
      );
    }
    if (!isFishTtsModelId(config.model) || text.trim().isEmpty) {
      throw const FishTtsException(
        '请选择有效的语音模型，并填写朗读文本',
        kind: FishTtsErrorKind.request,
      );
    }
    final generation = _generation;
    final uri = base.replace(path: '${base.path}/tts');
    void checkCurrent() {
      if (generation != _generation) throw http.RequestAbortedException(uri);
    }

    try {
      await _usage.reserve(CloudUsageKind.tts, check: checkCurrent);
      checkCurrent();
      final response = await _http.request(
        'POST',
        uri,
        followRedirects: false,
        headers: {
          'Authorization': 'Bearer ${config.apiKey}',
          'Content-Type': 'application/json; charset=utf-8',
          'Accept': 'audio/mpeg',
          'model': config.model,
        },
        body: jsonEncode({
          'text': text,
          'format': 'mp3',
          'latency': 'normal',
          'prosody': {'speed': fishSpeedFor(speed)},
          if (referenceId.trim().isNotEmpty) 'reference_id': referenceId.trim(),
        }),
      );
      checkCurrent();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _statusError(response.statusCode);
      }
      final type = (response.headers['content-type'] ?? '')
          .split(';')
          .first
          .trim()
          .toLowerCase();
      final bytes = response.bodyBytes;
      final mp3 =
          bytes.length >= 3 &&
          ((bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) ||
              (bytes[0] == 0xff && bytes[1] & 0xe0 == 0xe0));
      if (!mp3 ||
          !{
            'audio/mpeg',
            'audio/mp3',
            'application/octet-stream',
          }.contains(type)) {
        throw const FishTtsException(
          'Fish Audio 没有返回有效的 MP3 音频',
          kind: FishTtsErrorKind.response,
        );
      }
      return bytes;
    } on TimeoutException {
      throw const FishTtsException(
        'Fish Audio 请求超时，请重试',
        kind: FishTtsErrorKind.network,
      );
    } on SocketException {
      throw const FishTtsException(
        '网络不可用，请检查网络后重试',
        kind: FishTtsErrorKind.network,
      );
    } on http.ClientException {
      throw const FishTtsException(
        'Fish Audio 请求已中断或网络不可用',
        kind: FishTtsErrorKind.network,
      );
    } on FormatException {
      throw const FishTtsException(
        'Fish Audio 音频响应无效或超过大小限制',
        kind: FishTtsErrorKind.response,
      );
    }
  }

  Future<void> verify(FishTtsConfig config) async {
    await synthesize(config: config, text: '你好');
  }

  void cancelPending() {
    _generation++;
    _http.cancelPending();
  }

  void close() {
    cancelPending();
    _http.close();
    _catalogHttp.close();
    if (_ownsHttpClient) _http.inner.close();
  }

  FishTtsException _statusError(int status) {
    final (message, kind) = switch (status) {
      401 => (
        'Fish Audio API Key 无效，请检查后重新验证',
        FishTtsErrorKind.authentication,
      ),
      403 => ('Fish Audio API Key 无权使用此模型或音色', FishTtsErrorKind.authentication),
      402 => ('Fish Audio 当前模型额度不可用，请检查账号余额或选择免费模型', FishTtsErrorKind.quota),
      429 => ('Fish Audio 请求过于频繁，请稍后重试', FishTtsErrorKind.quota),
      400 ||
      404 ||
      422 => ('Fish Audio 模型或音色 ID 无效，请检查配置', FishTtsErrorKind.request),
      _ => (
        'Fish Audio 服务暂时不可用（HTTP $status），请稍后重试',
        FishTtsErrorKind.response,
      ),
    };
    return FishTtsException(message, kind: kind, statusCode: status);
  }
}
