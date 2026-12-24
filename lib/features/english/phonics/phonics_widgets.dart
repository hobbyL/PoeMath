import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/phonics/phonics_providers.dart';

class PhonicsCourseBody extends ConsumerWidget {
  const PhonicsCourseBody({super.key, required this.builder, this.pageTitle});
  final String? pageTitle;
  Widget _status(Widget child) => pageTitle == null
      ? child
      : AppScaffold(
          appBar: AppBar(title: Text(pageTitle!)),
          body: child,
        );
  final Widget Function(EnglishPhonicsCourse) builder;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(phonicsCourseProvider)
      .when(
        loading: () =>
            _status(const Center(child: CircularProgressIndicator())),
        error: (_, _) => _status(
          AppEmptyState(
            icon: Icons.refresh,
            title: '拼读课程暂时无法读取',
            actions: [
              TextButton(
                onPressed: () => ref.invalidate(phonicsCourseProvider),
                child: const Text('重新读取'),
              ),
            ],
          ),
        ),
        data: builder,
      );
}

/// Retains the accepted sample's spacing and centered, full-size icon hit areas.
class PhonicsSectionCard extends StatelessWidget {
  const PhonicsSectionCard({
    super.key,
    required this.title,
    this.trailing,
    this.bodyContainsAction = false,
    required this.child,
  });
  final String title;
  final Widget? trailing;
  final bool bodyContainsAction;
  final Widget child;
  static const actionInset =
      (SpacingTokens.minTapTarget - SpacingTokens.lg) / 2;
  static Widget inset(Widget child) => Padding(
    padding: const EdgeInsets.only(right: actionInset),
    child: child,
  );
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredCard(
      color: theme.colorScheme.primary,
      padding: const EdgeInsets.only(
        left: SpacingTokens.md,
        top: SpacingTokens.md,
        right: SpacingTokens.md - actionInset,
        bottom: SpacingTokens.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (trailing == null)
            inset(Text(title, style: theme.textTheme.titleMedium))
          else
            LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.6,
                    ),
                    child: Text(title, style: theme.textTheme.titleMedium),
                  ),
                  const SizedBox(width: SpacingTokens.sm),
                  Expanded(child: trailing!),
                ],
              ),
            ),
          const SizedBox(height: SpacingTokens.sm),
          if (bodyContainsAction) child else inset(child),
        ],
      ),
    );
  }
}

class PhonicsActionButton extends StatelessWidget {
  const PhonicsActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      iconSize: SpacingTokens.lg,
      constraints: const BoxConstraints.tightFor(
        width: SpacingTokens.minTapTarget,
        height: SpacingTokens.minTapTarget,
      ),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        alignment: Alignment.center,
      ),
      icon: Icon(icon),
    ),
  );
}

class PhonicsFeedback extends StatelessWidget {
  const PhonicsFeedback({
    super.key,
    required this.correct,
    required this.text,
    this.textKey,
  });
  final Key? textKey;
  final bool correct;
  final String text;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PhonicsSectionCard.inset(
      Row(
        children: [
          Expanded(
            child: Text(
              text,
              key: textKey,
              textAlign: TextAlign.end,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.72,
                ),
              ),
            ),
          ),
          const SizedBox(width: SpacingTokens.xs),
          Icon(
            correct ? Icons.check_circle_outline : Icons.lightbulb_outline,
            color: correct
                ? theme.semantic.success
                : theme.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

abstract class PhonicsAudioState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T>
    with WidgetsBindingObserver {
  late final audioKey = englishAudioKey(englishPhonicsCourseId);
  late final EnglishAudio audio;
  int _playRevision = 0;
  @override
  void initState() {
    super.initState();
    audio = ref.read(englishAudioProvider(audioKey));
    WidgetsBinding.instance.addObserver(this);
  }

  Future<bool> play(String text) async {
    final request = ++_playRevision;
    final voice = ref.read(englishVoiceProvider);
    if (voice == null) {
      AppFeedback.show(
        context,
        '请先在音频设置中配置英语朗读音色。',
        kind: AppFeedbackKind.warning,
      );
      return false;
    }
    try {
      final success = await audio.speak(text, voice);
      if (!mounted || request != _playRevision) return false;
      if (!success) {
        AppFeedback.show(context, audio.message, kind: AppFeedbackKind.error);
      }
      return success;
    } on Object catch (error) {
      if (mounted && request == _playRevision) englishMessage(context, error);
      return false;
    }
  }

  Future<void> replay({String? id}) async {
    final request = ++_playRevision;
    try {
      await audio.replay(id: id);
      if (mounted && request == _playRevision && audio.message != '回听结束') {
        AppFeedback.show(context, audio.message, kind: AppFeedbackKind.warning);
      }
    } on Object catch (error) {
      if (mounted && request == _playRevision) englishMessage(context, error);
    }
  }

  Future<void> stopAudio() {
    _playRevision++;
    return audio.stop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(stopAudio());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(stopAudio());
    super.dispose();
  }
}
