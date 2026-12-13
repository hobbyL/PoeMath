// lib/features/assistant/widgets/chat_message_bubble.dart
//
// 层级：features/assistant/widgets
// 职责：单条对话气泡。基于 ColoredCard（禁手写 BoxDecoration）：
//       用户消息 primary 右对齐，助手 / 工具消息 secondary 左对齐；
//       正文委托 AssistantMarkdown 渲染 Markdown + LaTeX。
//       长按复制；气泡底部操作行（按状态显隐）：助手气泡为复制 / 朗读 /
//       重新生成，用户气泡为复制 / 重新发送（回答失败或被中断后的唯一
//       重试入口）。停止操作在输入栏（流式中切为停止），不在气泡内
//       （见 design §4）。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:poemath/core/widgets/app_feedback.dart';
import 'package:poemath/core/services/llm/chat_message.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/colored_card.dart';
import 'package:poemath/features/assistant/widgets/assistant_markdown.dart';

/// 单条对话气泡。
///
/// - [role]：消息角色，决定对齐与配色（user 右 / 其余左）。
/// - [text]：正文（Markdown + `$...$` LaTeX）。
/// - [isStreaming]：流式气泡（启用淡入动画，禁用复制 / 操作行）。
/// - [onRegenerate]：非空时在助手气泡底部显示「重新生成」。
/// - [onResend]：非空时在用户气泡底部显示「重新发送」（会删除此条提问
///   之后的全部记录，故由调用方弹确认框后再执行）。
/// - [onSpeak]：非空时在助手气泡底部显示「朗读」按钮（播放当前回答）。
/// - [isSpeaking]：本条回答正在朗读（按钮切换为停止图标与主色）。
class ChatMessageBubble extends StatelessWidget {
  const ChatMessageBubble({
    super.key,
    required this.role,
    required this.text,
    this.isStreaming = false,
    this.onRegenerate,
    this.onResend,
    this.onSpeak,
    this.isSpeaking = false,
  });

  final ChatRole role;
  final String text;
  final bool isStreaming;
  final VoidCallback? onRegenerate;
  final VoidCallback? onResend;
  final VoidCallback? onSpeak;
  final bool isSpeaking;

  bool get _isUser => role == ChatRole.user;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxWidth = MediaQuery.sizeOf(context).width * 0.82;
    // 用户 primary、助手/工具 secondary；ColoredCard 内部按 8% 透明度着色。
    final bubbleColor = _isUser
        ? theme.colorScheme.primary
        : theme.colorScheme.secondary;
    // 已有消息始终保留复制操作；新回答生成时只移除重试按钮，
    // 不改变历史消息高度，避免用户上翻阅读的位置跳动。
    final showActions = !isStreaming;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: SpacingTokens.xs),
      child: Align(
        alignment: _isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: Column(
            crossAxisAlignment: _isUser
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              GestureDetector(
                onLongPress: isStreaming ? null : () => _copy(context),
                child: ColoredCard(
                  color: bubbleColor,
                  child: AssistantMarkdown(text, isStreaming: isStreaming),
                ),
              ),
              if (showActions) _buildActions(context, theme),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActions(BuildContext context, ThemeData theme) {
    final color = theme.colorScheme.onSurfaceVariant;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        IconButton(
          onPressed: () => _copy(context),
          icon: const Icon(Icons.copy_outlined, size: 18),
          tooltip: '复制',
          visualDensity: VisualDensity.compact,
          color: color,
        ),
        if (onSpeak != null)
          IconButton(
            onPressed: onSpeak,
            // 播放中切换为停止图标（主色高亮）；空闲为喇叭样式，
            // 与设置页「语音朗读」入口图标一致。
            icon: Icon(
              isSpeaking ? Icons.stop : Icons.volume_up_outlined,
              size: 18,
            ),
            tooltip: isSpeaking ? '停止朗读' : '朗读',
            visualDensity: VisualDensity.compact,
            color: isSpeaking ? theme.colorScheme.primary : color,
          ),
        if (onRegenerate != null)
          IconButton(
            onPressed: onRegenerate,
            icon: const Icon(Icons.refresh, size: 18),
            tooltip: '重新生成',
            visualDensity: VisualDensity.compact,
            color: color,
          ),
        if (onResend != null)
          IconButton(
            onPressed: onResend,
            // 与助手气泡「重新生成」同为刷新样式（语义同为「再来一次」），
            // tooltip 区分文案。
            icon: const Icon(Icons.refresh, size: 18),
            tooltip: '重新发送',
            visualDensity: VisualDensity.compact,
            color: color,
          ),
      ],
    );
  }

  void _copy(BuildContext context) {
    Clipboard.setData(ClipboardData(text: text));
    AppFeedback.show(
      context,
      '已复制',
      kind: AppFeedbackKind.success,
      duration: const Duration(seconds: 1),
    );
  }
}
