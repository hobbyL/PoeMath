import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';

final _config = MimoTtsConfig(
  base: Uri.parse('https://api.xiaomimimo.com/v1'),
  apiKey: 'mimo-private-test-key',
);
final _wav = Uint8List(44)
  ..setRange(0, 4, ascii.encode('RIFF'))
  ..setRange(8, 12, ascii.encode('WAVE'));

http.Response _wavResponse() => http.Response(
  jsonEncode({
    'choices': [
      {
        'message': {
          'audio': {'data': base64Encode(_wav)},
        },
      },
    ],
  }),
  200,
  headers: const {'content-type': 'application/json'},
);

void main() {
  test('非流式使用 /v1/chat/completions、api-key 与 WAV 预置音色契约', () async {
    late http.Request captured;
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        captured = request;
        return _wavResponse();
      }),
    );

    final result = await client.synthesizeWav(
      config: _config,
      text: '  你好，世界。  ',
      voice: '冰糖',
      paceInstruction: '请慢速朗读。',
    );

    expect(result, orderedEquals(_wav));
    expect(captured.method, 'POST');
    expect(captured.url.path, '/v1/chat/completions');
    expect(captured.headers['api-key'], _config.apiKey);
    expect(captured.headers['authorization'], isNull);
    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(body['model'], 'mimo-v2.5-tts');
    expect(body['stream'], isNull);
    expect(body['messages'], [
      {'role': 'user', 'content': '请慢速朗读。'},
      {'role': 'assistant', 'content': '你好，世界。'},
    ]);
    expect(body['audio'], {'format': 'wav', 'voice': '冰糖'});
    expect(captured.body, isNot(contains(_config.apiKey)));
    client.close();
  });

  test('流式解析分段 SSE PCM16 并忽略无 choice 事件', () async {
    late http.Request captured;
    final first = Uint8List.fromList([1, 2]);
    final second = Uint8List.fromList([3, 4, 5]);
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        captured = request;
        final events = [
          'data: {"choices":[]}\n\n',
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {
                  'audio': {'data': base64Encode(first)},
                },
              },
            ],
          })}\n\n',
          'data: ${jsonEncode({
            'choices': [
              {
                'delta': {
                  'audio': {'data': base64Encode(second)},
                },
              },
            ],
          })}\n\n',
          'data: [DONE]\n\n',
        ].join();
        return http.Response(
          events,
          200,
          headers: const {'content-type': 'text/event-stream'},
        );
      }),
    );

    final chunks = await client
        .streamPcm16(
          config: MimoTtsConfig(
            base: _config.base,
            apiKey: _config.apiKey,
            model: 'mimo-future-tts',
          ),
          text: 'Hello',
          voice: 'Mia',
        )
        .toList();

    expect(captured.url.path, '/v1/chat/completions');
    expect(captured.headers['accept'], 'text/event-stream');
    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(body['model'], 'mimo-future-tts');
    expect(body['stream'], isTrue);
    expect(body['audio'], {'format': 'pcm16', 'voice': 'Mia'});
    expect(body['messages'], [
      {'role': 'assistant', 'content': 'Hello'},
    ]);
    expect(chunks, [first, second]);
    client.close();
  });

  test('验证使用手动模型，空白或特殊模式模型不发送合成请求', () async {
    final requests = <http.Request>[];
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        requests.add(request);
        return _wavResponse();
      }),
    );
    addTearDown(client.close);
    MimoTtsConfig config(String model) =>
        MimoTtsConfig(base: _config.base, apiKey: _config.apiKey, model: model);
    await client.verify(config('proxy/custom-speech'));
    expect(jsonDecode(requests.single.body)['model'], 'proxy/custom-speech');
    for (final invalid in [
      '',
      'bad model\n',
      'mimo-v2.5-tts-voiceclone',
      'mimo-v2.5-tts-voicedesign',
    ]) {
      await expectLater(
        client.verify(config(invalid)),
        throwsA(
          isA<MimoTtsException>().having(
            (e) => e.kind,
            'kind',
            MimoTtsErrorKind.request,
          ),
        ),
      );
    }
    expect(requests, hasLength(1));
  });

  test('WAV 响应结构无效和鉴权错误均映射为安全错误', () async {
    final malformed = MimoTtsClient(
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
    await expectLater(
      malformed.synthesizeWav(config: _config, text: '你好', voice: '冰糖'),
      throwsA(
        isA<MimoTtsException>()
            .having((error) => error.kind, 'kind', MimoTtsErrorKind.response)
            .having(
              (error) => error.toString(),
              'redaction',
              isNot(contains(_config.apiKey)),
            ),
      ),
    );
    malformed.close();

    final unauthorized = MimoTtsClient(
      httpClient: MockClient(
        (_) async => http.Response('provider echoed secret', 401),
      ),
    );
    await expectLater(
      unauthorized.verify(_config),
      throwsA(
        isA<MimoTtsException>()
            .having(
              (error) => error.kind,
              'kind',
              MimoTtsErrorKind.authentication,
            )
            .having(
              (error) => error.message,
              'safe message',
              isNot(contains('secret')),
            ),
      ),
    );
    unauthorized.close();
  });

  test('MiMo 地址规范化保留版本路径并拒绝带凭据的 URL', () {
    expect(
      MimoTtsClient.normalizeBaseUrl('https://example.test/v1/').toString(),
      'https://example.test/v1',
    );
    expect(
      () => MimoTtsClient.normalizeBaseUrl('https://user:pass@example.test/v1'),
      throwsFormatException,
    );
  });
}
