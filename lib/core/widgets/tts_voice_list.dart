import 'package:flutter/material.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/app_tile_group.dart';

/// 中英文音色共用的分组、选中态和试听操作。
class TtsVoiceList extends StatelessWidget {
  const TtsVoiceList({
    super.key,
    required this.voices,
    required this.selectedVoice,
    required this.busy,
    required this.onSelected,
    required this.onPreview,
    this.subtitleBuilder,
    this.groupByQuality = true,
  });

  final List<WorkerTtsVoice> voices;
  final String? selectedVoice;
  final bool busy;
  final ValueChanged<WorkerTtsVoice> onSelected;
  final ValueChanged<WorkerTtsVoice> onPreview;
  final String Function(WorkerTtsVoice)? subtitleBuilder;
  final bool groupByQuality;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (!groupByQuality) {
      return AppTileGroup(
        children: [for (final voice in voices) _tile(theme, voice)],
      );
    }
    final standard = voices.where((voice) => !voice.isDragonHd).toList();
    final dragonHd = voices.where((voice) => voice.isDragonHd).toList();
    int compare(WorkerTtsVoice a, WorkerTtsVoice b) {
      final name = a.localName.compareTo(b.localName);
      return name == 0 ? a.locale.compareTo(b.locale) : name;
    }

    standard.sort(compare);
    dragonHd.sort(compare);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in [
          (title: '标准音色（Neural）', voices: standard),
          (title: '高清音色（DragonHD）', voices: dragonHd),
        ])
          if (group.voices.isNotEmpty) ...[
            const SizedBox(height: SpacingTokens.sm),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.md),
              child: Text(
                group.title,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),
            AppTileGroup(
              children: [for (final voice in group.voices) _tile(theme, voice)],
            ),
          ],
      ],
    );
  }

  AppTile _tile(ThemeData theme, WorkerTtsVoice voice) {
    final selected = voice.shortName == selectedVoice;
    return AppTile(
      flat: true,
      selected: selected,
      icon: selected ? Icons.check_circle : Icons.graphic_eq,
      iconColor: selected
          ? theme.colorScheme.primary
          : theme.colorScheme.outline,
      title: voice.localName,
      titleWrap: true,
      subtitle:
          subtitleBuilder?.call(voice) ??
          '${workerGenderLabel(voice.gender)} · ${workerStyleLabel(voice.bestStyle)}',
      trailing: busy && selected
          ? const SizedBox(
              width: SpacingTokens.md + SpacingTokens.xs,
              height: SpacingTokens.md + SpacingTokens.xs,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : IconButton(
              icon: Icon(
                Icons.play_circle_outline,
                color: theme.colorScheme.primary,
              ),
              tooltip: '试听',
              onPressed: busy ? null : () => onPreview(voice),
            ),
      allowTapWithTrailing: true,
      onTap: busy ? null : () => onSelected(voice),
    );
  }
}
