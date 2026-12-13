import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/colored_card.dart';

/// Compact, non-blocking status pill used while audio is being prepared.
class InlineAudioStatus extends StatelessWidget {
  const InlineAudioStatus({
    super.key,
    required this.message,
    this.statusKey,
    this.showProgress = false,
  });

  final String message;
  final Key? statusKey;
  final bool showProgress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Semantics(
      liveRegion: true,
      child: ColoredCard(
        key: statusKey,
        color: scheme.surface,
        backgroundOpacity: 1,
        paperSurface: false,
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: .7)),
        borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
        padding: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.md,
          vertical: SpacingTokens.xs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showProgress) ...[
              const SizedBox(
                width: SpacingTokens.md,
                height: SpacingTokens.md,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: SpacingTokens.sm),
            ],
            Text(message, style: theme.textTheme.bodySmall),
          ],
        ),
      ),
    );
  }
}
