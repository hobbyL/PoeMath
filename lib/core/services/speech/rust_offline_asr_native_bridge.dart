import 'package:poemath/core/services/speech/offline_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/rust_speech_bridge_initializer.dart';
import 'package:poemath/core/services/speech/rust/api.dart' as native;
import 'package:poemath/core/services/speech/rust/lib.dart' as native_types;

final class RustOfflineAsrNativeBridge implements OfflineAsrNativeBridge {
  Future<void> _ensureInitialized() =>
      RustSpeechBridgeInitializer.initialize();

  @override
  Future<void> initialize() => _ensureInitialized();

  @override
  Future<bool> modelReady(String modelDirectory) async {
    await _ensureInitialized();
    return native.modelReady(modelDir: modelDirectory);
  }

  @override
  Future<void> installModel(String archivePath, String targetDirectory) async {
    await _ensureInitialized();
    await native.installModel(
      archivePath: archivePath,
      targetDir: targetDirectory,
    );
  }

  @override
  Future<Object> createSession(String modelDirectory) async {
    await _ensureInitialized();
    return native.createSession(modelDir: modelDirectory);
  }

  native_types.AsrSession _session(Object session) {
    if (session is native_types.AsrSession) return session;
    throw ArgumentError.value(session, 'session', 'Invalid offline ASR handle');
  }

  @override
  Future<String?> pushPcm(Object session, List<int> samples) =>
      native.pushPcm(session: _session(session), samples: samples);

  @override
  Future<String> finishSession(Object session) =>
      native.finishSession(session: _session(session));

  @override
  Future<void> cancelSession(Object session) =>
      native.cancelSession(session: _session(session));
}
