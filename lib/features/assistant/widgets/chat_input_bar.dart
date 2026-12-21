// lib/features/assistant/widgets/chat_input_bar.dart
//
// 层级：features/assistant/widgets
// 职责：底部输入栏。多行 TextField + 主按钮；非在途时为「发送」（空文本禁用），
//       在途（loading/streaming）时切为「停止」。SafeArea 适配底部安全区。

import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';

/// 对话输入栏。
///
/// - [isBusy]：是否在途（loading/streaming）；为 true 时主按钮为「停止」。
/// - [onSend]：发送回调（已去空白、非空）。
/// - [onStop]：停止回调。
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.controller,
    required this.isBusy,
    required this.isVoicePreparing,
    required this.isVoiceRecording,
    required this.isVoiceStopping,
    required this.onStartVoice,
    required this.onStopVoice,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;
  final bool isBusy;
  final bool isVoicePreparing;
  final bool isVoiceRecording;
  final bool isVoiceStopping;
  final VoidCallback onStartVoice;
  final VoidCallback onStopVoice;
  final ValueChanged<String> onSend;
  final VoidCallback onStop;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  bool _canSend = false;

  @override
  void initState() {
    super.initState();
    _canSend = widget.controller.text.trim().isNotEmpty;
    widget.controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_onTextChanged);
    widget.controller.addListener(_onTextChanged);
    _canSend = widget.controller.text.trim().isNotEmpty;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    super.dispose();
  }

  void _onTextChanged() {
    final canSend = widget.controller.text.trim().isNotEmpty;
    if (canSend != _canSend) setState(() => _canSend = canSend);
  }

  void _handleSend() {
    final text = widget.controller.text.trim();
    if (text.isEmpty) return;
    widget.onSend(text);
    widget.controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.all(SpacingTokens.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: widget.controller,
                readOnly:
                    widget.isVoicePreparing ||
                    widget.isVoiceRecording ||
                    widget.isVoiceStopping,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                decoration: InputDecoration(
                  hintText: switch ((
                    widget.isVoicePreparing,
                    widget.isVoiceRecording,
                    widget.isVoiceStopping,
                  )) {
                    (true, _, _) => '正在准备语音输入…',
                    (_, true, _) => '正在录音，点麦克风结束…',
                    (_, _, true) => '正在识别语音…',
                    _ => '问问 AI 助手…',
                  },
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.md,
                    vertical: SpacingTokens.sm + 2,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(
                      SpacingTokens.radiusLarge,
                    ),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: SpacingTokens.sm),
            _buildVoiceButton(theme),
            const SizedBox(width: SpacingTokens.xs),
            _buildButton(theme),
          ],
        ),
      ),
    );
  }

  Widget _buildButton(ThemeData theme) {
    if (widget.isBusy) {
      return IconButton.filled(
        onPressed: widget.onStop,
        icon: const Icon(Icons.stop),
        tooltip: '停止',
        style: IconButton.styleFrom(
          backgroundColor: theme.colorScheme.error,
          foregroundColor: theme.colorScheme.onError,
        ),
      );
    }
    if (widget.isVoicePreparing ||
        widget.isVoiceRecording ||
        widget.isVoiceStopping) {
      return const IconButton.filled(
        onPressed: null,
        icon: Icon(Icons.arrow_upward),
        tooltip: '语音识别完成后发送',
      );
    }
    return IconButton.filled(
      onPressed: _canSend ? _handleSend : null,
      icon: const Icon(Icons.arrow_upward),
      tooltip: '发送',
    );
  }

  Widget _buildVoiceButton(ThemeData theme) {
    if (widget.isVoicePreparing || widget.isVoiceStopping) {
      return IconButton(
        onPressed: null,
        tooltip: widget.isVoicePreparing ? '正在准备麦克风' : '正在识别语音',
        icon: const SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    if (widget.isVoiceRecording) {
      return IconButton.filled(
        onPressed: widget.onStopVoice,
        icon: const Icon(Icons.stop),
        tooltip: '结束语音输入',
        style: IconButton.styleFrom(
          backgroundColor: theme.colorScheme.error,
          foregroundColor: theme.colorScheme.onError,
        ),
      );
    }

    return IconButton(
      onPressed: widget.isBusy ? null : widget.onStartVoice,
      icon: const Icon(Icons.mic_none_outlined),
      tooltip: '开始语音输入',
    );
  }
}
