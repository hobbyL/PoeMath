import 'dart:async';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'package:poemath/core/services/speech/online_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_audio_recorder.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';

/// Streams captured PCM through VoiceKey's Doubao or WeType protocol port.
final class OnlineSpeechRecognitionService
    implements
        SpeechRecognitionService,
        StreamingSpeechRecognitionService,
        FinalizedTranscriptSpeechRecognitionService,
        RetainedAudioSpeechRecognitionService {
  static const _maxPcmBytes = 16000 * 2 * 60;

  OnlineSpeechRecognitionService({
    required this._recorder,
    required this._bridge,
    required SpeechRecognitionMode mode,
    Future<String> Function()? supportDirectoryPath,
  }) : _mode = mode,
       _supportDirectoryPath =
           supportDirectoryPath ?? _defaultSupportDirectoryPath {
    if (mode != SpeechRecognitionMode.doubao &&
        mode != SpeechRecognitionMode.wetype) {
      throw ArgumentError.value(mode, 'mode', 'Expected an online ASR mode');
    }
  }

  final SpeechAudioRecorder _recorder;
  final OnlineAsrNativeBridge _bridge;
  final SpeechRecognitionMode _mode;
  final Future<String> Function() _supportDirectoryPath;
  final StreamController<String> _transcripts = StreamController.broadcast();
  final StreamController<String> _finalizedTranscripts =
      StreamController.broadcast();

  _OnlineRecordingSession? _session;
  int _generation = 0;
  bool _starting = false;
  bool _isRecording = false;
  bool _disposed = false;
  Uint8List? _lastAudio;
  Future<void> _recorderQueue = Future<void>.value();

  static Future<String> _defaultSupportDirectoryPath() async =>
      (await getApplicationSupportDirectory()).path;

  @override
  Stream<String> get transcriptStream => _transcripts.stream;

  @override
  Stream<String> get finalizedTranscriptStream => _finalizedTranscripts.stream;

  @override
  String get recognitionMode => _mode.name;

  @override
  bool get usedFallback => false;

  @override
  bool get isRecording => _isRecording;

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

  bool _current(_OnlineRecordingSession session) =>
      !_disposed &&
      !session.cancelled &&
      identical(_session, session) &&
      session.generation == _generation;

  void _check(_OnlineRecordingSession session) {
    if (!_current(session)) throw const SpeechRecognitionCancelled();
  }

  @override
  Future<void> initialize() async {
    if (_disposed) throw const SpeechRecognitionException('语音识别已关闭');
    await _bridge.initialize();
  }

  @override
  Future<void> start() async {
    if (_disposed) throw const SpeechRecognitionException('语音识别已关闭');
    if (_isRecording || _starting) {
      throw const SpeechRecognitionException('语音识别正在录音');
    }
    _starting = true;
    _lastAudio = null;
    final session = _OnlineRecordingSession(++_generation);
    _session = session;
    try {
      if (!await _recorder.hasPermission()) {
        throw const SpeechPermissionDeniedException();
      }
      _check(session);
      final supportDirectory = await _supportDirectoryPath();
      session.nativeSession = await _bridge.createSession(
        _mode,
        supportDirectory,
      );
      _check(session);
      await _withRecorder(() async {
        _check(session);
        final audioStream = await _recorder.startStream();
        _check(session);
        session.subscription = audioStream.listen(
          (chunk) => _onAudioChunk(session, chunk),
          onError: (Object _, StackTrace __) {
            session.error = '录音失败，请重试';
            session.finishInput();
          },
          onDone: session.finishInput,
        );
        _isRecording = true;
      });
      _check(session);
      session.transcriptTimer = Timer.periodic(
        const Duration(milliseconds: 80),
        (_) => unawaited(_refreshTranscript(session)),
      );
    } on SpeechRecognitionException {
      session.cancelled = true;
      session.finishInput();
      if (identical(_session, session)) {
        _session = null;
        _isRecording = false;
      }
      await _release(session, cancelNative: true);
      rethrow;
    } on Object {
      session.cancelled = true;
      session.finishInput();
      if (identical(_session, session)) {
        _session = null;
        _isRecording = false;
      }
      await _release(session, cancelNative: true);
      throw SpeechRecognitionException(
        _mode == SpeechRecognitionMode.doubao
            ? '无法连接豆包识别，请检查网络后重试'
            : '无法连接微信输入法识别，请检查网络后重试',
      );
    } finally {
      if (session.generation == _generation) _starting = false;
    }
  }

  void _onAudioChunk(_OnlineRecordingSession session, Uint8List chunk) {
    if (!_current(session)) return;
    final remaining = _maxPcmBytes - session.audio.length;
    final acceptedLength = chunk.length < remaining ? chunk.length : remaining;
    if (acceptedLength <= 0) {
      session.error ??= '录音不能超过 60 秒';
      return;
    }
    final acceptedChunk = acceptedLength == chunk.length
        ? chunk
        : Uint8List.sublistView(chunk, 0, acceptedLength);
    session.audio.add(acceptedChunk);
    if (acceptedLength < chunk.length) {
      session.error ??= '录音不能超过 60 秒';
    }
    final samples = _samplesFromChunk(session, acceptedChunk);
    if (samples.isEmpty || session.error != null) return;
    session.pushQueue = session.pushQueue
        .then((_) async {
          if (!_current(session) || session.error != null) return;
          final nativeSession = session.nativeSession;
          if (nativeSession == null) return;
          await _bridge.pushPcm(nativeSession, samples);
        })
        .catchError((Object _) {
          session.error ??= '在线识别连接中断，请重试';
        });
  }

  List<int> _samplesFromChunk(
    _OnlineRecordingSession session,
    Uint8List chunk,
  ) {
    final bytes = <int>[
      if (session.pendingSampleByte case final pending?) pending,
      ...chunk,
    ];
    final evenLength = bytes.length - bytes.length % 2;
    session.pendingSampleByte = evenLength == bytes.length ? null : bytes.last;
    if (evenLength == 0) return const [];
    final data = ByteData.sublistView(
      Uint8List.fromList(bytes.sublist(0, evenLength)),
    );
    return List<int>.generate(
      evenLength ~/ 2,
      (index) => data.getInt16(index * 2, Endian.little),
      growable: false,
    );
  }

  Future<void> _refreshTranscript(_OnlineRecordingSession session) async {
    if (!_current(session) || session.pollingTranscript) return;
    final nativeSession = session.nativeSession;
    if (nativeSession == null) return;
    session.pollingTranscript = true;
    try {
      final text = await _bridge.latestTranscript(nativeSession);
      if (_current(session) && text.isNotEmpty && text != session.lastText) {
        session.lastText = text;
        _transcripts.add(text);
      }
    } on Object {
      // The finalization call reports a stable error if the bridge failed.
    } finally {
      session.pollingTranscript = false;
    }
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
        throw SpeechRecognitionException(session.error!);
      }
      final recorded = session.audio.takeBytes();
      final evenLength = recorded.length - recorded.length % 2;
      if (evenLength == 0) {
        throw const SpeechRecognitionException('录音数据为空，请重试');
      }
      _lastAudio = Uint8List.fromList(recorded.sublist(0, evenLength));
      final nativeSession = session.nativeSession;
      if (nativeSession == null) {
        throw const SpeechRecognitionException('在线识别会话已结束');
      }
      session.transcriptTimer?.cancel();
      final text = await _bridge.finishSession(nativeSession);
      finishedNatively = true;
      _check(session);
      session.lastText = text;
      if (text.isNotEmpty) {
        _transcripts.add(text);
        _finalizedTranscripts.add(text);
      }
      return SpeechRecognitionResult(text: text, mode: _mode.name);
    } on SpeechRecognitionException {
      rethrow;
    } on Object {
      throw const SpeechRecognitionException('在线语音识别失败，请重试');
    } finally {
      if (identical(_session, session)) _session = null;
      await _release(session, cancelNative: !finishedNatively);
    }
  }

  Future<void> _release(
    _OnlineRecordingSession session, {
    required bool cancelNative,
  }) async {
    session.transcriptTimer?.cancel();
    try {
      await session.subscription?.cancel();
    } on Object {
      // Native session cleanup still runs if the recorder stream already ended.
    }
    session.finishInput();
    try {
      await session.pushQueue;
    } on Object {
      // The queued operation records errors on the session.
    }
    final nativeSession = session.nativeSession;
    session.nativeSession = null;
    if (cancelNative && nativeSession != null) {
      try {
        await _bridge.cancelSession(nativeSession);
      } on Object {
        // Dropping the opaque FRB handle releases its remaining native state.
      }
    }
    session.audio.clear();
  }

  @override
  Future<void> cancel() async {
    ++_generation;
    final session = _session;
    _session = null;
    final stopRecorder = _isRecording || _starting;
    _isRecording = false;
    _starting = false;
    if (session != null) {
      session.cancelled = true;
      session.finishInput();
    }
    if (stopRecorder) {
      try {
        await _withRecorder(_recorder.cancel);
      } on Object {
        // Continue releasing network and audio resources.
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

final class _OnlineRecordingSession {
  _OnlineRecordingSession(this.generation);

  final int generation;
  final BytesBuilder audio = BytesBuilder(copy: false);
  final Completer<void> done = Completer<void>();
  StreamSubscription<Uint8List>? subscription;
  Timer? transcriptTimer;
  Object? nativeSession;
  String? error;
  int? pendingSampleByte;
  String lastText = '';
  Future<void> pushQueue = Future<void>.value();
  bool cancelled = false;
  bool pollingTranscript = false;

  void finishInput() {
    if (!done.isCompleted) done.complete();
  }
}
