import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/fish_tts_catalog.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/profile/widgets/fish_tts_voice_sheet.dart';
import 'package:poemath/features/profile/widgets/fish_tts_model_sheet.dart';
import 'package:poemath/features/profile/widgets/tts_service_actions.dart';
import 'package:poemath/features/profile/widgets/tts_model_picker.dart';

class FishTtsSettingsCard extends ConsumerStatefulWidget {
  const FishTtsSettingsCard({
    super.key,
    required this.active,
    required this.busy,
    required this.onEnabledChanged,
    required this.onBusyChanged,
    required this.onConfigurationChanged,
  });

  final bool active;
  final bool busy;
  final ValueChanged<bool> onEnabledChanged;
  final ValueChanged<bool> onBusyChanged;
  final VoidCallback onConfigurationChanged;

  @override
  ConsumerState<FishTtsSettingsCard> createState() =>
      _FishTtsSettingsCardState();
}

class _FishTtsSettingsCardState extends ConsumerState<FishTtsSettingsCard> {
  final _base = TextEditingController(text: FishTtsClient.defaultBaseUrl);
  final _key = TextEditingController();
  final _model = TextEditingController();
  late final TtsService _tts;
  FishTtsModel? _modelInfo;
  String _chineseVoice = '';
  String? _error;
  bool _verified = false;
  bool _loaded = false;
  bool _editing = false;
  bool _obscure = true;
  bool _working = false;
  bool get _busy => widget.busy || _working;

  @override
  void initState() {
    super.initState();
    _tts = ref.read(ttsServiceProvider);
    _load();
  }

  Future<void> _load() async {
    try {
      final settings = ref.read(settingsRepositoryProvider);
      final config = await settings.readFishTtsConfig();
      final verified = await settings.isFishTtsVerified();
      if (!mounted) return;
      setState(() {
        _base.text = config?.base.toString() ?? FishTtsClient.defaultBaseUrl;
        _key.text = config?.apiKey ?? '';
        _model.text = config?.model ?? '';
        _modelInfo = null;
        _verified = verified;
        _chineseVoice =
            settings.fishTtsChineseVoiceName ?? settings.fishTtsChineseVoice;
        _editing = false;
        _obscure = true;
        _error = null;
        _loaded = true;
      });
    } on Object {
      if (mounted) {
        setState(() {
          _loaded = true;
          _error = '读取 Fish Audio 配置失败，请重试';
        });
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _working = true;
      _error = null;
    });
    widget.onBusyChanged(true);
    try {
      assertParentAccess(context);
      await action();
    } on Object catch (error) {
      try {
        final verified = await ref
            .read(settingsRepositoryProvider)
            .isFishTtsVerified();
        if (mounted) setState(() => _verified = verified);
      } on Object {
        if (mounted) setState(() => _verified = false);
      }
      if (mounted) {
        setState(
          () => _error = switch (error) {
            FishTtsException() => error.message,
            CloudQuotaExceededException() => error.message,
            FormatException() => error.message,
            _ => '保存或验证失败，请稍后重试',
          },
        );
      }
    } finally {
      if (mounted) {
        setState(() => _working = false);
        widget.onBusyChanged(false);
      }
    }
  }

  Future<void> _save() => _run(() async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    authorize();
    final config = FishTtsConfig(
      base: FishTtsClient.normalizeBaseUrl(_base.text),
      apiKey: _key.text.trim(),
      model: _model.text.trim(),
    );
    await _tts.verifyFish(config);
    if (!mounted) return;
    authorize();
    final settings = ref.read(settingsRepositoryProvider);
    await settings.saveFishTtsConfig(
      baseUrl: config.base.toString(),
      apiKey: config.apiKey,
      model: config.model,
    );
    authorize();
    await settings.markFishTtsVerified(expectedConfig: config);
    if (!mounted) return;
    setState(() {
      _model.text = config.model;
      _verified = true;
      _editing = false;
      _obscure = true;
    });
    widget.onConfigurationChanged();
  });

  Future<void> _selectChineseVoice() async {
    await showFishTtsVoiceSheet(context);
    if (!mounted) return;
    final settings = ref.read(settingsRepositoryProvider);
    setState(() {
      _chineseVoice =
          settings.fishTtsChineseVoiceName ?? settings.fishTtsChineseVoice;
    });
  }

  Future<void> _selectModel() async {
    try {
      final model = await showFishTtsModelSheet(
        context,
        base: FishTtsClient.normalizeBaseUrl(_base.text),
        selected: _model.text.trim(),
      );
      if (!mounted || model == null) return;
      setState(() {
        _model.text = model.id;
        _modelInfo = model;
      });
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除 Fish Audio 配置？'),
        content: const Text('将移除保存的 API Key；若正在使用此服务，会同时关闭朗读服务。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _run(() async {
      await _tts.stop();
      if (!mounted) return;
      await ref.read(settingsRepositoryProvider).deleteFishTtsConfig();
      if (!mounted) return;
      await _load();
      if (mounted) widget.onConfigurationChanged();
    });
  }

  @override
  void dispose() {
    _base.dispose();
    _key.dispose();
    _model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showForm = _loaded && (!_verified || _editing);
    return ColoredCard(
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppTile(
            flat: true,
            icon: Icons.graphic_eq,
            iconColor: theme.colorScheme.primary,
            title: 'Fish Audio',
            subtitle: !_loaded
                ? '正在读取服务配置…'
                : _verified
                ? '已验证 · ${Uri.tryParse(_base.text)?.host ?? ''}'
                : '配置中英文朗读服务',
            trailing: Switch(
              value: widget.active,
              onChanged: !_loaded || _busy || (!_verified && !widget.active)
                  ? null
                  : widget.onEnabledChanged,
            ),
          ),
          if (showForm) ...[
            const SizedBox(height: SpacingTokens.sm),
            TextField(
              controller: _base,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(labelText: '服务地址'),
            ),
            const SizedBox(height: SpacingTokens.sm),
            TextField(
              controller: _key,
              enabled: !_busy,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'API Key',
                suffixIcon: IconButton(
                  onPressed: _busy
                      ? null
                      : () => setState(() => _obscure = !_obscure),
                  tooltip: _obscure ? '显示密钥' : '隐藏密钥',
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),
            TtsModelField(
              inputKey: const ValueKey('fish-model-input'),
              selectorKey: const ValueKey('fish-model-selector'),
              controller: _model,
              enabled: !_busy,
              onChanged: (_) => setState(() {
                if (_model.text.trim() != _modelInfo?.id) _modelInfo = null;
              }),
              helperText: _modelInfo?.priceLabel,
              onSelect: _selectModel,
            ),
            const SizedBox(height: SpacingTokens.sm),
            Wrap(
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.sm,
              children: [
                FilledButton(
                  onPressed: _busy || _model.text.trim().isEmpty ? null : _save,
                  child: Text(_working ? '正在验证…' : '保存并验证'),
                ),
                if (_verified)
                  TextButton(
                    onPressed: _busy ? null : _load,
                    child: const Text('取消'),
                  ),
              ],
            ),
          ] else if (_loaded) ...[
            Text(
              _modelInfo == null
                  ? _model.text
                  : '${_model.text} · ${_modelInfo!.priceLabel}',
              style: theme.textTheme.bodySmall,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: SpacingTokens.sm),
            Text(
              _error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
          TtsServiceActions(
            backend: TtsBackend.fish,
            chineseVoiceName: _chineseVoice.isEmpty ? '默认音色' : _chineseVoice,
            onChineseVoice: _selectChineseVoice,
            showManagementActions: _loaded && !showForm,
            actionsEnabled: _loaded && !_busy,
            onEdit: () => setState(() => _editing = true),
            onDelete: _delete,
          ),
        ],
      ),
    );
  }
}
