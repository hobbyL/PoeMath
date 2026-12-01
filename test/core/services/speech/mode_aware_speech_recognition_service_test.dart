import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:poemath/core/services/speech/mode_aware_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

final class _Settings extends Mock implements SettingsRepository {}

final class _Backend
    implements
        SpeechRecognitionService,
        StreamingSpeechRecognitionService,
        FinalizedTranscriptSpeechRecognitionService,
        RetainedAudioSpeechRecognitionService {
  final StreamController<String> partials = StreamController.broadcast();
  final StreamController<String> finals = StreamController.broadcast();
  bool recording = false;
  bool disposed = false;
  Uint8List? audio = Uint8List.fromList([1, 2]);
  String mode;
  bool fallback;
  Object? startError;

  _Backend(this.mode, {this.fallback = false});

  @override
  bool get isRecording => recording;

  @override
  Stream<String> get transcriptStream => partials.stream;

  @override
  Stream<String> get finalizedTranscriptStream => finals.stream;

  @override
  String get recognitionMode => mode;

  @override
  bool get usedFallback => fallback;

  @override
  Uint8List? takeLastAudio() {
    final value = audio;
    audio = null;
    return value;
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<void> start() async {
    if (startError case final error?) throw error;
    recording = true;
    partials.add('中间文本');
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    recording = false;
    finals.add('最终文本');
    return SpeechRecognitionResult(text: '最终文本', mode: mode);
  }

  @override
  Future<void> cancel() async {
    recording = false;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await partials.close();
    await finals.close();
  }
}

void main() {
  late _Settings settings;
  late SpeechRecognitionMode mode;
  late _Backend offline;
  late _Backend tencent;
  late _Backend doubao;
  late _Backend wetype;
  late int offlineCreations;
  late int tencentCreations;
  late int doubaoCreations;
  late int wetypeCreations;
  late ModeAwareSpeechRecognitionService service;

  setUp(() {
    settings = _Settings();
    mode = SpeechRecognitionMode.offline;
    when(() => settings.speechRecognitionMode).thenAnswer((_) => mode);
    offline = _Backend('offline');
    tencent = _Backend('realtime', fallback: true);
    doubao = _Backend('doubao');
    wetype = _Backend('wetype');
    offlineCreations = 0;
    tencentCreations = 0;
    doubaoCreations = 0;
    wetypeCreations = 0;
    service = ModeAwareSpeechRecognitionService(
      settingsRepository: settings,
      offlineFactory: () {
        offlineCreations++;
        return offline;
      },
      tencentFactory: () {
        tencentCreations++;
        return tencent;
      },
      doubaoFactory: () {
        doubaoCreations++;
        return doubao;
      },
      wetypeFactory: () {
        wetypeCreations++;
        return wetype;
      },
    );
  });

  tearDown(() async {
    await service.dispose();
  });

  test(
    'offline mode creates only the offline backend and forwards transcripts',
    () async {
      final partials = <String>[];
      final finals = <String>[];
      final partialSubscription = service.transcriptStream.listen(partials.add);
      final firstPartial = service.transcriptStream.first;
      final finalSubscription = service.finalizedTranscriptStream.listen(
        finals.add,
      );

      await service.start();
      expect(service.recognitionMode, 'offline');
      expect(service.usedFallback, isFalse);
      expect(offlineCreations, 1);
      expect(tencentCreations, 0);
      expect(await firstPartial, '中间文本');
      await Future<void>.delayed(Duration.zero);
      expect(partials, ['中间文本']);

      final result = await service.stop();
      expect(result.mode, 'offline');
      expect(finals, ['最终文本']);
      expect(service.takeLastAudio(), [1, 2]);

      await partialSubscription.cancel();
      await finalSubscription.cancel();
    },
  );

  test('a recording keeps its selected backend; the next recording uses the new mode', () async {
    await service.start();
    await Future<void>.delayed(Duration.zero);
    mode = SpeechRecognitionMode.tencent;
    final first = await service.stop();
    expect(first.mode, 'offline');
    expect(tencentCreations, 0);

    await service.start();
    expect(tencentCreations, 1);
    expect(service.recognitionMode, 'realtime');
    expect(service.usedFallback, isTrue);
    expect((await service.stop()).mode, 'realtime');
  });

  test('offline failure never creates a Tencent fallback', () async {
    offline.startError = const SpeechRecognitionException('离线模型不可用');

    await expectLater(
      service.start(),
      throwsA(isA<SpeechRecognitionException>()),
    );

    expect(offlineCreations, 1);
    expect(tencentCreations, 0);
    expect(service.isRecording, isFalse);
  });

  test('Doubao and WeType routes do not construct Tencent or offline backends',
      () async {
    mode = SpeechRecognitionMode.doubao;
    await service.start();
    expect(service.recognitionMode, 'doubao');
    expect((await service.stop()).mode, 'doubao');
    expect(doubaoCreations, 1);
    expect(tencentCreations, 0);
    expect(wetypeCreations, 0);
    expect(offlineCreations, 0);

    mode = SpeechRecognitionMode.wetype;
    await service.start();
    expect(service.recognitionMode, 'wetype');
    expect((await service.stop()).mode, 'wetype');
    expect(wetypeCreations, 1);
    expect(tencentCreations, 0);
    expect(offlineCreations, 0);
  });
}
