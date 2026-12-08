import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/repositories/challenge_record_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/poem_progress_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/daily_goal_progress.dart';

/// 只读核对历史日期。目标取当前设置，学习证据取目标日真实完成记录。
class DailyGoalRepository {
  DailyGoalRepository({
    required this.settings,
    required this.activities,
    required this.poems,
    required this.sessions,
    required this.challenges,
  });

  final SettingsRepository settings;
  final LearningActivityRepository activities;
  final PoemProgressRepository poems;
  final MathSessionRepository sessions;
  final ChallengeRecordRepository challenges;

  DailyGoalHistory readHistory() => DailyGoalHistory(
    activities: activities.getAll(),
    poems: poems.getAll(),
    sessions: sessions.getAll(),
    challenges: challenges.getAll(),
    pictures: HiveBoxes.pictureStoryPractice.values
        .where((record) => record.profileId == ProfileScope.currentId)
        .toList(),
  );

  List<DailyGoalProgress> forDay(DateTime day, {DailyGoalHistory? history}) {
    final evidence = history ?? readHistory();
    final math = mathPracticeProgress(
      sessions: evidence.sessions,
      challenges: evidence.challenges,
      day: day,
      minimumAccuracyPercent: settings.mathCheckInAccuracyPercent,
    );
    final poemCount = poemPracticeSpacing(
      activities: evidence.activities,
      progress: evidence.poems,
      day: day,
    ).countedToday;
    final other = learningActivityCountsForDay(
      activities: evidence.activities,
      day: day,
      pictureStoryCount: pictureStoryPracticeSpacing(
        activities: evidence.activities,
        records: evidence.pictures,
        day: day,
      ).countedToday,
    );
    final selected = settings.dailyGoalTypes;
    return [
      for (final type in DailyGoalActivity.values)
        if (selected.contains(type))
          DailyGoalProgress(
            type: type,
            count: switch (type) {
              DailyGoalActivity.poem => poemCount,
              DailyGoalActivity.math => math.groups,
              DailyGoalActivity.textbookRecognition =>
                other.textbookRecognition,
              DailyGoalActivity.textbookWriting => other.textbookWriting,
              DailyGoalActivity.pictureStoryExpression =>
                other.pictureStoryExpression,
              DailyGoalActivity.english => other.english,
            },
            goal: switch (type) {
              DailyGoalActivity.poem => settings.dailyPoemGoal,
              DailyGoalActivity.math => settings.dailyMathGroupGoal,
              _ => 1,
            },
            additionalRequirementMet:
                type != DailyGoalActivity.math || math.accuracyMet,
          ),
    ];
  }

  bool canCheckIn(DateTime day) {
    final goals = forDay(day);
    return goals.isNotEmpty && goals.every((goal) => goal.isComplete);
  }
}

/// 一次读取供整月复用，浏览日历不会改变首页日键，也不会写入任何数据。
class DailyGoalHistory {
  const DailyGoalHistory({
    required this.activities,
    required this.poems,
    required this.sessions,
    required this.challenges,
    required this.pictures,
  });

  final List<LearningActivity> activities;
  final List<PoemProgress> poems;
  final List<MathSession> sessions;
  final List<ChallengeRecord> challenges;
  final List<PictureStoryPracticeRecord> pictures;
}
