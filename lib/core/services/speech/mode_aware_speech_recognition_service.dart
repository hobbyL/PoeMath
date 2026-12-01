import 'dart:async';
import 'dart:typed_data';

import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

typedef SpeechBackendFactory = SpeechRecognitionService Function();

/// Routes each utterance to the globally selected backend and keeps that
/// backend fixed until stop/cancel, even if the setting changes mid-session.
final class ModeAwareSpeechRecognitionService
    implements
        SpeechRecognitionService,
        StreamingSpeechRecognitionService,
        FinalizedTranscriptSpeechRecognitionService,
        RetainedAudioSpeechRecognitionService {
  ModeAwareSpeechRecognitionService({
    required this._settingsRepository,
    required this._tencentFactory,
    required this._doubaoFactory,
    required this._wetypeFactory,
    required this._offlineFactory,
  });

  final SettingsRepository _settingsRepository;
  final SpeechBackendFactory _tencentFactory;
  final SpeechBackendFactory _doubaoFactory;
  final SpeechBackendFactory _wetypeFactory;
  final SpeechBackendFactory _offlineFactory;
  final StreamController<String> _transcripts = StreamController.broadcast();
  final StreamController<String> _finalizedTranscripts =
      StreamController.broadcast();

  SpeechRecognitionService? _backend;
  SpeechRecognitionMode? _backendMode;
  SpeechRecognitionMode? _sessionMode;
  StreamSubscription<String>? _transcriptSubscription;
  StreamSubscription<String>? _finalizedSubscription;
  int _generation = 0;
  bool _starting = false;
  bool _isRecording = false;
  bool _disposed = false;

  @override
  Stream<String> get transcriptStream => _transcripts.stream;

  @override
  Stream<String> get finalizedTranscriptStream => _finalizedTranscripts.stream;

  @override
  bool get isRecording => _isRecording;

  @override
  String get recognitionMode {
    final backend = _backend;
    if (backend is StreamingSpeechRecognitionService) {
      return (backend as StreamingSpeechRecognitionService).recognitionMode;
    }
    return _sessionMode?.name ?? SpeechRecognitionMode.tencent.name;
  }

  @override
  bool get usedFallback {
    final backend = _backend;
    return backend is StreamingSpeechRecognitionService &&
        (backend as StreamingSpeechRecognitionService).usedFallback;
  }

  @override
  Uint8List? takeLastAudio() {
    final backend = _backend;
    return backend is RetainedAudioSpeechRecognitionService
        ? (backend as RetainedAudioSpeechRecognitionService).takeLastAudio()
        : null;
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
    final generation = ++_generation;
    final mode = _settingsRepository.speechRecognitionMode;
    _sessionMode = mode;
    try {
      await _detachForwarders();
      if (generation != _generation) {
        throw const SpeechRecognitionCancelled();
      }
      if (_backendMode != mode) {
        final previous = _backend;
        _backend = null;
        _backendMode = null;
        if (previous != null) {
          await previous.cancel();
          await previous.dispose();
        }
      }
      final backend = _backend ??= switch (mode) {
        SpeechRecognitionMode.tencent => _tencentFactory(),
        SpeechRecognitionMode.doubao => _doubaoFactory(),
        SpeechRecognitionMode.wetype => _wetypeFactory(),
        SpeechRecognitionMode.offline => _offlineFactory(),
      };
      _backendMode = mode;
      _attachForwarders(backend, generation);
      await backend.initialize();
      if (generation != _generation) {
        throw const SpeechRecognitionCancelled();
      }
      await backend.start();
      if (generation != _generation) {
        throw const SpeechRecognitionCancelled();
      }
      _isRecording = true;
    } on Object {
      await _detachForwarders();
      rethrow;
    } finally {
      if (generation == _generation) _starting = false;
    }
  }

  void _attachForwarders(SpeechRecognitionService backend, int generation) {
    if (backend is StreamingSpeechRecognitionService) {
      _transcriptSubscription = (backend as StreamingSpeechRecognitionService)
          .transcriptStream
          .listen((text) {
            if (!_disposed && generation == _generation) _transcripts.add(text);
          });
    }
    if (backend is FinalizedTranscriptSpeechRecognitionService) {
      _finalizedSubscription =
          (backend as FinalizedTranscriptSpeechRecognitionService)
              .finalizedTranscriptStream
              .listen((text) {
                if (!_disposed && generation == _generation) {
                  _finalizedTranscripts.add(text);
                }
              });
    }
  }

  Future<void> _detachForwarders() async {
    final transcript = _transcriptSubscription;
    final finalized = _finalizedSubscription;
    _transcriptSubscription = null;
    _finalizedSubscription = null;
    await transcript?.cancel();
    await finalized?.cancel();
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    final backend = _backend;
    if (!_isRecording || backend == null) {
      throw const SpeechRecognitionException('当前没有正在进行的录音');
    }
    _isRecording = false;
    try {
      return await backend.stop();
    } finally {
      await _detachForwarders();
    }
  }

  @override
  Future<void> cancel() async {
    ++_generation;
    _isRecording = false;
    _starting = false;
    await _detachForwarders();
    await _backend?.cancel();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await cancel();
    _disposed = true;
    final backend = _backend;
    _backend = null;
    _backendMode = null;
    await backend?.dispose();
    await _transcripts.close();
    await _finalizedTranscripts.close();
  }
}
