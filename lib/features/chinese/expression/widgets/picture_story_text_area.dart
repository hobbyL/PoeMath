import 'package:flutter/material.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';

/// Count visible characters, including punctuation, without spaces/newlines.
/// Grapheme clusters keep a supplementary Han character or emoji as one.
int pictureStoryTextLength(String text) =>
    text.characters.where((character) => character.trim().isNotEmpty).length;

/// Shared editing surface for recognized speech and later answer revisions.
class PictureStoryTextArea extends StatelessWidget {
  const PictureStoryTextArea({
    super.key,
    required this.controller,
    required this.onChanged,
    this.label = '识别文字（可修改）',
    this.readOnly = false,
    this.maxLength,
    this.style,
    this.showCharacterCountInsideBorder = false,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final String label;
  final bool readOnly;
  final int? maxLength;
  final TextStyle? style;
  final bool showCharacterCountInsideBorder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final floatingLabelStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1,
    );
    final characterCount = ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) => Text(
        '${pictureStoryTextLength(value.text)} 字',
        style: floatingLabelStyle,
      ),
    );
    var characterCountHalfHeight = 0.0;
    if (showCharacterCountInsideBorder) {
      final characterCountPainter = TextPainter(
        text: TextSpan(text: '6000 字', style: floatingLabelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      characterCountHalfHeight = characterCountPainter.height / 2;
      characterCountPainter.dispose();
    }
    final textField = TextField(
      controller: controller,
      readOnly: readOnly,
      minLines: 1,
      maxLines: null,
      maxLength: maxLength,
      keyboardType: TextInputType.multiline,
      textInputAction: TextInputAction.newline,
      textAlignVertical: TextAlignVertical.top,
      style: style ?? theme.textTheme.bodyLarge,
      decoration: InputDecoration(
        labelText: label,
        floatingLabelStyle: floatingLabelStyle,
        alignLabelWithHint: true,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        contentPadding: showCharacterCountInsideBorder
            ? const EdgeInsets.fromLTRB(
                SpacingTokens.md,
                SpacingTokens.md,
                SpacingTokens.md,
                SpacingTokens.md,
              )
            : null,
        counter: showCharacterCountInsideBorder
            ? const SizedBox.shrink()
            : characterCount,
      ),
      onChanged: onChanged,
    );
    if (!showCharacterCountInsideBorder) return textField;
    final characterCountLabel = Padding(
      padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.xs),
      child: characterCount,
    );
    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(bottom: characterCountHalfHeight),
          child: textField,
        ),
        Positioned(
          right: SpacingTokens.md - SpacingTokens.xs,
          bottom: 0,
          child: IgnorePointer(
            child: Stack(
              alignment: Alignment.topLeft,
              clipBehavior: Clip.none,
              children: [
                ClipRect(
                  key: const ValueKey(
                    'picture-story-character-count-background',
                  ),
                  child: Align(
                    alignment: Alignment.topCenter,
                    widthFactor: 1,
                    heightFactor: 0.5,
                    child: ColoredBox(
                      color: theme.colorScheme.surfaceContainerLow,
                      child: characterCountLabel,
                    ),
                  ),
                ),
                characterCountLabel,
              ],
            ),
          ),
        ),
      ],
    );
  }
}
