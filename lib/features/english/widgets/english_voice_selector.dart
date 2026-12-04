import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/core/widgets/tts_voice_list.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/profile/widgets/fish_tts_voice_sheet.dart';

/// 英文音色设置行；目录与选择操作在独立弹层中展示。
AppTile buildEnglishVoiceTile(
  BuildContext context,
  WidgetRef ref, {
  bool flat = false,
}) {
  final selected = ref.watch(englishVoiceProvider);
  final voices = ref.watch(englishVoicesProvider);
  return AppTile(
    icon: Icons.translate_outlined,
    iconColor: Theme.of(context).colorScheme.primary,
    title: '英文音色',
    subtitle: selected == null
        ? voices.when(
            data: (_) => '选择英语音色',
            loading: () => '正在获取音色',
            error: (_, __) => '音色读取失败，点击重试',
          )
        : '${selected.localName} · ${selected.locale}',
    flat: flat,
    onTap: () {
      final selectedBackend = ref.read(settingsRepositoryProvider).ttsBackend;
      final backend = selectedBackend == TtsBackend.none
          ? TtsBackend.worker
          : selectedBackend;
      if (backend == TtsBackend.fish) {
        showFishTtsVoiceSheet(context, english: true);
        return;
      }
      if (voices.hasError) {
        ref.invalidate(englishVoiceCatalogProvider(backend));
        ref.invalidate(englishVoicesProvider);
      }
      AppSelectionSheet.show<void>(
        context: context,
        title: '英文音色',
        builder: (_) =>
            _EnglishVoiceChoices(ownerContext: context, backend: backend),
      );
    },
  );
}

/// 服务卡片中的紧凑英文音色操作，保留完整音色名供辅助提示读取。
Widget buildEnglishVoiceAction(
  BuildContext context,
  WidgetRef ref, {
  required TtsBackend backend,
  required ButtonStyle style,
  bool enabled = true,
}) {
  final selected = ref.watch(englishVoiceForBackendProvider(backend));
  final voices = ref.watch(englishVoiceCatalogProvider(backend));
  final saved = ref.watch(englishSavedVoiceProvider(backend));
  final savedVoice = voices.valueOrNull
      ?.where((voice) => voice.shortName == saved)
      .firstOrNull;
  final name = saved == null || saved.isEmpty
      ? selected?.localName ?? '音色'
      : savedVoice?.localName ?? saved;
  return Tooltip(
    message: savedVoice == null
        ? '英文音色：$name'
        : '英文音色：$name · ${savedVoice.locale}',
    child: TextButton.icon(
      key: const ValueKey('tts-english-voice-action'),
      onPressed: enabled
          ? () {
              if (backend == TtsBackend.fish) {
                showFishTtsVoiceSheet(context, english: true);
                return;
              }
              if (voices.hasError) {
                ref.invalidate(englishVoiceCatalogProvider(backend));
              }
              AppSelectionSheet.show<void>(
                context: context,
                title: '英文音色',
                builder: (_) => _EnglishVoiceChoices(
                  ownerContext: context,
                  backend: backend,
                ),
              );
            }
          : null,
      style: style,
      icon: const Icon(Icons.translate_outlined, size: 18),
      label: Text(
        '英 $name',
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );
}

class _EnglishVoiceChoices extends ConsumerStatefulWidget {
  const _EnglishVoiceChoices({
    required this.ownerContext,
    required this.backend,
  });

  final BuildContext ownerContext;
  final TtsBackend backend;

  @override
  ConsumerState<_EnglishVoiceChoices> createState() =>
      _EnglishVoiceChoicesState();
}

class _EnglishVoiceChoicesState extends ConsumerState<_EnglishVoiceChoices> {
  static const _previewText = 'Hello! Let us learn English together.';
  late final TtsService _tts;
  bool _saving = false;
  bool _continuePreviewAfterClose = false;
  int? _previewSession;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tts = ref.read(ttsServiceProvider);
  }

  @override
  void dispose() {
    if (!_continuePreviewAfterClose &&
        _previewSession == _tts.currentSessionId) {
      unawaited(
        _tts.stop().onError((error, stackTrace) {
          AppLogger.e('停止英文音色试听失败', error: error, stackTrace: stackTrace);
        }),
      );
    }
    super.dispose();
  }

  Future<void> _select(WorkerTtsVoice voice, {required bool close}) async {
    if (_saving) return;
    final scaffold = ScaffoldMessenger.of(widget.ownerContext);
    int? session;
    var saved = false;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      assertParentAccess(context);
      final authorize = ParentAccessService.instance.captureAuthorization();
      authorize();
      final settings = ref.read(settingsRepositoryProvider);
      if (widget.backend == TtsBackend.mimo) {
        await settings.setMimoTtsEnglishVoice(voice.shortName);
      } else {
        await HiveBoxes.settings.put(englishVoiceSettingKey, voice.shortName);
      }
      saved = true;
      if (!mounted || !widget.ownerContext.mounted) return;
      authorize();
      ref.invalidate(englishSavedVoiceProvider(widget.backend));
      ref.invalidate(englishVoiceProvider);
      _continuePreviewAfterClose = close;
      if (close) Navigator.pop(context);
      final preview = _tts.previewCloud(
        _previewText,
        voice: voice,
        backend: widget.backend,
      );
      session = _previewSession = _tts.currentSessionId;
      await preview;
    } on Object catch (error, stackTrace) {
      if (session != null && session != _tts.currentSessionId) return;
      final message = switch (error) {
        WorkerTtsException() => error.message,
        MimoTtsException() => error.message,
        CloudQuotaExceededException() => error.message,
        TtsException() => error.message,
        _ => saved ? '试听失败，请检查网络后重试' : '音色保存失败，请重试',
      };
      AppLogger.e('英文音色选择或试听失败', error: error, stackTrace: stackTrace);
      if (mounted && !_continuePreviewAfterClose) {
        setState(() => _error = message);
      } else if (widget.ownerContext.mounted && scaffold.mounted) {
        scaffold.clearSnackBars();
        scaffold.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(englishVoiceForBackendProvider(widget.backend));
    final theme = Theme.of(context);
    return ref
        .watch(englishVoiceCatalogProvider(widget.backend))
        .when(
          loading: () => const Padding(
            padding: EdgeInsets.all(SpacingTokens.xl),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => AppEmptyState(
            icon: Icons.cloud_off_outlined,
            title: '音色暂时无法读取',
            description: '请检查语音服务地址和网络后重试。',
            actions: [
              TextButton(
                onPressed: () =>
                    ref.invalidate(englishVoiceCatalogProvider(widget.backend)),
                child: const Text('重试'),
              ),
            ],
          ),
          data: (voices) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (voices.isEmpty)
                const AppEmptyState(
                  icon: Icons.volume_off_outlined,
                  title: '没有英语音色',
                  description: '当前语音服务未返回英语音色，请检查服务后刷新。',
                )
              else
                TtsVoiceList(
                  voices: voices,
                  selectedVoice: selected?.shortName,
                  busy: _saving,
                  subtitleBuilder: (voice) =>
                      '${voice.locale} · ${workerGenderLabel(voice.gender)}',
                  onSelected: (voice) => _select(voice, close: true),
                  onPreview: (voice) => _select(voice, close: false),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    SpacingTokens.md,
                    SpacingTokens.sm,
                    SpacingTokens.md,
                    0,
                  ),
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              TextButton(
                onPressed: _saving
                    ? null
                    : () => ref.invalidate(
                        englishVoiceCatalogProvider(widget.backend),
                      ),
                child: const Text('刷新音色'),
              ),
            ],
          ),
        );
  }
}
