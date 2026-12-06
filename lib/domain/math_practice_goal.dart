/// 每日口算目标按完整练习组计数，与每组题数分别保存。
class MathPracticeGoal {
  const MathPracticeGoal._();

  static const settingsKey = 'daily_math_group_goal';
  static const defaultGroups = 1;

  /// 旧版题数目标向上折算，避免迁移后降低原定练习量。
  static int fromLegacyQuestions({
    required int questionGoal,
    required int batchSize,
  }) => (questionGoal + batchSize - 1) ~/ batchSize;
}
