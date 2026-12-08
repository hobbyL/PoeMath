import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/domain/daily_goal_progress.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/daily_practice_spacing.dart';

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
final _poemProgressChangesProvider = StreamProvider(
  (ref) => HiveBoxes.poemProgress.watch(),
);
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

final poemDailyPracticeSpacingProvider = Provider<DailyPracticeSpacing>((ref) {
  final today = DateTime.parse(ref.watch(dayKeyProvider));
  ref.watch(_poemProgressChangesProvider);
  final activities = ref.watch(learningActivityHistoryProvider);
  final progress = ref.watch(poemProgressRepositoryProvider).getAll();
  return poemPracticeSpacing(
    activities: activities,
    progress: progress,
    day: today,
  );
});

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
