import 'package:poemath/core/utils/calendar_dates.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/daily_practice_spacing.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/math_check_in_eligibility.dart';

/// 首页与历史日期共用的打卡目标进度，不包含路由或界面状态。
class DailyGoalProgress {
  const DailyGoalProgress({
    required this.type,
    required this.count,
    required this.goal,
    this.additionalRequirementMet = true,
  });

  final DailyGoalActivity type;
  final int count;
  final int goal;
  final bool additionalRequirementMet;

  bool get isComplete => count >= goal && additionalRequirementMet;
  String get unit => switch (type) {
    DailyGoalActivity.poem => '首',
    DailyGoalActivity.math => '组',
    _ => '次',
  };
  String get title => '${type.label} $count/$goal $unit';
}

class DailyLearningActivityCounts {
  const DailyLearningActivityCounts({
    this.textbookRecognition = 0,
    this.textbookWriting = 0,
    this.pictureStoryExpression = 0,
    this.english = 0,
  });

  final int textbookRecognition;
  final int textbookWriting;
  final int pictureStoryExpression;
  final int english;
}

DailyPracticeSpacing poemPracticeSpacing({
  required Iterable<LearningActivity> activities,
  required Iterable<PoemProgress> progress,
  required DateTime day,
}) => evaluateDailyPracticeSpacing([
  for (final activity in activities)
    if (activity.poemId != null &&
        const {
          LearningActivityType.poemRecitation,
          LearningActivityType.poemQuiz,
          LearningActivityType.poemDictation,
          LearningActivityType.readAlong,
        }.contains(activity.typeOrNull))
      (
        contentId: PoemIdentity.canonical(activity.poemId!),
        completedAt: activity.completedAt,
      ),
  // 旧数据只使用确实已知的首末日期，不能从累计次数补造历史。
  for (final poem in progress) ...[
    if (poem.firstStudiedAt case final first?)
      (contentId: PoemIdentity.canonical(poem.poemId), completedAt: first),
    if (poem.lastStudiedAt case final last?)
      (contentId: PoemIdentity.canonical(poem.poemId), completedAt: last),
  ],
], day: day);

DailyPracticeSpacing pictureStoryPracticeSpacing({
  required Iterable<LearningActivity> activities,
  required Iterable<PictureStoryPracticeRecord> records,
  required DateTime day,
}) {
  final promptIds = {
    for (final record in records)
      if (record.status == 'completed' && record.completedAt != null)
        'picture-story:${record.id}': record.promptId,
  };
  return evaluateDailyPracticeSpacing([
    for (final activity in activities)
      if (activity.typeOrNull == LearningActivityType.pictureStoryExpression)
        if (promptIds[activity.id] case final promptId?)
          (contentId: promptId, completedAt: activity.completedAt),
  ], day: day);
}

({int groups, bool accuracyMet}) mathPracticeProgress({
  required Iterable<MathSession> sessions,
  required Iterable<ChallengeRecord> challenges,
  required DateTime day,
  required int minimumAccuracyPercent,
}) {
  final bounds = localDayBounds(day);
  bool includes(DateTime date) =>
      !date.isBefore(bounds.start) && date.isBefore(bounds.end);
  final results = [
    for (final session in sessions)
      if (session.countsAsOralPracticeGroup && includes(session.finishedAt!))
        (correct: session.correctCount, total: session.totalProblems),
    for (final challenge in challenges)
      if (challenge.totalAnswered > 0 && includes(challenge.createdAt))
        (correct: challenge.correctCount, total: challenge.totalAnswered),
  ];
  return (
    groups: results.length,
    accuracyMet: results.any(
      (result) => MathCheckInEligibility.meetsAccuracy(
        correctCount: result.correct,
        totalCount: result.total,
        minimumAccuracyPercent: minimumAccuracyPercent,
      ),
    ),
  );
}

DailyLearningActivityCounts learningActivityCountsForDay({
  required Iterable<LearningActivity> activities,
  required DateTime day,
  required int pictureStoryCount,
}) {
  final bounds = localDayBounds(day);
  var recognition = 0, writing = 0, english = 0;
  for (final activity in activities) {
    if (activity.completedAt.isBefore(bounds.start) ||
        !activity.completedAt.isBefore(bounds.end)) {
      continue;
    }
    switch (activity.typeOrNull) {
      case LearningActivityType.textbookRecognition:
        recognition++;
      case LearningActivityType.textbookWriting:
        writing++;
      case LearningActivityType.englishPractice ||
          LearningActivityType.englishSpeaking:
        english++;
      default:
        break;
    }
  }
  return DailyLearningActivityCounts(
    textbookRecognition: recognition,
    textbookWriting: writing,
    pictureStoryExpression: pictureStoryCount,
    english: english,
  );
}
