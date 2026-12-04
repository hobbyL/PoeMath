import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/pcm_stream_player.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../../helpers/narration_fakes.dart';
import '../../../helpers/textbook_course_fixture.dart';

final _config = MimoTtsConfig(
  base: Uri.parse('https://api.xiaomimimo.com/v1'),
  apiKey: 'routing-test-key',
);
final _wav = Uint8List(44)
  ..setRange(0, 4, ascii.encode('RIFF'))
  ..setRange(8, 12, ascii.encode('WAVE'));

class _Settings extends Fake implements SettingsRepository {
  _Settings({
    this.backend = TtsBackend.mimo,
    this.enabled = true,
    this.verified = true,
  });

  final TtsBackend backend;
  final bool enabled;
  final bool verified;
  String model = 'mimo-v2.5-tts';

  @override
  TtsBackend get ttsBackend => backend;
  @override
  bool get ttsCloudEnabled => enabled;
  @override
  double get ttsSpeed => 0.5;
  @override
  String get mimoTtsChineseVoice => '茉莉';
  @override
  Future<bool> isMimoTtsVerified() async => verified;
  @override
  Future<MimoTtsConfig?> readMimoTtsConfig() async =>
      MimoTtsConfig(base: _config.base, apiKey: _config.apiKey, model: model);
}

class _PcmPlayer implements PcmStreamPlayer {
  final chunks = <Uint8List>[];
  int stopCount = 0;

  @override
  Future<void> prepare() async {}

  @override
  Future<void> play(
    Stream<Uint8List> source, {
    required void Function() onFirstChunk,
  }) async {
    await for (final chunk in source) {
      if (chunks.isEmpty) onFirstChunk();
      chunks.add(chunk);
    }
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> dispose() async {}
}

class _StreamingHttpClient extends http.BaseClient {
  _StreamingHttpClient() {
    body = StreamController<List<int>>(onListen: () => listening.complete());
  }

  late final StreamController<List<int>> body;
  final listening = Completer<void>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        body.stream,
        200,
        headers: const {'content-type': 'text/event-stream'},
      );

  @override
  void close() {
    unawaited(body.close());
  }
}

void main() {
  test('未启用服务的 MiMo 试听按显式后端请求，仍需验证且不启用全局朗读', () async {
    var requests = 0;
    final pcm = Uint8List.fromList([1, 0]);
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        requests++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['audio'], {'format': 'pcm16', 'voice': 'Chloe'});
        final event = jsonEncode({
          'choices': [
            {
              'delta': {
                'audio': {'data': base64Encode(pcm)},
              },
            },
          ],
        });
        return http.Response('data: $event\n\ndata: [DONE]\n\n', 200);
      }),
    );
    addTearDown(client.close);
    for (final verified in [false, true]) {
      final settings = _Settings(
        backend: TtsBackend.none,
        enabled: false,
        verified: verified,
      );
      final player = _PcmPlayer();
      final service = TtsService(
        settings,
        mimoClient: client,
        pcmPlayer: player,
      );
      addTearDown(service.dispose);
      final preview = service.previewCloud(
        'Hello.',
        backend: TtsBackend.mimo,
        voice: kMimoEnglishVoices[1],
      );
      if (verified) {
        await preview;
        expect(player.chunks, [pcm]);
      } else {
        await expectLater(preview, throwsA(isA<MimoTtsException>()));
        expect(requests, 0);
      }
      expect(settings.ttsBackend, TtsBackend.none);
      expect(settings.ttsCloudEnabled, isFalse);
      await expectLater(service.speak('普通朗读'), throwsA(isA<TtsException>()));
      expect(service.isSpeaking, isFalse);
    }
    expect(requests, 1);
  });

  test('普通朗读通过 MiMo PCM 流播放，不经过 Worker 音频播放器', () async {
    late http.Request captured;
    final pcm = Uint8List.fromList([1, 0, 2, 0]);
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        captured = request;
        final event = jsonEncode({
          'choices': [
            {
              'delta': {
                'audio': {'data': base64Encode(pcm)},
              },
            },
          ],
        });
        return http.Response('data: $event\n\ndata: [DONE]\n\n', 200);
      }),
    );
    final player = _PcmPlayer();
    final service = TtsService(
      _Settings()..model = 'mimo-future-tts',
      mimoClient: client,
      pcmPlayer: player,
    );

    await service.speak('床前明月光');

    final body = jsonDecode(captured.body) as Map<String, dynamic>;
    expect(captured.url.path, '/v1/chat/completions');
    expect(body['model'], 'mimo-future-tts');
    expect(body['stream'], isTrue);
    expect(body['audio'], {'format': 'pcm16', 'voice': '茉莉'});
    expect(player.chunks, [pcm]);
    expect(service.isSpeaking, isFalse);
    await service.stop();
    service.dispose();
    client.close();
  });

  test('MiMo startNarration 使用 WAV、英语场景保留传入的预置音色并缓存', () async {
    final requests = <http.Request>[];
    final client = MimoTtsClient(
      httpClient: MockClient((request) async {
        final captured = request;
        requests.add(captured);
        return http.Response(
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
        );
      }),
    );
    final player = RecordingNarrationPlayer()..automatic = true;
    final cache = MemoryNarrationCache();
    final settings = _Settings();
    final service = TtsService(
      settings,
      mimoClient: client,
      narrationPlayerFactory: () => player,
    );

    Future<void> narrate() async {
      await service
          .startNarration(
            ['Hello, everyone.'],
            bookId: courseFixtureHash,
            cache: cache,
            cloudVoice: kMimoEnglishVoices[1],
          )
          .completed;
    }

    await narrate();
    await narrate();

    expect(requests, hasLength(1));
    final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
    expect(body['stream'], isNull);
    expect(body['audio'], {'format': 'wav', 'voice': 'Chloe'});
    expect(player.audio, hasLength(2));
    expect(player.audio.map((clip) => clip.format), everyElement('wav'));
    expect(cache.entries.keys.single, contains('|wav'));
    settings.model = 'mimo-future-tts';
    await narrate();
    await narrate();
    expect(requests, hasLength(2));
    expect(jsonDecode(requests.last.body)['model'], 'mimo-future-tts');
    expect(cache.entries, hasLength(2));
    expect(player.audio, hasLength(4));
    service.dispose();
    client.close();
  });

  test('MiMo 请求失败时不自动播放系统音色', () async {
    final client = MimoTtsClient(
      httpClient: MockClient((_) async => http.Response('down', 503)),
    );
    final player = _PcmPlayer();
    final service = TtsService(
      _Settings(),
      mimoClient: client,
      pcmPlayer: player,
    );

    await expectLater(service.speak('测试'), throwsA(isA<TtsException>()));

    expect(player.chunks, isEmpty);
    expect(service.isSpeaking, isFalse);
    await service.stop();
    service.dispose();
    client.close();
  });

  test('stop 同时中断 MiMo 请求与 PCM 播放会话', () async {
    final transport = _StreamingHttpClient();
    final client = MimoTtsClient(httpClient: transport);
    final player = _PcmPlayer();
    final service = TtsService(
      _Settings(),
      mimoClient: client,
      pcmPlayer: player,
    );
    final pcm = Uint8List.fromList([1, 0]);

    final speaking = service.speak('需要中断的文本');
    await transport.listening.future;
    transport.body.add(
      utf8.encode(
        'data: ${jsonEncode({
          'choices': [
            {
              'delta': {
                'audio': {'data': base64Encode(pcm)},
              },
            },
          ],
        })}\n\n',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(player.chunks, [pcm]);

    await service.stop();
    await speaking;

    expect(transport.body.hasListener, isFalse);
    expect(player.stopCount, greaterThan(0));
    expect(service.isSpeaking, isFalse);
    service.dispose();
    client.close();
    transport.close();
  });
}
