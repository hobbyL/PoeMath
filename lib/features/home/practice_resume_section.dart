import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/features/home/home_section.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/home/textbook_resume_section.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/core/utils/profile_scope.dart';

final practiceDraftsProvider =
    StreamProvider.autoDispose<List<Map<String, dynamic>>>((ref) async* {
      final profileChanges = ProfileScope.changes.listen(
        (_) => ref.invalidateSelf(),
      );
      ref.onDispose(() => unawaited(profileChanges.cancel()));
      final drafts = PracticeDraftRepository();
      List<Map<String, dynamic>> read() {
        final result = <Map<String, dynamic>>[];
        for (final kind in PracticeDraftRepository.kinds) {
          try {
            final draft = drafts.get(kind);
            if (draft != null) {
              if (draft['records'] is! List || draft['problems'] is! List) {
                throw const FormatException('草稿题组无法读取');
              }
              result.add(draft);
            }
          } catch (_) {
            if (drafts.exists(kind)) {
              result.add({'kind': kind, 'invalid': true});
            }
          }
        }
        for (final scope in drafts.scopes(MathAdventureNode.draftKind)) {
          try {
            final node = MathAdventureNode.fromScope(scope);
            final draft = drafts.get(MathAdventureNode.draftKind, scope: scope);
            if (draft == null) continue;
            final request = MathPracticeRequest.fromJson(
              draft['request'] as Map<String, dynamic>,
            );
            if (request.adventureNode?.scope != scope ||
                request.adventureProfileId != draft['profileId'] ||
                draft['problems'] is! List ||
                draft['records'] is! List) {
              throw const FormatException('探险草稿无法读取');
            }
            result.add({
              ...draft,
              'label': '${node.volumeLabel} · ${node.skill.label}',
              'route': AppRoutes.mathAdventurePracticeOf(
                node.grade,
                node.semester,
                node.skillId,
                resume: true,
              ),
            });
          } on Object {
            result.add({
              'kind': MathAdventureNode.draftKind,
              'scope': scope,
              'invalid': true,
            });
          }
        }
        for (final kind in PracticeDraftRepository.poemKinds) {
          for (final scope in drafts.scopes(kind)) {
            try {
              final draft = drafts.get(kind, scope: scope);
              if (draft == null) continue;
              if (draft['poemVersion'] != 1 ||
                  draft['title'] is! String ||
                  draft['label'] is! String ||
                  draft['state'] is! Map ||
                  draft['route'] is! String ||
                  !(draft['route'] as String).startsWith('/poem/')) {
                throw const FormatException('诗词草稿无法读取');
              }
              final route = Uri.tryParse(draft['route'] as String);
              if (kind == 'poemQuiz' &&
                  (route?.queryParameters['type'] == 'fill' ||
                      draft['label'] == '填空测试')) {
                continue;
              }
              result.add(draft);
            } on Object {
              result.add({'kind': kind, 'scope': scope, 'invalid': true});
            }
          }
        }
        return result;
      }

      yield read();
      await for (final _ in drafts.changes()) {
        yield read();
      }
    });

class PracticeResumeSection extends ConsumerWidget {
  const PracticeResumeSection({super.key});

  Future<void> _discard(
    BuildContext context,
    String kind, {
    String? scope,
    String? sessionId,
  }) async {
    final drafts = PracticeDraftRepository();
    final profile = ProfileScope.currentId;
    final revision = ProfileScope.revision;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃未完成的题组？'),
        content: const Text('已完成的练习记录会保留，本次未完成部分不再继续。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('保留草稿'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃草稿'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      try {
        if (profile != ProfileScope.currentId ||
            revision != ProfileScope.revision) {
          throw StateError('档案已切换，请重新选择要放弃的草稿');
        }
        await drafts.remove(kind, scope: scope, sessionId: sessionId);
      } catch (_) {
        if (context.mounted) {
          AppFeedback.show(context, '草稿未能删除，请重试', kind: AppFeedbackKind.error);
        }
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final drafts = ref.watch(practiceDraftsProvider).valueOrNull ?? [];
    final theme = Theme.of(context);
    final poemProgress = ref.watch(todayPoemModeProgressProvider);
    final selectedPoemId = ref.watch(activePoemPracticeIdProvider);
    final currentPoem = activePoemDailyModeProgress(
      poemProgress,
      selectedPoemId: selectedPoemId,
    );
    final currentPoemId = selectedPoemId ?? currentPoem?.poemId;
    final poems = ref.watch(poemRepositoryProvider);
    Widget? readingCard;
    try {
      final recent = ref.watch(recentTextbookProvider);
      if (recent != null) {
        readingCard = TextbookResumeCard(book: recent.book, page: recent.page);
      }
    } on Object {
      readingCard = AppTile(
        flat: theme.appearance.ink,
        icon: Icons.refresh,
        iconColor: theme.colorScheme.error,
        title: '最近阅读暂时无法读取',
        titleMaxLines: 1,
        subtitle: '点击重试',
        onTap: () => ref.invalidate(recentTextbookProvider),
      );
    }
    final cards = <Widget>[
      for (final progress in poemProgress.where(
        (poem) => poem.poemId != currentPoemId,
      ))
        AppTile(
          flat: theme.appearance.ink,
          icon: progress.allModesComplete
              ? Icons.check_circle_outline
              : Icons.menu_book_outlined,
          iconColor: theme.colorScheme.primary,
          title: progress.allModesComplete
              ? '恢复《${poems.getById(progress.poemId)?.title ?? progress.poemId}》今日进度'
              : '继续《${poems.getById(progress.poemId)?.title ?? progress.poemId}》',
          titleMaxLines: 1,
          subtitle: progress.allModesComplete
              ? '四项已完成 · 点击后首页会切回这首诗'
              : '${progress.completedModeCount}/4 项已完成 · 点击继续${_nextPoemMode(progress)}',
          onTap: () => _resumePoem(context, ref, progress),
        ),
      for (final draft in drafts)
        AppTile(
          flat: theme.appearance.ink,
          icon: draft['kind'] == MathAdventureNode.draftKind
              ? Icons.explore_outlined
              : draft['kind'] == 'math'
              ? Icons.calculate_outlined
              : Icons.auto_awesome_outlined,
          iconColor: theme.colorScheme.primary,
          title: draft['kind'] == MathAdventureNode.draftKind
              ? '继续探险${draft['label'] == null ? '' : ' · ${draft['label']}'}'
              : PracticeDraftRepository.poemKinds.contains(draft['kind'])
              ? '继续${draft['label'] ?? '诗词练习'}'
              : draft['kind'] == 'math'
              ? '继续上次口算'
              : '继续上次应用题',
          titleMaxLines: 1,
          subtitle: draft['invalid'] == true
              ? '草稿无法读取，可放弃后重新练习'
              : PracticeDraftRepository.poemKinds.contains(draft['kind'])
              ? draft['title'] as String
              : '已答 ${(draft['records'] as List<dynamic>).length} / ${(draft['problems'] as List<dynamic>).length} 题',
          onTap: draft['invalid'] == true
              ? null
              : () => context.push(
                  PracticeDraftRepository.poemKinds.contains(draft['kind']) ||
                          draft['kind'] == MathAdventureNode.draftKind
                      ? draft['route'] as String
                      : '${draft['kind'] == 'math' ? AppRoutes.mathPractice : AppRoutes.wordProblemPractice}?resume=1',
                ),
          trailingPrefixGap: theme.appearance.ink
              ? SpacingTokens.xs
              : SpacingTokens.xs / 2,
          trailingPrefix: TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(
                SpacingTokens.minTapTarget,
                SpacingTokens.minTapTarget,
              ),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              textStyle: theme.textTheme.bodySmall?.copyWith(height: 1.2),
            ),
            onPressed: () => _discard(
              context,
              draft['kind'] as String,
              scope: draft['scope'] as String?,
              sessionId: draft['sessionId'] as String?,
            ),
            child: const Text('放弃草稿', maxLines: 1, softWrap: false),
          ),
        ),
      if (readingCard != null) readingCard,
    ];
    if (cards.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const HomeSectionHeading('继续练习'),
        const SizedBox(height: SpacingTokens.sm),
        HomeEntryGroup(children: cards),
        const SizedBox(height: SpacingTokens.lg),
      ],
    );
  }

  String _nextPoemMode(PoemDailyModeProgress progress) {
    if (!progress.progressiveRecitationComplete) return '渐进背诵';
    if (!progress.choiceQuizComplete) return '选择题';
    if (!progress.fullDictationComplete) return '全诗听写';
    if (!progress.readAlongComplete) return '跟读';
    return '练习';
  }

  void _resumePoem(
    BuildContext context,
    WidgetRef ref,
    PoemDailyModeProgress progress,
  ) {
    ref.read(activePoemPracticeIdProvider.notifier).select(progress.poemId);
    final poemId = Uri.encodeComponent(progress.poemId);
    final route = !progress.progressiveRecitationComplete
        ? AppRoutes.poemReciteOf(poemId)
        : !progress.choiceQuizComplete
        ? '${AppRoutes.poemQuizOf(poemId)}?type=choice'
        : !progress.fullDictationComplete
        ? AppRoutes.poemDictationOf(poemId)
        : !progress.readAlongComplete
        ? AppRoutes.poemReadAlongOf(poemId)
        : null;
    if (route != null) {
      context.push(route);
      return;
    }
    final title = ref
        .read(poemRepositoryProvider)
        .getById(progress.poemId)
        ?.title;
    AppFeedback.show(
      context,
      title == null ? '已恢复这首诗的今日进度' : '已恢复《$title》的今日进度',
      kind: AppFeedbackKind.success,
    );
  }
}
