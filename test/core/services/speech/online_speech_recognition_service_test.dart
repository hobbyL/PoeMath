import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/speech/online_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/online_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_audio_recorder.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';

final class _Recorder implements SpeechAudioRecorder {
  StreamController<Uint8List>? _frames;
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  @override
  Future<bool> hasPermission() async => true;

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
    cancelCalls++;
    await _frames?.close();
  }

  @override
  Future<void> dispose() async {
    await _frames?.close();
  }
}

final class _Bridge implements OnlineAsrNativeBridge {
  final handle = Object();
  final pushedSamples = <List<int>>[];
  SpeechRecognitionMode? createdMode;
  String? createdDirectory;
  int finishCalls = 0;
  int cancelCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<Object> createSession(
    SpeechRecognitionMode mode,
    String appSupportDirectory,
  ) async {
    createdMode = mode;
    createdDirectory = appSupportDirectory;
    return handle;
  }

  @override
  Future<void> pushPcm(Object session, List<int> samples) async {
    pushedSamples.add(List<int>.of(samples));
  }

  @override
  Future<String> latestTranscript(Object session) async => '实时文本';

  @override
  Future<String> finishSession(Object session) async {
    finishCalls++;
    return '最终文本';
  }

  @override
  Future<void> cancelSession(Object session) async {
    cancelCalls++;
  }
}

void main() {
  test(
    'streams PCM to the selected online backend and returns its final text',
    () async {
      final recorder = _Recorder();
      final bridge = _Bridge();
      final service = OnlineSpeechRecognitionService(
        recorder: recorder,
        bridge: bridge,
        mode: SpeechRecognitionMode.wetype,
        supportDirectoryPath: () async => '/app/support',
      );
      final partials = <String>[];
      final subscription = service.transcriptStream.listen(partials.add);

      try {
        await service.initialize();
        await service.start();
        recorder.add([0x34, 0x12, 0x78]);
        recorder.add([0x56]);
        await Future<void>.delayed(const Duration(milliseconds: 100));

        final result = await service.stop();

        expect(bridge.createdMode, SpeechRecognitionMode.wetype);
        expect(bridge.createdDirectory, '/app/support');
        expect(bridge.pushedSamples, [
          <int>[0x1234],
          <int>[0x5678],
        ]);
        expect(result.text, '最终文本');
        expect(result.mode, 'wetype');
        expect(service.recognitionMode, 'wetype');
        expect(service.takeLastAudio(), [0x34, 0x12, 0x78, 0x56]);
        expect(bridge.finishCalls, 1);
        expect(bridge.cancelCalls, 0);
        expect(recorder.startCalls, 1);
        expect(recorder.stopCalls, 1);
        expect(partials, containsAll(['实时文本', '最终文本']));
      } finally {
        await subscription.cancel();
        await service.dispose();
      }
    },
  );

  test('cancels the recorder and online native session together', () async {
    final recorder = _Recorder();
    final bridge = _Bridge();
    final service = OnlineSpeechRecognitionService(
      recorder: recorder,
      bridge: bridge,
      mode: SpeechRecognitionMode.doubao,
      supportDirectoryPath: () async => '/app/support',
    );

    await service.start();
    await service.cancel();

    expect(service.isRecording, isFalse);
    expect(recorder.cancelCalls, 1);
    expect(bridge.cancelCalls, 1);
    await service.dispose();
  });
}
