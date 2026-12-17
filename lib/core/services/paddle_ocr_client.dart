import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:poemath/core/services/bounded_http_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';

const _paddleOcrJobsEndpoint =
    'https://paddleocr.aistudio-app.com/api/v2/ocr/jobs';

typedef PaddleOcrSentenceRecognizer = Future<String> Function({
  required Uint8List imageBytes,
  required String token,
  required PaddleOcrModel model,
  required PaddleOcrCancelToken cancelToken,
});

enum PaddleOcrFailure {
  noText,
  timeout,
  network,
  credentials,
  rateLimited,
  invalidResult,
  service,
}

final class PaddleOcrException implements Exception {
  const PaddleOcrException(
    this.message, [
    this.failure = PaddleOcrFailure.service,
  ]);

  final String message;
  final PaddleOcrFailure failure;

  @override
  String toString() => 'PaddleOcrException: $message';
}

/// One OCR attempt owns its cancellation state across upload, polling and fetch.
final class PaddleOcrCancelToken {
  final _cancelled = Completer<void>();
  bool _isCancelled = false;

  bool get isCancelled => _isCancelled;
  Future<void> get abortTrigger => _cancelled.future;

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    _cancelled.complete();
  }

  void check() {
    if (_isCancelled) throw const PaddleOcrException('识别请求已取消');
  }

  Future<T> wait<T>(Future<T> operation) async {
    final value = await Future.any<T>([
      operation,
      abortTrigger.then<T>((_) => throw const PaddleOcrException('识别请求已取消')),
    ]);
    check();
    return value;
  }
}

/// PaddleOCR AI Studio async API client.
///
/// The token is supplied per request and is never retained or logged.
final class PaddleOcrClient {
  PaddleOcrClient({http.Client? httpClient})
    : this._(httpClient ?? http.Client(), ownsClient: httpClient == null);

  PaddleOcrClient._(http.Client client, {required this._ownsClient})
    : _httpClient = client,
      _bounded = BoundedHttpClient(
        client,
        timeout: const Duration(seconds: 18),
        maxResponseBytes: 2 * 1024 * 1024,
      );

  final http.Client _httpClient;
  final bool _ownsClient;
  final BoundedHttpClient _bounded;
  static const _pollInterval = Duration(seconds: 3);
  static const _maxWait = Duration(seconds: 75);
  static const maxImageBytes = 5 * 1024 * 1024;

  Future<String> recognizeSentence({
    required Uint8List imageBytes,
    required String token,
    PaddleOcrModel model = PaddleOcrModel.defaultModel,
    required PaddleOcrCancelToken cancelToken,
    bool singleCharacter = false,
  }) async {
    if (imageBytes.isEmpty || imageBytes.length > maxImageBytes) {
      throw const PaddleOcrException('书写图片为空或超出大小限制');
    }
    final normalizedToken = token.trim();
    if (normalizedToken.isEmpty) {
      throw const PaddleOcrException(
        'PaddleOCR Token 未配置',
        PaddleOcrFailure.credentials,
      );
    }
    cancelToken.check();
    final startedAt = DateTime.now();

    try {
      final jobId = await _submitJob(
        imageBytes: imageBytes,
        token: normalizedToken,
        model: model,
        cancelToken: cancelToken,
        singleCharacter: singleCharacter,
      );
      final resultUrl = await _waitForResult(
        jobId: jobId,
        token: normalizedToken,
        startedAt: startedAt,
        cancelToken: cancelToken,
      );
      final jsonl = await _getJsonl(resultUrl, cancelToken);
      final text = _recognizedTextFromJsonl(jsonl, model);
      if (text.trim().isEmpty) {
        throw const PaddleOcrException(
          'PaddleOCR 没有识别出文字',
          PaddleOcrFailure.noText,
        );
      }
      cancelToken.check();
      return text;
    } on PaddleOcrException {
      rethrow;
    } on Object {
      cancelToken.check();
      throw const PaddleOcrException(
        'PaddleOCR 网络请求失败',
        PaddleOcrFailure.network,
      );
    }
  }

  Future<String> _submitJob({
    required Uint8List imageBytes,
    required String token,
    required PaddleOcrModel model,
    required PaddleOcrCancelToken cancelToken,
    required bool singleCharacter,
  }) async {
    final uri = Uri.parse(_paddleOcrJobsEndpoint);
    final boundary = 'poemath-${DateTime.now().microsecondsSinceEpoch}';
    final request =
        http.AbortableRequest(
            'POST',
            uri,
            abortTrigger: cancelToken.abortTrigger,
          )
          ..followRedirects = false
          ..headers.addAll({
            'Authorization': 'Bearer $token',
            'Content-Type': 'multipart/form-data; boundary=$boundary',
          })
          ..bodyBytes = _multipartBody(
            boundary,
            imageBytes,
            model,
            singleCharacter,
          );

    final response = await _send(request, cancelToken);
    final payload = _decodeObject(response.body);
    _requireSuccessCode(payload);
    final data = payload['data'];
    final jobId = data is Map<String, dynamic> ? data['jobId'] : null;
    if (response.statusCode != 200 || jobId is! String || jobId.isEmpty) {
      throw const PaddleOcrException('PaddleOCR 未能创建识别任务');
    }
    return jobId;
  }

  Future<Uri> _waitForResult({
    required String jobId,
    required String token,
    required DateTime startedAt,
    required PaddleOcrCancelToken cancelToken,
  }) async {
    final jobUri = Uri.https(
      'paddleocr.aistudio-app.com',
      '/api/v2/ocr/jobs/${Uri.encodeComponent(jobId)}',
    );
    while (DateTime.now().difference(startedAt) < _maxWait) {
      cancelToken.check();
      final request =
          http.AbortableRequest(
              'GET',
              jobUri,
              abortTrigger: cancelToken.abortTrigger,
            )
            ..followRedirects = false
            ..headers['Authorization'] = 'Bearer $token';
      final response = await _send(request, cancelToken);
      final payload = _decodeObject(response.body);
      _requireSuccessCode(payload);
      if (response.statusCode != 200) {
        throw const PaddleOcrException('PaddleOCR 任务查询失败');
      }
      final data = payload['data'];
      if (data is! Map<String, dynamic>) {
        throw const PaddleOcrException('PaddleOCR 返回了无效的任务状态');
      }
      switch (data['state']) {
        case 'pending':
        case 'running':
          await cancelToken.wait(Future<void>.delayed(_pollInterval));
          break;
        case 'failed':
          throw const PaddleOcrException('PaddleOCR 识别任务失败');
        case 'done':
          final resultUrl = data['resultUrl'];
          final jsonUrl = resultUrl is Map<String, dynamic>
              ? resultUrl['jsonUrl']
              : null;
          if (jsonUrl is! String) {
            throw const PaddleOcrException('PaddleOCR 结果地址无效');
          }
          final uri = Uri.tryParse(jsonUrl);
          if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
            throw const PaddleOcrException('PaddleOCR 结果地址不安全');
          }
          return uri;
        default:
          throw const PaddleOcrException('PaddleOCR 返回了未知任务状态');
      }
    }
    throw const PaddleOcrException('PaddleOCR 识别超时', PaddleOcrFailure.timeout);
  }

  Future<String> _getJsonl(Uri uri, PaddleOcrCancelToken cancelToken) async {
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: cancelToken.abortTrigger,
    )..followRedirects = false;
    final response = await _send(request, cancelToken);
    if (response.statusCode != 200) {
      throw const PaddleOcrException('PaddleOCR 结果下载失败');
    }
    try {
      return utf8.decode(response.bodyBytes);
    } on FormatException {
      throw const PaddleOcrException(
        'PaddleOCR 结果编码无效',
        PaddleOcrFailure.invalidResult,
      );
    }
  }

  Future<http.Response> _send(
    http.AbortableRequest request,
    PaddleOcrCancelToken cancelToken,
  ) async {
    try {
      final response = await _bounded.sendBounded(
        request,
        deadline: const Duration(seconds: 18),
      );
      final result = await http.Response.fromStream(response);
      cancelToken.check();
      if (request.url.host == 'paddleocr.aistudio-app.com') {
        if (result.statusCode == 401 || result.statusCode == 403) {
          throw const PaddleOcrException(
            'PaddleOCR 授权失败',
            PaddleOcrFailure.credentials,
          );
        }
        if (result.statusCode == 429) {
          throw const PaddleOcrException(
            'PaddleOCR 请求受限',
            PaddleOcrFailure.rateLimited,
          );
        }
      }
      return result;
    } on PaddleOcrException {
      rethrow;
    } on TimeoutException {
      cancelToken.check();
      throw const PaddleOcrException(
        'PaddleOCR 请求超时',
        PaddleOcrFailure.timeout,
      );
    } on http.RequestAbortedException {
      cancelToken.check();
      throw const PaddleOcrException('PaddleOCR 请求已中止');
    } on Object {
      cancelToken.check();
      throw const PaddleOcrException(
        'PaddleOCR 网络请求失败',
        PaddleOcrFailure.network,
      );
    }
  }

  Map<String, dynamic> _decodeObject(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) return decoded;
    } on FormatException {
      // The caller receives a static message that cannot reveal server data.
    }
    throw const PaddleOcrException(
      'PaddleOCR 返回了无效数据',
      PaddleOcrFailure.invalidResult,
    );
  }

  void _requireSuccessCode(Map<String, dynamic> payload) {
    final code = payload['code'];
    if (code is num && code != 0) {
      throw const PaddleOcrException('PaddleOCR 请求未成功');
    }
  }

  String _recognizedTextFromJsonl(String jsonl, PaddleOcrModel model) {
    const invalidResult = PaddleOcrException(
      'PaddleOCR 结果格式无效',
      PaddleOcrFailure.invalidResult,
    );
    final recognized = <String>[];
    final isTextOcr = model == PaddleOcrModel.ppOcrV5;
    final resultKey = isTextOcr ? 'ocrResults' : 'layoutParsingResults';
    for (final line in const LineSplitter().convert(jsonl)) {
      if (line.trim().isEmpty) continue;
      try {
        final record = jsonDecode(line);
        final result = record is Map<String, dynamic> ? record['result'] : null;
        final pages = result is Map<String, dynamic> ? result[resultKey] : null;
        if (pages is! List<Object?>) {
          throw invalidResult;
        }
        for (final page in pages) {
          final lines = switch ((isTextOcr, page)) {
            (
              true,
              {'prunedResult': {'rec_texts': final List<Object?> texts}},
            ) =>
              texts,
            (false, {'markdown': {'text': final String text}}) => [text],
            _ => throw invalidResult,
          };
          for (final text in lines) {
            if (text is! String) {
              throw invalidResult;
            }
            if (text.trim().isNotEmpty) recognized.add(text);
          }
        }
      } on FormatException {
        throw invalidResult;
      }
    }
    return recognized.join('\n');
  }

  Uint8List _multipartBody(
    String boundary,
    Uint8List imageBytes,
    PaddleOcrModel model,
    bool singleCharacter,
  ) {
    final bytes = BytesBuilder(copy: false);
    void field(String name, String value) {
      bytes.add(utf8.encode('--$boundary\r\n'));
      bytes.add(
        utf8.encode('Content-Disposition: form-data; name="$name"\r\n\r\n'),
      );
      bytes.add(utf8.encode('$value\r\n'));
    }

    field('model', model.id);
    field(
      'optionalPayload',
      jsonEncode({
        'useDocOrientationClassify': false,
        'useDocUnwarping': false,
        if (model == PaddleOcrModel.ppOcrV5)
          'useTextlineOrientation': false
        else
          'useChartRecognition': false,
        // 单字画布本身就是一个文字区域。普通相册或拍照测试保留版面解析。
        if (singleCharacter && model.isVisionLanguage) ...{
          'useLayoutDetection': false,
          'promptLabel': 'ocr',
          'visualize': false,
        },
      }),
    );
    bytes.add(utf8.encode('--$boundary\r\n'));
    bytes.add(
      utf8.encode(
        'Content-Disposition: form-data; name="file"; filename="sentence.png"\r\n'
        'Content-Type: image/png\r\n\r\n',
      ),
    );
    bytes.add(imageBytes);
    bytes.add(utf8.encode('\r\n--$boundary--\r\n'));
    return bytes.takeBytes();
  }

  void close() {
    _bounded.close();
    if (_ownsClient) _httpClient.close();
  }
}
