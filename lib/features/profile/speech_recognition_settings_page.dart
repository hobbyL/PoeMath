// lib/features/profile/speech_recognition_settings_page.dart

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_asr_client.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/speech_recognition_consent.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';

class SpeechRecognitionSettingsPage extends ConsumerStatefulWidget {
  const SpeechRecognitionSettingsPage({super.key});

  @override
  ConsumerState<SpeechRecognitionSettingsPage> createState() =>
      _SpeechRecognitionSettingsPageState();
}

class _SpeechRecognitionSettingsPageState
    extends ConsumerState<SpeechRecognitionSettingsPage> {
  static const String _testPhrase = '床前明月光';

  late final TextEditingController _secretIdController;
  late final TextEditingController _secretKeyController;
  late final TextEditingController _appIdController;
  String _storedAppId = '';
  SpeechRecognitionSettingsState _settings =
      const SpeechRecognitionSettingsState(
        hasCredentials: false,
        isVerified: false,
      );
  bool _loadingSettings = true;
  bool _obscureSecretKey = true;
  bool _showRealtimeSettings = false;
  bool _preferRealtime = false;
  bool _busy = false;
  bool _recording = false;
  String? _message;
  bool _messageIsError = false;
  Timer? _recordingTimer;
  StreamSubscription<String>? _transcriptSubscription;
  String _liveText = '';
  bool _usedSentenceFallback = false;
  bool _hasTestResult = false;
  int _testGeneration = 0;
  SpeechRecognitionMode _selectedMode = SpeechRecognitionMode.doubao;
  SpeechRecognitionMode _testMode = SpeechRecognitionMode.doubao;
  OfflineAsrModelManager? _modelManager;
  OfflineAsrModelState _modelState = const OfflineAsrModelState(
    phase: OfflineAsrModelPhase.unknown,
  );
  StreamSubscription<OfflineAsrModelState>? _modelSubscription;
  late final SpeechRecognitionService _speechService;

  @override
  void initState() {
    super.initState();
    _secretIdController = TextEditingController();
    _secretKeyController = TextEditingController();
    _appIdController = TextEditingController();
    _selectedMode = ref.read(settingsRepositoryProvider).speechRecognitionMode;
    _testMode = _selectedMode;
    _speechService = ref.read(speechRecognitionServiceFactoryProvider)();
    _modelManager = ref.read(offlineAsrModelManagerProvider);
    _modelState = _modelManager!.state;
    _modelSubscription = _modelManager!.stateChanges.listen((state) {
      if (mounted) setState(() => _modelState = state);
    });
    unawaited(_loadSettings());
  }

  Future<void> _loadSettings() async {
    final repo = ref.read(settingsRepositoryProvider);
    try {
      final snapshot = await repo.loadSpeechRecognitionSettingsSnapshot();
      if (!mounted) return;
      if (snapshot.settings.mode == SpeechRecognitionMode.offline) {
        try {
          await _modelManager!.isReady();
        } on Object {
          // Model state remains visible as a retryable failure; cloud settings
          // and credentials are still loaded independently.
        }
      }
      if (!mounted) return;
      _secretIdController.text = snapshot.credentials?.secretId ?? '';
      _secretKeyController.text = snapshot.credentials?.secretKey ?? '';
      _appIdController.text = snapshot.credentials?.appId ?? '';
      _storedAppId = snapshot.credentials?.appId ?? '';
      setState(() {
        _settings = snapshot.settings;
        _modelState = _modelManager!.state;
        _selectedMode = snapshot.settings.mode;
        _preferRealtime = snapshot.settings.preferRealtime;
        _showRealtimeSettings = _storedAppId.isNotEmpty;
        _loadingSettings = false;
      });
    } on Object catch (error) {
      AppLogger.e('读取语音识别设置失败', tag: 'Speech', error: error);
      if (!mounted) return;
      _secretIdController.clear();
      _secretKeyController.clear();
      _appIdController.clear();
      _storedAppId = '';
      setState(() {
        _selectedMode = ref
            .read(settingsRepositoryProvider)
            .speechRecognitionMode;
        _testMode = _selectedMode;
        _preferRealtime = false;
        _settings = const SpeechRecognitionSettingsState(
          hasCredentials: false,
          isVerified: false,
          mode: SpeechRecognitionMode.doubao,
        );
        _loadingSettings = false;
        _message = '读取本地密钥失败，请重新输入';
        _messageIsError = true;
      });
    }
  }

  TencentAsrCredentials? _readFormCredentials() {
    final credentials = TencentAsrCredentials(
      secretId: _secretIdController.text.trim(),
      secretKey: _secretKeyController.text.trim(),
      appId: _appIdController.text.trim(),
    );
    if (!credentials.isComplete) return null;
    return credentials;
  }

  Future<TencentAsrCredentials?> _saveFormCredentials() async {
    final repo = ref.read(settingsRepositoryProvider);
    final credentials = _readFormCredentials();
    if (credentials == null) {
      _showMessage('请填写 SecretId 和 SecretKey', isError: true);
      return null;
    }
    final preferRealtime =
        _preferRealtime && credentials.hasRealtimeCredentials;
    await repo.saveTencentAsrCredentials(
      secretId: credentials.secretId,
      secretKey: credentials.secretKey,
    );
    if (credentials.appId.isNotEmpty || _storedAppId.isNotEmpty) {
      await repo.saveTencentAsrAppId(credentials.appId);
      _storedAppId = credentials.appId;
    }
    await repo.setTencentAsrPreferRealtime(preferRealtime);
    return credentials;
  }

  Future<void> _saveCredentials() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _liveText = '';
      _usedSentenceFallback = false;
      _hasTestResult = false;
    });
    try {
      final credentials = await _saveFormCredentials();
      if (credentials == null || !mounted) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      await _loadSettings();
      if (mounted) {
        _showMessage(
          _settings.isVerified ? '密钥已保存，认字与跟读均可用' : '密钥已保存，认字已可用；跟读需完成录音测试',
        );
      }
    } on Object {
      if (mounted) _showMessage('密钥保存失败，请稍后重试', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startTest() async {
    if (_busy || _recording) return;
    final generation = ++_testGeneration;
    setState(() {
      _busy = true;
      _message = null;
      _liveText = '';
      _usedSentenceFallback = false;
      _hasTestResult = false;
    });
    try {
      _testMode = _selectedMode;
      if (!await ensureSpeechRecognitionConsent(
        context,
        ref.read(settingsRepositoryProvider),
      )) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (!mounted || generation != _testGeneration) return;
      if (_testMode == SpeechRecognitionMode.tencent) {
        final credentials = await _saveFormCredentials();
        if (credentials == null || !mounted) {
          if (mounted) setState(() => _busy = false);
          return;
        }
      } else if (_testMode == SpeechRecognitionMode.offline) {
        if (!await _modelManager!.isReady()) {
          throw const SpeechRecognitionException('请先下载并安装离线模型');
        }
      }
      await _speechService.initialize();
      if (!mounted) return;
      _stopTranscriptUpdates();
      final speech = _speechService;
      if (speech is StreamingSpeechRecognitionService) {
        _transcriptSubscription = (speech as StreamingSpeechRecognitionService)
            .transcriptStream
            .listen((text) {
              if (mounted && generation == _testGeneration) {
                setState(() => _liveText = text);
              }
            });
      }
      await _speechService.start();
      if (!mounted) {
        await _speechService.cancel();
        return;
      }
      setState(() {
        _recording = true;
        _busy = false;
        _message = '请朗读：$_testPhrase';
        _usedSentenceFallback =
            speech is StreamingSpeechRecognitionService &&
            (speech as StreamingSpeechRecognitionService).usedFallback;
      });
      _recordingTimer = Timer(const Duration(seconds: 15), _finishTest);
    } on SpeechPermissionDeniedException catch (error) {
      if (mounted) _showMessage(error.message, isError: true);
      if (mounted) setState(() => _busy = false);
    } on SpeechRecognitionException catch (error) {
      if (mounted) _showMessage(error.message, isError: true);
      if (mounted) setState(() => _busy = false);
    } on Object {
      if (mounted) _showMessage('无法开始录音，请检查麦克风权限', isError: true);
      if (mounted) setState(() => _busy = false);
    } finally {
      if (!mounted || !_recording) _stopTranscriptUpdates();
    }
  }

  Future<void> _finishTest() async {
    if (!_recording) return;
    final repo = ref.read(settingsRepositoryProvider);
    _recordingTimer?.cancel();
    _recordingTimer = null;
    final credentials = _testMode == SpeechRecognitionMode.tencent
        ? _readFormCredentials()
        : null;
    setState(() {
      _recording = false;
      _busy = true;
      _message = switch (_testMode) {
        SpeechRecognitionMode.tencent => '正在验证腾讯云识别…',
        SpeechRecognitionMode.doubao => '正在等待豆包输入法定稿…',
        SpeechRecognitionMode.wetype => '正在等待微信输入法定稿…',
        SpeechRecognitionMode.offline => '正在测试本地离线识别…',
      };
    });
    try {
      if (_testMode == SpeechRecognitionMode.tencent && credentials == null) {
        throw const SpeechRecognitionException('腾讯云密钥已被清空');
      }
      final result = await _speechService.stop();
      if (!mounted) return;
      _stopTranscriptUpdates();
      if (result.text.trim().isEmpty) {
        throw const SpeechRecognitionException('测试未返回文字，请重新朗读');
      }
      setState(() {
        _liveText = result.text;
        _hasTestResult = true;
        _usedSentenceFallback = result.usedFallback;
      });
      if (_testMode == SpeechRecognitionMode.tencent) {
        await repo.markTencentAsrCredentialsVerified(
          testedCredentials: credentials!,
        );
        if (!mounted) return;
        await _loadSettings();
      }
      if (mounted) {
        _showMessage(
          result.text.isEmpty
              ? '测试未返回文字'
              : _testMode == SpeechRecognitionMode.tencent
              ? '腾讯云测试成功，跟读评分已可用'
              : switch (_testMode) {
                  SpeechRecognitionMode.tencent => '腾讯云测试成功',
                  SpeechRecognitionMode.doubao => '豆包输入法测试成功',
                  SpeechRecognitionMode.wetype => '微信输入法测试成功',
                  SpeechRecognitionMode.offline => '离线测试成功，语音只在本机识别',
                },
        );
      }
    } on TencentAsrException catch (error) {
      if (!mounted) return;
      if (_testMode == SpeechRecognitionMode.tencent) {
        await _invalidateAfterFailedTest();
      }
      if (mounted) _showMessage(error.message, isError: true);
    } on SpeechRecognitionException catch (error) {
      if (!mounted) return;
      if (_testMode == SpeechRecognitionMode.tencent) {
        await _invalidateAfterFailedTest();
      }
      if (mounted) _showMessage(error.message, isError: true);
    } on Object {
      if (!mounted) return;
      if (_testMode == SpeechRecognitionMode.tencent) {
        await _invalidateAfterFailedTest();
      }
      if (mounted) {
        _showMessage(
          _testMode == SpeechRecognitionMode.tencent
              ? '测试失败，请检查网络后重试'
              : _testMode == SpeechRecognitionMode.offline
              ? '离线测试失败，请检查模型后重试'
              : '在线识别测试失败，请检查网络后重试',
          isError: true,
        );
      }
    } finally {
      _stopTranscriptUpdates();
      if (mounted) setState(() => _busy = false);
    }
  }

  void _stopTranscriptUpdates() {
    final subscription = _transcriptSubscription;
    _transcriptSubscription = null;
    unawaited(subscription?.cancel());
  }

  Future<void> _invalidateAfterFailedTest() async {
    if (!mounted) return;
    await ref
        .read(settingsRepositoryProvider)
        .invalidateTencentAsrVerification();
    if (mounted) {
      final settings = await ref
          .read(settingsRepositoryProvider)
          .loadSpeechRecognitionSettings();
      if (mounted) setState(() => _settings = settings);
    }
  }

  Future<void> _cancelTest() async {
    if (!_recording) return;
    _recordingTimer?.cancel();
    _recordingTimer = null;
    ++_testGeneration;
    _stopTranscriptUpdates();
    setState(() {
      _recording = false;
      _busy = true;
      _liveText = '';
      _usedSentenceFallback = false;
    });
    await _speechService.cancel();
    if (_testMode == SpeechRecognitionMode.tencent) {
      await _invalidateAfterFailedTest();
    }
    if (mounted) {
      setState(() {
        _recording = false;
        _busy = false;
      });
      _showMessage('测试已取消', isError: true);
    }
  }

  Future<void> _deleteCredentials() async {
    if (_busy || _recording) return;
    setState(() {
      _busy = true;
      _liveText = '';
      _usedSentenceFallback = false;
      _hasTestResult = false;
    });
    try {
      await ref.read(settingsRepositoryProvider).deleteTencentAsrCredentials();
      if (!mounted) return;
      _secretIdController.clear();
      _secretKeyController.clear();
      await _loadSettings();
      if (mounted) _showMessage('腾讯云密钥已删除，跟读需重新配置');
    } on Object {
      if (mounted) _showMessage('删除密钥失败，请稍后重试', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _message = message;
      _messageIsError = isError;
      if (isError && !_recording) {
        _liveText = '';
        _usedSentenceFallback = false;
        _hasTestResult = false;
      }
    });
  }

  @override
  void dispose() {
    ++_testGeneration;
    _recordingTimer?.cancel();
    _stopTranscriptUpdates();
    unawaited(_modelSubscription?.cancel());
    unawaited(_speechService.dispose());
    _secretIdController.dispose();
    _secretKeyController.dispose();
    _appIdController.dispose();
    super.dispose();
  }

  Future<void> _selectMode(SpeechRecognitionMode mode) async {
    if (_busy || _recording || _loadingSettings || mode == _selectedMode) {
      return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await ref.read(settingsRepositoryProvider).setSpeechRecognitionMode(mode);
      if (!mounted) return;
      setState(() {
        _selectedMode = mode;
        _testMode = mode;
        _liveText = '';
        _hasTestResult = false;
      });
      if (mode == SpeechRecognitionMode.offline) {
        final ready = await _modelManager!.isReady();
        if (!mounted) return;
        if (!ready) _showMessage('已切换到离线模式，请先下载并安装约 103 MB 的模型');
      } else {
        _showMessage(switch (mode) {
          SpeechRecognitionMode.tencent => '已切换到腾讯云模式',
          SpeechRecognitionMode.doubao => '已切换到豆包输入法在线识别',
          SpeechRecognitionMode.wetype => '已切换到微信输入法在线识别',
          SpeechRecognitionMode.offline => '已切换到独立离线模式',
        });
      }
      await _loadSettings();
    } on Object {
      if (mounted) _showMessage('切换识别模式失败，请重试', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installOfflineModel() async {
    if (_busy || _recording) return;
    setState(() {
      _busy = true;
      _message = '正在从腾讯 CDN 下载模型…';
    });
    try {
      await _modelManager!.downloadAndInstall();
      if (mounted) _showMessage('模型安装完成，离线识别已就绪');
    } on Object catch (error) {
      if (mounted) {
        final message = error is OfflineAsrModelException
            ? error.message
            : '模型下载或安装失败，请重试';
        _showMessage(message, isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteOfflineModel() async {
    if (_busy || _recording) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('删除离线模型？'),
          content: const Text(
            '这会删除本机已下载的模型文件（约 103 MB）。删除后，离线模式需要重新下载模型才能识别；当前识别模式不会自动切换。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('保留模型'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('删除模型'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      await _modelManager!.deleteModel();
      if (mounted) _showMessage('离线模型已删除，可重新下载');
    } on OfflineAsrModelException catch (error) {
      if (mounted) _showMessage(error.message, isError: true);
    } on Object {
      if (mounted) _showMessage('删除离线模型失败，请重试', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    final theme = Theme.of(context);
    final statusColor = _messageIsError
        ? theme.colorScheme.error
        : theme.colorScheme.primary;
    final testButtonLabel = _recording
        ? _testMode == SpeechRecognitionMode.tencent
              ? '结束并验证'
              : _testMode == SpeechRecognitionMode.offline
              ? '结束测试'
              : '结束并识别'
        : '开始测试';
    final hasAppId = _appIdController.text.trim().isNotEmpty;
    final isTencentMode = _selectedMode == SpeechRecognitionMode.tencent;
    final isOfflineMode = _selectedMode == SpeechRecognitionMode.offline;
    final modeReady = switch (_selectedMode) {
      SpeechRecognitionMode.tencent => settings.isVerified,
      SpeechRecognitionMode.doubao || SpeechRecognitionMode.wetype => true,
      SpeechRecognitionMode.offline =>
        _modelState.phase == OfflineAsrModelPhase.ready,
    };

    return AppScaffold(
      appBar: AppBar(
        title: const Text('语音识别设置'),
        actions: <Widget>[
          if (isTencentMode)
            IconButton(
              onPressed: _loadingSettings || _busy || _recording
                  ? null
                  : _deleteCredentials,
              icon: const Icon(Icons.delete_outline),
              tooltip: '删除腾讯云密钥',
            ),
        ],
      ),
      body: SafeArea(
        child: AnimatedPageBody(
          padding: const EdgeInsets.all(SpacingTokens.lg),
          children: <Widget>[
            AppTileChoiceGroup<SpeechRecognitionMode>(
              selectedValue: _selectedMode,
              onChanged: _selectMode,
              maxColumns: 2,
              choices: const [
                AppTileChoice(
                  value: SpeechRecognitionMode.doubao,
                  title: '豆包输入法',
                  subtitle: '流式实现；音频发送至字节跳动服务',
                  icon: Icons.graphic_eq_outlined,
                ),
                AppTileChoice(
                  value: SpeechRecognitionMode.tencent,
                  title: '腾讯云模式',
                  subtitle: '实时识别优先，可在额度耗尽时使用一句话识别',
                  icon: Icons.cloud_outlined,
                ),
                AppTileChoice(
                  value: SpeechRecognitionMode.wetype,
                  title: '微信输入法',
                  subtitle: '流式实现；音频发送至腾讯服务',
                  icon: Icons.mic_none_outlined,
                ),
                AppTileChoice(
                  value: SpeechRecognitionMode.offline,
                  title: '独立离线模式',
                  subtitle: '模型安装后在本机识别，不调用腾讯云识别接口',
                  icon: Icons.offline_bolt_outlined,
                ),
              ],
            ),
            const SizedBox(height: SpacingTokens.md),
            if (isOfflineMode) ...[
              ColoredCard(
                color: theme.colorScheme.primary,
                width: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('离线模型', style: theme.textTheme.titleMedium),
                    if (_modelState.phase != OfflineAsrModelPhase.ready) ...[
                      const SizedBox(height: SpacingTokens.xs),
                      Text(
                        switch (_modelState.phase) {
                          OfflineAsrModelPhase.downloading =>
                            '正在下载模型：${(_modelState.progress * 100).round()}%',
                          OfflineAsrModelPhase.verifying => '正在校验模型文件…',
                          OfflineAsrModelPhase.installing => '正在验证并安装模型…',
                          OfflineAsrModelPhase.deleting => '正在删除离线模型…',
                          OfflineAsrModelPhase.failed =>
                            _modelState.errorMessage ?? '模型不可用，请重试',
                          OfflineAsrModelPhase.cancelled =>
                            _modelState.errorMessage ?? '下载已取消',
                          _ => '首次安装需要联网下载约 103 MB 模型，来源为腾讯 CDN。',
                        },
                        style:
                            _modelState.phase == OfflineAsrModelPhase.unknown ||
                                _modelState.phase ==
                                    OfflineAsrModelPhase.missing
                            ? theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              )
                            : theme.textTheme.bodyMedium,
                      ),
                    ],
                    if (_modelState.phase ==
                        OfflineAsrModelPhase.downloading) ...[
                      const SizedBox(height: SpacingTokens.sm),
                      Row(
                        children: [
                          Expanded(
                            child: LinearProgressIndicator(
                              value: _modelState.progress,
                            ),
                          ),
                          const SizedBox(width: SpacingTokens.xs),
                          TextButton.icon(
                            onPressed: _modelManager!.cancelDownload,
                            icon: const Icon(Icons.close),
                            label: const Text('取消下载'),
                          ),
                        ],
                      ),
                    ] else if (_modelState.phase ==
                        OfflineAsrModelPhase.deleting) ...[
                      const SizedBox(height: SpacingTokens.sm),
                      const LinearProgressIndicator(),
                    ],
                    const SizedBox(height: SpacingTokens.md),
                    if (_modelState.phase == OfflineAsrModelPhase.ready)
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.xs,
                        children: [
                          FilledButton.icon(
                            onPressed: _busy || _recording
                                ? null
                                : _installOfflineModel,
                            icon: const Icon(Icons.check_circle_outline),
                            label: const Text('重新安装离线模型'),
                          ),
                          TextButton.icon(
                            onPressed: _busy || _recording
                                ? null
                                : _deleteOfflineModel,
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('删除离线模型'),
                          ),
                        ],
                      )
                    else if (_modelState.phase !=
                            OfflineAsrModelPhase.downloading &&
                        _modelState.phase != OfflineAsrModelPhase.deleting)
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _busy || _recording
                              ? null
                              : _installOfflineModel,
                          icon: const Icon(Icons.download_outlined),
                          label: const Text('下载并安装离线模型'),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
            ],
            if (isTencentMode) ...[
              Text('腾讯云密钥（仅腾讯云模式使用）', style: theme.textTheme.titleMedium),
              if (_loadingSettings) ...[
                const SizedBox(height: SpacingTokens.sm),
                const LinearProgressIndicator(),
              ],
              const SizedBox(height: SpacingTokens.sm),
              TextField(
                controller: _secretIdController,
                enabled: !_loadingSettings && !_busy && !_recording,
                decoration: const InputDecoration(
                  labelText: 'SecretId (AK)',
                  prefixIcon: Icon(Icons.key_outlined),
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: SpacingTokens.sm),
              TextField(
                controller: _secretKeyController,
                enabled: !_loadingSettings && !_busy && !_recording,
                obscureText: _obscureSecretKey,
                decoration: InputDecoration(
                  labelText: 'SecretKey (SK)',
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    onPressed: () =>
                        setState(() => _obscureSecretKey = !_obscureSecretKey),
                    icon: Icon(
                      _obscureSecretKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    tooltip: _obscureSecretKey ? '显示密钥' : '隐藏密钥',
                  ),
                ),
                textInputAction: TextInputAction.done,
              ),
              const SizedBox(height: SpacingTokens.sm),
              TextButton.icon(
                onPressed: _loadingSettings || _busy || _recording
                    ? null
                    : () => setState(
                        () => _showRealtimeSettings = !_showRealtimeSettings,
                      ),
                icon: Icon(
                  _showRealtimeSettings ? Icons.expand_less : Icons.expand_more,
                ),
                label: const Text('高级设置：手动填写 APPID'),
              ),
              if (_showRealtimeSettings) ...[
                TextField(
                  controller: _appIdController,
                  enabled: !_loadingSettings && !_busy && !_recording,
                  onChanged: (value) => setState(() {
                    if (value.trim().isEmpty) _preferRealtime = false;
                  }),
                  decoration: const InputDecoration(
                    labelText: 'APPID',
                    prefixIcon: Icon(Icons.swap_horiz_outlined),
                    helperText: '选填，从腾讯云账号信息页复制；留空使用一句话识别',
                    helperMaxLines: 3,
                  ),
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                ),
              ],
              const SizedBox(height: SpacingTokens.sm),
              AppTile(
                icon: Icons.graphic_eq_outlined,
                iconColor: theme.colorScheme.primary,
                title: '优先使用实时识别',
                subtitle: !hasAppId
                    ? '未配置 APPID，使用一句话识别'
                    : _preferRealtime
                    ? '录音时实时识别，额度用完后使用一句话识别'
                    : '使用一句话识别，录音结束后返回结果',
                trailing: Switch(
                  value: hasAppId && _preferRealtime,
                  onChanged:
                      _loadingSettings || _busy || _recording || !hasAppId
                      ? null
                      : (value) => setState(() => _preferRealtime = value),
                ),
              ),
              const SizedBox(height: SpacingTokens.sm),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _loadingSettings || _busy || _recording
                      ? null
                      : _saveCredentials,
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存设置'),
                ),
              ),
              const SizedBox(height: SpacingTokens.lg),
              Text(
                '腾讯云模式下，修改密钥后点击「保存设置」；测试会按当前选择的模式执行。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SpacingTokens.sm),
            ],
            ColoredCard(
              color: theme.colorScheme.primary,
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: [
                      Icon(
                        modeReady
                            ? Icons.check_circle_outline
                            : Icons.info_outline,
                        size: 20,
                        color: modeReady
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: SpacingTokens.xs),
                      Expanded(
                        child: Text(switch (_selectedMode) {
                          SpeechRecognitionMode.tencent =>
                            settings.isVerified
                                ? '已配置 · 跟读评分可用'
                                : settings.hasCredentials
                                ? '密钥已保存 · 认字可用，跟读需完成录音测试'
                                : '未配置 · 跟读功能需先填写密钥并通过测试',
                          SpeechRecognitionMode.doubao => '豆包输入法已选择 · 在线流式识别',
                          SpeechRecognitionMode.wetype => '微信输入法已选择 · 在线流式识别',
                          SpeechRecognitionMode.offline =>
                            modeReady
                                ? '离线模式已就绪 · 音频在本机识别'
                                : '离线模式尚未就绪 · 请先安装模型',
                        }, style: theme.textTheme.bodyMedium),
                      ),
                    ],
                  ),
                  const SizedBox(height: SpacingTokens.md),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final promptStyle = theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w600);
                      final textScaler = MediaQuery.textScalerOf(context);
                      final promptPainter = TextPainter(
                        text: TextSpan(text: _testPhrase, style: promptStyle),
                        textDirection: Directionality.of(context),
                        textScaler: textScaler,
                      )..layout();
                      final labelPainter = TextPainter(
                        text: TextSpan(
                          text: testButtonLabel,
                          style: theme.textTheme.labelLarge,
                        ),
                        textDirection: Directionality.of(context),
                        textScaler: textScaler,
                      )..layout();
                      final buttonWidth =
                          labelPainter.width +
                          18 +
                          SpacingTokens.xs +
                          SpacingTokens.sm * 2;
                      final fitsInline =
                          promptPainter.width +
                              SpacingTokens.sm +
                              buttonWidth <=
                          constraints.maxWidth;
                      promptPainter.dispose();
                      labelPainter.dispose();

                      final testButton = FilledButton.icon(
                        onPressed: _loadingSettings || _busy
                            ? null
                            : _recording
                            ? _finishTest
                            : _startTest,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: SpacingTokens.sm,
                          ),
                          minimumSize: const Size(
                            0,
                            SpacingTokens.minTapTarget,
                          ),
                        ),
                        icon: Icon(
                          _recording ? Icons.stop : Icons.mic_none_outlined,
                          size: 18,
                        ),
                        label: Text(
                          testButtonLabel,
                          maxLines: 1,
                          softWrap: false,
                        ),
                      );
                      final prompt = Text(
                        _testPhrase,
                        maxLines: 1,
                        softWrap: false,
                        style: promptStyle,
                      );

                      if (fitsInline) {
                        return Row(
                          children: [prompt, const Spacer(), testButton],
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          prompt,
                          const SizedBox(height: SpacingTokens.sm),
                          Align(
                            alignment: Alignment.centerRight,
                            child: testButton,
                          ),
                        ],
                      );
                    },
                  ),
                  if (_recording) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _cancelTest,
                        icon: const Icon(Icons.close),
                        label: const Text('取消测试'),
                      ),
                    ),
                  ],
                  if (_usedSentenceFallback) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    Text(
                      _hasTestResult
                          ? '实时识别额度已用完，本次使用一句话识别。'
                          : '实时识别额度已用完，将在录音结束后识别。',
                    ),
                  ],
                  if (_liveText.isNotEmpty) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    Text(
                      _hasTestResult ? '系统识别到的文字' : '正在识别的文字',
                      style: theme.textTheme.labelSmall,
                    ),
                    const SizedBox(height: SpacingTokens.xs),
                    Text(
                      _liveText,
                      key: const ValueKey('speech-test-live-transcript'),
                      style: theme.textTheme.bodyLarge,
                    ),
                  ],
                ],
              ),
            ),
            if (_message != null) ...[
              const SizedBox(height: SpacingTokens.sm),
              Text(
                _message!,
                style: theme.textTheme.bodyMedium?.copyWith(color: statusColor),
              ),
            ],
            const SizedBox(height: SpacingTokens.md),
            Text(
              switch (_selectedMode) {
                SpeechRecognitionMode.tencent =>
                  '腾讯云模式会将录音发送至腾讯云识别；额度与费用以腾讯云账户状态为准。',
                SpeechRecognitionMode.doubao => '豆包模式直接向字节跳动服务发送录音和协议所需设备/会话信息，不经过韵算服务器；看图表达保存的录音片段仍按本地保存设置管理。',
                SpeechRecognitionMode.wetype =>
                  '微信输入法模式直接向腾讯服务发送录音和协议会话信息，不经过韵算服务器；看图表达保存的录音片段仍按本地保存设置管理。',
                SpeechRecognitionMode.offline =>
                  '离线模式的识别音频只在本机处理；看图表达保存的录音片段仍按该功能的本地保存设置管理。',
              },
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
