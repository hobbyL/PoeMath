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
  final initializationGates = <Completer<void>>[];
  Completer<SpeechRecognitionResult>? stopping;
  Completer<void>? cancelling;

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
  Future<void> initialize() async {
    if (initializationGates.isNotEmpty) {
      await initializationGates.removeAt(0).future;
    }
  }

  @override
  Future<void> start() async {
    if (startError case final error?) throw error;
    recording = true;
    partials.add('中间文本');
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    recording = false;
    if (stopping case final gate?) return gate.future;
    finals.add('最终文本');
    return SpeechRecognitionResult(text: '最终文本', mode: mode);
  }

  @override
  Future<void> cancel() async {
    recording = false;
    await cancelling?.future;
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
    for (final mode in SpeechRecognitionMode.values) {
      when(() => settings.hasSpeechRecognitionConsent(mode)).thenReturn(true);
    }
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

  for (final waitingForStart in [true, false]) {
    test(
      'late ${waitingForStart ? 'start' : 'stop'} cleanup preserves new partial/final subscriptions',
      () async {
        final initialization = Completer<void>();
        final result = Completer<SpeechRecognitionResult>();
        if (waitingForStart) offline.initializationGates.add(initialization);
        if (!waitingForStart) {
          await service.start();
          offline.stopping = result;
        }
        final old = waitingForStart ? service.start() : service.stop();
        final oldOutcome = expectLater(
          old,
          throwsA(isA<SpeechRecognitionCancelled>()),
        );
        await Future<void>.delayed(Duration.zero);
        await service.cancel();
        offline.stopping = null;
        await service.start();
        if (waitingForStart) {
          initialization.complete();
        } else {
          result.complete(const SpeechRecognitionResult(text: '过期结果'));
        }
        await oldOutcome;
        final partial = service.transcriptStream.first;
        final finalText = service.finalizedTranscriptStream.first;
        offline.partials.add('新会话中间文字');
        offline.finals.add('新会话最终文字');
        expect(await partial, '新会话中间文字');
        expect(await finalText, '新会话最终文字');
        expect(service.isRecording, isTrue);
      },
    );
  }

  test(
    'cancel while switching backend prevents obsolete backend creation',
    () async {
      await service.start();
      await service.stop();
      final cancellation = Completer<void>();
      offline.cancelling = cancellation;
      mode = SpeechRecognitionMode.tencent;
      final old = expectLater(
        service.start(),
        throwsA(isA<SpeechRecognitionCancelled>()),
      );
      await Future<void>.delayed(Duration.zero);
      await service.cancel();
      mode = SpeechRecognitionMode.doubao;
      await service.start();
      cancellation.complete();
      await old;
      expect(tencentCreations, 0);
      expect(doubaoCreations, 1);
      expect(service.recognitionMode, 'doubao');
      final partial = service.transcriptStream.first;
      doubao.partials.add('仍然有效');
      expect(await partial, '仍然有效');
    },
  );

  test(
    'dispose rejects a new start while backend cancellation is pending',
    () async {
      await service.start();
      final cancellation = Completer<void>();
      offline.cancelling = cancellation;
      final disposing = service.dispose();
      await expectLater(
        service.start(),
        throwsA(isA<SpeechRecognitionException>()),
      );
      cancellation.complete();
      await disposing;
      expect(offline.disposed, isTrue);
    },
  );

  for (final onlineMode in [
    SpeechRecognitionMode.tencent,
    SpeechRecognitionMode.doubao,
    SpeechRecognitionMode.wetype,
  ]) {
    test('unapproved $onlineMode cannot create or start any backend', () async {
      mode = onlineMode;
      when(() => settings.hasSpeechRecognitionConsent(onlineMode))
          .thenReturn(false);
      await expectLater(
        service.start(),
        throwsA(isA<SpeechRecognitionConsentRequired>()),
      );
      expect(
        [tencentCreations, doubaoCreations, wetypeCreations, offlineCreations],
        [0, 0, 0, 0],
      );
      expect(service.isRecording, isFalse);
      when(() => settings.hasSpeechRecognitionConsent(onlineMode))
          .thenReturn(true);
      await service.start();
      expect(service.isRecording, isTrue);
    });
  }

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

  test(
    'Doubao and WeType routes do not construct Tencent or offline backends',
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
    },
  );
}
