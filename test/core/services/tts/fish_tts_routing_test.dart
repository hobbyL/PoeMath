import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../../helpers/narration_fakes.dart';
import '../../../helpers/textbook_course_fixture.dart';

class _Settings extends Fake implements SettingsRepository {
  bool enabled = true;
  bool verified = true;
  String model = 's3-pro-free';
  String voice = 'chinese-voice';
  Future<FishTtsConfig?> Function()? readConfig;
  @override
  TtsBackend get ttsBackend => TtsBackend.fish;
  @override
  bool get ttsCloudEnabled => enabled;
  @override
  double get ttsSpeed => 0.5;
  @override
  String get fishTtsChineseVoice => voice;
  @override
  Future<bool> isFishTtsVerified() async => verified;
  @override
  Future<FishTtsConfig?> readFishTtsConfig() async => readConfig != null
      ? await readConfig!()
      : FishTtsConfig(
          base: Uri.parse(FishTtsClient.defaultBaseUrl),
          apiKey: 'private-key',
          model: model,
        );
}

class _Player implements CloudAudioPlayer {
  final played = <Uint8List>[];
  @override
  Future<void> play(Uint8List bytes) async {
    played.add(bytes);
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

class _HoldingPlayer extends _Player {
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<void> play(Uint8List bytes) async {
    await super.play(bytes);
    if (!started.isCompleted) started.complete();
    await release.future;
  }
}

http.Response _audio() => http.Response.bytes(
  [73, 68, 51, 4, 0, 0, 0, 0, 0, 0],
  200,
  headers: {'content-type': 'audio/mpeg'},
);

void main() {
  test('旧配置迟到不能覆盖新会话正在使用的模型', () async {
    final settings = _Settings();
    final oldConfig = Completer<FishTtsConfig?>();
    final oldRead = Completer<void>();
    var reads = 0;
    settings.readConfig = () {
      if (++reads == 1) {
        oldRead.complete();
        return oldConfig.future;
      }
      return Future.value(
        FishTtsConfig(
          base: Uri.parse(FishTtsClient.defaultBaseUrl),
          apiKey: 'key',
          model: 's2.1-pro-free',
        ),
      );
    };
    final models = <String>[];
    final client = FishTtsClient(
      httpClient: MockClient((request) async {
        models.add(request.headers['model']!);
        return _audio();
      }),
    );
    final player = _HoldingPlayer();
    final service = TtsService(
      settings,
      fishClient: client,
      cloudPlayer: player,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    final old = service.speak('旧会话');
    await oldRead.future;
    final current = service.speakLines(['新会话一', '新会话二']);
    await player.started.future;
    oldConfig.complete(
      FishTtsConfig(
        base: Uri.parse(FishTtsClient.defaultBaseUrl),
        apiKey: 'old-key',
        model: 's3-pro-free',
      ),
    );
    await old;
    player.release.complete();
    await current;
    expect(models, ['s2.1-pro-free', 's2.1-pro-free']);
  });
  test('全文、逐句、逐行共用 Fish 路由，缓存隔离模型和音色', () async {
    final requests = <http.Request>[];
    final settings = _Settings();
    final client = FishTtsClient(
      httpClient: MockClient((r) async {
        requests.add(r);
        return _audio();
      }),
    );
    final player = _Player();
    final service = TtsService(
      settings,
      fishClient: client,
      cloudPlayer: player,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    final lines = <int>[];
    await service.speak('你好');
    await service.speak('你好');
    expect(requests, hasLength(1));
    settings.model = 's2.1-pro-free';
    await service.speak('你好');
    settings.voice = 'other-voice';
    await service.speak('你好');
    await service.speakLines([
      '第一行',
      '第二行',
    ], onLineStart: (index, _) => lines.add(index));
    await service.speakSentences('第三句。第四句。');
    expect(lines, [0, 1]);
    expect(requests.take(3).map((r) => r.headers['model']), [
      's3-pro-free',
      's2.1-pro-free',
      's2.1-pro-free',
    ]);
    expect(jsonDecode(requests[2].body)['reference_id'], 'other-voice');
    expect(requests, hasLength(7));
    expect(player.played, hasLength(8));
    expect(service.isSpeaking, isFalse);
  });

  test('关闭或未验证禁止朗读；已验证的停用服务仍能显式试听英文', () async {
    var calls = 0;
    final settings = _Settings()..enabled = false;
    final client = FishTtsClient(
      httpClient: MockClient((r) async {
        calls++;
        expect(jsonDecode(r.body)['reference_id'], 'english-voice');
        return _audio();
      }),
    );
    final player = _Player();
    final service = TtsService(
      settings,
      fishClient: client,
      cloudPlayer: player,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    await expectLater(service.speak('你好'), throwsA(isA<TtsException>()));
    expect(calls, 0);
    await service.previewCloud(
      'Hello',
      backend: TtsBackend.fish,
      voice: fishTtsVoice('english-voice', english: true),
    );
    expect(calls, 1);
    settings
      ..enabled = true
      ..verified = false;
    await expectLater(service.speak('你好'), throwsA(isA<TtsException>()));
    await expectLater(
      service.previewCloud('你好'),
      throwsA(isA<FishTtsException>()),
    );
    expect(calls, 1);
    expect(service.isSpeaking, isFalse);
  });

  test('停止后迟到合成不播放、不缓存、不报告完成', () async {
    final response = Completer<http.Response>();
    final entered = Completer<void>();
    final client = FishTtsClient(
      httpClient: MockClient((_) {
        entered.complete();
        return response.future;
      }),
    );
    final player = _Player();
    final service = TtsService(
      _Settings(),
      fishClient: client,
      cloudPlayer: player,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    var completed = false;
    final pending = service.speakLines([
      '你好',
      '下一行',
    ], onComplete: (_) => completed = true);
    await entered.future;
    await service.stop();
    response.complete(_audio());
    await pending;
    expect(player.played, isEmpty);
    expect(service.cloudCacheUsage.entries, 0);
    expect(completed, isFalse);
  });

  test('教材英文音色使用 MP3 持久缓存，切模型后重新合成', () async {
    final requests = <http.Request>[];
    final settings = _Settings();
    final client = FishTtsClient(
      httpClient: MockClient((r) async {
        requests.add(r);
        return _audio();
      }),
    );
    final player = RecordingNarrationPlayer()..automatic = true;
    final service = TtsService(
      settings,
      fishClient: client,
      narrationPlayerFactory: () => player,
    );
    final cache = MemoryNarrationCache();
    addTearDown(service.dispose);
    addTearDown(client.close);
    Future<void> narrate() => service
        .startNarration(
          ['Hello everyone.'],
          bookId: courseFixtureHash,
          cache: cache,
          cloudVoice: fishTtsVoice('english-voice', english: true),
        )
        .completed;
    await narrate();
    await narrate();
    settings.model = 's2.1-pro-free';
    await narrate();
    expect(requests, hasLength(2));
    expect(
      requests.map((r) => jsonDecode(r.body)['reference_id']),
      everyElement('english-voice'),
    );
    expect(player.audio.map((a) => a.format), ['mp3', 'mp3', 'mp3']);
    expect(cache.entries, hasLength(2));
  });

  test('服务错误不回退系统、不跳过失败行，试听恢复空闲', () async {
    var calls = 0;
    final client = FishTtsClient(
      httpClient: MockClient((_) async {
        calls++;
        return http.Response('', 429);
      }),
    );
    final player = _Player();
    final service = TtsService(
      _Settings(),
      fishClient: client,
      cloudPlayer: player,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    await expectLater(
      service.speakLines(['你好', '下一行']),
      throwsA(
        isA<TtsException>().having((e) => e.message, 'message', contains('频繁')),
      ),
    );
    expect(calls, 1);
    expect(player.played, isEmpty);
    await expectLater(
      service.previewCloud('你好'),
      throwsA(isA<FishTtsException>()),
    );
    expect(service.isSpeaking, isFalse);
  });
}
