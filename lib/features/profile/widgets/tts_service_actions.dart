import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/features/english/widgets/english_voice_selector.dart';
import 'package:poemath/features/profile/widgets/service_card_actions.dart';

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
    final actionStyle = ServiceCardActions.buttonStyle(context);
    return ServiceCardActions(
      service: 'tts',
      editLabel: '修改',
      showManagementActions: showManagementActions,
      onEdit: actionsEnabled ? onEdit : null,
      onDelete: actionsEnabled ? onDelete : null,
      leadingActions: [
        Tooltip(
          message: '中文音色：$chineseVoiceName',
          child: TextButton.icon(
            key: const ValueKey('tts-chinese-voice-action'),
            onPressed: actionsEnabled ? onChineseVoice : null,
            style: actionStyle,
            icon: const Icon(Icons.record_voice_over_outlined, size: 18),
            label: Text(
              '中 $chineseVoiceName',
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        buildEnglishVoiceAction(
          context,
          ref,
          backend: backend,
          style: actionStyle,
          enabled: actionsEnabled,
        ),
      ],
    );
  }
}
