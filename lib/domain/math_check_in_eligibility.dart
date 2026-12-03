/// 口算每日目标的单次练习正确率门槛。
class MathCheckInEligibility {
  const MathCheckInEligibility._();

  static const int defaultMinimumAccuracyPercent = 95;
  static const int minimumConfigurableAccuracyPercent = 0;
  static const int maximumConfigurableAccuracyPercent = 100;

  /// 使用整数比较，避免显示百分比的四舍五入影响资格判定。
  static bool meetsAccuracy({
    required int correctCount,
    required int totalCount,
    int minimumAccuracyPercent = defaultMinimumAccuracyPercent,
  }) {
    if (totalCount <= 0 ||
        correctCount < 0 ||
        correctCount > totalCount ||
        minimumAccuracyPercent < minimumConfigurableAccuracyPercent ||
        minimumAccuracyPercent > maximumConfigurableAccuracyPercent) {
      return false;
    }
    return correctCount * 100 >= totalCount * minimumAccuracyPercent;
  }
}
