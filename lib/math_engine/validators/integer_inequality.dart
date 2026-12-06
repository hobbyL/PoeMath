import '../models/math_problem.dart';

/// 单次乘除不等式的正整数解界。空格与除法的商都必须为正整数。
/// null 表示无解或最大值无界；不能截断搜索范围冒充最大值。
class IntegerInequality {
  const IntegerInequality._();

  static int? extremum({
    required Operator operator,
    required int missingIndex,
    required int known,
    required int target,
    required CompareRelation relation,
    required bool maximum,
  }) {
    if (known <= 0 ||
        target <= 0 ||
        (missingIndex != 0 && missingIndex != 1) ||
        relation == CompareRelation.equal) {
      return null;
    }
    final less = relation == CompareRelation.lessThan;
    int? answer;
    switch (operator) {
      case Operator.multiply:
        answer = maximum
            ? (less ? (target - 1) ~/ known : null)
            : (less ? (known < target ? 1 : null) : target ~/ known + 1);
      case Operator.divide:
        if (missingIndex == 0) {
          answer = maximum
              ? (less ? (target - 1) * known : null)
              : (less ? (target > 1 ? known : null) : (target + 1) * known);
        } else {
          final candidates = divisors(known)
              .where((n) => less ? known ~/ n < target : known ~/ n > target)
              .toList();
          if (candidates.isEmpty) return null;
          answer = maximum ? candidates.last : candidates.first;
        }
      case Operator.add:
      case Operator.subtract:
        return null;
    }
    return answer != null && answer > 0 ? answer : null;
  }

  /// 正因数即未知除数的完整定义域，不能只搜索 1～9。
  static List<int> divisors(int number) {
    final values = <int>[];
    for (var n = 1; n <= number ~/ n; n++) {
      if (number % n != 0) continue;
      values.add(n);
      if (n != number ~/ n) values.add(number ~/ n);
    }
    return values..sort();
  }

  /// 在满足整除的定义域内找相邻值，供极值讲解核验边界。
  static int? adjacent({
    required Operator operator,
    required int missingIndex,
    required int known,
    required int answer,
    required bool larger,
  }) {
    if (operator == Operator.divide && missingIndex == 1) {
      final next = divisors(known)
          .where((n) => larger ? n > answer : n < answer)
          .toList();
      return next.isEmpty
          ? null
          : larger
          ? next.first
          : next.last;
    }
    final next =
        answer + (larger ? 1 : -1) * (operator == Operator.divide ? known : 1);
    return next > 0 ? next : null;
  }
}
