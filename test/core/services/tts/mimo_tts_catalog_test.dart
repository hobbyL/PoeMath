import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';

import '../../../helpers/mimo_tts_catalog_fixtures.dart';

http.Response _models() => http.Response(jsonEncode(mimoModelsFixture()), 200);

void main() {
  final base = Uri.parse('https://api.xiaomimimo.com/v1');

  test('官方模型目录使用 api-key，筛选 TTS、去重并标明不兼容的音色模式', () async {
    late http.Request sent;
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        sent = request;
        return _models();
      }),
    );
    addTearDown(client.close);
    final models = await client.listModels(base: base, apiKey: 'private-key');
    expect(sent.method, 'GET');
    expect(sent.url.toString(), 'https://api.xiaomimimo.com/v1/models');
    expect(sent.headers['api-key'], 'private-key');
    expect(sent.body, isEmpty);
    expect(sent.followRedirects, isFalse);
    expect(models.map((m) => m.id), [
      'mimo-v2.5-tts',
      'mimo-future-tts',
      'mimo-v2.5-tts-voiceclone',
      'mimo-v2.5-tts-voicedesign',
    ]);
    expect(models[1].unavailableReason, isNull);
    expect(models[2].unavailableReason, contains('参考音频'));
    expect(models[3].unavailableReason, contains('音色描述'));
    await client.listModels(
      base: Uri.parse('https://proxy.example/mimo/v1/'),
      apiKey: 'proxy-key',
    );
    expect(sent.url.toString(), 'https://proxy.example/mimo/v1/models');
    expect(sent.headers['api-key'], 'proxy-key');
  });

  test('音频停止不取消目录，弹层关闭取消请求并忽略迟到响应', () async {
    final entered = Completer<void>();
    final response = Completer<http.Response>();
    final abort = Completer<void>();
    final client = MimoTtsClient(
      httpClient: MockClient((_) {
        entered.complete();
        return response.future;
      }),
    );
    addTearDown(client.close);
    var finished = false;
    final pending = client.listModels(
      base: base,
      apiKey: 'key',
      abortTrigger: abort.future,
    );
    final check = expectLater(
      pending.whenComplete(() => finished = true),
      throwsA(isA<MimoTtsException>()),
    );
    await entered.future;
    client.cancelPending();
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    abort.complete();
    await check;
    response.complete(_models());
  });

  test('缺 Key 不联网，鉴权/格式/超限错误不回显密钥或服务端内容', () async {
    for (final response in [
      http.Response('private-key', 401),
      http.Response('private-key', 429),
      http.Response('<html>private-key</html>', 200),
      http.Response('{"data":{}}', 200),
      http.Response('x' * (2 * 1024 * 1024 + 1), 200),
    ]) {
      var calls = 0;
      final client = MimoTtsClient(
        httpClient: MockClient((_) async {
          calls++;
          return response;
        }),
      );
      addTearDown(client.close);
      await expectLater(
        client.listModels(base: base, apiKey: ''),
        throwsA(isA<MimoTtsException>()),
      );
      expect(calls, 0);
      await expectLater(
        client.listModels(base: base, apiKey: 'private-key'),
        throwsA(
          isA<MimoTtsException>().having(
            (e) => e.message,
            'safe message',
            isNot(contains('private-key')),
          ),
        ),
      );
      expect(calls, 1);
    }
  });
}
