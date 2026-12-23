import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/initiation/initiation_providers.dart';

class InitiationCourseBody extends ConsumerWidget {
  const InitiationCourseBody({
    super.key,
    required this.builder,
    this.pageTitle,
  });
  final String? pageTitle;
  Widget status(Widget child) => pageTitle == null
      ? child
      : AppScaffold(
          appBar: AppBar(title: Text(pageTitle!)),
          body: child,
        );
  final Widget Function(EnglishInitiationCourse) builder;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(initiationCourseProvider)
      .when(
        loading: () => status(const Center(child: CircularProgressIndicator())),
        error: (_, _) => status(
          AppEmptyState(
            icon: Icons.refresh,
            title: '启蒙课程暂时无法读取',
            actions: [
              TextButton(
                onPressed: () => ref.invalidate(initiationCourseProvider),
                child: const Text('重新读取'),
              ),
            ],
          ),
        ),
        data: (course) {
          try {
            ref.watch(initiationProgressProvider(course));
            return builder(course);
          } on Object catch (error) {
            return status(
              AppEmptyState(
                icon: Icons.info_outline,
                title: '学习记录暂时无法读取',
                description: '$error',
                actions: [
                  TextButton(
                    onPressed: () =>
                        ref.invalidate(initiationProgressProvider(course)),
                    child: const Text('重试'),
                  ),
                ],
              ),
            );
          }
        },
      );
}

class InitiationCard extends StatelessWidget {
  const InitiationCard({
    super.key,
    required this.child,
    this.title,
    this.action,
  });
  final Widget child;
  final String? title;
  final Widget? action;
  @override
  Widget build(BuildContext context) => ColoredCard(
    color: Theme.of(context).colorScheme.primary,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  title!,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (action != null) action!,
            ],
          ),
          const SizedBox(height: SpacingTokens.sm),
        ],
        child,
      ],
    ),
  );
}

abstract class InitiationAudioState<T extends ConsumerStatefulWidget>
    extends ConsumerState<T>
    with WidgetsBindingObserver {
  late final audioKey = englishAudioKey(englishInitiationCourseId);
  late final EnglishAudio audio;
  int audioRevision = 0;
  @override
  void initState() {
    super.initState();
    audio = ref.read(englishAudioProvider(audioKey));
    WidgetsBinding.instance.addObserver(this);
  }

  Future<bool> playText(String text) async {
    final revision = ++audioRevision, voice = ref.read(englishVoiceProvider);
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
      if (!mounted || revision != audioRevision) return false;
      if (!success) {
        AppFeedback.show(context, audio.message, kind: AppFeedbackKind.error);
      }
      return success;
    } on Object catch (e) {
      if (mounted && revision == audioRevision) englishMessage(context, e);
      return false;
    }
  }

  Future<void> stopAudio() {
    audioRevision++;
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
