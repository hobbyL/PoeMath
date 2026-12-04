import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/features/english/widgets/english_voice_selector.dart';

/// 所有朗读服务共用的中英文音色、修改和删除操作栏。
class TtsServiceActions extends ConsumerWidget {
  const TtsServiceActions({
    super.key,
    required this.backend,
    required this.chineseVoiceName,
    required this.onChineseVoice,
    required this.showManagementActions,
    required this.actionsEnabled,
    this.onEdit,
    this.onDelete,
  });

  final TtsBackend backend;
  final String chineseVoiceName;
  final VoidCallback onChineseVoice;
  final bool showManagementActions;
  final bool actionsEnabled;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actionStyle = TextButton.styleFrom(
      minimumSize: const Size(0, SpacingTokens.minTapTarget),
      padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.xs),
      textStyle: Theme.of(context).textTheme.labelSmall,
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
                    onPressed: actionsEnabled ? onChineseVoice : null,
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
                    onPressed: actionsEnabled ? onEdit : null,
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
                    onPressed: actionsEnabled ? onDelete : null,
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
}
