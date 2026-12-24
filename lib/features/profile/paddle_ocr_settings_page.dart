import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/bounded_image.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';
import 'package:poemath/features/profile/providers/paddle_ocr_test_image_provider.dart';
import 'package:poemath/features/profile/widgets/paddle_ocr_test_dialog.dart';
import 'package:poemath/features/profile/widgets/service_card_actions.dart';

class PaddleOcrSettingsPage extends ConsumerStatefulWidget {
  const PaddleOcrSettingsPage({super.key});

  @override
  ConsumerState<PaddleOcrSettingsPage> createState() =>
      _PaddleOcrSettingsPageState();
}

class _PaddleOcrSettingsPageState extends ConsumerState<PaddleOcrSettingsPage> {
  late final TextEditingController _tokenController;
  PaddleOcrSettingsSnapshot _settings = const PaddleOcrSettingsSnapshot(
    token: null,
    enabled: false,
  );
  bool _loading = true;
  bool _busy = false;
  bool _obscureToken = true;
  bool _editing = false;
  PaddleOcrModel _draftModel = PaddleOcrModel.defaultModel;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _tokenController = TextEditingController();
    unawaited(_loadSettings());
  }

  @override
  void dispose() {
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    try {
      final settings = await ref
          .read(settingsRepositoryProvider)
          .loadPaddleOcrSettings();
      if (mounted) setState(() => _settings = settings);
    } on Object {
      if (mounted) {
        setState(() {
          _message = '读取 PaddleOCR 设置失败';
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _setEditing(bool editing) {
    _tokenController.text = editing ? _settings.token ?? '' : '';
    setState(() {
      _editing = editing;
      _draftModel = _settings.model;
      _obscureToken = true;
      _message = null;
      _messageIsError = false;
    });
  }

  Future<void> _selectModel() async {
    FocusScope.of(context).unfocus();
    final selected = await AppSelectionSheet.show<PaddleOcrModel>(
      context: context,
      title: '选择模型',
      builder: (sheetContext) => AppTileChoiceGroup<PaddleOcrModel>(
        choices: [
          for (final model in PaddleOcrModel.values)
            AppTileChoice(value: model, title: model.id),
        ],
        selectedValue: _draftModel,
        onChanged: (model) => Navigator.pop(sheetContext, model),
      ),
    );
    if (!mounted || selected == null || !_editing || _busy) return;
    setState(() => _draftModel = selected);
  }

  Future<void> _saveSettings() async {
    final token = _tokenController.text.trim();
    if (_busy || token.isEmpty) return;
    final needsConsent = _settings.enabled && token != _settings.token;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await ref
          .read(settingsRepositoryProvider)
          .savePaddleOcrToken(token, model: _draftModel);
      if (!mounted) return;
      _setEditing(false);
      await _loadSettings();
      if (mounted && needsConsent && !_messageIsError) {
        setState(() {
          _message = 'Token 已更换，请重新启用识别。';
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _message = '保存 OCR 配置失败，请重试';
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    if (_busy || _loading || !_settings.hasToken) return;
    if (enabled && !_settings.expandedConsentConfirmed) {
      final approved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('确认启用 PaddleOCR？'),
          content: const Text(
            '启用后，诗词默写会上传当前字的笔迹图片。数学练习卷识别会在你每次主动点击“开始识别”时，把选中的整页图片发送至百度 AI Studio。\n\n'
            '图片可能包含姓名、学校或其他个人信息。应用不会后台扫描或自动上传，Token 仅保存在本机安全存储中。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('暂不启用'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('确认启用'),
            ),
          ],
        ),
      );
      if (approved != true || !mounted) return;
    }
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      final settings = ref.read(settingsRepositoryProvider);
      if (enabled && !_settings.expandedConsentConfirmed) {
        await settings.confirmPaddleOcrExpandedConsent();
      }
      await settings.setPaddleOcrEnabled(enabled);
      await _loadSettings();
    } on Object {
      if (mounted) {
        setState(() {
          _message = '保存识别授权失败，请重试';
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testRecognition() async {
    if (_busy || _editing || !_settings.hasToken) return;
    setState(() {
      _busy = true;
      _message = null;
      _messageIsError = false;
    });
    try {
      final authorize = ParentAccessService.instance.captureAuthorization();
      final source = await selectOcrTestSource(context);
      if (!mounted || source == null) return;
      authorize();
      assertParentAccess(context);
      final bytes = await ref.read(paddleOcrTestImagePickerProvider)(source);
      if (!mounted || bytes == null) return;
      authorize();
      assertParentAccess(context);
      final recognize = ref.read(paddleOcrSentenceRecognizerProvider);
      await showDialog<void>(
        context: context,
        builder: (_) => PaddleOcrTestDialog(
          imageBytes: bytes,
          settings: _settings,
          recognize: recognize,
          authorize: authorize,
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _messageIsError = true;
      _message = switch (error) {
        ParentAccessDenied() => '请先由家长解锁',
        ImagePreparationException(:final message) => message,
        PlatformException(code: 'no_available_camera') => '此设备没有可用相机，请从相册选择图片',
        PlatformException() => '无法获取图片，请检查相机或相册权限后重试',
        _ => '无法读取图片，请重新选择',
      };
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteToken() async {
    if (_busy || !_settings.hasToken) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除 PaddleOCR Token？'),
        content: const Text('删除后会同时关闭云端识别。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await ref.read(settingsRepositoryProvider).deletePaddleOcrToken();
      if (!mounted) return;
      await _loadSettings();
      if (mounted) {
        setState(() {
          _message = 'Token 已删除，诗词和练习卷 OCR 已关闭';
          _messageIsError = false;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _message = '删除 Token 失败，请重试';
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : !_settings.hasToken && !_editing
        ? AppEmptyState(
            icon: Icons.document_scanner_outlined,
            title: '还没有 OCR 配置',
            description: _messageIsError
                ? _message
                : '添加 AI Studio Token 后，可在诗词默写和数学练习卷中主动使用 OCR。',
            actions: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _setEditing(true),
                icon: const Icon(Icons.add_outlined),
                label: const Text('新增配置'),
              ),
            ],
          )
        : ListView(
            padding: const EdgeInsets.all(SpacingTokens.md),
            children: [
              ColoredCard(
                color: theme.colorScheme.surface,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_editing) ...[
                      Text(
                        _settings.hasToken ? '输入新的 Token 以更换本机保存的凭据。' : '从 PaddleOCR 官网的 API 调用示例中获取 Token。只粘贴 Token 值即可，粘贴 Bearer 前缀也会自动去除。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      TextField(
                        controller: _tokenController,
                        enabled: !_busy,
                        obscureText: _obscureToken,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: TextInputAction.done,
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => unawaited(_saveSettings()),
                        decoration: InputDecoration(
                          labelText: 'Token',
                          suffixIcon: IconButton(
                            tooltip: _obscureToken ? '显示 Token' : '隐藏 Token',
                            onPressed: _busy
                                ? null
                                : () => setState(
                                    () => _obscureToken = !_obscureToken,
                                  ),
                            icon: Icon(
                              _obscureToken
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      AppTile(
                        flat: true,
                        title: '识别模型',
                        subtitle: _draftModel.id,
                        iconColor: theme.colorScheme.primary,
                        trailingIcon: Icons.expand_more,
                        onTap: _busy ? null : _selectModel,
                      ),
                      const SizedBox(height: SpacingTokens.md),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          TextButton(
                            onPressed: _busy ? null : () => _setEditing(false),
                            child: const Text('取消'),
                          ),
                          FilledButton.icon(
                            onPressed:
                                _busy || _tokenController.text.trim().isEmpty
                                ? null
                                : _saveSettings,
                            icon: const Icon(Icons.save_outlined),
                            label: const Text('安全保存'),
                          ),
                        ],
                      ),
                    ] else ...[
                      AppTile(
                        flat: true,
                        icon: Icons.document_scanner_outlined,
                        iconColor: theme.colorScheme.primary,
                        title: '启用 PaddleOCR 识别',
                        subtitle: _settings.model.id,
                        subtitleContent: Text(
                          '默写会上传当前字笔迹；练习卷只在你主动开始时上传整页图片，识别结果可能有误。',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        trailing: Switch(
                          value: _settings.enabled,
                          onChanged: _busy ? null : _setEnabled,
                        ),
                      ),
                      ServiceCardActions(
                        service: 'ocr',
                        enabled: !_busy,
                        onTest: _testRecognition,
                        onEdit: () => _setEditing(true),
                        onDelete: _deleteToken,
                      ),
                    ],
                  ],
                ),
              ),
              if (_message case final message?) ...[
                const SizedBox(height: SpacingTokens.sm),
                Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _messageIsError
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          );
    return AppScaffold(
      appBar: AppBar(title: const Text('OCR设置')),
      body: body,
    );
  }
}
