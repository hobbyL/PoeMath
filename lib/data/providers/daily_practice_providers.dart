import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/domain/daily_goal_progress.dart';
import 'package:poemath/domain/daily_practice_spacing.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/data/providers/repository_providers.dart';

/// 今日日期 key（yyyy-MM-dd）。每 30 秒比对，驱动目标及练习列表跨天更新。
class DayKeyNotifier extends Notifier<String> {
  @override
  String build() {
    final timer = Timer.periodic(const Duration(seconds: 30), (_) => refresh());
    ref.onDispose(timer.cancel);
    return _todayKey();
  }

  /// 提交打卡前同步日期，不能等待下一次轮询再判断当天目标。
  String refresh({DateTime? now}) {
    final today = _todayKey(now);
    if (state != today) state = today;
    return today;
  }
}

final dayKeyProvider = NotifierProvider<DayKeyNotifier, String>(
  DayKeyNotifier.new,
);

String _todayKey([DateTime? at]) {
  final now = (at ?? DateTime.now()).toLocal();
  return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
}

final _profileChangesProvider = StreamProvider((ref) => ProfileScope.changes);
final _learningActivityChangesProvider = StreamProvider(
  (ref) => HiveBoxes.learningActivities.watch(),
);
final _expressionCompletionChangesProvider = StreamProvider(
  (ref) => HiveBoxes.pictureStoryPractice.watch(),
);

/// 当前孩子的完整已知完成历史，包含看图活动漏写时的只读恢复。
final learningActivityHistoryProvider = Provider<List<LearningActivity>>((ref) {
  ref.watch(_profileChangesProvider);
  ref.watch(_learningActivityChangesProvider);
  ref.watch(_expressionCompletionChangesProvider);
  return ref.watch(learningActivityRepositoryProvider).getAll();
});

final poemDailyPracticeSummaryProvider = Provider<PoemDailyPracticeSummary>((
  ref,
) {
  final today = DateTime.parse(ref.watch(dayKeyProvider));
  final activities = ref.watch(learningActivityHistoryProvider);
  return poemDailyPracticeSummary(activities: activities, day: today);
});

final activePoemPracticeIdProvider =
    NotifierProvider<ActivePoemPracticeIdNotifier, String?>(
      ActivePoemPracticeIdNotifier.new,
    );

class ActivePoemPracticeIdNotifier extends Notifier<String?> {
  String get _settingsKey => ProfileScope.key('active_poem_practice');

  @override
  String? build() {
    ref.watch(_profileChangesProvider);
    final dayKey = ref.watch(dayKeyProvider);
    final value = HiveBoxes.settings.get(_settingsKey);
    if (value is! Map) return null;
    if (value['dayKey'] != dayKey) return null;
    final poemId = value['poemId'];
    return poemId is String && poemId.isNotEmpty
        ? PoemIdentity.canonical(poemId)
        : null;
  }

  void select(String poemId) {
    final dayKey = ref.read(dayKeyProvider);
    final canonicalId = PoemIdentity.canonical(poemId);
    state = canonicalId;
    unawaited(_persistSelection(dayKey, canonicalId));
  }

  Future<void> _persistSelection(String dayKey, String poemId) async {
    try {
      await HiveBoxes.settings.put(_settingsKey, {
        'dayKey': dayKey,
        'poemId': poemId,
      });
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '保存当前诗词练习失败',
        tag: 'PoemPractice',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }
}

final activePoemDailyProgressProvider = Provider<PoemDailyModeProgress?>((ref) {
  return activePoemDailyModeProgress(
    ref.watch(poemDailyPracticeSummaryProvider).today,
    selectedPoemId: ref.watch(activePoemPracticeIdProvider),
  );
});

final poemDailyPracticeSpacingProvider = Provider<DailyPracticeSpacing>(
  (ref) => ref.watch(poemDailyPracticeSummaryProvider).spacing,
);

final pictureStoryDailyPracticeSpacingProvider = Provider<DailyPracticeSpacing>(
  (ref) {
    final today = DateTime.parse(ref.watch(dayKeyProvider));
    final activities = ref.watch(learningActivityHistoryProvider);
    return pictureStoryPracticeSpacing(
      activities: activities,
      records: HiveBoxes.pictureStoryPractice.values.where(
        (record) => record.profileId == ProfileScope.currentId,
      ),
      day: today,
    );
  },
);
