// lib/features/profile/tts_settings_page.dart
//
// 层级：features/profile
// 职责：TTS 音频设置子页面 — 共用本地/自建 TTS 服务，中英文独立音色弹层与统一语速。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/worker_tts_client.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/tts_voice_list.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/widgets/english_voice_selector.dart';

class TtsSettingsPage extends ConsumerStatefulWidget {
  const TtsSettingsPage({super.key});

  /// 语速落盘的防抖窗口：停手满这个时长才写入 Hive。
  ///
  /// 取 400ms：短于用户「连续拖动中的停顿」（通常 >1s），长于一次快速滑动的
  /// 帧间隔，所以正常拖动过程中不会触发中间写入。松手时由 `onChangeEnd`
  /// 立即落盘，用户不必等满这个窗口。
  static const speedPersistDebounce = Duration(milliseconds: 400);

  @override
  ConsumerState<TtsSettingsPage> createState() => _TtsSettingsPageState();
}

class _TtsSettingsPageState extends ConsumerState<TtsSettingsPage> {
  final _voiceChanges = ValueNotifier<int>(0);

  void _updateState(VoidCallback update) {
    if (!mounted) return;
    setState(update);
    _voiceChanges.value++;
  }

  late final TtsService _tts;
  late double _speed;

  // ====== 云端朗读（自建 Worker 合成） ======
  bool _workerVerified = false;
  bool _mimoVerified = false;
  bool _verificationLoaded = false;
  TtsBackend _backend = TtsBackend.worker;
  bool _cloudEnabled = false;
  String _cloudVoice = kDefaultWorkerVoice;
  String _mimoVoice = kMimoChineseVoices.first.shortName;

  /// 「保存并验证」/ 试听进行中。
  bool _cloudBusy = false;

  /// 修改模式：已验证时重新展开输入表单。
  bool _editingConfig = false;
  bool _editingMimoConfig = false;

  /// 验证失败的行内提示（具体原因），下次保存时清除。
  String? _verifyError;
  String? _mimoVerifyError;

  /// 动态音色目录；null 表示尚未加载。
  List<WorkerTtsVoice>? _cloudVoices;
  bool _cloudVoicesLoading = false;
  int _voiceRequest = 0;

  /// 拉取失败标志：展示内置精选 + 提示。
  bool _cloudVoicesFailed = false;

  late final TextEditingController _baseUrlController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _mimoBaseUrlController;
  late final TextEditingController _mimoApiKeyController;
  bool _obscureApiKey = true;
  bool _obscureMimoApiKey = true;

  /// 语速落盘防抖定时器。
  ///
  /// 滑块的 `onChanged` 在**拖动期间逐帧触发**（Slider 每帧都回调），而
  /// `setTtsSpeed` 是真实的 Hive 落盘。原实现每帧 await 一次写盘：一次拖动
  /// 可产生上百次写入，低端机表现为掉帧，且写入顺序无保证（后发的写可能先
  /// 落盘，留下与滑块不同的值）。
  ///
  /// 现在只有 [TtsSettingsPage.speedPersistDebounce] 内的**最后一次**取值会落盘 ——
  /// 中途值全部丢弃，这正是防抖想要的效果（用户只在停手的那一刻要持久化）。
  /// 拖动过程本身不需要等待写盘：`_speed` 已经 setState，滑块用的是内存值。
  Timer? _speedDebounce;

  static const _previewText = '床前明月光，疑是地上霜。';

  @override
  void initState() {
    super.initState();
    _tts = ref.read(ttsServiceProvider);
    final settingsRepo = ref.read(settingsRepositoryProvider);
    _speed = settingsRepo.ttsSpeed;
    _backend = settingsRepo.ttsBackend;
    _cloudEnabled = settingsRepo.ttsCloudEnabled;
    _cloudVoice = settingsRepo.ttsCloudVoice;
    _mimoVoice = settingsRepo.mimoTtsChineseVoice;
    _baseUrlController = TextEditingController(
      text: settingsRepo.ttsCloudBaseUrl,
    );
    _apiKeyController = TextEditingController();
    _mimoBaseUrlController = TextEditingController(
      text: settingsRepo.mimoTtsBaseUrl,
    );
    _mimoApiKeyController = TextEditingController();
    _loadVerification();
  }

  Future<void> _loadVerification() async {
    final settingsRepo = ref.read(settingsRepositoryProvider);
    try {
      final verified = await settingsRepo.isWorkerTtsVerified();
      // 回填已保存的 API Key（安全存储，与 ASR 页回填模式一致）。
      final config = await settingsRepo.readWorkerTtsConfig();
      final mimoVerified = await settingsRepo.isMimoTtsVerified();
      final mimoConfig = await settingsRepo.readMimoTtsConfig();
      if (!mounted) return;
      _updateState(() {
        _workerVerified = verified;
        _mimoVerified = mimoVerified;
        _verificationLoaded = true;
      });
      final savedKey = config?.apiKey ?? '';
      if (savedKey.isNotEmpty) {
        _apiKeyController.text = savedKey;
      }
      if (verified) _loadCloudVoices();
      _mimoBaseUrlController.text = settingsRepo.mimoTtsBaseUrl;
      _mimoApiKeyController.text = mimoConfig?.apiKey ?? '';
    } on Object catch (error, stackTrace) {
      // `on Object` 而非 `on Exception`：`settingsRepo` 的读取链最终落到
      // `HiveBoxes`，Hive 抛的 `HiveError extends Error`，`on Exception` 捕不到。
      // 本方法没有 finally 兜底，异常一旦逃逸会直接把未捕获错误抛给框架，
      // 用户看到的是「验证状态一直转圈」而无任何提示。
      AppLogger.e(
        '读取自建服务验证状态失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        _updateState(() {
          _workerVerified = false;
          _mimoVerified = false;
          _verificationLoaded = true;
        });
      }
    }
  }

  /// 只更新内存态，不落盘 —— 见 [_speedDebounce]。
  void _onSpeedChanged(double speed) {
    _updateState(() => _speed = speed);
    _speedDebounce?.cancel();
    _speedDebounce = Timer(TtsSettingsPage.speedPersistDebounce, _persistSpeed);
  }

  /// 拖动结束：立刻落盘并取消待执行的防抖任务。
  ///
  /// `onChangeEnd` 在松手时触发，比防抖更准 —— 用户停手就持久化，不必再等
  /// 一个防抖周期。两者都通向 `_persistSpeed`，且都会先 cancel，所以同一次
  /// 拖动只会写一次盘。
  void _onSpeedChangeEnd(double speed) {
    _updateState(() => _speed = speed);
    _speedDebounce?.cancel();
    _speedDebounce = null;
    _persistSpeed();
  }

  /// 把当前内存中的语速写入 Hive。
  ///
  /// 计时器回调与 [TtsSettingsPage] 的 dispose 都可能调用；不读 `_speed` 之外的
  /// 任何 `State`，也不 setState，因此页面销毁后仍可安全完成这次写入。
  Future<void> _persistSpeed() async {
    _speedDebounce = null;
    try {
      await ref.read(settingsRepositoryProvider).setTtsSpeed(_speed);
    } on Object catch (error, stackTrace) {
      // 这是唯一会静默丢弃用户操作的地方：拖动结束没写进去，用户看到的
      // 滑块位置与重启后的值不一致。捕获以免抛出到计时器；Hive 已按约定
      // 在内存中生效，故不弹提示打断，但必须留日志可查。
      AppLogger.e(
        '语速保存失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  // ====== 云端朗读（自建 Worker 合成） ======

  Future<void> _selectBackend(TtsBackend backend) async {
    if (_cloudBusy || (backend == _backend && _cloudEnabled)) return;
    if (backend == TtsBackend.worker && !_workerVerified) return;
    if (backend == TtsBackend.mimo && !_mimoVerified) return;
    _updateState(() => _cloudBusy = true);
    try {
      await _tts.stop();
      final settings = ref.read(settingsRepositoryProvider);
      await settings.setTtsBackend(backend);
      await settings.setTtsCloudEnabled(true);
      if (!mounted) return;
      _updateState(() {
        _backend = backend;
        _cloudEnabled = true;
      });
      if (backend == TtsBackend.worker && _cloudVoices == null) {
        _loadCloudVoices();
      }
      ref.invalidate(englishVoicesProvider);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '切换 TTS 服务失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text('切换 TTS 服务失败，请重试')));
      }
    } finally {
      if (mounted) _updateState(() => _cloudBusy = false);
    }
  }

  Future<void> _clearBackend(TtsBackend backend) async {
    if (_cloudBusy || !_cloudEnabled || _backend != backend) return;
    _updateState(() => _cloudBusy = true);
    try {
      await _tts.stop();
      final settings = ref.read(settingsRepositoryProvider);
      await settings.setTtsBackend(TtsBackend.none);
      await settings.setTtsCloudEnabled(false);
      if (!mounted) return;
      _updateState(() {
        _backend = TtsBackend.none;
        _cloudEnabled = false;
      });
      ref.invalidate(englishVoicesProvider);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '取消当前 TTS 服务失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text('取消当前 TTS 服务失败，请重试')));
      }
    } finally {
      if (mounted) _updateState(() => _cloudBusy = false);
    }
  }

  /// 拉取动态音色目录；失败回退内置精选并提示。
  Future<void> _loadCloudVoices({bool refresh = false}) async {
    if (_cloudVoicesLoading && !refresh) return;
    final request = ++_voiceRequest;
    _updateState(() {
      _cloudVoicesLoading = true;
      _cloudVoicesFailed = false;
    });
    try {
      final voices = await _tts.listCloudVoices(backend: TtsBackend.worker);
      if (!mounted || request != _voiceRequest) return;
      _updateState(() {
        _cloudVoices = voices;
        _cloudVoicesLoading = false;
      });
    } on Object catch (error, stackTrace) {
      // `listCloudVoices` 读 `_settings.ttsCloudBaseUrl`（Hive 读），
      // `HiveError extends Error` 不被 `on Exception` 接住。此处有回退列表
      // 兜底，但漏捕会让这个兜底永远执行不到，列表停在 loading 态。
      AppLogger.e(
        '获取在线音色失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted || request != _voiceRequest) return;
      _updateState(() {
        _cloudVoices = kWorkerFallbackVoices;
        _cloudVoicesLoading = false;
        _cloudVoicesFailed = true;
      });
    }
  }

  /// 保存并验证：先零成本探测，通过后才持久化并标记已验证。
  Future<void> _onSaveAndVerify() async {
    final settingsRepo = ref.read(settingsRepositoryProvider);
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _apiKeyController.text.trim();
    if (baseUrl.isEmpty || apiKey.isEmpty) {
      _updateState(() => _verifyError = '服务地址与 API Key 均需填写');
      return;
    }

    _updateState(() {
      _cloudBusy = true;
      _verifyError = null;
    });
    try {
      final authorize = ParentAccessService.instance.captureAuthorization();
      // 先验证后落盘：无效 Key 不写入安全存储。
      final config = WorkerTtsConfig(
        base: WorkerTtsClient.normalizeBaseUrl(baseUrl),
        apiKey: apiKey,
      );
      await _tts.verifyCloud(config);
      if (!mounted) return;
      authorize();
      await settingsRepo.saveWorkerTtsConfig(baseUrl: baseUrl, apiKey: apiKey);
      authorize();
      await settingsRepo.markWorkerTtsVerified(expectedConfig: config);
      if (mounted) {
        _updateState(() {
          _workerVerified = true;
          _editingConfig = false;
        });
        unawaited(_loadCloudVoices(refresh: true));
        AppLogger.d('自建语音服务验证成功', tag: 'TtsSettings');
      }
    } on FormatException catch (error) {
      if (mounted) _updateState(() => _verifyError = error.message);
    } on WorkerTtsException catch (error) {
      if (mounted) _updateState(() => _verifyError = error.message);
    } on Object catch (error, stackTrace) {
      // `on Object` 兜在具体类型之后：`saveWorkerTtsConfig` /
      // `markWorkerTtsVerified` 写 `HiveBoxes`，失败抛 `HiveError extends
      // Error`，`on Exception` 接不住。守卫位有 `finally` 兜底不会卡死，
      // 但漏捕会让「保存」按钮点了毫无反馈（异常直抛框架）。
      AppLogger.e(
        '自建语音服务保存或验证失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) _updateState(() => _verifyError = '保存或验证失败，请稍后重试');
    } finally {
      if (mounted) _updateState(() => _cloudBusy = false);
    }
  }

  Future<void> _onSaveAndVerifyMimo() async {
    final settings = ref.read(settingsRepositoryProvider);
    final baseUrl = _mimoBaseUrlController.text.trim();
    final apiKey = _mimoApiKeyController.text.trim();
    if (baseUrl.isEmpty || apiKey.isEmpty) {
      _updateState(() => _mimoVerifyError = '服务地址与 API Key 均需填写');
      return;
    }
    _updateState(() {
      _cloudBusy = true;
      _mimoVerifyError = null;
    });
    try {
      final authorize = ParentAccessService.instance.captureAuthorization();
      final config = MimoTtsConfig(
        base: MimoTtsClient.normalizeBaseUrl(baseUrl),
        apiKey: apiKey,
      );
      await _tts.verifyMimo(config);
      if (!mounted) return;
      authorize();
      await settings.saveMimoTtsConfig(baseUrl: baseUrl, apiKey: apiKey);
      authorize();
      await settings.markMimoTtsVerified(expectedConfig: config);
      if (!mounted) return;
      _updateState(() {
        _mimoVerified = true;
        _editingMimoConfig = false;
      });
      AppLogger.d('MiMo 语音服务验证成功', tag: 'TtsSettings');
    } on FormatException catch (error) {
      if (mounted) _updateState(() => _mimoVerifyError = error.message);
    } on MimoTtsException catch (error) {
      if (mounted) _updateState(() => _mimoVerifyError = error.message);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        'MiMo 语音服务保存或验证失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) _updateState(() => _mimoVerifyError = '保存或验证失败，请稍后重试');
    } finally {
      if (mounted) _updateState(() => _cloudBusy = false);
    }
  }

  Future<void> _cancelMimoEdit() async {
    final settings = ref.read(settingsRepositoryProvider);
    try {
      final config = await settings.readMimoTtsConfig();
      if (!mounted) return;
      _updateState(() {
        _editingMimoConfig = false;
        _mimoBaseUrlController.text = settings.mimoTtsBaseUrl;
        _mimoApiKeyController.text = config?.apiKey ?? '';
        _obscureMimoApiKey = true;
        _mimoVerifyError = null;
      });
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '恢复 MiMo 配置失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) _updateState(() => _mimoVerifyError = '读取已保存的 MiMo 配置失败');
    }
  }

  Future<void> _confirmDeleteMimoConfig() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除 MiMo 配置？'),
        content: const Text('将删除 MiMo 服务地址与安全存储中的 API Key。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final settings = ref.read(settingsRepositoryProvider);
      await settings.deleteMimoTtsConfig();
      if (_backend == TtsBackend.mimo && _cloudEnabled) {
        await settings.setTtsBackend(TtsBackend.none);
        await settings.setTtsCloudEnabled(false);
      }
      if (!mounted) return;
      _updateState(() {
        _mimoVerified = false;
        _editingMimoConfig = false;
        _mimoVerifyError = null;
        if (_backend == TtsBackend.mimo) {
          _backend = TtsBackend.none;
          _cloudEnabled = false;
        }
        _mimoApiKeyController.clear();
        _mimoBaseUrlController.text = MimoTtsClient.defaultBaseUrl;
        _mimoVoice = settings.mimoTtsChineseVoice;
      });
      ref.invalidate(englishVoicesProvider);
      AppLogger.d('MiMo 语音服务配置已删除', tag: 'TtsSettings');
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '删除 MiMo 语音服务配置失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text('MiMo 配置删除失败，请重试')));
      }
    }
  }

  /// 删除配置（确认对话框 → 删 Key + 指纹 + 设置并关闭云端开关）。
  Future<void> _confirmDeleteConfig() async {
    final scaffold = ScaffoldMessenger.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除服务配置？'),
        content: const Text('将删除已保存的服务地址与 API Key，并关闭中英文朗读服务。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final settingsRepo = ref.read(settingsRepositoryProvider);
    try {
      await settingsRepo.deleteWorkerTtsConfig();
      if (_backend == TtsBackend.worker && _cloudEnabled) {
        await settingsRepo.setTtsBackend(TtsBackend.none);
      }
      if (!mounted) return;
      _voiceRequest++;
      _updateState(() {
        _workerVerified = false;
        if (_backend == TtsBackend.worker) {
          _backend = TtsBackend.none;
          _cloudEnabled = false;
        }
        _cloudVoice = settingsRepo.ttsCloudVoice;
        _editingConfig = false;
        _verifyError = null;
        _cloudVoices = null;
        _cloudVoicesLoading = false;
        _cloudVoicesFailed = false;
      });
      // 输入框回到默认地址，清除 Key 明文。
      _baseUrlController.text = settingsRepo.ttsCloudBaseUrl;
      _apiKeyController.clear();
      ref.invalidate(englishVoicesProvider);
      AppLogger.d('自建语音服务配置已删除', tag: 'TtsSettings');
    } on Object catch (error, stackTrace) {
      // `deleteWorkerTtsConfig` 删的是 `HiveBoxes` 与安全存储；Hive 侧失败抛
      // `HiveError extends Error`，`on Exception` 捕不到。本方法无 finally，
      // 漏捕时用户点了「删除」既看不到成功提示、也看不到失败提示。
      AppLogger.e(
        '删除自建语音服务配置失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        scaffold.clearSnackBars();
        scaffold.showSnackBar(const SnackBar(content: Text('配置删除失败，请稍后重试')));
      }
    }
  }

  /// 选择云端音色：持久化 voice + 最佳风格，随后试听（不回退，展示具体原因）。
  Future<void> _selectCloudVoice(
    WorkerTtsVoice voice,
    TtsBackend backend,
  ) async {
    if (_cloudBusy) return;
    _updateState(() => _cloudBusy = true);
    final settingsRepo = ref.read(settingsRepositoryProvider);
    final scaffold = ScaffoldMessenger.of(context);
    try {
      if (backend == TtsBackend.mimo) {
        await settingsRepo.setMimoTtsChineseVoice(voice.shortName);
      } else {
        await settingsRepo.setTtsCloudVoice(voice.shortName);
        await settingsRepo.setTtsCloudStyle(voice.bestStyle);
      }
      if (!mounted) return;
      _updateState(() {
        if (backend == TtsBackend.mimo) {
          _mimoVoice = voice.shortName;
        } else {
          _cloudVoice = voice.shortName;
        }
      });
      await _tts.stop();
      if (!mounted) return;
      await _tts.previewCloud(_previewText, backend: backend);
    } on WorkerTtsException catch (error) {
      if (mounted) {
        scaffold.clearSnackBars();
        scaffold.showSnackBar(SnackBar(content: Text(error.message)));
      }
    } on MimoTtsException catch (error) {
      if (mounted) {
        scaffold.clearSnackBars();
        scaffold.showSnackBar(SnackBar(content: Text(error.message)));
      }
    } on Object catch (error, stackTrace) {
      // `setTtsCloudVoice` / `setTtsCloudStyle` 直写 `HiveBoxes.settings`，
      // 失败抛 `HiveError extends Error`。`finally` 会复位 `_cloudBusy`
      // （不会卡住），但漏捕时用户点音色后无任何反馈。
      AppLogger.e(
        '云端音色试听失败',
        tag: 'TtsSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        scaffold.clearSnackBars();
        scaffold.showSnackBar(const SnackBar(content: Text('试听失败，请检查网络后重试')));
      }
    } finally {
      if (mounted) _updateState(() => _cloudBusy = false);
    }
  }

  @override
  void dispose() {
    // 最后一次拖动可能仍在防抖窗口内：取消计时器会丢掉尚未落盘的取值，
    // 所以先触发一次写入再取消（不等它完成 —— dispose 不能 await）。
    if (_speedDebounce?.isActive ?? false) {
      unawaited(_persistSpeed());
    }
    _speedDebounce?.cancel();
    _speedDebounce = null;
    // 离开页面停止试听
    unawaited(
      _tts.stop().onError(
        (error, stackTrace) => AppLogger.e(
          '退出音频设置页时停止试听失败',
          tag: 'TtsSettings',
          error: error,
          stackTrace: stackTrace,
        ),
      ),
    );
    _voiceChanges.dispose();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _mimoBaseUrlController.dispose();
    _mimoApiKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AppScaffold(
      appBar: AppBar(title: const Text('音频设置')),
      body: SafeArea(
        child: AnimatedPageBody(
          padding: const EdgeInsets.all(SpacingTokens.lg),
          children: [
            // ====== 语速调节 ======
            ColoredCard(
              color: theme.colorScheme.primary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.speed, color: theme.colorScheme.primary),
                      const SizedBox(width: SpacingTokens.sm),
                      Text(
                        '语速调节',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  Row(
                    children: [
                      Text(
                        '慢',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: _speed,
                          min: 0.1,
                          max: 1.0,
                          divisions: 9,
                          label: _speed.toStringAsFixed(1),
                          onChanged: _onSpeedChanged,
                          // 松手即落盘，不必等防抖窗口走完。
                          onChangeEnd: _onSpeedChangeEnd,
                        ),
                      ),
                      Text(
                        '快',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  Center(
                    child: Text(
                      '当前语速：${_speed.toStringAsFixed(1)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: SpacingTokens.lg),

            ResponsiveCardGrid(
              preferredTileWidth: 400,
              children: [_buildCloudCard(theme), _buildMimoCard(theme)],
            ),
          ],
        ),
      ),
    );
  }

  String _chineseVoiceSummary(TtsBackend backend) {
    final voices = backend == TtsBackend.mimo
        ? kMimoChineseVoices
        : _cloudVoices ?? kWorkerFallbackVoices;
    final saved = backend == TtsBackend.mimo ? _mimoVoice : _cloudVoice;
    final selected = voices
        .where((voice) => voice.shortName == saved)
        .firstOrNull;
    return selected?.localName ?? saved;
  }

  Widget _buildVoiceSettings(
    ThemeData theme, {
    required TtsBackend backend,
    required bool showManagementActions,
    required bool actionsEnabled,
    VoidCallback? onEdit,
    VoidCallback? onDelete,
  }) {
    final chineseVoiceName = _chineseVoiceSummary(backend);
    final actionStyle = TextButton.styleFrom(
      minimumSize: const Size(0, SpacingTokens.minTapTarget),
      padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.xs),
      textStyle: theme.textTheme.labelSmall,
    );
    return Padding(
      padding: const EdgeInsets.only(top: SpacingTokens.sm),
      child: Column(
        children: [
          const Divider(),
          Row(
            key: const ValueKey('tts-service-action-row'),
            children: [
              Expanded(
                flex: 3,
                child: Tooltip(
                  message: '中文音色：$chineseVoiceName',
                  child: TextButton.icon(
                    key: const ValueKey('tts-chinese-voice-action'),
                    onPressed: actionsEnabled
                        ? () => _showChineseVoices(backend)
                        : null,
                    style: actionStyle,
                    icon: const Icon(
                      Icons.record_voice_over_outlined,
                      size: 18,
                    ),
                    label: Text(
                      '中 $chineseVoiceName',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: SpacingTokens.xs),
              Expanded(
                flex: 3,
                child: buildEnglishVoiceAction(
                  context,
                  ref,
                  backend: backend,
                  style: actionStyle,
                  enabled: actionsEnabled,
                ),
              ),
              if (showManagementActions) ...[
                const SizedBox(width: SpacingTokens.xs),
                Expanded(
                  flex: 2,
                  child: TextButton.icon(
                    key: const ValueKey('tts-edit-action'),
                    onPressed: onEdit,
                    style: actionStyle,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text(
                      '修改',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: SpacingTokens.xs),
                Expanded(
                  flex: 2,
                  child: TextButton.icon(
                    key: const ValueKey('tts-delete-action'),
                    onPressed: onDelete,
                    style: actionStyle,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text(
                      '删除',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  void _showChineseVoices(TtsBackend backend) {
    if (backend == TtsBackend.worker && _cloudVoices == null) {
      _loadCloudVoices();
    }
    AppSelectionSheet.show<void>(
      context: context,
      title: '中文音色',
      builder: (sheetContext) => ValueListenableBuilder<int>(
        valueListenable: _voiceChanges,
        builder: (_, __, ___) {
          final theme = Theme.of(sheetContext);
          void close() => Navigator.pop(sheetContext);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: _buildCloudVoiceDirectory(
              theme,
              backend: backend,
              onSelected: close,
            ),
          );
        },
      ),
    );
  }

  /// Worker 配置与音色归在同一卡片；开关代表是否为当前服务。
  Widget _buildCloudCard(ThemeData theme) {
    final showForm =
        _verificationLoaded && (!_workerVerified || _editingConfig);
    final active = _backend == TtsBackend.worker && _cloudEnabled;
    final host =
        Uri.tryParse(_baseUrlController.text.trim())?.host ??
        kDefaultWorkerBaseUrl;

    return ColoredCard(
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.cloud_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: SpacingTokens.sm),
              Expanded(
                child: Text(
                  '自建 Worker TTS',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Switch(
                value: active,
                onChanged:
                    !_verificationLoaded ||
                        _cloudBusy ||
                        (!active && !_workerVerified)
                    ? null
                    : (enabled) => enabled
                          ? _selectBackend(TtsBackend.worker)
                          : _clearBackend(TtsBackend.worker),
              ),
            ],
          ),
          const SizedBox(height: SpacingTokens.xs),
          if (!_verificationLoaded) ...[
            Text(
              '正在读取服务配置…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ] else if (showForm) ...[
            Text(
              _workerVerified
                  ? '修改服务地址或 API Key 后需重新验证'
                  : '填写本地或自建 TTS 服务地址与 API Key，中英文共用此服务',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),
            TextField(
              controller: _baseUrlController,
              enabled: !_cloudBusy,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: '服务地址',
                prefixIcon: Icon(Icons.language_outlined),
                hintText: kDefaultWorkerBaseUrl,
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),
            TextField(
              controller: _apiKeyController,
              enabled: !_cloudBusy,
              obscureText: _obscureApiKey,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'API Key',
                prefixIcon: const Icon(Icons.key_outlined),
                suffixIcon: IconButton(
                  onPressed: _cloudBusy
                      ? null
                      : () => _updateState(
                          () => _obscureApiKey = !_obscureApiKey,
                        ),
                  icon: Icon(
                    _obscureApiKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  tooltip: _obscureApiKey ? '显示密钥' : '隐藏密钥',
                ),
              ),
            ),
            if (_verifyError != null) ...[
              const SizedBox(height: SpacingTokens.sm),
              Text(
                _verifyError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: SpacingTokens.sm),
            Wrap(
              spacing: SpacingTokens.md,
              runSpacing: SpacingTokens.xs,
              children: [
                FilledButton.icon(
                  onPressed: _cloudBusy ? null : _onSaveAndVerify,
                  icon: _cloudBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_done_outlined),
                  label: const Text('保存并验证'),
                ),
                if (_workerVerified) ...[
                  TextButton(
                    onPressed: _cloudBusy
                        ? null
                        : () => _updateState(() => _editingConfig = false),
                    child: const Text('取消'),
                  ),
                ],
              ],
            ),
          ] else ...[
            Text(
              '已验证 · $host',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          _buildVoiceSettings(
            theme,
            backend: TtsBackend.worker,
            showManagementActions: _verificationLoaded && !showForm,
            actionsEnabled: _verificationLoaded && !_cloudBusy,
            onEdit: _cloudBusy
                ? null
                : () => _updateState(() => _editingConfig = true),
            onDelete: _cloudBusy ? null : _confirmDeleteConfig,
          ),
        ],
      ),
    );
  }

  Widget _buildMimoCard(ThemeData theme) {
    final showForm =
        _verificationLoaded && (!_mimoVerified || _editingMimoConfig);
    final active = _backend == TtsBackend.mimo && _cloudEnabled;
    final host =
        Uri.tryParse(_mimoBaseUrlController.text.trim())?.host ??
        MimoTtsClient.defaultBaseUrl;
    return ColoredCard(
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.graphic_eq_outlined,
                size: 20,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(width: SpacingTokens.sm),
              Expanded(
                child: Text(
                  'MiMo TTS',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Switch(
                value: active,
                onChanged:
                    !_verificationLoaded ||
                        _cloudBusy ||
                        (!active && !_mimoVerified)
                    ? null
                    : (enabled) => enabled
                          ? _selectBackend(TtsBackend.mimo)
                          : _clearBackend(TtsBackend.mimo),
              ),
            ],
          ),
          const SizedBox(height: SpacingTokens.xs),
          if (!_verificationLoaded) ...[
            Text(
              '正在读取服务配置…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ] else if (showForm) ...[
            Text(
              _mimoVerified
                  ? '修改服务地址或 API Key 后需重新验证'
                  : '填写 MiMo API 地址与 API Key',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),
            TextField(
              controller: _mimoBaseUrlController,
              enabled: !_cloudBusy,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'MiMo API 地址',
                prefixIcon: Icon(Icons.language_outlined),
                hintText: MimoTtsClient.defaultBaseUrl,
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),
            TextField(
              controller: _mimoApiKeyController,
              enabled: !_cloudBusy,
              obscureText: _obscureMimoApiKey,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'MiMo API Key',
                prefixIcon: const Icon(Icons.key_outlined),
                suffixIcon: IconButton(
                  onPressed: _cloudBusy
                      ? null
                      : () => _updateState(
                          () => _obscureMimoApiKey = !_obscureMimoApiKey,
                        ),
                  icon: Icon(
                    _obscureMimoApiKey
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  tooltip: _obscureMimoApiKey ? '显示密钥' : '隐藏密钥',
                ),
              ),
            ),
            if (_mimoVerifyError != null) ...[
              const SizedBox(height: SpacingTokens.sm),
              Text(
                _mimoVerifyError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: SpacingTokens.sm),
            Wrap(
              spacing: SpacingTokens.md,
              runSpacing: SpacingTokens.xs,
              children: [
                FilledButton.icon(
                  onPressed: _cloudBusy ? null : _onSaveAndVerifyMimo,
                  icon: _cloudBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.cloud_done_outlined),
                  label: const Text('保存并验证 MiMo'),
                ),
                if (_mimoVerified)
                  TextButton(
                    onPressed: _cloudBusy ? null : _cancelMimoEdit,
                    child: const Text('取消'),
                  ),
              ],
            ),
          ] else ...[
            Text(
              '已验证 · $host',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          _buildVoiceSettings(
            theme,
            backend: TtsBackend.mimo,
            showManagementActions: _verificationLoaded && !showForm,
            actionsEnabled: _verificationLoaded && !_cloudBusy,
            onEdit: _cloudBusy
                ? null
                : () => _updateState(() => _editingMimoConfig = true),
            onDelete: _cloudBusy ? null : _confirmDeleteMimoConfig,
          ),
        ],
      ),
    );
  }

  /// 动态音色目录：标准 Neural / DragonHD 高清分组，trailing 试听即选择。
  List<Widget> _buildCloudVoiceDirectory(
    ThemeData theme, {
    required TtsBackend backend,
    required VoidCallback onSelected,
  }) {
    final isWorker = backend == TtsBackend.worker;
    if (isWorker && _cloudVoicesLoading) {
      return const [
        Padding(
          padding: EdgeInsets.all(SpacingTokens.md),
          child: Center(child: CircularProgressIndicator()),
        ),
      ];
    }
    final voices = isWorker ? _cloudVoices : kMimoChineseVoices;
    if (voices == null || voices.isEmpty) {
      return [
        AppEmptyState(
          icon: Icons.volume_off_outlined,
          title: '没有中文音色',
          description: '当前语音服务未返回中文音色，请检查服务后刷新。',
          actions: [
            TextButton(onPressed: _loadCloudVoices, child: const Text('刷新音色')),
          ],
        ),
      ];
    }

    return [
      if (isWorker && _cloudVoicesFailed)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            SpacingTokens.md,
            SpacingTokens.xs,
            SpacingTokens.md,
            0,
          ),
          child: Text(
            '在线音色获取失败，已展示内置精选',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      TtsVoiceList(
        voices: voices,
        selectedVoice: isWorker ? _cloudVoice : _mimoVoice,
        busy: _cloudBusy,
        onSelected: (voice) {
          onSelected();
          _selectCloudVoice(voice, backend);
        },
        onPreview: (voice) => _selectCloudVoice(voice, backend),
      ),
      if (isWorker)
        TextButton(onPressed: _loadCloudVoices, child: const Text('刷新音色')),
    ];
  }
}
