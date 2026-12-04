import 'dart:async';

import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';

/// Shared editable model field for providers with an online model catalog.
class TtsModelField extends StatelessWidget {
  const TtsModelField({
    super.key,
    required this.inputKey,
    required this.selectorKey,
    required this.controller,
    required this.enabled,
    required this.onChanged,
    required this.onSelect,
    this.helperText,
  });

  final Key inputKey;
  final Key selectorKey;
  final TextEditingController controller;
  final bool enabled;
  final ValueChanged<String> onChanged;
  final VoidCallback onSelect;
  final String? helperText;

  @override
  Widget build(BuildContext context) => TextField(
    key: inputKey,
    controller: controller,
    enabled: enabled,
    autocorrect: false,
    enableSuggestions: false,
    onChanged: onChanged,
    decoration: InputDecoration(
      labelText: '语音模型',
      hintText: '输入模型 ID 或从列表选择',
      helperText: helperText,
      suffixIcon: IconButton(
        key: selectorKey,
        onPressed: enabled ? onSelect : null,
        tooltip: '选择模型',
        icon: const Icon(Icons.list_alt_outlined),
      ),
    ),
  );
}

class TtsModelChoice<T> {
  const TtsModelChoice({
    required this.value,
    required this.id,
    required this.title,
    this.subtitle,
    this.enabled = true,
  });

  final T value;
  final String id;
  final String title;
  final String? subtitle;
  final bool enabled;
}

Future<T?> showTtsModelSheet<T>(
  BuildContext context, {
  required String title,
  required String? selected,
  required Future<List<TtsModelChoice<T>>> Function(Future<void>) load,
  required String Function(Object) errorMessage,
  String unlistedDescription = '当前模型 · 官方目录暂未列出',
}) => AppSelectionSheet.show<T>(
  context: context,
  title: title,
  builder: (_) => _TtsModels<T>(
    selected: selected,
    load: load,
    errorMessage: errorMessage,
    unlistedDescription: unlistedDescription,
  ),
);

class _TtsModels<T> extends StatefulWidget {
  const _TtsModels({
    required this.selected,
    required this.load,
    required this.errorMessage,
    required this.unlistedDescription,
  });

  final String? selected;
  final Future<List<TtsModelChoice<T>>> Function(Future<void>) load;
  final String Function(Object) errorMessage;
  final String unlistedDescription;

  @override
  State<_TtsModels<T>> createState() => _TtsModelsState<T>();
}

class _TtsModelsState<T> extends State<_TtsModels<T>> {
  List<TtsModelChoice<T>>? _models;
  String? _error;
  Completer<void>? _request;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _request?.complete();
    final request = _request = Completer<void>();
    setState(() {
      _models = null;
      _error = null;
    });
    try {
      final models = await widget.load(request.future);
      if (!mounted || _request != request) return;
      setState(() => _models = models);
    } on Object catch (error) {
      if (!mounted || _request != request) return;
      setState(() => _error = widget.errorMessage(error));
    }
  }

  @override
  void dispose() {
    _request?.complete();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final models = _models;
    if (_error != null) {
      return AppEmptyState(
        icon: Icons.cloud_off_outlined,
        title: '模型暂时无法读取',
        description: _error!,
        actions: [TextButton(onPressed: _load, child: const Text('重试'))],
      );
    }
    if (models == null) {
      return const Padding(
        padding: EdgeInsets.all(SpacingTokens.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.selected?.isNotEmpty == true &&
            !models.any((model) => model.id == widget.selected))
          AppTile(
            flat: true,
            selected: true,
            icon: Icons.check_circle,
            iconColor: Theme.of(context).colorScheme.primary,
            title: widget.selected!,
            titleWrap: true,
            subtitle: widget.unlistedDescription,
          ),
        if (models.isEmpty)
          const AppEmptyState(
            icon: Icons.graphic_eq,
            title: '暂无语音合成模型',
            description: '可以稍后刷新，或返回输入模型 ID。',
          )
        else
          AppTileGroup(
            children: [
              for (final model in models)
                AppTile(
                  flat: true,
                  selected: model.id == widget.selected,
                  icon: model.id == widget.selected
                      ? Icons.check_circle
                      : Icons.radio_button_unchecked,
                  iconColor: Theme.of(context).colorScheme.primary,
                  title: model.title,
                  titleWrap: true,
                  subtitle: model.subtitle ?? '',
                  onTap: model.enabled
                      ? () => Navigator.pop(context, model.value)
                      : null,
                ),
            ],
          ),
        TextButton(onPressed: _load, child: const Text('刷新模型')),
      ],
    );
  }
}
