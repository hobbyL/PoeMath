import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';

final class _FunctionClient extends http.BaseClient {
  _FunctionClient(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  handler;
  final requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return handler(request);
  }
}

http.StreamedResponse _jsonResponse(
  http.BaseRequest request,
  Object payload, {
  int statusCode = 200,
}) => http.StreamedResponse(
  Stream.value(utf8.encode(jsonEncode(payload))),
  statusCode,
  request: request,
  headers: const {'content-type': 'application/json; charset=utf-8'},
);

_FunctionClient _completedJob(Map<String, Object?> result) =>
    _FunctionClient((request) async {
      if (request.method == 'POST') {
        return _jsonResponse(request, {
          'code': 0,
          'data': {'jobId': 'job-1'},
        });
      }
      if (request.url.path.endsWith('/job-1')) {
        return _jsonResponse(request, {
          'code': 0,
          'data': {
            'state': 'done',
            'resultUrl': {'jsonUrl': 'https://result.example.test/line.jsonl'},
          },
        });
      }
      return http.StreamedResponse(
        Stream.value(utf8.encode('${jsonEncode({'result': result})}\n')),
        200,
        request: request,
      );
    });

void main() {
  test('试卷识别保留 PP-OCRv5 文本区域坐标供题目来源定位', () async {
    final client = _completedJob({
      'ocrResults': [
        {
          'prunedResult': {
            'rec_texts': ['12 + 3 = 15'],
            'dt_polys': [
              [
                [10, 20],
                [180, 20],
                [180, 50],
                [10, 50],
              ],
            ],
          },
        },
      ],
    });
    final api = PaddleOcrClient(httpClient: client);
    addTearDown(api.close);

    final result = await api.recognizeDocument(
      imageBytes: Uint8List.fromList([1]),
      token: 'worksheet-token',
      model: PaddleOcrModel.ppOcrV5,
      cancelToken: PaddleOcrCancelToken(),
    );

    expect(result.text, '12 + 3 = 15');
    expect(result.blocks.single['text'], '12 + 3 = 15');
    expect(result.blocks.single['polygon'], [
      [10, 20],
      [180, 20],
      [180, 50],
      [10, 50],
    ]);
  });

  test('提交句子图片、轮询任务并解析 JSONL Markdown', () async {
    final client = _completedJob({
      'layoutParsingResults': [
        {
          'markdown': {'text': '床前 明月\n光。'},
        },
      ],
    });
    final clientUnderTest = PaddleOcrClient(httpClient: client);
    addTearDown(clientUnderTest.close);

    final recognized = await clientUnderTest.recognizeSentence(
      imageBytes: Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10]),
      token: 'Bearer family-token',
      cancelToken: PaddleOcrCancelToken(),
    );

    expect(recognized, '床前 明月\n光。');
    expect(client.requests, hasLength(3));
    final upload = client.requests.first as http.Request;
    expect(
      upload.url.toString(),
      'https://paddleocr.aistudio-app.com/api/v2/ocr/jobs',
    );
    expect(upload.headers['authorization'], 'Bearer family-token');
    expect(upload.headers['content-type'], contains('multipart/form-data'));
    final body = utf8.decode(upload.bodyBytes, allowMalformed: true);
    expect(body, contains('PaddleOCR-VL-1.8'));
    expect(body, contains('optionalPayload'));
    expect(body, isNot(contains('useLayoutDetection')));
    expect(body, isNot(contains('promptLabel')));
    expect(body, contains('filename="sentence.png"'));
    expect(client.requests[1].headers['authorization'], 'Bearer family-token');
    expect(client.requests[2].headers.containsKey('authorization'), isFalse);
  });

  for (final model in PaddleOcrModel.values) {
    test('单字核对仅对支持的模型关闭版面检测 $model', () async {
      final client = _completedJob({
        if (model == PaddleOcrModel.ppOcrV5)
          'ocrResults': [
            {
              'prunedResult': {
                'rec_texts': ['知'],
              },
            },
          ]
        else
          'layoutParsingResults': [
            {
              'markdown': {'text': '知'},
            },
          ],
      });
      final api = PaddleOcrClient(httpClient: client);
      addTearDown(api.close);
      final result = await api.recognizeSentence(
        imageBytes: Uint8List.fromList([1]),
        token: 'test-token',
        model: model,
        singleCharacter: true,
        cancelToken: PaddleOcrCancelToken(),
      );
      expect(result, '知');
      expect(client.requests.where((r) => r.method == 'POST'), hasLength(1));
      final body = utf8.decode(
        (client.requests.first as http.Request).bodyBytes,
      );
      final isVl = model.id.startsWith('PaddleOCR-VL');
      expect(body.contains('"useLayoutDetection":false'), isVl);
      expect(body.contains('"promptLabel":"ocr"'), isVl);
      expect(body, isNot(contains('知')));
    });

    test('${model.id} 提交所选模型和对应参数，按返回顺序读取文字', () async {
      final isOcr = model == PaddleOcrModel.ppOcrV5;
      final client = _completedJob({
        if (isOcr)
          'ocrResults': [
            {
              'prunedResult': {
                'rec_texts': ['床前', '明月光'],
              },
            },
          ]
        else
          'layoutParsingResults': [
            {
              'markdown': {'text': '床前明月光'},
            },
          ],
      });
      final recognizer = PaddleOcrClient(httpClient: client);
      addTearDown(recognizer.close);
      final recognized = await recognizer.recognizeSentence(
        imageBytes: Uint8List.fromList([1]),
        token: 'family-token',
        model: model,
        cancelToken: PaddleOcrCancelToken(),
      );
      expect(recognized, isOcr ? '床前\n明月光' : '床前明月光');
      final request = client.requests.first as http.Request;
      final body = utf8.decode(request.bodyBytes);
      expect(body, contains('name="model"\r\n\r\n${model.id}\r\n'));
      expect(body.contains('"useTextlineOrientation":false'), isOcr);
      expect(body.contains('"useChartRecognition":false'), !isOcr);
    });
  }

  test('PP-OCRv5 结果为空、字段不匹配或文本残缺时拒绝判分', () async {
    for (final result in <Map<String, Object?>>[
      {
        'layoutParsingResults': [
          {
            'markdown': {'text': '床前明月光'},
          },
        ],
      },
      for (final texts in <List<String?>>[
        [],
        [' '],
        ['床前明月光', null],
      ])
        {
          'ocrResults': [
            {
              'prunedResult': {'rec_texts': texts},
            },
          ],
        },
    ]) {
      final recognizer = PaddleOcrClient(httpClient: _completedJob(result));
      addTearDown(recognizer.close);
      await expectLater(
        recognizer.recognizeSentence(
          imageBytes: Uint8List.fromList([1]),
          token: 'family-token',
          model: PaddleOcrModel.ppOcrV5,
          cancelToken: PaddleOcrCancelToken(),
        ),
        throwsA(isA<PaddleOcrException>()),
      );
    }
  });

  test('服务端错误不会把远端错误文本或 Token 带进异常', () async {
    final client = _FunctionClient((request) async {
      return _jsonResponse(request, {
        'code': 401,
        'msg': 'invalid family-token',
      }, statusCode: 401);
    });
    final clientUnderTest = PaddleOcrClient(httpClient: client);
    addTearDown(clientUnderTest.close);

    await expectLater(
      clientUnderTest.recognizeSentence(
        imageBytes: Uint8List.fromList([1]),
        token: 'family-token',
        cancelToken: PaddleOcrCancelToken(),
      ),
      throwsA(
        isA<PaddleOcrException>()
            .having(
              (error) => error.failure,
              'failure',
              PaddleOcrFailure.credentials,
            )
            .having(
              (error) => error.toString(),
              'safe error text',
              allOf(
                isNot(contains('family-token')),
                isNot(contains('invalid')),
              ),
            ),
      ),
    );
  });

  test('403 且错误码 12001 显示当日额度用尽，不误报 Token 错误', () async {
    final client = _FunctionClient((request) async {
      return _jsonResponse(request, {
        'code': 12001,
        'msg': 'daily page limit reached',
      }, statusCode: 403);
    });
    final clientUnderTest = PaddleOcrClient(httpClient: client);
    addTearDown(clientUnderTest.close);

    await expectLater(
      clientUnderTest.recognizeDocument(
        imageBytes: Uint8List.fromList([1]),
        token: 'family-token',
        cancelToken: PaddleOcrCancelToken(),
      ),
      throwsA(
        isA<PaddleOcrException>()
            .having(
              (error) => error.failure,
              'failure',
              PaddleOcrFailure.quotaExceeded,
            )
            .having(
              (error) => error.toString(),
              'safe error text',
              allOf(
                contains('当日页数额度'),
                isNot(contains('family-token')),
                isNot(contains('daily page limit')),
              ),
            ),
      ),
    );
  });

  test('非额度类 403 保留安全状态码供家长排查', () async {
    final client = _FunctionClient((request) async {
      return _jsonResponse(request, {
        'code': 403,
        'msg': 'token does not match service',
      }, statusCode: 403);
    });
    final clientUnderTest = PaddleOcrClient(httpClient: client);
    addTearDown(clientUnderTest.close);

    await expectLater(
      clientUnderTest.recognizeDocument(
        imageBytes: Uint8List.fromList([1]),
        token: 'family-token',
        cancelToken: PaddleOcrCancelToken(),
      ),
      throwsA(
        isA<PaddleOcrException>()
            .having((error) => error.httpStatusCode, 'HTTP status code', 403)
            .having((error) => error.apiCode, 'service error code', 403)
            .having(
              (error) => error.toString(),
              'safe error text',
              allOf(
                isNot(contains('family-token')),
                isNot(contains('does not match')),
              ),
            ),
      ),
    );
  });

  test('取消令牌会中止未完成的 HTTP 请求', () async {
    final pending = Completer<http.StreamedResponse>();
    final client = _FunctionClient((_) => pending.future);
    final clientUnderTest = PaddleOcrClient(httpClient: client);
    addTearDown(clientUnderTest.close);
    final cancelToken = PaddleOcrCancelToken();
    final recognition = clientUnderTest.recognizeSentence(
      imageBytes: Uint8List.fromList([1]),
      token: 'family-token',
      cancelToken: cancelToken,
    );
    await Future<void>.delayed(Duration.zero);
    cancelToken.cancel();

    await expectLater(recognition, throwsA(isA<PaddleOcrException>()));
    expect(client.requests, hasLength(1));
  });

  test('拒绝不安全的任务结果 URL', () async {
    final client = _FunctionClient((request) async {
      if (request.method == 'POST') {
        return _jsonResponse(request, {
          'code': 0,
          'data': {'jobId': 'job-1'},
        });
      }
      return _jsonResponse(request, {
        'code': 0,
        'data': {
          'state': 'done',
          'resultUrl': {'jsonUrl': 'http://untrusted.example.test/result'},
        },
      });
    });
    final clientUnderTest = PaddleOcrClient(httpClient: client);
    addTearDown(clientUnderTest.close);

    await expectLater(
      clientUnderTest.recognizeSentence(
        imageBytes: Uint8List.fromList([1]),
        token: 'family-token',
        cancelToken: PaddleOcrCancelToken(),
      ),
      throwsA(isA<PaddleOcrException>()),
    );
    expect(client.requests, hasLength(2));
  });
}
