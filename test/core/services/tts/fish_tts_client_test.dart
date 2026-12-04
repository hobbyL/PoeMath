import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';

const _audio = [0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 0];
FishTtsConfig _config([String model = 's3-pro-free']) => FishTtsConfig(
  base: Uri.parse('https://api.fish.audio/v1'),
  apiKey: 'private-fish-key',
  model: model,
);
http.Response _response() =>
    http.Response.bytes(_audio, 200, headers: {'content-type': 'audio/mpeg'});

void main() {
  for (final model in [
    's3-pro-free',
    's2.1-pro-free',
    's3-pro',
    'future-tts',
  ]) {
    test('$model 通过请求头选择，发送原文、音色和语速并返回 MP3', () async {
      late http.Request sent;
      final client = FishTtsClient(
        httpClient: MockClient((request) async {
          sent = request;
          return _response();
        }),
      );
      addTearDown(client.close);
      expect(
        await client.synthesize(
          config: _config(model),
          text: '你好，世界！',
          referenceId: ' voice-id ',
          speed: 0.1,
        ),
        _audio,
      );
      expect(sent.url.toString(), 'https://api.fish.audio/v1/tts');
      expect(sent.method, 'POST');
      expect(sent.headers['authorization'], 'Bearer private-fish-key');
      expect(sent.headers['model'], model);
      expect(sent.followRedirects, isFalse);
      expect(jsonDecode(sent.body), {
        'text': '你好，世界！',
        'reference_id': 'voice-id',
        'format': 'mp3',
        'latency': 'normal',
        'prosody': {'speed': 0.5},
      });
      expect(sent.body, isNot(contains('private-fish-key')));
    });
  }

  test('默认音色验证不发送 reference_id，空文本与无效模型 ID 本地拒绝', () async {
    final requests = <http.Request>[];
    final client = FishTtsClient(
      httpClient: MockClient((request) async {
        requests.add(request);
        return _response();
      }),
    );
    addTearDown(client.close);
    await client.verify(_config());
    expect(jsonDecode(requests.single.body), {
      'text': '你好',
      'format': 'mp3',
      'latency': 'normal',
      'prosody': {'speed': 1.0},
    });
    await expectLater(
      client.synthesize(config: _config('bad model\n'), text: '你好'),
      throwsA(isA<FishTtsException>()),
    );
    await expectLater(
      client.synthesize(config: _config(), text: '  '),
      throwsA(isA<FishTtsException>()),
    );
    expect(requests, hasLength(1));
  });

  for (final entry in {
    400: FishTtsErrorKind.request,
    401: FishTtsErrorKind.authentication,
    402: FishTtsErrorKind.quota,
    403: FishTtsErrorKind.authentication,
    429: FishTtsErrorKind.quota,
    500: FishTtsErrorKind.response,
  }.entries) {
    test('HTTP ${entry.key} 分类正确且不回显服务端密钥', () async {
      final client = FishTtsClient(
        httpClient: MockClient(
          (_) async =>
              http.Response('{"message":"private-fish-key"}', entry.key),
        ),
      );
      addTearDown(client.close);
      await expectLater(
        client.verify(_config()),
        throwsA(
          isA<FishTtsException>()
              .having((e) => e.kind, 'kind', entry.value)
              .having((e) => e.statusCode, 'status', entry.key)
              .having(
                (e) => e.toString(),
                'safe message',
                isNot(contains('private-fish-key')),
              ),
        ),
      );
    });
  }

  test('拒绝空音频、JSON 错误伪装、超限正文', () async {
    for (final response in [
      http.Response('', 200, headers: {'content-type': 'audio/mpeg'}),
      http.Response(
        '{"message":"error"}',
        200,
        headers: {'content-type': 'audio/mpeg'},
      ),
      http.Response.bytes(
        _audio,
        200,
        headers: {'content-type': 'application/json'},
      ),
      http.Response.bytes(
        [..._audio, ...List.filled(40, 0)],
        200,
        headers: {'content-type': 'audio/mpeg'},
      ),
    ]) {
      final client = FishTtsClient(
        maxResponseBytes: 32,
        httpClient: MockClient((_) async => response),
      );
      await expectLater(
        client.verify(_config()),
        throwsA(
          isA<FishTtsException>().having(
            (e) => e.kind,
            'kind',
            FishTtsErrorKind.response,
          ),
        ),
      );
      client.close();
    }
  });

  test('超时与取消及时结束，迟到响应不作为成功', () async {
    for (final cancel in [false, true]) {
      final entered = Completer<void>();
      final response = Completer<http.Response>();
      final client = FishTtsClient(
        requestTimeout: const Duration(milliseconds: 20),
        httpClient: MockClient((_) {
          entered.complete();
          return response.future;
        }),
      );
      final pending = client.verify(_config());
      final check = expectLater(
        pending,
        throwsA(
          isA<FishTtsException>().having(
            (e) => e.kind,
            'kind',
            FishTtsErrorKind.network,
          ),
        ),
      );
      await entered.future;
      if (cancel) client.cancelPending();
      await check;
      response.complete(_response());
      client.close();
    }
  });

  test('地址规范化与语速边界', () {
    expect(
      FishTtsClient.normalizeBaseUrl('https://api.fish.audio/').toString(),
      'https://api.fish.audio/v1',
    );
    expect(
      FishTtsClient.normalizeBaseUrl('https://api.fish.audio/v1/').toString(),
      'https://api.fish.audio/v1',
    );
    for (final url in [
      'http://api.fish.audio',
      'https://user:pass@api.fish.audio',
      'https://api.fish.audio?key=secret',
    ]) {
      expect(() => FishTtsClient.normalizeBaseUrl(url), throwsFormatException);
    }
    expect([fishSpeedFor(-1), fishSpeedFor(0.5), fishSpeedFor(3)], [0.5, 1, 2]);
  });
}
