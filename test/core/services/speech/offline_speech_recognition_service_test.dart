import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/offline_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/offline_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_audio_recorder.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';

final class _Recorder implements SpeechAudioRecorder {
  StreamController<Uint8List>? _frames;
  bool permitted = true;
  int startCalls = 0;
  int stopCalls = 0;

  @override
  Future<bool> hasPermission() async => permitted;

  @override
  Future<Stream<Uint8List>> startStream() async {
    startCalls++;
    _frames = StreamController<Uint8List>();
    return _frames!.stream;
  }

  void add(List<int> bytes) => _frames!.add(Uint8List.fromList(bytes));

  @override
  Future<void> stop() async {
    stopCalls++;
    await _frames?.close();
  }

  @override
  Future<void> cancel() async {
    await _frames?.close();
  }

  @override
  Future<void> dispose() async {
    await _frames?.close();
  }
}

final class _ModelManager implements OfflineAsrModelManager {
  _ModelManager({required this.ready});

  final bool ready;

  @override
  OfflineAsrModelState get state => OfflineAsrModelState(
    phase: ready ? OfflineAsrModelPhase.ready : OfflineAsrModelPhase.missing,
  );

  @override
  Stream<OfflineAsrModelState> get stateChanges => const Stream.empty();

  @override
  Future<String> get modelDirectoryPath async => '/test/model';

  @override
  Future<bool> isReady() async => ready;

  @override
  Future<void> downloadAndInstall() async {}

  @override
  Future<void> deleteModel() async {}

  @override
  Future<void> cancelDownload() async {}

  @override
  Future<void> dispose() async {}
}

final class _NativeBridge implements OfflineAsrNativeBridge {
  final pushedSamples = <List<int>>[];
  int createCalls = 0;
  int finishCalls = 0;
  int cancelCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> modelReady(String modelDirectory) async => true;

  @override
  Future<void> installModel(String archivePath, String targetDirectory) async {}

  @override
  Future<Object> createSession(String modelDirectory) async {
    createCalls++;
    return Object();
  }

  @override
  Future<String?> pushPcm(Object session, List<int> samples) async {
    pushedSamples.add(List<int>.of(samples));
    return pushedSamples.length == 1 ? '中间文字' : null;
  }

  @override
  Future<String> finishSession(Object session) async {
    finishCalls++;
    return '最终识别文字';
  }

  @override
  Future<void> cancelSession(Object session) async {
    cancelCalls++;
  }
}

void main() {
  test(
    'serializes split PCM16 samples and returns local transcripts and audio',
    () async {
      final recorder = _Recorder();
      final bridge = _NativeBridge();
      final service = OfflineSpeechRecognitionService(
        recorder: recorder,
        modelManager: _ModelManager(ready: true),
        bridge: bridge,
      );
      final partials = <String>[];
      final partialSubscription = service.transcriptStream.listen(partials.add);
      final finalized = <String>[];
      final finalSubscription = service.finalizedTranscriptStream.listen(
        finalized.add,
      );

      try {
        await service.initialize();
        await service.start();
        recorder.add([0x34, 0x12, 0x78]);
        recorder.add([0x56]);

        final result = await service.stop();

        expect(result.text, '最终识别文字');
        expect(result.mode, 'offline');
        expect(service.recognitionMode, 'offline');
        expect(service.usedFallback, isFalse);
        expect(bridge.pushedSamples, [
          <int>[0x1234],
          <int>[0x5678],
        ]);
        expect(bridge.finishCalls, 1);
        expect(recorder.startCalls, 1);
        expect(recorder.stopCalls, 1);
        expect(service.takeLastAudio(), [0x34, 0x12, 0x78, 0x56]);
        expect(service.takeLastAudio(), isNull);
        await Future<void>.delayed(Duration.zero);
        expect(partials, ['中间文字', '最终识别文字']);
        expect(finalized, ['最终识别文字']);
      } finally {
        await partialSubscription.cancel();
        await finalSubscription.cancel();
        await service.dispose();
      }
    },
  );

  test('does not start recording when the offline model is missing', () async {
    final recorder = _Recorder();
    final bridge = _NativeBridge();
    final service = OfflineSpeechRecognitionService(
      recorder: recorder,
      modelManager: _ModelManager(ready: false),
      bridge: bridge,
    );

    try {
      await expectLater(
        service.start(),
        throwsA(isA<SpeechRecognitionException>()),
      );
      expect(recorder.startCalls, 0);
      expect(bridge.createCalls, 0);
    } finally {
      await service.dispose();
    }
  });
}
