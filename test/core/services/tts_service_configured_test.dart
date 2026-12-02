import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/tts/narration_session.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';

import '../../helpers/narration_fakes.dart';
import '../../helpers/english_fixture.dart';

class _Engine extends NarrationEngine {
  int initializations = 0;

  @override
  Future<dynamic> setLanguage(String language) async {
    initializations++;
    return 1;
  }
}

class _Player implements CloudAudioPlayer {
  final audio = <Uint8List>[];

  @override
  Future<void> play(Uint8List bytes) async => audio.add(bytes);

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}

void main() {
  test('关闭服务时显式 Worker 试听只验证指定配置，不改变全局开关', () async {
    final settings = NarrationSettings()..enabled = false;
    final cloud = NarrationCloud();
    final player = _Player();
    final tts = TtsService(
      settings,
      cloudClient: cloud.client,
      cloudPlayer: player,
    );
    addTearDown(tts.dispose);
    await tts.previewCloud(
      'Hello.',
      voice: englishTestVoice,
      backend: TtsBackend.worker,
    );
    expect(cloud.requests.single['voice'], englishTestVoice.shortName);
    expect(settings.enabled, isFalse);
    expect(player.audio, hasLength(1));
    await expectLater(tts.speak('普通朗读'), throwsA(isA<TtsException>()));
    expect(cloud.requests, hasLength(1));
  });

  test('英文试听使用指定音色和共用语速，缓存与中文隔离且不改中文偏好', () async {
    final settings = NarrationSettings()
      ..enabled = true
      ..speed = .7;
    final cloud = NarrationCloud(), engine = _Engine(), player = _Player();
    final tts = TtsService(
      settings,
      flutterTts: engine,
      cloudClient: cloud.client,
      cloudPlayer: player,
    );
    addTearDown(tts.dispose);
    await tts.previewCloud('Hello.', voice: englishTestVoice);
    expect(cloud.requests.single['voice'], englishTestVoice.shortName);
    expect(cloud.requests.single['style'], 'general');
    expect(cloud.requests.single['rate'], '+40');
    await tts.previewCloud('Hello.');
    expect(cloud.requests.last['voice'], kDefaultWorkerVoice);
    expect(cloud.requests.last['style'], 'poetry-reading');
    await tts.previewCloud('Hello.', voice: englishTestVoice);
    expect(cloud.requests, hasLength(2));
    expect(player.audio, hasLength(3));
    expect(engine.initializations, 0);
    expect(engine.spoken, isEmpty);
  });

  test('中文全文、逐句、逐行与试听默认共用服务且不初始化系统引擎', () async {
    final settings = NarrationSettings()
      ..enabled = true
      ..speed = .7;
    final cloud = NarrationCloud();
    final engine = _Engine(), player = _Player();
    final tts = TtsService(
      settings,
      flutterTts: engine,
      cloudClient: cloud.client,
      cloudPlayer: player,
    );
    addTearDown(tts.dispose);

    await tts.speak('全文');
    await tts.speakSentences('第一句。第二句。');
    await tts.speakLines(['第一行', '第二行']);
    await tts.preview('试听');

    expect(cloud.texts, ['全文', '第一句', '第二句', '第一行', '第二行', '试听']);
    expect(player.audio, hasLength(6));
    expect(
      cloud.requests.every((r) => r['voice'] == kDefaultWorkerVoice),
      isTrue,
    );
    expect(cloud.requests.every((r) => r['rate'] == '+40'), isTrue);
    expect(engine.initializations, 0);
    expect(engine.spoken, isEmpty);
    expect(tts.isSpeaking, isFalse);
  });

  for (final failure in [
    'disabled',
    'unverified',
    'unauthorized',
    'network',
    'quota',
  ]) {
    for (final entry in ['全文', '逐句', '逐行', '教材']) {
      test('中文 $entry 在 $failure 时提示错误且禁止系统回退', () async {
        final settings = NarrationSettings()
          ..enabled = failure != 'disabled'
          ..verified = failure != 'unverified';
        final cloud = NarrationCloud()
          ..unauthorized = failure == 'unauthorized';
        cloud.usage.exhausted = failure == 'quota';
        if (failure == 'network') {
          cloud.generate = (_) => throw const SocketException('offline');
        }
        final engine = _Engine(), player = _Player(), synth = NarrationSynth();
        final narrationPlayer = RecordingNarrationPlayer()..automatic = true;
        final tts = TtsService(
          settings,
          flutterTts: engine,
          cloudClient: cloud.client,
          cloudPlayer: player,
          fileSynthesizer: synth,
          narrationPlayerFactory: () => narrationPlayer,
        );
        addTearDown(tts.dispose);
        final reason = switch (failure) {
          'disabled' || 'unverified' => '配置、验证并开启 TTS 服务',
          'unauthorized' => 'API Key',
          'network' => '网络',
          _ => '额度',
        };
        var completed = false;
        if (entry == '教材') {
          final failed = Completer<NarrationState>();
          final session = tts.startNarration(
            ['床前明月光', '疑是地上霜'],
            bookId: 'configured-tts-test',
            cache: MemoryNarrationCache(),
            onState: (state, _) {
              if (state.status == NarrationStatus.failed &&
                  !failed.isCompleted) {
                failed.complete(state);
              }
              if (state.status == NarrationStatus.completed) completed = true;
            },
          );
          final state = await failed.future.timeout(const Duration(seconds: 3));
          expect(state.message, contains(reason));
          await session.cancel();
          await session.completed;
        } else {
          final result = switch (entry) {
            '全文' => tts.speak('床前明月光'),
            '逐句' => tts.speakSentences(
              '床前明月光。疑是地上霜。',
              onComplete: (_) => completed = true,
            ),
            _ => tts.speakLines([
              '床前明月光',
              '疑是地上霜',
            ], onComplete: (_) => completed = true),
          };
          await expectLater(
            result,
            throwsA(
              isA<TtsException>().having(
                (error) => error.message,
                'message',
                contains(reason),
              ),
            ),
          );
        }
        expect(completed, isFalse);
        expect(engine.initializations, 0);
        expect(engine.spoken, isEmpty);
        expect(synth.texts, isEmpty);
        expect(player.audio, isEmpty);
        expect(narrationPlayer.audio, isEmpty);
        expect(tts.isSpeaking, isFalse);
      });
    }
  }
}
