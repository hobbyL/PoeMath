import 'models/operation_counts.dart';
import 'models/problem_skeleton.dart';

/// Shared operation-count rules for word-problem generation entry points.
class WordProblemOperationPolicy {
  const WordProblemOperationPolicy._();

  static const mixedOperationCounts = {2, 3};

  /// Automatic application-question batches cover each count supported by
  /// the selected topic, instead of inheriting the legacy one-step-only path.
  static OperationCounts automaticCountsForTopic(WordProblemTopic topic) =>
      OperationCounts(
        topic == WordProblemTopic.mixed
            ? mixedOperationCounts
            : const {1, 2, 3},
      );

  static String? incompatibilityMessage({
    required Iterable<WordProblemTopic> topics,
    required OperationCounts? operationCounts,
  }) {
    if (operationCounts == null ||
        !topics.contains(WordProblemTopic.mixed) ||
        operationCounts.values.any(mixedOperationCounts.contains)) {
      return null;
    }
    return '混合运算题至少需要 2 步。当前只选择了 1 步，请在口算设置中增加 2 步或 3 步后再生成。';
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
    WordProblemTopic topic,
  ) {
    final selectedCounts = operationCounts ?? automaticCountsForTopic(topic);
    final supported = topic == WordProblemTopic.mixed
        ? mixedOperationCounts
        : const {1, 2, 3};
    return List.unmodifiable(selectedCounts.values.where(supported.contains));
  }
}
