import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/data/providers/daily_practice_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';

/// Asks before replacing the poem with saved progress for today's practice.
///
/// The prior poem's saved activities are retained when a replacement is
/// confirmed. The active poem selection is stored for the current profile and
/// day so the home page continues to show the explicitly selected poem.
Future<bool> confirmPoemPracticeSwitch({
  required BuildContext context,
  required WidgetRef ref,
  required String poemId,
}) async {
  final targetId = PoemIdentity.canonical(poemId);
  final currentProgress = ref.read(activePoemDailyProgressProvider);

  if (currentProgress != null && currentProgress.poemId != targetId) {
    final poemRepository = ref.read(poemRepositoryProvider);
    final currentTitle =
        poemRepository.getById(currentProgress.poemId)?.title ??
        currentProgress.poemId;
    final targetTitle = poemRepository.getById(targetId)?.title ?? targetId;
    final shouldReplace = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('已有诗词练习进度'),
        content: Text(
          '《$currentTitle》已有练习进度。切换到《$targetTitle》后，首页将显示新诗词的进度，原有练习记录会保留。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('替换'),
          ),
        ],
      ),
    );
    if (shouldReplace != true) return false;
  }

  ref.read(activePoemPracticeIdProvider.notifier).select(targetId);
  return true;
}
