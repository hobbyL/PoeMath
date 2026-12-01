import 'package:poemath/core/services/speech/online_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/rust_speech_bridge_initializer.dart';
import 'package:poemath/core/services/speech/rust/api.dart' as native;
import 'package:poemath/core/services/speech/rust/online_asr.dart'
    as online_types;
import 'package:poemath/core/services/speech/speech_recognition_models.dart';

final class RustOnlineAsrNativeBridge implements OnlineAsrNativeBridge {
  @override
  Future<void> initialize() => RustSpeechBridgeInitializer.initialize();

  @override
  Future<Object> createSession(
    SpeechRecognitionMode mode,
    String appSupportDirectory,
  ) async {
    if (mode != SpeechRecognitionMode.doubao &&
        mode != SpeechRecognitionMode.wetype) {
      throw ArgumentError.value(mode, 'mode', 'Expected an online ASR mode');
    }
    await initialize();
    return native.createOnlineSession(
      backend: mode.name,
      appSupportDir: appSupportDirectory,
    );
  }

  online_types.OnlineAsrSession _session(Object session) {
    if (session is online_types.OnlineAsrSession) return session;
    throw ArgumentError.value(session, 'session', 'Invalid online ASR handle');
  }

  @override
  Future<void> pushPcm(Object session, List<int> samples) =>
      native.pushOnlinePcm(session: _session(session), samples: samples);

  @override
  Future<String> latestTranscript(Object session) =>
      native.latestOnlineTranscript(session: _session(session));

  @override
  Future<String> finishSession(Object session) =>
      native.finishOnlineSession(session: _session(session));

  @override
  Future<void> cancelSession(Object session) =>
      native.cancelOnlineSession(session: _session(session));
}
