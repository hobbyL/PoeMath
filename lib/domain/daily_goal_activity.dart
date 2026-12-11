/// 可纳入每日目标的活动类型。
enum DailyGoalActivity {
  poem('诗词'),
  math('口算'),
  wordProblem('应用题'),
  pictureStoryExpression('看图表达');

  const DailyGoalActivity(this.label);

  final String label;

  static const defaults = {poem, math};
  static const _legacyNames = {
    'textbookRecognition',
    'textbookWriting',
    'english',
  };

  static Set<DailyGoalActivity> decode(String value) {
    final names = value.split(',');
    final activities = <DailyGoalActivity>{};
    for (final name in names) {
      if (_legacyNames.contains(name)) continue;
      final activity = DailyGoalActivity.values
          .where((candidate) => candidate.name == name)
          .firstOrNull;
      if (activity == null || !activities.add(activity)) {
        throw const FormatException('每日目标类型无效');
      }
    }
    if (activities.isEmpty) {
      if (names.isNotEmpty && names.every(_legacyNames.contains)) {
        return defaults;
      }
      throw const FormatException('每日目标类型不能为空');
    }
    return Set.unmodifiable(activities);
  }

  static String encode(Iterable<DailyGoalActivity> activities) {
    final selected = activities.toSet();
    if (selected.isEmpty) throw ArgumentError('每日目标类型不能为空');
    return [
      for (final activity in values)
        if (selected.contains(activity)) activity.name,
    ].join(',');
  }
}
