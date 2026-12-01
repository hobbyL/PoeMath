import 'dart:async';
import 'dart:typed_data';

import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/offline_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_audio_recorder.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';

/// Records PCM16/16 kHz/mono, sends it only to the local Rust engine, and
/// retains the same PCM for picture-story clips.
final class OfflineSpeechRecognitionService
    implements
        SpeechRecognitionService,
        StreamingSpeechRecognitionService,
        FinalizedTranscriptSpeechRecognitionService,
        RetainedAudioSpeechRecognitionService {
  OfflineSpeechRecognitionService({
    required this._recorder,
    required this._modelManager,
    required this._bridge,
  });

  final SpeechAudioRecorder _recorder;
  final OfflineAsrModelManager _modelManager;
  final OfflineAsrNativeBridge _bridge;
  final StreamController<String> _transcripts = StreamController.broadcast();
  final StreamController<String> _finalizedTranscripts =
      StreamController.broadcast();

  _OfflineRecordingSession? _session;
  int _generation = 0;
  bool _starting = false;
  bool _isRecording = false;
  bool _disposed = false;
  Uint8List? _lastAudio;
  Future<void> _recorderQueue = Future<void>.value();

  @override
  Stream<String> get transcriptStream => _transcripts.stream;

  @override
  Stream<String> get finalizedTranscriptStream => _finalizedTranscripts.stream;

  @override
  bool get isRecording => _isRecording;

  @override
  String get recognitionMode => 'offline';

  @override
  bool get usedFallback => false;

  @override
  Uint8List? takeLastAudio() {
    final audio = _lastAudio;
    _lastAudio = null;
    return audio == null ? null : Uint8List.fromList(audio);
  }

  Future<T> _withRecorder<T>(Future<T> Function() operation) {
    final result = _recorderQueue.then((_) => operation());
    _recorderQueue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  bool _current(_OfflineRecordingSession session) =>
      !_disposed &&
      !session.cancelled &&
      identical(_session, session) &&
      session.generation == _generation;

  void _check(_OfflineRecordingSession session) {
    if (!_current(session)) throw const SpeechRecognitionCancelled();
  }

  @override
  Future<void> initialize() async {
    if (_disposed) throw const SpeechRecognitionException('语音识别已关闭');
  }

  @override
  Future<void> start() async {
    if (_disposed) throw const SpeechRecognitionException('语音识别已关闭');
    if (_isRecording || _starting) {
      throw const SpeechRecognitionException('语音识别正在录音');
    }
    _starting = true;
    _lastAudio = null;
    final session = _OfflineRecordingSession(++_generation);
    _session = session;
    try {
      final permission = await _recorder.hasPermission();
      _check(session);
      if (!permission) throw const SpeechPermissionDeniedException();
      if (!await _modelManager.isReady()) {
        throw const SpeechRecognitionException('请先在语音识别设置中下载离线模型');
      }
      _check(session);
      session.nativeSession = await _bridge.createSession(
        await _modelManager.modelDirectoryPath,
      );
      _check(session);
      await _withRecorder(() async {
        _check(session);
        final audioStream = await _recorder.startStream();
        _check(session);
        session.subscription = audioStream.listen(
          (chunk) => _onAudioChunk(session, chunk),
          onError: (Object error, StackTrace stack) {
            session.error ??= error;
            session.stack ??= stack;
            session.finishInput();
          },
          onDone: session.finishInput,
        );
        _isRecording = true;
      });
      _check(session);
    } on Object {
      session.cancelled = true;
      session.finishInput();
      if (identical(_session, session)) {
        _session = null;
        _isRecording = false;
      }
      await _release(session, cancelNative: true);
      rethrow;
    } finally {
      if (session.generation == _generation) _starting = false;
    }
  }

  void _onAudioChunk(_OfflineRecordingSession session, Uint8List chunk) {
    if (!_current(session)) return;
    session.audio.add(chunk);
    final samples = _samplesFromChunk(session, chunk);
    if (samples.isEmpty || session.error != null) return;
    session.pushQueue = session.pushQueue
        .then((_) async {
          if (!_current(session) || session.error != null) return;
          final nativeSession = session.nativeSession;
          if (nativeSession == null) return;
          final partial = await _bridge.pushPcm(nativeSession, samples);
          if (_current(session) && partial != null && partial.isNotEmpty) {
            _transcripts.add(partial);
          }
        })
        .catchError((Object error, StackTrace stack) {
          session.error ??= error;
          session.stack ??= stack;
        });
  }

  List<int> _samplesFromChunk(
    _OfflineRecordingSession session,
    Uint8List chunk,
  ) {
    final bytes = <int>[
      if (session.pendingSampleByte case final pending?) pending,
      ...chunk,
    ];
    final sampleByteCount = bytes.length - bytes.length % 2;
    session.pendingSampleByte = sampleByteCount == bytes.length
        ? null
        : bytes.last;
    if (sampleByteCount == 0) return const [];
    final evenBytes = Uint8List.fromList(bytes.sublist(0, sampleByteCount));
    final data = ByteData.sublistView(evenBytes);
    return List<int>.generate(
      sampleByteCount ~/ 2,
      (index) => data.getInt16(index * 2, Endian.little),
      growable: false,
    );
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    final session = _session;
    if (!_isRecording || session == null) {
      throw const SpeechRecognitionException('当前没有正在进行的录音');
    }
    _isRecording = false;
    var finishedNatively = false;
    try {
      await _withRecorder(_recorder.stop);
      await session.done.future;
      await session.pushQueue;
      _check(session);
      if (session.error != null) {
        throw const SpeechRecognitionException('录音失败，请重试');
      }
      final recorded = session.audio.takeBytes();
      final evenLength = recorded.length - recorded.length % 2;
      if (evenLength == 0) {
        throw const SpeechRecognitionException('录音数据为空，请重试');
      }
      final pcm = Uint8List.fromList(recorded.sublist(0, evenLength));
      _lastAudio = Uint8List.fromList(pcm);
      final nativeSession = session.nativeSession;
      if (nativeSession == null) {
        throw const SpeechRecognitionException('离线识别会话已结束');
      }
      final text = await _bridge.finishSession(nativeSession);
      finishedNatively = true;
      _check(session);
      _transcripts.add(text);
      if (text.isNotEmpty) _finalizedTranscripts.add(text);
      return SpeechRecognitionResult(text: text, mode: 'offline');
    } on SpeechRecognitionException {
      rethrow;
    } on Object {
      throw const SpeechRecognitionException('离线识别失败，请重试');
    } finally {
      if (identical(_session, session)) _session = null;
      await _release(session, cancelNative: !finishedNatively);
    }
  }

  Future<void> _release(
    _OfflineRecordingSession session, {
    required bool cancelNative,
  }) async {
    try {
      await session.subscription?.cancel();
    } on Object {
      // The session is already invalidated; releasing native state is enough.
    }
    session.finishInput();
    try {
      await session.pushQueue;
    } on Object {
      // pushQueue stores errors on the session and remains recoverable.
    }
    final nativeSession = session.nativeSession;
    session.nativeSession = null;
    if (cancelNative && nativeSession != null) {
      try {
        await _bridge.cancelSession(nativeSession);
      } on Object {
        // Dropping the opaque handle still releases it when FRB collects it.
      }
    }
    session.audio.clear();
  }

  @override
  Future<void> cancel() async {
    ++_generation;
    final session = _session;
    _session = null;
    final shouldCancelRecorder = _isRecording || _starting;
    _isRecording = false;
    _starting = false;
    if (session != null) {
      session.cancelled = true;
      session.finishInput();
    }
    if (shouldCancelRecorder) {
      try {
        await _withRecorder(_recorder.cancel);
      } on Object {
        // Continue releasing the session even if the platform recorder failed.
      }
    }
    if (session != null) await _release(session, cancelNative: true);
    _lastAudio = null;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await cancel();
    _disposed = true;
    await _recorder.dispose();
    await _transcripts.close();
    await _finalizedTranscripts.close();
  }
}

final class _OfflineRecordingSession {
  _OfflineRecordingSession(this.generation);

  final int generation;
  final BytesBuilder audio = BytesBuilder(copy: false);
  final Completer<void> done = Completer<void>();
  StreamSubscription<Uint8List>? subscription;
  Object? nativeSession;
  Object? error;
  StackTrace? stack;
  int? pendingSampleByte;
  Future<void> pushQueue = Future<void>.value();
  bool cancelled = false;

  void finishInput() {
    if (!done.isCompleted) done.complete();
  }
}
