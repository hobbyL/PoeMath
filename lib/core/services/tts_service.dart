// lib/core/services/tts_service.dart
//
// 中英文共用已配置的 TTS 服务；应用默认禁止设备系统音色及自动回退。

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_tts/flutter_tts.dart';

import 'package:poemath/core/services/cache_file_storage.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/pcm_stream_player.dart';
import 'package:poemath/core/services/tts/worker_tts_client.dart';
import 'package:poemath/core/services/tts/narration_audio_cache.dart';
import 'package:poemath/core/services/tts/narration_player.dart';
import 'package:poemath/core/services/tts/narration_session.dart';
import 'package:poemath/core/services/tts/system_tts_file_synthesizer.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

/// flutter_tts 的错误/取消回调不保证结束 speak Future，需要独立释放等待。
class _SystemSpeech {
  _SystemSpeech(this.generation);

  final int generation;
  final completion = Completer<void>();
}

/// TTS 朗读服务。
///
/// 支持全文朗读、逐句/逐行朗读与音色选择；云端模式逐段合成、
/// 逐段播放，`onLineStart` / `onSentenceStart` 回调时序与系统模式一致。
class TtsService {
  static const String _logTag = 'Tts';

  /// 云端合成内存 LRU 容量（行级 mp3，< 2MB）。
  static const int _cloudCacheCapacity = 32;
  static const int _cloudCacheByteLimit = 8 * 1024 * 1024;
  int _cloudCacheBytes = 0;
  int _cloudCacheGeneration = 0;

  FlutterTts? _systemTts;
  FlutterTts get _tts => _systemTts ??= FlutterTts();
  final SettingsRepository _settings;
  final WorkerTtsClient? _cloudClient;
  final MimoTtsClient? _mimoClient;
  final FishTtsClient? _fishClient;
  final PcmStreamPlayer Function()? _pcmPlayerFactory;
  final Future<void> Function(bool active)? onPlaybackStateChanged;

  /// 旧系统引擎的兼容接口，仅显式启用时可用；应用使用默认服务模式。
  final bool allowSystemFallback;

  CloudAudioPlayer? _cloudPlayer;
  PcmStreamPlayer? _pcmPlayer;
  SystemTtsFileSynthesizer? _fileSynthesizer;
  final NarrationPlayer Function()? _narrationPlayerFactory;
  NarrationSession? _narration;
  Future<void>? _narrationRetirement;
  final Map<String, Uint8List> _cloudCache = <String, Uint8List>{};

  WorkerTtsConfig? _cloudConfig;
  MimoTtsConfig? _mimoConfig;
  FishTtsConfig? _fishConfig;
  TtsBackend? _activeBackend;

  /// 鉴权类错误（401）后置位：本次朗读整段降级系统音色，
  /// 避免逐行重复撞错；下次朗读入口重置。
  bool _cloudSessionDisabled = false;

  bool _initialized = false;
  bool _isSpeaking = false;
  int? _playbackStateSessionId;
  _SystemSpeech? _systemSpeech;

  /// 用户停止或当前系统语音取消/出错后终止序列，新会话入口复位。
  bool _stopRequested = false;

  /// 会话代际令牌：新朗读入口 / [stop] / [dispose] 均递增。
  ///
  /// 朗读入口在方法最前（任何 await 之前，含引擎初始化与云端状态刷新
  /// 窗口）递增并捕获本会话代际——入口调用即宣告新会话诞生，窗口内
  /// 的 stop/dispose 递增计数后，本会话首个循环检查即死。在途会话在
  /// 循环迭代与段发起（onReady 触发、`play(bytes)` / `speak(text)`
  /// 发起）前校验，失配即退出——根治「stop 失败后旧循环复活双读」
  /// 「停止后合成返回仍出声的孤儿音频」与「初始化窗口内页面已销毁
  /// resume 后整首照播」三类竞态，不再依赖事件循环时序运气。
  int _sessionGeneration = 0;

  TtsService(
    this._settings, {
    FlutterTts? flutterTts,
    this._cloudClient,
    this._mimoClient,
    this._fishClient,
    this._pcmPlayer,
    this._pcmPlayerFactory,
    this._cloudPlayer,
    this._fileSynthesizer,
    this._narrationPlayerFactory,
    this.onPlaybackStateChanged,
    this.allowSystemFallback = false,
  }) : _systemTts = flutterTts;

  /// 当前是否正在朗读。
  bool get isSpeaking => _isSpeaking;

  CacheUsage get cloudCacheUsage =>
      CacheUsage(bytes: _cloudCacheBytes, entries: _cloudCache.length);

  /// 释放缓存，不打断当前播放；旧合成结果不能重新填入缓存。
  void clearCloudCache() {
    _cloudCacheGeneration++;
    _cloudCache.clear();
    _cloudCacheBytes = 0;
  }

  /// 当前会话代际令牌。
  ///
  /// 页面用途：朗读回调均携带本会话的 `sessionId`，回调内比对
  /// `sessionId == tts.currentSessionId` 即可判断「我是否仍是当前会话」，
  /// 页面无需自建代际计数器与服务 lockstep 维护（挂账 R3）。
  ///
  /// 页面侧若需在 catch/finally（非回调）中做同样判断，可在入口同步段
  /// 捕获：`final f = tts.speakLines(...); final id = tts.currentSessionId;`
  /// ——朗读入口在任何 await 之前递增令牌，两语句之间无挂起点，读到的
  /// 即本次会话的 id。
  int get currentSessionId => _sessionGeneration;

  /// 云端播放器（懒创建，未注入且从未走云路径时为 null，不触平台通道）。
  CloudAudioPlayer get _cloudPlayerResolved =>
      _cloudPlayer ??= AudioplayersCloudAudioPlayer();

  PcmStreamPlayer get _pcmPlayerResolved =>
      _pcmPlayer ??= _pcmPlayerFactory?.call() ?? AudioStreamPcmPlayer();

  TtsBackend? _snapshotBackend() {
    // Existing test and compatibility constructions inject only the Worker
    // client. Production injects all clients through Riverpod.
    if (_mimoClient == null && _fishClient == null) return TtsBackend.worker;
    try {
      return _settings.ttsBackend;
    } on Object {
      AppLogger.w('读取 TTS 服务选择失败', tag: _logTag);
      return null;
    }
  }

  void _warmMimoPlayer() {
    if (_mimoClient == null || _activeBackend != TtsBackend.mimo) return;
    unawaited(
      _pcmPlayerResolved.prepare().catchError((Object error) {
        AppLogger.w('准备 MiMo 播放器失败：$error', tag: _logTag);
      }),
    );
  }

  /// 初始化 TTS 引擎。
  Future<void> _ensureInitialized() async {
    if (_initialized) return;

    await _runEngineOperation('语音引擎初始化失败', () async {
      await _tts.setLanguage('zh-CN');
      await _tts.setSpeechRate(_settings.ttsSpeed);
      await _tts.setVolume(1.0);
      await _tts.setPitch(1.0);

      final savedVoice = _settings.ttsVoice;
      if (savedVoice != null) {
        await _tts.setVoice(savedVoice);
      }

      // 该设置决定后续 speak() 的 Future 是否等待朗读完成，
      // 必须在第一次 speak() 之前启用。
      await _tts.awaitSpeakCompletion(true);

      // 只有当前实际调用的系统 utterance 接收引擎事件。旧系统 stop/error
      // 不能打断云端合成、播放或教材文件朗读。保留会话身份，让页面的
      // catch/finally 仍能恢复按钮并显示错误。
      _tts.setCancelHandler(() {
        if (_currentSystemSpeech == null) return;
        _stopRequested = true;
        _finishSystemSpeech();
      });

      _tts.setErrorHandler((message) {
        final speech = _currentSystemSpeech;
        if (speech == null) return;
        _stopRequested = true;
        speech.completion.completeError(TtsException('语音引擎异常：$message'));
      });
    });

    _initialized = true;
  }

  /// 朗读会话入口：刷新云端可用状态（开关 + 自建服务验证）。
  Future<void> _refreshCloudState({bool forProviderPreview = false}) async {
    final generation = _sessionGeneration;
    _cloudSessionDisabled = false;
    _cloudConfig = null;
    _mimoConfig = null;
    _fishConfig = null;
    if (_cloudClient == null && _mimoClient == null && _fishClient == null) {
      return;
    }
    if (!forProviderPreview && !_settings.ttsCloudEnabled) {
      return;
    }
    try {
      switch (_activeBackend ?? _snapshotBackend()) {
        case TtsBackend.worker:
          if (_cloudClient == null || !await _settings.isWorkerTtsVerified()) {
            return;
          }
          final config = await _settings.readWorkerTtsConfig();
          if (generation != _sessionGeneration) return;
          _cloudConfig = config;
        case TtsBackend.mimo:
          if (_mimoClient == null || !await _settings.isMimoTtsVerified()) {
            return;
          }
          final config = await _settings.readMimoTtsConfig();
          if (generation != _sessionGeneration) return;
          _mimoConfig = config;
        case TtsBackend.fish:
          if (_fishClient == null || !await _settings.isFishTtsVerified()) {
            return;
          }
          final config = await _settings.readFishTtsConfig();
          if (generation != _sessionGeneration) return;
          _fishConfig = config;
        case TtsBackend.none:
          return;
        case null:
          return;
      }
    } on Object catch (error) {
      if (generation != _sessionGeneration) return;
      AppLogger.w('读取朗读服务配置失败：$error', tag: _logTag);
      _cloudConfig = null;
      _mimoConfig = null;
      _fishConfig = null;
    }
  }

  /// 本次会话是否走云端合成。
  bool get _cloudMode => switch (_activeBackend) {
    TtsBackend.worker =>
      _cloudClient != null && _cloudConfig != null && !_cloudSessionDisabled,
    TtsBackend.mimo =>
      _mimoClient != null && _mimoConfig != null && !_cloudSessionDisabled,
    TtsBackend.fish =>
      _fishClient != null && _fishConfig != null && !_cloudSessionDisabled,
    TtsBackend.none => false,
    null => false,
  };

  /// 严格合成：命中缓存或请求云端，异常上抛。
  Future<Uint8List> _synthesizeStrict(
    String text, {
    WorkerTtsVoice? voice,
  }) async {
    if (_activeBackend == TtsBackend.fish) {
      return _synthesizeFishStrict(text, voice: voice);
    }
    final voiceName = voice?.shortName ?? _settings.ttsCloudVoice;
    final style = voice == null ? _settings.ttsCloudStyle : 'general';
    final rate = workerRateFor(_settings.ttsSpeed);
    final cacheKey =
        'worker|${_cloudConfig!.base}|$voiceName|$style|$rate|$text';
    final cached = _cloudCache.remove(cacheKey);
    if (cached != null) {
      _cloudCache[cacheKey] = cached;
      return cached;
    }

    final generation = _sessionGeneration;
    final cacheGeneration = _cloudCacheGeneration;
    final bytes = await _cloudClient!.synthesize(
      config: _cloudConfig!,
      text: text,
      voice: voiceName,
      style: style,
      rate: rate,
    );
    if (generation == _sessionGeneration &&
        cacheGeneration == _cloudCacheGeneration) {
      _storeCache(cacheKey, bytes);
    }
    return bytes;
  }

  Future<Uint8List> _synthesizeFishStrict(
    String text, {
    WorkerTtsVoice? voice,
  }) async {
    final config = _fishConfig!;
    final referenceId = voice?.shortName ?? _settings.fishTtsChineseVoice;
    final speed = _settings.ttsSpeed;
    final key = NarrationAudioCache.key([
      1,
      'fish',
      config.base.toString(),
      config.model,
      referenceId,
      fishSpeedFor(speed),
      'mp3',
      text,
    ]);
    final cached = _cloudCache.remove(key);
    if (cached != null) {
      _cloudCache[key] = cached;
      return cached;
    }
    final generation = _sessionGeneration;
    final cacheGeneration = _cloudCacheGeneration;
    final bytes = await _fishClient!.synthesize(
      config: config,
      text: text,
      referenceId: referenceId,
      speed: speed,
    );
    if (_sessionCompleted(generation) &&
        cacheGeneration == _cloudCacheGeneration) {
      _storeCache(key, bytes);
    }
    return bytes;
  }

  /// 默认直接报告合成错误；仅旧引擎兼容模式允许返回 null 并回退。
  ///
  /// 鉴权类错误（401，key 被换/撤销）将本次朗读整段降级。
  Future<Uint8List?> _synthesizeCloud(String text) async {
    if (!_cloudMode) return null;
    try {
      return await _synthesizeStrict(text);
    } on CloudQuotaExceededException catch (error) {
      if (!allowSystemFallback) throw TtsException(error.message);
      _cloudSessionDisabled = true;
      return null;
    } on FishTtsException catch (error) {
      if (!allowSystemFallback) throw TtsException(error.message);
      _cloudSessionDisabled = true;
      return null;
    } on WorkerTtsException catch (error) {
      if (!allowSystemFallback) throw TtsException(error.message);
      if (error.kind == WorkerTtsErrorKind.authentication) {
        _cloudSessionDisabled = true;
      }
      AppLogger.w('云端合成失败，回退系统音色：${error.message}', tag: _logTag);
      return null;
    } on Object catch (error) {
      if (!allowSystemFallback) throw TtsException('语音合成失败，请重试', cause: error);
      AppLogger.w('云端合成异常，回退系统音色：$error', tag: _logTag);
      return null;
    }
  }

  Future<void> _streamMimoSegment(
    String text, {
    required int generation,
    void Function()? onFirstReady,
    WorkerTtsVoice? voice,
  }) async {
    final client = _mimoClient;
    final config = _mimoConfig;
    if (client == null || config == null) {
      throw const MimoTtsException(
        '请先保存并验证 MiMo 服务，再开启云端 TTS',
        kind: MimoTtsErrorKind.authentication,
      );
    }
    final voiceName = voice?.shortName ?? _settings.mimoTtsChineseVoice;
    await _pcmPlayerResolved.play(
      client.streamPcm16(
        config: config,
        text: text,
        voice: voiceName,
        paceInstruction: mimoPaceInstructionFor(_settings.ttsSpeed),
      ),
      onFirstChunk: () {
        if (!_sessionCompleted(generation)) {
          unawaited(_pcmPlayerResolved.stop());
          return;
        }
        onFirstReady?.call();
      },
    );
  }

  void _storeCache(String key, Uint8List bytes) {
    _cloudCacheBytes -= _cloudCache.remove(key)?.length ?? 0;
    if (bytes.length > _cloudCacheByteLimit) return;
    _cloudCache[key] = bytes;
    _cloudCacheBytes += bytes.length;
    while (_cloudCache.length > _cloudCacheCapacity ||
        _cloudCacheBytes > _cloudCacheByteLimit) {
      _cloudCacheBytes -= _cloudCache.remove(_cloudCache.keys.first)!.length;
    }
  }

  /// 单段朗读统一入口：使用已配置的服务，默认禁止系统引擎回退。
  ///
  /// [generation] 为本次朗读会话的代际令牌：在触发 [onFirstReady] 与
  /// 发起 `play(bytes)` / `speak(text)` **之前**校验（合成 await 返回后、
  /// 引擎准备完成后各校验一次），失配或已请求停止则返回，
  /// 不触发回调、不发起播放，
  /// 消灭「用户已请求停止后合成返回仍完整播出」的孤儿音频。
  ///
  /// [onFirstReady]：该段为本次朗读首段时，在播放动作**发起前**触发一次
  /// （云端在 `play(bytes)` 之前、系统在 `speak(text)` 之前）——语义是
  /// 「首段音频就绪、播放即将开始」，页面遮罩在出声前解除；播放失败
  /// 由页面的 catch/finally 恢复状态。合成/引擎准备异常路径不触发；
  /// 触发时若已请求停止
  /// （stop 抢跑）或会话已过期不触发。
  Future<void> _speakSegmentBestEffort(
    String text, {
    required int generation,
    void Function()? onFirstReady,
    bool systemOnly = false,
  }) async {
    if (_stopRequested || generation != _sessionGeneration) {
      return;
    }
    if (!allowSystemFallback && !_cloudMode) {
      throw const TtsException('请在“音频设置”中配置、验证并开启 TTS 服务');
    }
    if (!systemOnly && _cloudMode && _activeBackend == TtsBackend.mimo) {
      try {
        await _streamMimoSegment(
          text,
          generation: generation,
          onFirstReady: onFirstReady,
        );
        return;
      } on MimoTtsException catch (error) {
        if (!_sessionCompleted(generation)) return;
        if (!allowSystemFallback) {
          throw TtsException(error.message, cause: error);
        }
        _cloudSessionDisabled = true;
        AppLogger.w('MiMo 语音失败，回退系统音色：${error.message}', tag: _logTag);
      } on CloudQuotaExceededException catch (error) {
        if (!_sessionCompleted(generation)) return;
        if (!allowSystemFallback) {
          throw TtsException(error.message, cause: error);
        }
        _cloudSessionDisabled = true;
        AppLogger.w('MiMo 今日额度已用完：${error.message}', tag: _logTag);
      } on Object catch (error) {
        if (!_sessionCompleted(generation)) return;
        if (!allowSystemFallback) {
          throw TtsException('MiMo 音频播放失败，请稍后重试', cause: error);
        }
        _cloudSessionDisabled = true;
        AppLogger.w('MiMo 音频播放失败，回退系统音色：$error', tag: _logTag);
      }
    }
    if (!systemOnly &&
        _cloudMode &&
        (_activeBackend == TtsBackend.worker ||
            _activeBackend == TtsBackend.fish)) {
      final Uint8List? bytes;
      try {
        bytes = await _synthesizeCloud(text);
      } on Object {
        if (!_sessionCompleted(generation)) return;
        rethrow;
      }
      if (bytes != null) {
        // 合成 await 是长窗口：返回后再次校验代际，stop 抢跑或新会话
        // 接管均不再发起播放（孤儿音频根治点）。
        if (_stopRequested || generation != _sessionGeneration) {
          return;
        }
        // 首段就绪：在播放动作发起前触发，遮罩在出声前解除。
        onFirstReady?.call();
        if (!_sessionCompleted(generation)) return;
        try {
          await _cloudPlayerResolved.play(bytes);
          return;
        } on Object catch (error) {
          if (!_sessionCompleted(generation)) return;
          // 已开始播放后不自动补读，避免重复；也不能漏句后宣称整首完成。
          AppLogger.w('云端音频播放失败，停止本次朗读：$error', tag: _logTag);
          throw TtsException('云端音频播放失败，请稍后重试', cause: error);
        }
      }
    }
    // 合成取消或旧请求返回时，不再初始化系统引擎触发额外错误。
    if (!_sessionCompleted(generation)) return;
    if (!allowSystemFallback) {
      throw const TtsException('TTS 服务暂时不可用，请重试');
    }
    // 云音频可直接播放；只有实际回退系统朗读时才初始化本机引擎。
    await _ensureInitialized();
    // failureMessage 会被页面拼接前缀（如「朗读失败：${message}」），
    // 文案须自成体系且不含前缀字样，避免「朗读失败：朗读失败」式重复。
    await _runEngineOperation('系统语音引擎异常', () async {
      await _tts.setSpeechRate(_settings.ttsSpeed);
      // 播放动作发起前触发（紧随 setSpeechRate、speak 之前）；
      // stop 抢跑或代际失配则整段不发起（含系统路径的孤儿音频守卫）。
      if (_stopRequested || generation != _sessionGeneration) return;
      onFirstReady?.call();
      if (!_sessionCompleted(generation)) return;
      final speech = _SystemSpeech(generation);
      _systemSpeech = speech;
      try {
        final playing = Future<void>.sync(() async {
          final result = await _tts.speak(text);
          if (!_sessionCompleted(generation)) return;
          if (result == 0 || result == -1 || result == false) {
            throw const TtsException('系统语音引擎未能开始朗读，请检查中文音色后重试');
          }
        });
        // Android 的 onError/onStop 可能只有回调，speak Future 始终不返回。
        // 同时监听两条完成路径，迟到的插件结果也会被消费。
        await Future.any([playing, speech.completion.future]);
      } finally {
        if (identical(_systemSpeech, speech)) _systemSpeech = null;
      }
    });
  }

  /// 会话是否完整跑完（未被 stop 打断、未被新会话接管）。
  bool _sessionCompleted(int generation) =>
      !_stopRequested && generation == _sessionGeneration;

  void _setPlaybackState(int generation, bool active) {
    if (active) {
      if (!_sessionCompleted(generation)) return;
      _playbackStateSessionId = generation;
    } else {
      if (_playbackStateSessionId != generation) return;
      _playbackStateSessionId = null;
    }
    final callback = onPlaybackStateChanged;
    if (callback == null) return;
    unawaited(
      Future<void>.sync(() async => callback(active))
          .catchError((Object error) {
            AppLogger.w('更新系统朗读状态失败：$error', tag: _logTag);
          }),
    );
  }

  void _clearPlaybackState() {
    final generation = _playbackStateSessionId;
    if (generation != null) _setPlaybackState(generation, false);
  }

  _SystemSpeech? get _currentSystemSpeech {
    final speech = _systemSpeech;
    return speech != null &&
            speech.generation == _sessionGeneration &&
            !speech.completion.isCompleted
        ? speech
        : null;
  }

  void _finishSystemSpeech() {
    final speech = _systemSpeech;
    _systemSpeech = null;
    if (speech != null && !speech.completion.isCompleted) {
      speech.completion.complete();
    }
  }

  Future<T> _runEngineOperation<T>(
    String failureMessage,
    Future<T> Function() operation,
  ) async {
    try {
      return await operation();
    } on TtsException {
      rethrow;
    } on Object catch (error) {
      // `on Object` 而非 `on Exception`：操作体内会读 `_settings`（Hive），
      // `HiveError extends Error` 不被 `on Exception` 接住 —— 它会**穿透**
      // 本方法，绕过这里的统一包装，把裸 `HiveError` 抛给页面。下游调用点
      // 普遍按 `TtsException` 分层处理（透传中文 message + 通用兜底），
      // 包装一旦缺失，这些分支全部失效。
      throw TtsException(failureMessage, cause: error);
    }
  }

  /// 获取可用的中文音色列表（已去重）。
  ///
  /// 返回 `List<Map<String, String>>`，每个 Map 至少包含 name 和 locale。
  /// 仅返回 locale 以 "zh" 开头的音色（zh-CN, zh-TW, zh-HK 等）。
  /// 按 name+locale 去重，避免 Android 上返回多个完全相同的条目。
  Future<List<Map<String, String>>> getChineseVoices() =>
      getVoices(language: 'zh');

  /// 音色请求显式按语言筛选；不改变当前中文朗读偏好。
  Future<List<Map<String, String>>> getVoices({
    required String language,
  }) async {
    await _ensureInitialized();
    final Object? voices = await _runEngineOperation<Object?>(
      '获取系统音色失败',
      () => _tts.getVoices,
    );
    if (voices is! List<Object?>) {
      throw const TtsException('系统返回了无效的音色数据');
    }

    final seen = <String>{};
    final chineseVoices = <Map<String, String>>[];

    for (final voice in voices) {
      if (voice is! Map<Object?, Object?>) continue;
      final locale = (voice['locale'] ?? '').toString();
      if (locale.split(RegExp('[-_]')).first.toLowerCase() !=
          language.toLowerCase()) {
        continue;
      }

      final name = (voice['name'] ?? '').toString();
      final key = '$name|$locale';
      if (seen.contains(key)) continue;
      seen.add(key);

      chineseVoices.add({
        'name': name,
        'locale': locale,
        if (voice['network_required'] != null)
          'network_required': voice['network_required'].toString(),
      });
    }

    // 按 locale → name 排序，zh-CN 优先
    chineseVoices.sort((a, b) {
      final localeCompare = a['locale']!.compareTo(b['locale']!);
      if (localeCompare != 0) return localeCompare;
      return a['name']!.compareTo(b['name']!);
    });

    return chineseVoices;
  }

  /// 设置系统音色并保存到设置。传 null 恢复系统默认。
  Future<void> setVoice(Map<String, String>? voice) async {
    await _ensureInitialized();
    await _runEngineOperation('设置系统音色失败', () async {
      if (voice != null) {
        await _tts.setVoice(voice);
      } else {
        // 恢复默认：重设语言让系统选择默认音色
        await _tts.setLanguage('zh-CN');
      }
    });
    await _settings.setTtsVoice(voice);
  }

  /// 试听当前音色；只有显式兼容模式使用旧系统音色。
  Future<void> preview(String text) =>
      allowSystemFallback ? _speak(text, systemOnly: true) : previewCloud(text);

  /// 使用已配置的服务试听，失败上抛具体原因（设置页展示）。
  /// [voice] 仅覆盖本次试听的音色，并使用通用风格，不修改中文音色设置。
  /// 显式 [backend] 允许试听未启用但已验证的服务，不改变当前服务选择。
  Future<void> previewCloud(
    String text, {
    WorkerTtsVoice? voice,
    TtsBackend? backend,
  }) async {
    _activeBackend = backend ?? _snapshotBackend();
    _warmMimoPlayer();
    final stopping = stop();
    final generation = _sessionGeneration;
    await stopping;
    if (generation != _sessionGeneration) return;
    _stopRequested = false;
    _isSpeaking = true;
    try {
      await _refreshCloudState(forProviderPreview: backend != null);
    } on Object {
      if (generation == _sessionGeneration) _isSpeaking = false;
      rethrow;
    }
    if (generation != _sessionGeneration) return;
    if (_activeBackend == TtsBackend.mimo) {
      if (_mimoClient == null || _mimoConfig == null) {
        _isSpeaking = false;
        throw const MimoTtsException(
          '请先保存并验证 MiMo 服务',
          kind: MimoTtsErrorKind.authentication,
        );
      }
      try {
        await _streamMimoSegment(
          text,
          generation: generation,
          voice: voice,
          onFirstReady: () => _setPlaybackState(generation, true),
        );
      } finally {
        if (generation == _sessionGeneration) {
          _isSpeaking = false;
          _setPlaybackState(generation, false);
        }
      }
      return;
    }
    if (_activeBackend == TtsBackend.fish &&
        (_fishClient == null || _fishConfig == null)) {
      _isSpeaking = false;
      throw const FishTtsException(
        '请先保存并验证 Fish Audio 服务',
        kind: FishTtsErrorKind.authentication,
      );
    }
    if (_activeBackend != TtsBackend.fish &&
        (_cloudClient == null || _cloudConfig == null)) {
      _isSpeaking = false;
      throw const WorkerTtsException(
        '请先保存并验证 TTS 服务',
        kind: WorkerTtsErrorKind.authentication,
      );
    }
    try {
      final bytes = await _synthesizeStrict(text, voice: voice);
      if (generation != _sessionGeneration) return;
      _setPlaybackState(generation, true);
      await _cloudPlayerResolved.play(bytes);
    } on Object {
      if (generation != _sessionGeneration) return;
      rethrow;
    } finally {
      if (generation == _sessionGeneration) {
        _isSpeaking = false;
        _setPlaybackState(generation, false);
      }
    }
  }

  /// 验证自建服务配置（使用短文本进行真实合成探测）。
  ///
  /// 设置页专用入口：异常上抛由页面展示具体原因。
  Future<void> verifyCloud(WorkerTtsConfig config) async {
    final client = _cloudClient;
    if (client == null) {
      throw const WorkerTtsException(
        '语音服务客户端不可用',
        kind: WorkerTtsErrorKind.response,
      );
    }
    await client.verify(config);
  }

  /// 验证 MiMo 预置音色服务（设置页专用，使用短 WAV 合成探测）。
  Future<void> verifyMimo(MimoTtsConfig config) async {
    final client = _mimoClient;
    if (client == null) {
      throw const MimoTtsException(
        'MiMo 语音客户端不可用',
        kind: MimoTtsErrorKind.response,
      );
    }
    await client.verify(config);
  }

  Future<void> verifyFish(FishTtsConfig config) async {
    final client = _fishClient;
    if (client == null) {
      throw const FishTtsException(
        'Fish Audio 客户端不可用',
        kind: FishTtsErrorKind.response,
      );
    }
    await client.verify(config);
  }

  /// 拉取云端音色目录（voices 端点无需认证）。
  ///
  /// 地址取自已保存的设置；失败上抛，调用方回退内置精选。
  Future<List<WorkerTtsVoice>> listCloudVoices({
    String locale = 'zh-CN',
    TtsBackend? backend,
  }) async {
    final selectedBackend = backend ?? _snapshotBackend();
    if (selectedBackend == TtsBackend.fish) {
      final english = locale.split(RegExp('[-_]')).first.toLowerCase() == 'en';
      final config = await _settings.readFishTtsConfig();
      final client = _fishClient;
      if (client == null || config == null) {
        throw const FishTtsException(
          '请先配置 Fish Audio 服务',
          kind: FishTtsErrorKind.authentication,
        );
      }
      return (await client.listVoices(
        config: config,
        language: english ? 'en' : 'zh',
      )).voices;
    }
    if (selectedBackend == TtsBackend.mimo) {
      return locale.split(RegExp('[-_]')).first.toLowerCase() == 'en'
          ? kMimoEnglishVoices
          : kMimoChineseVoices;
    }
    final client = _cloudClient;
    if (client == null) {
      throw const WorkerTtsException(
        '语音服务客户端不可用',
        kind: WorkerTtsErrorKind.response,
      );
    }
    return client.listVoices(
      WorkerTtsClient.normalizeBaseUrl(_settings.ttsCloudBaseUrl),
      locale: locale,
    );
  }

  /// 朗读文本（全文一次性读完）。
  ///
  /// [onReady] 在首段播放动作发起时触发一次（合成成功后、play/speak 之前，
  /// 缓存命中/系统 TTS 也保证触发）；合成异常或已请求停止时不触发。
  /// 回调携带本次会话的 `sessionId`（见 [currentSessionId]），调用方据此
  /// 判断回调归属，无需自建代际计数器。
  ///
  /// 云端模式下该段合成成功但播放失败时上抛 [TtsException]，
  /// 页面按朗读失败提示，不再静默（缺陷 4）。
  Future<void> speak(String text, {void Function(int sessionId)? onReady}) =>
      _speak(text, onReady: onReady);

  Future<void> _speak(
    String text, {
    void Function(int sessionId)? onReady,
    bool systemOnly = false,
  }) async {
    _clearPlaybackState();
    final retiring = _retireNarration();
    _finishSystemSpeech();
    // 会话令牌在入口同步段捕获（任何 await 之前，含引擎初始化与云端
    // 状态刷新窗口）：入口调用本身即宣告新会话诞生，此后窗口内任何
    // stop/dispose 递增代际都会使本会话在首个段检查即死——消灭
    // 「冷启动初始化窗口内页面已销毁，resume 后整首照播」（缺陷 1）。
    // 停止标志同时复位——新会话自身需在「先 stop 再 speak」流程
    // （如跟读范读切换）后正常运行；旧会话不再因复位而复活。
    final generation = ++_sessionGeneration;
    _stopRequested = false;
    _isSpeaking = true;
    _activeBackend = _snapshotBackend();
    _mimoClient?.cancelPending();
    _fishClient?.cancelPending();
    _warmMimoPlayer();

    try {
      if (retiring != null) {
        await retiring;
        if (generation != _sessionGeneration) return;
      }
      if (!systemOnly) await _refreshCloudState();
      if (allowSystemFallback &&
          (systemOnly || !_cloudMode) &&
          _sessionCompleted(generation)) {
        await _ensureInitialized();
      }
      await _speakSegmentBestEffort(
        text,
        generation: generation,
        onFirstReady: () {
          _setPlaybackState(generation, true);
          onReady?.call(generation);
        },
        systemOnly: systemOnly,
      );
    } finally {
      // 过期会话不清位（新会话正持有 _isSpeaking），仅当前会话清零。
      if (generation == _sessionGeneration) {
        _isSpeaking = false;
        _setPlaybackState(generation, false);
      }
    }
  }

  /// 逐句朗读：按句号、问号、感叹号、中文逗号、换行分割，依次朗读。
  ///
  /// 顿号 `、` **不**作为分割点——词组内停顿会破坏语义（如「李白、杜甫」）。
  ///
  /// [onSentenceStart] 回调：传入当前朗读的句子索引与本次会话 `sessionId`。
  /// [onReady] 在首句播放动作发起时触发一次（speak 之前）；合成异常或
  /// 已请求停止时不触发。
  /// [onComplete] 在全部朗读完毕时调用。
  /// 三个回调均携带 `sessionId`（见 [currentSessionId]）。
  ///
  /// 任一句播放失败即上抛 [TtsException]，不得漏句后报告完成。
  Future<void> speakSentences(
    String text, {
    void Function(int index, int sessionId)? onSentenceStart,
    void Function(int sessionId)? onReady,
    void Function(int sessionId)? onComplete,
  }) async {
    final retiring = _retireNarration();
    _finishSystemSpeech();
    // 会话令牌在入口同步段捕获（任何 await 之前，含引擎初始化与云端
    // 状态刷新窗口）：窗口内 stop/dispose 递增代际后，本会话首个循环
    // 检查即死，不再「页面已销毁整首照播」（缺陷 1）。
    final generation = ++_sessionGeneration;
    _stopRequested = false;
    _activeBackend = _snapshotBackend();
    _mimoClient?.cancelPending();
    _fishClient?.cancelPending();
    _warmMimoPlayer();

    // 分割句子（按中文标点和换行）。
    //
    // 中文逗号参与分割（挂账 R1）：译文/赏析等散文长句多为「逗号串句、
    // 句末才有句号」，不拆逗号会让整段一次送入引擎——无朗读停顿，云端
    // 合成长文本也更易失败。实测赏析字段最长段由 p95 45 字 / 最大 111 字
    // 降至 p95 23 字 / 最大 45 字。
    //
    // 英文逗号不纳入：诗词内容为中文语料，正文字段实测几乎不含 `,`
    // （译文/创作背景/名句 0 处），纳入属无收益的行为面扩大。
    // 顿号 `、` 同样不纳入（词组内停顿破坏语义）。
    final sentences = text
        .split(RegExp(r'[。！？，\n]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    await _runSegments(
      sentences,
      generation: generation,
      retiring: retiring,
      onSegmentStart: onSentenceStart,
      onReady: onReady,
      onComplete: onComplete,
    );
  }

  /// 逐行朗读：调用方提供已拆分的行列表，确保索引与视觉行一一对应。
  ///
  /// [onLineStart] 回调：传入当前朗读的行索引（合成 await 之前触发）与
  /// 本次会话 `sessionId`。
  /// [onReady] 在首行播放动作发起时触发一次（合成成功后、播放之前）；
  /// 合成异常或已请求停止时不触发。
  /// [onComplete] 在全部朗读完毕时调用。
  /// 三个回调均携带 `sessionId`（见 [currentSessionId]）。
  ///
  /// 任一行播放失败即上抛 [TtsException]，不得漏行后报告完成。
  Future<void> speakLines(
    List<String> lines, {
    void Function(int index, int sessionId)? onLineStart,
    void Function(int sessionId)? onReady,
    void Function(int sessionId)? onComplete,
  }) async {
    final retiring = _retireNarration();
    _finishSystemSpeech();
    // 会话令牌在入口同步段捕获（任何 await 之前）——语义同
    // [speakSentences]（缺陷 1）。
    final generation = ++_sessionGeneration;
    _stopRequested = false;
    _activeBackend = _snapshotBackend();
    _mimoClient?.cancelPending();
    _fishClient?.cancelPending();
    _warmMimoPlayer();

    await _runSegments(
      lines,
      generation: generation,
      retiring: retiring,
      onSegmentStart: onLineStart,
      onReady: onReady,
      onComplete: onComplete,
    );
  }

  /// speakSentences / speakLines 共享的会话执行体（缺陷 4 抽取）。
  ///
  /// [generation] 由入口在任何 await 之前捕获递增；本方法承载初始化、
  /// 云端状态刷新与逐段循环，两个入口只差
  /// 分段来源与回调名。
  Future<void> _runSegments(
    List<String> segments, {
    required int generation,
    Future<void>? retiring,
    void Function(int index, int sessionId)? onSegmentStart,
    void Function(int sessionId)? onReady,
    void Function(int sessionId)? onComplete,
  }) async {
    _clearPlaybackState();
    var completed = false;
    _isSpeaking = true;
    try {
      if (retiring != null) {
        await retiring;
        if (generation != _sessionGeneration) return;
      }
      await _refreshCloudState();
      if (allowSystemFallback && !_cloudMode && _sessionCompleted(generation)) {
        await _ensureInitialized();
      }
      for (var i = 0; i < segments.length; i++) {
        if (_stopRequested || generation != _sessionGeneration) break;
        onSegmentStart?.call(i, generation);
        await _speakSegmentBestEffort(
          segments[i],
          generation: generation,
          onFirstReady: i == 0
              ? () {
                  _setPlaybackState(generation, true);
                  onReady?.call(generation);
                }
              : null,
        );
      }
      completed = _sessionCompleted(generation);
    } finally {
      // 过期会话不清位（新会话正持有 _isSpeaking），仅当前会话清零。
      if (generation == _sessionGeneration) {
        _isSpeaking = false;
        _setPlaybackState(generation, false);
      }
    }

    if (completed) onComplete?.call(generation);
  }

  /// 停止朗读（云端与系统引擎均停止）。
  Future<void> stop() async {
    _clearPlaybackState();
    _stopRequested = true;
    _finishSystemSpeech();
    final cancelling = _retireNarration();
    _cloudClient?.cancelPending();
    _mimoClient?.cancelPending();
    _fishClient?.cancelPending();
    // 会话令牌递增：所有在途会话（含引擎 stop 失败后仍挂起的旧循环）
    // 在下一次迭代 / 段发起前按代际退出——即使后续新入口复位
    // `_stopRequested`，旧会话也不会复活（缺陷 1 根治点）。
    _sessionGeneration++;
    // 捕获本次 stop 递增后的代际快照：下方每个平台调用发起前重校验。
    // player.stop() 可挂数百 ms——期间若有新会话入口（或另一次 stop）
    // 递增了代际，则跳过晚到的平台 stop：新会话自身的播放命令会顶掉
    // 旧音频，另一次 stop 已完成平台工作，此处晚到的引擎 stop 反而会
    // 取消新会话当前句、令其静默中断（缺陷 3 根治点）。
    final generation = _sessionGeneration;
    _isSpeaking = false;
    if (cancelling != null) await cancelling;
    final player = _cloudPlayer;
    if (player != null) {
      if (_sessionGeneration != generation) return;
      try {
        await player.stop();
      } on Object catch (error) {
        AppLogger.w('停止云端播放失败（忽略）：$error', tag: _logTag);
      }
    }
    final pcmPlayer = _pcmPlayer;
    if (pcmPlayer != null) {
      if (_sessionGeneration != generation) return;
      try {
        await pcmPlayer.stop();
      } on Object catch (error) {
        AppLogger.w('停止 MiMo PCM 播放失败（忽略）：$error', tag: _logTag);
      }
    }
    // 页面离开时可能从未启动过引擎；无需触发平台通道。
    if (!_initialized) return;
    // 引擎 stop 发起前的代际重校验（跨过 player.stop 挂起窗口）。
    if (_sessionGeneration != generation) return;
    await _runEngineOperation('停止朗读失败', _tts.stop);
  }

  /// 释放资源。
  void dispose() {
    _clearPlaybackState();
    _stopRequested = true;
    _finishSystemSpeech();
    _retireNarration();
    final synthesizer = _fileSynthesizer;
    if (synthesizer != null) {
      unawaited(synthesizer.dispose().catchError((Object _) {}));
    }
    _cloudClient?.cancelPending();
    _mimoClient?.cancelPending();
    _fishClient?.cancelPending();
    clearCloudCache();
    _sessionGeneration++; // 使所有在途会话失效。
    _isSpeaking = false;
    final player = _cloudPlayer;
    if (player != null) {
      unawaited(
        player.dispose().then<void>(
          (_) {},
          onError: (Object error, StackTrace stackTrace) {},
        ),
      );
    }
    final pcmPlayer = _pcmPlayer;
    if (pcmPlayer != null) {
      unawaited(
        pcmPlayer.dispose().then<void>(
          (_) {},
          onError: (Object error, StackTrace stackTrace) {},
        ),
      );
    }
    if (_initialized) {
      unawaited(
        _tts.stop().then<void>(
          (_) {},
          onError: (Object error, StackTrace stackTrace) {},
        ),
      );
    }
  }

  Future<void>? _retireNarration() {
    final narration = _narration;
    _narration = null;
    if (narration != null) {
      final cancelling = narration.cancel().catchError((Object _) {});
      _narrationRetirement = cancelling;
      unawaited(
        cancelling.then((_) {
          if (identical(_narrationRetirement, cancelling)) {
            _narrationRetirement = null;
          }
        }),
      );
    }
    return _narrationRetirement;
  }

  /// 教材长文：首段优先，随后有限预生成，所有音色通过同一文件播放器。
  /// 入口同步分配身份，取消/旧请求均不得启动后续音频。
  NarrationSession startNarration(
    List<String> texts, {
    required String bookId,
    required NarrationAudioCache cache,
    Map<String, String>? systemVoice,
    double? speechSpeed,
    bool systemOnly = false,
    WorkerTtsVoice? cloudVoice,
    bool cloudOnly = false,
    void Function(NarrationState state, int sessionId)? onState,
    void Function(int index, int sessionId)? onSegmentStart,
    void Function(int index, NarrationAudioIdentity identity, int sessionId)?
    onAudioReady,
  }) {
    _clearPlaybackState();
    cloudOnly = cloudOnly || !allowSystemFallback;
    if (systemOnly && cloudOnly) {
      throw ArgumentError('朗读不能同时限定为系统音色和云端音色');
    }
    final retiring = _retireNarration();
    _finishSystemSpeech();
    _cloudClient?.cancelPending();
    _mimoClient?.cancelPending();
    _fishClient?.cancelPending();
    final generation = ++_sessionGeneration;
    _stopRequested = false;
    _isSpeaking = true;
    final backend = _snapshotBackend();
    _activeBackend = backend;
    final bookRevision = cache.revision(bookId);
    bool current() =>
        generation == _sessionGeneration &&
        !_stopRequested &&
        cache.revision(bookId) == bookRevision;
    Future<void>? quieting;
    Future<void> quietLegacy() async {
      if (retiring != null) await retiring;
      if (_cloudPlayer != null && current()) await _cloudPlayer!.stop();
      if (_pcmPlayer != null && current()) await _pcmPlayer!.stop();
      if (_initialized && current()) await _tts.stop();
    }

    final double speed;
    final Map<String, String>? voice;
    final String cloudVoiceName;
    final String style;
    final bool cloudEnabled;
    try {
      speed = speechSpeed ?? _settings.ttsSpeed;
      voice = cloudOnly
          ? null
          : systemVoice != null
          ? Map<String, String>.unmodifiable(systemVoice)
          : _settings.ttsVoice == null
          ? null
          : Map<String, String>.unmodifiable(_settings.ttsVoice!);
      cloudVoiceName =
          cloudVoice?.shortName ??
          switch (backend) {
            TtsBackend.fish => _settings.fishTtsChineseVoice,
            TtsBackend.mimo => _settings.mimoTtsChineseVoice,
            _ => _settings.ttsCloudVoice,
          };
      style = backend == TtsBackend.worker && cloudVoice == null
          ? _settings.ttsCloudStyle
          : 'general';
      cloudEnabled = !systemOnly && _settings.ttsCloudEnabled;
    } on Object catch (error) {
      _isSpeaking = false;
      throw TtsException('读取朗读设置失败', cause: error);
    }
    final rate = workerRateFor(speed);
    Future<WorkerTtsConfig?>? configuration;
    Future<MimoTtsConfig?>? mimoConfiguration;
    Future<FishTtsConfig?>? fishConfiguration;
    Future<String>? systemIdentity;
    var allowCloudRequest = true;
    Future<WorkerTtsConfig?> config() => configuration ??= (() async {
      if (backend != TtsBackend.worker ||
          _cloudClient == null ||
          !cloudEnabled) {
        return null;
      }
      try {
        if (!await _settings.isWorkerTtsVerified()) return null;
        return await _settings.readWorkerTtsConfig();
      } on Object {
        return null;
      }
    })();
    Future<MimoTtsConfig?> mimoConfig() => mimoConfiguration ??= (() async {
      if (backend != TtsBackend.mimo || _mimoClient == null || !cloudEnabled) {
        return null;
      }
      try {
        if (!await _settings.isMimoTtsVerified()) return null;
        return await _settings.readMimoTtsConfig();
      } on Object {
        return null;
      }
    })();
    Future<FishTtsConfig?> fishConfig() => fishConfiguration ??= (() async {
      if (backend != TtsBackend.fish || _fishClient == null || !cloudEnabled) {
        return null;
      }
      try {
        if (!await _settings.isFishTtsVerified()) return null;
        return await _settings.readFishTtsConfig();
      } on Object {
        return null;
      }
    })();
    Future<NarrationAudio> prepare(int index) async {
      if (!current()) throw const NarrationException('已停止朗读');
      await (quieting ??= quietLegacy());
      if (!current()) throw const NarrationException('已停止朗读');
      final text = texts[index];
      if (backend == TtsBackend.fish) {
        final fish = await fishConfig();
        if (!current()) throw const NarrationException('已停止朗读');
        if (fish == null) {
          throw const NarrationException('请在“音频设置”中配置、验证并开启 Fish Audio 服务');
        }
        final key = NarrationAudioCache.key([
          1,
          'fish',
          fish.base.toString(),
          fish.model,
          cloudVoiceName,
          fishSpeedFor(speed),
          'mp3',
          text,
        ]);
        try {
          return await cache.obtain(
            bookId,
            key,
            'mp3',
            backend: NarrationBackend.cloud,
            revision: bookRevision,
            isCurrent: current,
            generate: () {
              if (!current()) throw const NarrationException('云端请求已停止');
              return _fishClient!.synthesize(
                config: fish,
                text: text,
                referenceId: cloudVoiceName,
                speed: speed,
              );
            },
          );
        } on FishTtsException catch (error) {
          throw NarrationException(error.message);
        } on CloudQuotaExceededException catch (error) {
          throw NarrationException(error.message);
        }
      }
      if (backend == TtsBackend.mimo) {
        final mimo = await mimoConfig();
        if (!current()) throw const NarrationException('已停止朗读');
        if (cloudOnly && mimo == null) {
          throw const NarrationException('请在“音频设置”中配置、验证并开启 TTS 服务');
        }
        if (mimo != null) {
          final pace = mimoPaceInstructionFor(speed) ?? 'natural';
          final key = NarrationAudioCache.key([
            2,
            'mimo',
            mimo.base.toString(),
            mimo.model,
            cloudVoiceName,
            pace,
            'wav',
            text,
          ]);
          final cached = await cache.read(
            bookId,
            key,
            'wav',
            backend: NarrationBackend.cloud,
          );
          if (cached != null) return cached;
          if (current()) {
            try {
              return await cache.obtain(
                bookId,
                key,
                'wav',
                backend: NarrationBackend.cloud,
                revision: bookRevision,
                isCurrent: current,
                generate: () {
                  if (!current() || !allowCloudRequest) {
                    throw const NarrationException('云端请求已停止');
                  }
                  return _mimoClient!.synthesizeWav(
                    config: mimo,
                    text: text,
                    voice: cloudVoiceName,
                    paceInstruction: pace == 'natural' ? null : pace,
                  );
                },
              );
            } on CloudQuotaExceededException catch (error) {
              if (cloudOnly) throw NarrationException(error.message);
              allowCloudRequest = false;
            } on MimoTtsException catch (error) {
              if (cloudOnly) throw NarrationException(error.message);
              if (error.kind == MimoTtsErrorKind.authentication) {
                allowCloudRequest = false;
              }
            } on NarrationException {
              if (cloudOnly) rethrow;
            }
          }
        }
      }
      final cloud = await config();
      if (!current()) throw const NarrationException('已停止朗读');
      if (cloudOnly && cloud == null && backend != TtsBackend.mimo) {
        throw const NarrationException('请在“音频设置”中配置、验证并开启 TTS 服务');
      }
      if (cloud != null) {
        final key = NarrationAudioCache.key([
          1,
          'cloud',
          cloud.base.toString(),
          cloudVoiceName,
          style,
          rate,
          'mp3',
          text,
        ]);
        final cached = await cache.read(
          bookId,
          key,
          'mp3',
          backend: NarrationBackend.cloud,
        );
        if (cached != null) return cached;
        if (allowCloudRequest && current()) {
          try {
            return await cache.obtain(
              bookId,
              key,
              'mp3',
              backend: NarrationBackend.cloud,
              revision: bookRevision,
              isCurrent: current,
              generate: () {
                if (!current() || !allowCloudRequest) {
                  throw const NarrationException('云端请求已停止');
                }
                return _cloudClient!.synthesize(
                  config: cloud,
                  text: text,
                  voice: cloudVoiceName,
                  style: style,
                  rate: rate,
                );
              },
            );
          } on CloudQuotaExceededException catch (error) {
            if (cloudOnly) throw NarrationException(error.message);
            allowCloudRequest = false;
          } on WorkerTtsException catch (error) {
            if (cloudOnly) throw NarrationException(error.message);
            if (error.kind == WorkerTtsErrorKind.authentication) {
              allowCloudRequest = false;
            }
          } on NarrationException {
            if (cloudOnly) rethrow;
            /* 缺失段使用系统音色 */
          }
        }
      }
      if (cloudOnly) {
        throw const NarrationException('云端朗读暂时不可用，请重试');
      }
      if (!current()) throw const NarrationException('已停止朗读');
      final synth = _fileSynthesizer ??= AndroidSystemTtsFileSynthesizer();
      final String identity;
      try {
        identity = await (systemIdentity ??= synth.describeVoice(voice, speed));
      } on Exception {
        systemIdentity = null;
        rethrow;
      }
      if (!current()) throw const NarrationException('已停止朗读');
      final key = NarrationAudioCache.key([
        1,
        'system',
        identity,
        speed,
        'wav',
        text,
      ]);
      return cache.obtain(
        bookId,
        key,
        'wav',
        backend: NarrationBackend.system,
        revision: bookRevision,
        isCurrent: current,
        generate: () {
          if (!current()) throw const NarrationException('已停止朗读');
          return synth.synthesize(
            sessionId: generation,
            text: text,
            voice: voice,
            speed: speed,
          );
        },
      );
    }

    final NarrationPlayer player;
    try {
      player = _narrationPlayerFactory?.call() ?? AudioplayersNarrationPlayer();
    } on Object catch (error) {
      _isSpeaking = false;
      throw TtsException('音频播放器初始化失败', cause: error);
    }
    final session = NarrationSession(
      sessionId: generation,
      count: texts.length,
      player: player,
      isCurrent: current,
      prepare: prepare,
      onState: (state, sessionId) {
        switch (state.status) {
          case NarrationStatus.playing:
            _setPlaybackState(sessionId, true);
            break;
          case NarrationStatus.paused:
          case NarrationStatus.failed:
          case NarrationStatus.completed:
          case NarrationStatus.stopped:
            _setPlaybackState(sessionId, false);
            break;
          case NarrationStatus.preparing:
          case NarrationStatus.buffering:
            break;
        }
        onState?.call(state, sessionId);
      },
      onSegmentStart: onSegmentStart,
      onAudioReady: onAudioReady,
      cancelPreparation: () {
        // 此回调的同步段发生在新请求入口之前；原生按身份单独取消。
        if (generation == _sessionGeneration) {
          _cloudClient?.cancelPending();
          _mimoClient?.cancelPending();
          _fishClient?.cancelPending();
        }
        return _fileSynthesizer?.cancelSession(generation) ??
            Future<void>.value();
      },
    );
    _narration = session;
    session.start();
    unawaited(
      session.completed.then<void>(
        (_) {
          if (generation == _sessionGeneration) {
            _isSpeaking = false;
            _narration = null;
            _setPlaybackState(generation, false);
          }
        },
        onError: (Object _, StackTrace __) {
          if (generation == _sessionGeneration) {
            _isSpeaking = false;
            _narration = null;
            _setPlaybackState(generation, false);
          }
        },
      ),
    );
    return session;
  }
}

/// TTS 引擎初始化或调用失败。
class TtsException implements Exception {
  const TtsException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'TtsException: $message';
}
