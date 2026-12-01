/// Native operations implemented by the local Rust ASR crate.
///
/// Session handles stay opaque to Dart; test doubles can exercise the recording
/// and download flows without loading native libraries or Tencent's model.
abstract interface class OfflineAsrNativeBridge {
  Future<void> initialize();

  Future<bool> modelReady(String modelDirectory);

  Future<void> installModel(String archivePath, String targetDirectory);

  Future<Object> createSession(String modelDirectory);

  Future<String?> pushPcm(Object session, List<int> samples);

  Future<String> finishSession(Object session);

  Future<void> cancelSession(Object session);
}
