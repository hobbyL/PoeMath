import 'models/operation_counts.dart';
import 'models/difficulty_level.dart';
import 'models/problem_skeleton.dart';

/// Shared operation-count rules for word-problem generation entry points.
class WordProblemOperationPolicy {
  const WordProblemOperationPolicy._();

  static const mixedOperationCounts = {2, 3, 4};
  static const regularOperationCounts = {1, 2, 3};

  /// Automatic application-question batches cover each count supported by
  /// the selected topic. Hard difficulty raises the minimum count so the
  /// difficulty setting changes the reasoning structure, not only the values
  /// and relation direction.
  static OperationCounts automaticCountsForTopic(
    WordProblemTopic topic, {
    DifficultyLevel difficulty = DifficultyLevel.medium,
  }) => OperationCounts(switch ((topic, difficulty)) {
    (WordProblemTopic.mixed, DifficultyLevel.hard) => const {3, 4},
    (WordProblemTopic.mixed, _) => mixedOperationCounts,
    (_, DifficultyLevel.hard) => const {2, 3},
    (_, _) => regularOperationCounts,
  });

  static String? incompatibilityMessage({
    required Iterable<WordProblemTopic> topics,
    required OperationCounts? operationCounts,
  }) {
    if (operationCounts == null) return null;
    final supportsRegularTopic = operationCounts.values.any(
      regularOperationCounts.contains,
    );
    if (topics.any((topic) => topic != WordProblemTopic.mixed) &&
        !supportsRegularTopic) {
      return '当前只有四步设置时，应用题仅支持混合运算买赠题。请改选混合运算，或增加 1 至 3 步。';
    }
    if (!topics.contains(WordProblemTopic.mixed) ||
        operationCounts.values.any(mixedOperationCounts.contains)) {
      return null;
    }
    return '混合运算题至少需要 2 步。当前只选择了 1 步，请在口算设置中增加 2、3 或 4 步后再生成。';
  }

  static String? adjustmentNotice({
    required Iterable<WordProblemTopic> topics,
    required OperationCounts? operationCounts,
  }) {
    if (operationCounts == null ||
        !topics.contains(WordProblemTopic.mixed) ||
        !operationCounts.values.contains(1) ||
        !operationCounts.values.any(mixedOperationCounts.contains)) {
      return null;
    }
    final supported = operationCounts.values
        .where(mixedOperationCounts.contains)
        .join('、');
    return '混合运算题至少需要 2 步，本次忽略不适用的 1 步选项，混合题按可选的 $supported 步数分配。';
  }

  static List<int> countsForTopic(
    OperationCounts? operationCounts,
    WordProblemTopic topic, {
    DifficultyLevel difficulty = DifficultyLevel.medium,
  }) {
    final selectedCounts =
        operationCounts ??
        automaticCountsForTopic(topic, difficulty: difficulty);
    final supported = topic == WordProblemTopic.mixed
        ? mixedOperationCounts
        : const {1, 2, 3};
    return List.unmodifiable(selectedCounts.values.where(supported.contains));
  }
}
