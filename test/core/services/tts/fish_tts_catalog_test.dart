import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/tts/fish_tts_catalog.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';

import '../../../helpers/fish_tts_catalog_fixtures.dart';

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  final base = Uri.parse('https://api.fish.audio/v1');
  final config = FishTtsConfig(base: base, apiKey: 'private-fish-key');

  test('模型从公开官方目录获取，动态支持新模型与价格类型，过滤 ASR 和重复项', () async {
    late http.Request sent;
    final client = FishTtsClient(
      httpClient: MockClient((request) async {
        sent = request;
        return _json({
          'data': [
            fishModelEntry('future-free'),
            fishModelEntry('future-paid', price: '.000015'),
            fishModelEntry('future-unknown', price: null),
            fishModelEntry('future-free'),
            {
              ...fishModelEntry('transcribe-2'),
              'architecture': {
                'output_modalities': ['text'],
              },
            },
            {...fishModelEntry('other'), 'id': 'other-provider/tts'},
            {...fishModelEntry('invalid'), 'id': 'fish-audio/bad id'},
          ],
        });
      }),
    );
    addTearDown(client.close);
    final models = await client.listModels(base);
    expect(
      sent.url.toString(),
      'https://api.fish.audio/compat/api/v1/models?output_modalities=speech',
    );
    expect(sent.headers.containsKey('authorization'), isFalse);
    expect(sent.method, 'GET');
    expect(sent.followRedirects, isFalse);
    expect(models.map((m) => (m.id, m.priceLabel)).toList(), [
      ('future-free', '免费'),
      ('future-paid', '付费'),
      ('future-unknown', '价格未提供'),
    ]);
    expect(models[1].name, 'Fish Audio: future-paid');
  });

  test('音色接口发送 Bearer、语言、搜索与分页，返回可用音色和正确的后续页', () async {
    late http.Request sent;
    final client = FishTtsClient(
      httpClient: MockClient((request) async {
        sent = request;
        return _json({
          'total': 100,
          'has_more': true,
          'items': [
            fishVoiceEntry('en-a', 'Reader A', language: 'en'),
            fishVoiceEntry('en-a', '重复', language: 'en'),
            {...fishVoiceEntry('training', '训练中'), 'state': 'training'},
            {...fishVoiceEntry('removed', '已下架'), 'dmca_taken_down': true},
            {...fishVoiceEntry('svc', '其他'), 'type': 'svc'},
          ],
        });
      }),
    );
    addTearDown(client.close);
    final page = await client.listVoices(
      config: config,
      language: 'en',
      query: ' reader ',
      page: 2,
      owned: true,
    );
    expect(sent.url.path, '/model');
    expect(sent.headers['authorization'], 'Bearer private-fish-key');
    expect(sent.url.queryParameters, {
      'page_number': '2',
      'page_size': '20',
      'language': 'en',
      'self': 'true',
      'sort_by': 'score',
      'title': 'reader',
    });
    expect(sent.followRedirects, isFalse);
    expect(
      page.voices.map((v) => (v.shortName, v.localName, v.locale)).toList(),
      [('en-a', 'Reader A', 'en')],
    );
    expect(page.hasMore, isTrue);
  });

  test('显式结束、窗口上限与空页不再翻页', () {
    for (final extra in [
      {'has_more': false},
      {'has_more': true, 'max_offset': 19},
      {'has_more': true, 'accessible_upper_bound': 20},
      {'total': 20},
      {'has_more': true, 'items': <Object>[]},
    ]) {
      final page = FishTtsVoicePage.fromJson(
        {
          'total': 100,
          'items': [fishVoiceEntry('id', 'Name')],
          ...extra,
        },
        language: 'zh',
        page: 1,
        pageSize: 20,
      );
      expect(page.hasMore, isFalse);
    }
  });

  test('自定义服务保留代理路径，目录请求不会把密钥发给其他来源', () async {
    final urls = <Uri>[];
    final client = FishTtsClient(
      httpClient: MockClient((request) async {
        urls.add(request.url);
        return _json(
          request.url.path.endsWith('/models')
              ? fishModelsFixture()
              : fishVoicesFixture(),
        );
      }),
    );
    addTearDown(client.close);
    final proxy = Uri.parse('https://proxy.example/fish/v1');
    await client.listModels(proxy);
    await client.listVoices(
      config: FishTtsConfig(base: proxy, apiKey: 'test'),
    );
    expect(urls.map((u) => u.host).toList(), [
      'proxy.example',
      'proxy.example',
    ]);
    expect(urls.map((u) => u.path).toList(), [
      '/fish/compat/api/v1/models',
      '/fish/model',
    ]);
  });

  test('目录取消由请求持有，试听停止不误取消目录，关闭后迟到响应无效', () async {
    final entered = Completer<void>();
    final response = Completer<http.Response>();
    final abort = Completer<void>();
    final client = FishTtsClient(
      httpClient: MockClient((_) {
        entered.complete();
        return response.future;
      }),
    );
    addTearDown(client.close);
    final request = client.listModels(base, abortTrigger: abort.future);
    var finished = false;
    final check = expectLater(
      request.whenComplete(() => finished = true),
      throwsA(isA<FishTtsException>()),
    );
    await entered.future;
    client.cancelPending();
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    abort.complete();
    await check;
    response.complete(_json(fishModelsFixture()));
  });

  test('目录失败和超限不会泄漏远端内容，缺少密钥时不请求音色', () async {
    for (final response in [
      http.Response('private-fish-key', 401),
      http.Response('private-fish-key', 429),
      http.Response('<html>private-fish-key</html>', 200),
      http.Response('x' * (2 * 1024 * 1024 + 1), 200),
    ]) {
      var calls = 0;
      final client = FishTtsClient(
        httpClient: MockClient((_) async {
          calls++;
          return response;
        }),
      );
      await expectLater(
        client.listModels(base),
        throwsA(
          isA<FishTtsException>().having(
            (e) => e.toString(),
            'safe error',
            isNot(contains('private-fish-key')),
          ),
        ),
      );
      await expectLater(
        client.listVoices(
          config: FishTtsConfig(base: base, apiKey: ''),
        ),
        throwsA(isA<FishTtsException>()),
      );
      expect(calls, 1);
      client.close();
    }
  });
}
