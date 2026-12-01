import 'package:poemath/core/services/speech/speech_recognition_models.dart';

/// Native online protocol sessions ported from VoiceKey.
abstract interface class OnlineAsrNativeBridge {
  Future<void> initialize();

  Future<Object> createSession(
    SpeechRecognitionMode mode,
    String appSupportDirectory,
  );

  Future<void> pushPcm(Object session, List<int> samples);

  Future<String> latestTranscript(Object session);

  Future<String> finishSession(Object session);

  Future<void> cancelSession(Object session);
}
