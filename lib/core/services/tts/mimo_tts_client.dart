import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:poemath/core/services/bounded_http_client.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/tts/mimo_tts_catalog.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/worker_tts_client.dart';

final class MimoTtsConfig {
  const MimoTtsConfig({
    required this.base,
    required this.apiKey,
    this.model = kDefaultMimoTtsModel,
  });

  final Uri base;
  final String apiKey;
  final String model;

  bool get isComplete => base.host.isNotEmpty && apiKey.isNotEmpty;
}

enum MimoTtsErrorKind { authentication, request, response, network }

final class MimoTtsException implements Exception {
  const MimoTtsException(this.message, {required this.kind, this.statusCode});

  final String message;
  final MimoTtsErrorKind kind;
  final int? statusCode;

  @override
  String toString() => 'MimoTtsException: $message';
}

/// Xiaomi MiMo chat-completions TTS client.
///
/// Credentials are sent only in the `api-key` header. Request and response
/// bodies, which may contain user text, are never written to logs.
final class MimoTtsClient {
  MimoTtsClient({
    http.Client? httpClient,
    CloudUsageService? usage,
    this.requestTimeout = const Duration(seconds: 90),
    this.maxResponseBytes = 32 * 1024 * 1024,
  }) : _usage = usage ?? CloudUsageService.instance,
       _httpClient = BoundedHttpClient(
         httpClient ?? http.Client(),
         timeout: requestTimeout,
         maxResponseBytes: maxResponseBytes,
       ),
       _ownsHttpClient = httpClient == null;

  static const String defaultBaseUrl = 'https://api.xiaomimimo.com/v1';
  static const String _completionPath = 'chat/completions';
  static const String _jsonContentType = 'application/json; charset=utf-8';

  final BoundedHttpClient _httpClient;
  late final _catalogHttp = BoundedHttpClient(
    _httpClient.inner,
    timeout: const Duration(seconds: 20),
    maxResponseBytes: 2 * 1024 * 1024,
  );
  final CloudUsageService _usage;
  final bool _ownsHttpClient;
  final Duration requestTimeout;
  final int maxResponseBytes;
  int _requestGeneration = 0;

  static Uri normalizeBaseUrl(String raw) {
    final base = WorkerTtsClient.normalizeBaseUrl(raw);
    if (base.userInfo.isNotEmpty || base.hasQuery || base.hasFragment) {
      throw const FormatException('MiMo 服务地址不能包含用户名、查询参数或片段');
    }
    return base;
  }

  static Uri _completionUri(Uri base) {
    final path = base.path.replaceFirst(RegExp(r'/+$'), '');
    final joined = '$path/$_completionPath';
    return base.replace(path: joined, query: null, fragment: null);
  }

  Future<List<MimoTtsModel>> listModels({
    required Uri base,
    required String apiKey,
    Future<void>? abortTrigger,
  }) async {
    final normalized = normalizeBaseUrl(base.toString());
    if (apiKey.trim().isEmpty) {
      throw const MimoTtsException(
        '请先填写 MiMo API Key，再获取模型',
        kind: MimoTtsErrorKind.authentication,
      );
    }
    try {
      final path = normalized.path.replaceFirst(RegExp(r'/+$'), '');
      final request =
          http.AbortableRequest(
              'GET',
              normalized.replace(path: '$path/models'),
              abortTrigger: abortTrigger,
            )
            ..followRedirects = false
            ..headers.addAll(_headers(apiKey.trim()));
      final response = await http.Response.fromStream(
        await _catalogHttp.send(request),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _statusError(response.statusCode);
      }
      final json = jsonDecode(utf8.decode(response.bodyBytes));
      if (json is! Map<String, dynamic>) throw const FormatException('目录无效');
      return MimoTtsModel.parseCatalog(json);
    } on TimeoutException {
      throw const MimoTtsException(
        'MiMo 模型目录请求超时，请重试',
        kind: MimoTtsErrorKind.network,
      );
    } on SocketException {
      throw const MimoTtsException(
        '网络不可用，请检查网络后重试',
        kind: MimoTtsErrorKind.network,
      );
    } on http.ClientException {
      throw const MimoTtsException(
        'MiMo 模型目录请求已中断，请重试',
        kind: MimoTtsErrorKind.network,
      );
    } on FormatException {
      throw const MimoTtsException(
        'MiMo 模型目录响应无效或超过大小限制',
        kind: MimoTtsErrorKind.response,
      );
    }
  }

  Future<Uint8List> synthesizeWav({
    required MimoTtsConfig config,
    required String text,
    required String voice,
    String? paceInstruction,
  }) async {
    _validate(config, text, voice);
    final response = await _requestJson(
      config: config,
      text: text,
      voice: voice,
      format: 'wav',
      paceInstruction: paceInstruction,
      stream: false,
    );
    return _decodeWav(response);
  }

  /// Emits decoded mono PCM16LE chunks as the provider sends SSE events.
  Stream<Uint8List> streamPcm16({
    required MimoTtsConfig config,
    required String text,
    required String voice,
    String? paceInstruction,
  }) async* {
    _validate(config, text, voice);
    final generation = _requestGeneration;
    void checkCurrent() {
      if (generation != _requestGeneration) {
        throw http.RequestAbortedException(_completionUri(config.base));
      }
    }

    try {
      await _usage.reserve(CloudUsageKind.tts, check: checkCurrent);
      checkCurrent();
      final request = _request(
        config: config,
        text: text,
        voice: voice,
        format: 'pcm16',
        paceInstruction: paceInstruction,
        stream: true,
      )..headers['accept'] = 'text/event-stream';
      final response = await _httpClient.sendBounded(
        request,
        deadline: requestTimeout,
      );
      checkCurrent();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await http.Response.fromStream(response);
        throw _statusError(body.statusCode);
      }

      var eventData = StringBuffer();
      var receivedAudio = false;
      final lines = boundedLines(
        response.stream.transform(utf8.decoder),
        maxChars: 1024 * 1024,
      );
      await for (final line in lines) {
        checkCurrent();
        if (line.isEmpty) {
          final raw = eventData.toString().trimRight();
          eventData = StringBuffer();
          if (raw.isEmpty) continue;
          if (raw == '[DONE]') break;
          final chunk = _parseAudioEvent(raw);
          if (chunk != null) {
            receivedAudio = true;
            yield chunk;
          }
          continue;
        }
        if (line.startsWith(':')) continue;
        if (line.startsWith('data:')) {
          if (eventData.isNotEmpty) eventData.write('\n');
          final value = line.substring(5);
          eventData.write(value.startsWith(' ') ? value.substring(1) : value);
        }
      }
      if (eventData.isNotEmpty) {
        final raw = eventData.toString().trimRight();
        if (raw.isNotEmpty && raw != '[DONE]') {
          final chunk = _parseAudioEvent(raw);
          if (chunk != null) {
            receivedAudio = true;
            yield chunk;
          }
        }
      }
      if (!receivedAudio) {
        throw const MimoTtsException(
          'MiMo 服务没有返回可播放的音频',
          kind: MimoTtsErrorKind.response,
        );
      }
    } on MimoTtsException {
      rethrow;
    } on TimeoutException {
      throw const MimoTtsException(
        'MiMo 语音请求超时，请重试',
        kind: MimoTtsErrorKind.network,
      );
    } on SocketException {
      throw const MimoTtsException(
        '网络不可用，请检查网络后重试',
        kind: MimoTtsErrorKind.network,
      );
    } on http.ClientException {
      throw const MimoTtsException(
        'MiMo 网络请求失败，请检查服务地址和网络',
        kind: MimoTtsErrorKind.network,
      );
    } on FormatException {
      throw const MimoTtsException(
        'MiMo 服务返回了无效的流式音频数据',
        kind: MimoTtsErrorKind.response,
      );
    }
  }

  Future<void> verify(MimoTtsConfig config) async {
    await synthesizeWav(
      config: config,
      text: '你好',
      voice: kMimoChineseVoices.first.shortName,
    );
  }

  void cancelPending() {
    _requestGeneration++;
    _httpClient.cancelPending();
  }

  void close() {
    cancelPending();
    _catalogHttp.close();
    _httpClient.close();
    if (_ownsHttpClient) _httpClient.inner.close();
  }

  Future<http.Response> _requestJson({
    required MimoTtsConfig config,
    required String text,
    required String voice,
    required String format,
    required String? paceInstruction,
    required bool stream,
  }) async {
    final generation = _requestGeneration;
    void checkCurrent() {
      if (generation != _requestGeneration) {
        throw http.RequestAbortedException(_completionUri(config.base));
      }
    }

    try {
      await _usage.reserve(CloudUsageKind.tts, check: checkCurrent);
      checkCurrent();
      final response = await _httpClient.request(
        'POST',
        _completionUri(config.base),
        deadline: requestTimeout,
        headers: _headers(config.apiKey),
        body: jsonEncode(
          _body(
            model: config.model,
            text: text,
            voice: voice,
            format: format,
            paceInstruction: paceInstruction,
            stream: stream,
          ),
        ),
      );
      checkCurrent();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _statusError(response.statusCode);
      }
      return response;
    } on MimoTtsException {
      rethrow;
    } on TimeoutException {
      throw const MimoTtsException(
        'MiMo 语音请求超时，请重试',
        kind: MimoTtsErrorKind.network,
      );
    } on SocketException {
      throw const MimoTtsException(
        '网络不可用，请检查网络后重试',
        kind: MimoTtsErrorKind.network,
      );
    } on http.ClientException {
      throw const MimoTtsException(
        'MiMo 网络请求失败，请检查服务地址和网络',
        kind: MimoTtsErrorKind.network,
      );
    }
  }

  http.Request _request({
    required MimoTtsConfig config,
    required String text,
    required String voice,
    required String format,
    required String? paceInstruction,
    required bool stream,
  }) => http.Request('POST', _completionUri(config.base))
    ..headers.addAll(_headers(config.apiKey))
    ..body = jsonEncode(
      _body(
        model: config.model,
        text: text,
        voice: voice,
        format: format,
        paceInstruction: paceInstruction,
        stream: stream,
      ),
    );

  Map<String, String> _headers(String apiKey) => <String, String>{
    'api-key': apiKey,
    'content-type': _jsonContentType,
    'accept': 'application/json',
  };

  Map<String, Object> _body({
    required String model,
    required String text,
    required String voice,
    required String format,
    required String? paceInstruction,
    required bool stream,
  }) => <String, Object>{
    'model': model,
    'messages': <Map<String, String>>[
      if (paceInstruction != null && paceInstruction.trim().isNotEmpty)
        <String, String>{'role': 'user', 'content': paceInstruction.trim()},
      <String, String>{'role': 'assistant', 'content': text.trim()},
    ],
    'audio': <String, String>{'format': format, 'voice': voice},
    if (stream) 'stream': true,
  };

  void _validate(MimoTtsConfig config, String text, String voice) {
    if (!config.isComplete) {
      throw const MimoTtsException(
        'MiMo 服务地址或 API Key 未填写完整',
        kind: MimoTtsErrorKind.authentication,
      );
    }
    if (!isMimoTtsModelId(config.model)) {
      throw const MimoTtsException(
        '请选择或输入有效的 MiMo 语音模型 ID',
        kind: MimoTtsErrorKind.request,
      );
    }
    final unavailable = mimoTtsModelUnavailableReason(config.model);
    if (unavailable != null) {
      throw MimoTtsException(unavailable, kind: MimoTtsErrorKind.request);
    }
    if (text.trim().isEmpty) {
      throw const MimoTtsException('合成文本不能为空', kind: MimoTtsErrorKind.request);
    }
    if (voice.trim().isEmpty) {
      throw const MimoTtsException(
        '请选择 MiMo 预置音色',
        kind: MimoTtsErrorKind.request,
      );
    }
  }

  Uint8List _decodeWav(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _statusError(response.statusCode);
    }
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<Object?, Object?>) {
        throw const FormatException('response root');
      }
      final choices = decoded['choices'];
      if (choices is! List<Object?> || choices.isEmpty) {
        throw const FormatException('choices');
      }
      final first = choices.first;
      if (first is! Map<Object?, Object?>) {
        throw const FormatException('choice');
      }
      final message = first['message'];
      final audio = message is Map<Object?, Object?> ? message['audio'] : null;
      final data = audio is Map<Object?, Object?> ? audio['data'] : null;
      if (data is! String || data.isEmpty) {
        throw const FormatException('audio.data');
      }
      final bytes = base64Decode(data);
      if (!_looksLikeWav(bytes)) throw const FormatException('wav');
      return Uint8List.fromList(bytes);
    } on FormatException {
      throw const MimoTtsException(
        'MiMo 服务返回了无效的 WAV 音频数据',
        kind: MimoTtsErrorKind.response,
      );
    }
  }

  Uint8List? _parseAudioEvent(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<Object?, Object?>) {
        throw const FormatException('event root');
      }
      if (decoded.containsKey('error')) {
        throw const MimoTtsException(
          'MiMo 流式合成失败，请检查配置后重试',
          kind: MimoTtsErrorKind.response,
        );
      }
      final choices = decoded['choices'];
      if (choices is! List<Object?> || choices.isEmpty) return null;
      final first = choices.first;
      if (first is! Map<Object?, Object?>) {
        throw const FormatException('choice');
      }
      final delta = first['delta'];
      final audio = delta is Map<Object?, Object?> ? delta['audio'] : null;
      if (audio == null) return null;
      if (audio is! Map<Object?, Object?>) {
        throw const FormatException('audio');
      }
      final data = audio['data'];
      if (data == null) return null;
      if (data is! String || data.isEmpty) {
        throw const FormatException('audio.data');
      }
      return Uint8List.fromList(base64Decode(data));
    } on MimoTtsException {
      rethrow;
    } on FormatException {
      rethrow;
    }
  }

  MimoTtsException _statusError(int statusCode) => switch (statusCode) {
    401 => MimoTtsException(
      'MiMo API Key 无效或已失效',
      kind: MimoTtsErrorKind.authentication,
      statusCode: statusCode,
    ),
    403 => MimoTtsException(
      'MiMo API Key 无权访问该模型',
      kind: MimoTtsErrorKind.authentication,
      statusCode: statusCode,
    ),
    400 => MimoTtsException(
      'MiMo 请求参数无效，请检查模型、音色或服务地址',
      kind: MimoTtsErrorKind.request,
      statusCode: statusCode,
    ),
    _ => MimoTtsException(
      'MiMo 服务暂时不可用（HTTP $statusCode）',
      kind: MimoTtsErrorKind.response,
      statusCode: statusCode,
    ),
  };

  bool _looksLikeWav(List<int> bytes) =>
      bytes.length >= 44 &&
      ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
      ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WAVE';
}

/// MiMo accepts a natural-language pace direction instead of a numeric rate.
/// The shared slider's neutral value is 0.5; adjacent values remain natural,
/// while the outer values add a clearer slow/fast instruction.
String? mimoPaceInstructionFor(double speed) {
  final value = speed.clamp(0.1, 1.0);
  if (value <= 0.2) return '请明显放慢语速，清晰、从容地朗读。';
  if (value <= 0.4) return '请比自然语速稍慢，清晰地朗读。';
  if (value < 0.6) return null;
  if (value < 0.8) return '请比自然语速稍快，保持清晰地朗读。';
  return '请适当加快语速，清晰、连贯地朗读。';
}
