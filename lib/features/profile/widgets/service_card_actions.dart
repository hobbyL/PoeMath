import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';

/// 设置卡片共用的操作栏。编辑、删除前可放音色选择或服务测试。
class ServiceCardActions extends StatelessWidget {
  const ServiceCardActions({
    super.key,
    required this.service,
    required this.onEdit,
    required this.onDelete,
    this.onTest,
    this.enabled = true,
    this.editLabel = '编辑',
    this.leadingActions = const [],
    this.showManagementActions = true,
  });

  final String service;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onTest;
  final bool enabled;
  final String editLabel;
  final List<Widget> leadingActions;
  final bool showManagementActions;

  static ButtonStyle buttonStyle(BuildContext context) => TextButton.styleFrom(
    minimumSize: const Size(0, SpacingTokens.minTapTarget),
    padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.xs),
    textStyle: Theme.of(context).textTheme.labelSmall,
  );

  @override
  Widget build(BuildContext context) {
    final style = buttonStyle(context);
    Widget action(
      String name,
      IconData icon,
      String label,
      VoidCallback? onTap,
    ) {
      return Expanded(
        flex: 2,
        child: TextButton.icon(
          key: ValueKey('$service-$name-action'),
          onPressed: enabled ? onTap : null,
          style: style,
          icon: Icon(icon, size: 18),
          label: Text(
            label,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: SpacingTokens.sm),
      child: Column(
        children: [
          const Divider(),
          Row(
            key: ValueKey('$service-service-action-row'),
            spacing: SpacingTokens.xs,
            children: [
              for (final child in leadingActions)
                Expanded(flex: 3, child: child),
              if (showManagementActions) ...[
                if (onTest != null)
                  action('test', Icons.science_outlined, '测试', onTest),
                action('edit', Icons.edit_outlined, editLabel, onEdit),
                action('delete', Icons.delete_outline, '删除', onDelete),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
