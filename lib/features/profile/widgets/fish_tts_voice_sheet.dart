import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/core/widgets/tts_voice_list.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/english/english_providers.dart';

Future<void> showFishTtsVoiceSheet(
  BuildContext context, {
  bool english = false,
}) async {
  await AppSelectionSheet.show<void>(
    context: context,
    title: english ? 'Fish Audio 英文音色' : 'Fish Audio 中文音色',
    builder: (_) => _FishVoiceChoices(ownerContext: context, english: english),
  );
}

class _FishVoiceChoices extends ConsumerStatefulWidget {
  const _FishVoiceChoices({required this.ownerContext, required this.english});
  final BuildContext ownerContext;
  final bool english;

  @override
  ConsumerState<_FishVoiceChoices> createState() => _FishVoiceChoicesState();
}

class _FishVoiceChoicesState extends ConsumerState<_FishVoiceChoices> {
  final _search = TextEditingController();
  late final TtsService _tts;
  late WorkerTtsVoice _selected;
  List<WorkerTtsVoice> _voices = [];
  Completer<void>? _request;
  Timer? _debounce;
  bool _loading = true;
  bool _owned = false;
  bool _hasMore = false;
  bool _busy = false;
  bool _continuePreviewAfterClose = false;
  int _page = 1;
  int _requestedPage = 1;
  int? _session;
  String? _loadError;
  String? _actionError;

  @override
  void initState() {
    super.initState();
    _tts = ref.read(ttsServiceProvider);
    final settings = ref.read(settingsRepositoryProvider);
    _selected = fishTtsVoice(
      widget.english
          ? settings.fishTtsEnglishVoice
          : settings.fishTtsChineseVoice,
      english: widget.english,
      name: widget.english
          ? settings.fishTtsEnglishVoiceName
          : settings.fishTtsChineseVoiceName,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_load());
    });
  }

  Future<void> _load({int page = 1}) async {
    _debounce?.cancel();
    _request?.complete();
    final request = _request = Completer<void>();
    final query = _search.text;
    final owned = _owned;
    setState(() {
      _loading = true;
      _loadError = null;
      _requestedPage = page;
    });
    try {
      assertParentAccess(context);
      final authorize = ParentAccessService.instance.captureAuthorization();
      authorize();
      final config = await ref
          .read(settingsRepositoryProvider)
          .readFishTtsConfig();
      if (!mounted || _request != request) return;
      authorize();
      if (config == null) {
        throw const FishTtsException(
          '请先保存并验证 Fish Audio 配置，再获取音色',
          kind: FishTtsErrorKind.authentication,
        );
      }
      final result = await ref
          .read(fishTtsClientProvider)
          .listVoices(
            config: config,
            language: widget.english ? 'en' : 'zh',
            query: query,
            page: page,
            owned: owned,
            abortTrigger: request.future,
          );
      if (!mounted || _request != request) return;
      authorize();
      setState(() {
        _voices = result.voices;
        _hasMore = result.hasMore;
        _page = page;
        _loading = false;
      });
    } on Object catch (error) {
      if (!mounted || _request != request) return;
      setState(() {
        _loading = false;
        _loadError = error is FishTtsException ? error.message : '音色目录读取失败，请重试';
      });
    }
  }

  void _searchChanged(String _) {
    _debounce?.cancel();
    _request?.complete();
    _request = null;
    setState(() {
      _voices = [];
      _hasMore = false;
      _loading = true;
      _loadError = null;
    });
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  Future<void> _select(WorkerTtsVoice voice, {required bool close}) async {
    if (_busy) return;
    final scaffold = ScaffoldMessenger.of(widget.ownerContext);
    setState(() {
      _busy = true;
      _actionError = null;
      _session = null;
    });
    try {
      assertParentAccess(context);
      final authorize = ParentAccessService.instance.captureAuthorization();
      authorize();
      await ref
          .read(settingsRepositoryProvider)
          .setFishTtsVoice(
            voice.shortName,
            english: widget.english,
            name: voice.shortName.isEmpty || voice.shortName == voice.localName
                ? null
                : voice.localName,
          );
      if (!mounted || !widget.ownerContext.mounted) return;
      authorize();
      setState(() => _selected = voice);
      ref.invalidate(englishSavedVoiceProvider(TtsBackend.fish));
      ref.invalidate(englishVoiceCatalogProvider(TtsBackend.fish));
      ref.invalidate(englishVoiceProvider);
      _continuePreviewAfterClose = close;
      if (close) Navigator.pop(context);
      final preview = _tts.previewCloud(
        widget.english
            ? 'Hello! Let us learn English together.'
            : '床前明月光，疑是地上霜。',
        backend: TtsBackend.fish,
        voice: voice,
      );
      _session = _tts.currentSessionId;
      await preview;
    } on Object catch (error) {
      if (_session != null && _session != _tts.currentSessionId) return;
      final message = switch (error) {
        FishTtsException() => error.message,
        CloudQuotaExceededException() => error.message,
        TtsException() => error.message,
        _ => '音色保存或试听失败，请重试',
      };
      if (mounted && !_continuePreviewAfterClose) {
        setState(() => _actionError = message);
      } else if (widget.ownerContext.mounted && scaffold.mounted) {
        scaffold.clearSnackBars();
        scaffold.showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _request?.complete();
    if (!_continuePreviewAfterClose && _session == _tts.currentSessionId) {
      unawaited(_tts.stop().catchError((Object _) {}));
    }
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final voices = [
      fishTtsVoice('', english: widget.english),
      if (_selected.shortName.isNotEmpty &&
          !_voices.any((voice) => voice.shortName == _selected.shortName))
        _selected,
      ..._voices,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _search,
                  enabled: !_busy,
                  onChanged: _searchChanged,
                  onSubmitted: (_) => _load(),
                  textInputAction: TextInputAction.search,
                  decoration: const InputDecoration(
                    labelText: '搜索音色',
                    prefixIcon: Icon(Icons.search),
                  ),
                ),
                const SizedBox(height: SpacingTokens.sm),
                Wrap(
                  spacing: SpacingTokens.sm,
                  runSpacing: SpacingTokens.xs,
                  children: [
                    for (final owned in [false, true])
                      ChoiceChip(
                        label: Text(owned ? '我的音色' : '公共音色'),
                        selected: _owned == owned,
                        onSelected: _busy
                            ? null
                            : (_) {
                                setState(() {
                                  _owned = owned;
                                  _voices = [];
                                });
                                _load();
                              },
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: SpacingTokens.sm),
          TtsVoiceList(
            voices: voices,
            groupByQuality: false,
            selectedVoice: _selected.shortName,
            busy: _busy,
            subtitleBuilder: (voice) =>
                voice.shortName.isEmpty ? '使用当前模型的默认音色' : voice.locale,
            onSelected: (voice) => _select(voice, close: true),
            onPreview: (voice) => _select(voice, close: false),
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(SpacingTokens.md),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_loadError != null)
            AppEmptyState(
              icon: Icons.cloud_off_outlined,
              title: '音色暂时无法读取',
              description: _loadError!,
              actions: [
                TextButton(
                  onPressed: () => _load(page: _requestedPage),
                  child: const Text('重试'),
                ),
              ],
            )
          else if (_voices.isEmpty)
            const AppEmptyState(
              icon: Icons.search_off,
              title: '没有找到音色',
              description: '可以更换关键词或音色范围后再试。',
            ),
          Padding(
            padding: const EdgeInsets.all(SpacingTokens.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_loading && _loadError == null)
                  Wrap(
                    spacing: SpacingTokens.sm,
                    runSpacing: SpacingTokens.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      TextButton(
                        onPressed: _busy || _page <= 1
                            ? null
                            : () => _load(page: _page - 1),
                        child: const Text('上一页'),
                      ),
                      Text('第 $_page 页'),
                      TextButton(
                        onPressed: _busy || !_hasMore
                            ? null
                            : () => _load(page: _page + 1),
                        child: const Text('下一页'),
                      ),
                    ],
                  ),
                if (_actionError != null)
                  Text(
                    _actionError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                Wrap(
                  spacing: SpacingTokens.sm,
                  runSpacing: SpacingTokens.sm,
                  children: [
                    TextButton(
                      onPressed: _busy || _loading
                          ? null
                          : () => _load(page: _page),
                      child: const Text('刷新音色'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
