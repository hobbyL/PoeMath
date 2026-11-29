import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/colored_card.dart';

/// A shared paper surface for related settings and navigation rows.
class AppTileGroup extends StatelessWidget {
  const AppTileGroup({super.key, required this.children});

  final List<AppTile> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final backgroundOpacity = switch (theme.appearance.visualStyle) {
      AppVisualStyle.pine => .02,
      AppVisualStyle.ink => .035,
      AppVisualStyle.storybook => .02,
      AppVisualStyle.space => .015,
    };
    return ColoredCard(
      color: theme.colorScheme.primary,
      backgroundOpacity: backgroundOpacity,
      padding: EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, child) in children.indexed) ...[
            if (index > 0) const Divider(height: 0),
            child.copyWith(flat: true),
          ],
        ],
      ),
    );
  }
}

/// A shared, selectable list for settings and filter sheets.
class AppTileChoiceGroup<T> extends StatelessWidget {
  const AppTileChoiceGroup({
    super.key,
    required this.choices,
    required this.selectedValue,
    required this.onChanged,
  });

  final List<AppTileChoice<T>> choices;
  final T selectedValue;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppTileGroup(
      children: [
        for (final choice in choices)
          AppTile(
            icon: choice.icon,
            iconColor: theme.colorScheme.primary,
            title: choice.title,
            subtitle: choice.subtitle,
            flat: true,
            selected: choice.value == selectedValue,
            allowTapWithTrailing: true,
            trailing: Icon(
              choice.value == selectedValue
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              color: choice.value == selectedValue
                  ? theme.colorScheme.onPrimaryContainer
                  : theme.colorScheme.onSurfaceVariant,
            ),
            onTap: () => onChanged(choice.value),
          ),
      ],
    );
  }
}

class AppTileChoice<T> {
  const AppTileChoice({
    required this.value,
    required this.title,
    this.subtitle = '',
    this.icon,
  });

  final T value;
  final String title;
  final String subtitle;
  final IconData? icon;
}
