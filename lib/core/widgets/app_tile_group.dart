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
    this.maxColumns = 1,
    this.minColumnWidth = 320,
  }) : assert(maxColumns > 0),
       assert(minColumnWidth > 0);

  final List<AppTileChoice<T>> choices;
  final T selectedValue;
  final ValueChanged<T> onChanged;

  /// Maximum number of columns. The group stays a divided list by default.
  final int maxColumns;

  /// Minimum width reserved for each choice before adding another column.
  final double minColumnWidth;

  Widget _leading(ThemeData theme, AppTileChoice<T> choice, bool selected) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
          color: selected
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant,
          size: SpacingTokens.lg,
        ),
        if (choice.icon != null) ...[
          const SizedBox(width: SpacingTokens.xs),
          Icon(
            choice.icon,
            color: theme.colorScheme.primary,
            size: SpacingTokens.lg,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (maxColumns == 1) {
      return AppTileGroup(
        children: [
          for (final choice in choices)
            AppTile(
              leading: _leading(theme, choice, choice.value == selectedValue),
              iconColor: theme.colorScheme.primary,
              title: choice.title,
              subtitle: choice.subtitle,
              flat: true,
              selected: choice.value == selectedValue,
              allowTapWithTrailing: true,
              trailing: const SizedBox.shrink(),
              onTap: () => onChanged(choice.value),
            ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth;
        final columnCount = availableWidth.isFinite
            ? ((availableWidth + SpacingTokens.md) /
                      (minColumnWidth + SpacingTokens.md))
                  .floor()
                  .clamp(1, maxColumns)
                  .toInt()
            : maxColumns;
        final tileWidth = availableWidth.isFinite
            ? (availableWidth - SpacingTokens.md * (columnCount - 1)) /
                  columnCount
            : minColumnWidth;

        return Wrap(
          spacing: SpacingTokens.md,
          runSpacing: SpacingTokens.md,
          children: [
            for (final choice in choices)
              SizedBox(
                width: tileWidth,
                child: Semantics(
                  selected: choice.value == selectedValue,
                  child: AppTile(
                    leading: _leading(
                      theme,
                      choice,
                      choice.value == selectedValue,
                    ),
                    iconColor: theme.colorScheme.primary,
                    title: choice.title,
                    subtitle: choice.subtitle,
                    allowTapWithTrailing: true,
                    trailing: const SizedBox.shrink(),
                    onTap: () => onChanged(choice.value),
                  ),
                ),
              ),
          ],
        );
      },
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
