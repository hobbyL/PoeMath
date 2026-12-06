// lib/math_engine/validators/constraint_checker.dart
//
// 约束校验器：检查生成的题目是否满足约束条件。

import '../models/grade_config.dart';
import '../models/math_problem.dart';
import '../models/math_skill.dart';
import '../models/number_value.dart';
import 'expression_evaluator.dart';
import 'integer_inequality.dart';

/// 约束校验器。
class ConstraintChecker {
  const ConstraintChecker._();

  /// 自选次数的整数口算：约束实际运算步骤，不能仅检查最终答案。
  static String? checkIntegerSteps(
    EvaluationTrace? trace,
    GradeConfig config, {
    bool tableDivisionOnly = true,
  }) {
    if (trace == null) return '表达式无法求值';
    for (final step in trace.steps) {
      if (!config.allowedOperators.contains(step.operator)) {
        return '运算符超出学期范围';
      }
      if (!step.value.isInteger) return '中间结果不是整数';
      final a = step.left.asInteger;
      final b = step.right.asInteger;
      final value = step.value.asInteger;
      if ((!config.allowNegative && value < 0) ||
          value.abs() > config.maxResult) {
        return '中间结果超出范围';
      }
      if ((step.operator == Operator.add && !config.allowCarry ||
              step.operator == Operator.subtract && !config.allowBorrow) &&
          MathSkill.hasIntegerRegrouping(a, b, step.operator)) {
        return '中间步骤需要进退位';
      }
      if (step.operator == Operator.multiply &&
          (a.abs() > config.maxMultiplier || b.abs() > config.maxMultiplier)) {
        return '乘法因数超出范围';
      }
      if (step.operator == Operator.divide &&
          (b == 0 ||
              a.abs() > config.maxDividend ||
              (tableDivisionOnly &&
                  config.grade == 2 &&
                  (b.abs() > config.maxMultiplier ||
                      value.abs() > config.maxMultiplier)))) {
        return '除法超出范围';
      }
    }
    return null;
  }

  /// 检查题目是否满足所有约束。返回 null 表示通过，否则返回原因。
  static String? check(MathProblem problem, GradeConfig config) {
    // 1. 结果非负（除非允许负数）
    if (!config.allowNegative && problem.result.isNegative) {
      return '结果为负数';
    }
    final target = problem.compareTarget;
    if (target != null &&
        ((!config.allowNegative && target.isNegative) ||
            target.asDouble.abs() > config.maxResult)) {
      return '比较目标超出学期范围';
    }

    // 2. 结果不超范围
    if (problem.result.asDouble.abs() > config.maxResult) {
      return '结果超出范围 (${config.maxResult})';
    }

    // 3. 除法整除性（非余数模式时）
    if (problem.resultForm != ResultForm.withRemainder) {
      for (var i = 0; i < problem.operators.length; i++) {
        if (problem.operators[i] == Operator.divide) {
          // 用精确 double 判零：分数除数（如 3/4）经 asInteger 会截断为 0，
          // 被误报「除数为零」，导致六上分数除法题全部被拒。
          final divisor = problem.operands[i + 1].asDouble;
          if (divisor == 0) return '除数为零';
        }
      }
    }

    // 4. 余数 < 除数
    if (problem.resultForm == ResultForm.withRemainder &&
        problem.remainder != null) {
      final divisor = problem.operands[1].asInteger;
      if (problem.remainder! >= divisor) {
        return '余数 (${problem.remainder}) ≥ 除数 ($divisor)';
      }
      if (problem.remainder! < 0) {
        return '余数为负';
      }
    }

    // 5. 操作数范围
    for (final op in problem.operands) {
      if (op.asDouble < config.minOperand || op.asDouble > config.maxOperand) {
        return '操作数超出范围 [${config.minOperand}, ${config.maxOperand}]';
      }
    }

    // 6. 模式白名单：生成器产出的模式必须在本学期允许列表内
    if (!config.allowedModes.contains(problem.mode)) {
      return '题目模式未被允许 (${problem.mode.name})';
    }

    if (problem.mode.isOralPractice) return _checkOralPractice(problem, config);
    if (problem.rightOperands.isNotEmpty || problem.rightOperators.isNotEmpty) {
      return '当前题型不支持右侧算式';
    }

    // 7. 所有模式共享表达式语义，转换后也不能绕过核验。
    if (problem.resultForm != ResultForm.withRemainder) {
      final evaluated = ExpressionEvaluator.evaluate(
        problem.operands,
        problem.operators,
        bracketRange: problem.bracketRange,
      );
      final expected = problem.mode == ProblemMode.findMissing
          ? problem.expressionResult
          : problem.result;
      if (evaluated == null ||
          expected == null ||
          evaluated != expected.asFraction) {
        return problem.bracketRange != null ? '括号题答案与显示语义不一致' : '题目答案与显示语义不一致';
      }
      if (!config.allowFraction &&
          !config.allowDecimal &&
          problem.operands.every((o) => o.isInteger) &&
          !evaluated.isInteger) {
        return problem.bracketRange != null ? '括号题答案与显示语义不一致' : '题目答案与显示语义不一致';
      }
      if (problem.mode == ProblemMode.findMissing) {
        final index = problem.missingIndex;
        if (index == null ||
            index < 0 ||
            index >= problem.operands.length ||
            problem.operands[index] != problem.result) {
          return '未知项答案不一致';
        }
        // 单个未知数只出现一次时，四则表达式是一次分式函数。
        // 非常数函数在有效定义域内一一对应；另一个有效值仍得到同值即为退化常数题。
        for (final replacement in [1, 2, 3]) {
          final value = NumberValue.fromInt(replacement);
          if (value == problem.result) continue;
          final operands = List<NumberValue>.of(problem.operands)
            ..[index] = value;
          final alternative = ExpressionEvaluator.evaluate(
            operands,
            problem.operators,
            bracketRange: problem.bracketRange,
          );
          if (alternative == evaluated) return '未知项不唯一';
        }
      }
      if (problem.mode == ProblemMode.compare) {
        if (target == null) return '缺少比较目标';
        final relation = problem.result > target
            ? CompareRelation.greaterThan
            : problem.result < target
            ? CompareRelation.lessThan
            : CompareRelation.equal;
        if (problem.compareRelation != relation) return '比较关系与表达式不一致';
      }
    }

    return null;
  }

  static String? _checkOralPractice(MathProblem p, GradeConfig config) {
    if (p.displayText != null ||
        p.remainder != null ||
        p.resultForm != ResultForm.integer ||
        !p.result.isInteger ||
        p.result.isNegative ||
        p.operands.length < 2 ||
        p.operands.length > 4 ||
        p.operators.length != p.operands.length - 1 ||
        p.operands.any((n) => !n.isInteger || n.isNegative) ||
        p.operators.any((op) => !config.allowedOperators.contains(op))) {
      return '口算题结构或数值无效';
    }
    if (p.mode != ProblemMode.tableCompare &&
        (p.rightOperands.isNotEmpty || p.rightOperators.isNotEmpty)) {
      return '当前题型不支持右侧算式';
    }
    final trace = ExpressionEvaluator.evaluateWithSteps(
      p.operands,
      p.operators,
      bracketRange: p.bracketRange,
    );
    if (trace == null) return '表达式无法求值';
    if (p.mode.isExtremum) {
      if (!trace.value.isInteger || trace.value.numerator <= 0) {
        return '除法的商必须为正整数';
      }
      final index = p.missingIndex;
      final target = p.compareTarget;
      final relation = p.compareRelation;
      if (p.operators.length != 1 ||
          index == null ||
          index < 0 ||
          index > 1 ||
          p.bracketRange != null ||
          p.expressionResult != null ||
          p.operands.any((n) => n.asInteger <= 0) ||
          p.operands[index] != p.result ||
          target == null ||
          !target.isInteger ||
          target.asInteger <= 0 ||
          relation == null) {
        return '极值填空结构无效';
      }
      final answer = IntegerInequality.extremum(
        operator: p.operators.single,
        missingIndex: index,
        known: p.operands[1 - index].asInteger,
        target: target.asInteger,
        relation: relation,
        maximum: p.mode == ProblemMode.maxMissing,
      );
      if (answer == null || answer != p.result.asInteger) {
        return '不是满足不等式的正整数极值';
      }
      return null;
    }
    final stepError = checkIntegerSteps(
      trace,
      config,
      tableDivisionOnly: !p.mode.isMixedArithmetic,
    );
    if (stepError != null) return stepError;
    if (trace.steps.any((s) => s.value.numerator < 0)) return '中间结果为负数';
    if (trace.steps.any(
      (s) => s.operator == Operator.divide && s.value.numerator <= 0,
    )) {
      return '除法的商必须为正整数';
    }
    if (p.mode.isMixedArithmetic) {
      final low = p.operators.any(
        (op) => op == Operator.add || op == Operator.subtract,
      );
      final high = p.operators.any(
        (op) => op == Operator.multiply || op == Operator.divide,
      );
      if (!low ||
          !high ||
          p.operationCount < 2 ||
          p.operationCount > 3 ||
          p.missingIndex != null ||
          p.compareTarget != null ||
          p.compareRelation != null ||
          p.expressionResult != null ||
          trace.value != p.result.asFraction) {
        return '混合运算结构或答案无效';
      }
      final br = p.bracketRange;
      if (p.mode == ProblemMode.mixedArithmetic) {
        return br == null ? null : '无括号题包含括号';
      }
      if (br == null ||
          !p.operators
              .sublist(br.$1, br.$2 - 1)
              .any((op) => op == Operator.add || op == Operator.subtract) ||
          ![
            ...p.operators.sublist(0, br.$1),
            ...p.operators.sublist(br.$2 - 1),
          ].any((op) => op == Operator.multiply || op == Operator.divide)) {
        return '括号未体现先加减后乘除';
      }
      return null;
    }
    if (!_isTableFact(p.operands, p.operators) || p.bracketRange != null) {
      return '不是表内乘除算式';
    }
    if (p.mode == ProblemMode.tableFill) {
      if (p.compareTarget != null || p.compareRelation != null) {
        return '填空题含比较结构';
      }
      final index = p.missingIndex;
      if (index == null) {
        return p.expressionResult == null && trace.value == p.result.asFraction
            ? null
            : '结果填空答案不一致';
      }
      if (index < 0 ||
          index > 1 ||
          p.operands[index] != p.result ||
          p.expressionResult?.asFraction != trace.value) {
        return '操作数填空答案不一致';
      }
      return null;
    }
    if (p.missingIndex != null ||
        p.expressionResult != null ||
        !_isTableFact(p.rightOperands, p.rightOperators) ||
        p.rightOperands.any(
          (n) =>
              n.asDouble < config.minOperand || n.asDouble > config.maxOperand,
        ) ||
        p.rightOperators.any((op) => !config.allowedOperators.contains(op))) {
      return '右侧表内算式无效';
    }
    final right = ExpressionEvaluator.evaluateWithSteps(
      p.rightOperands,
      p.rightOperators,
    );
    final rightError = checkIntegerSteps(right, config);
    if (rightError != null) return rightError;
    if (p.result.asFraction != trace.value ||
        p.compareTarget?.asFraction != right!.value) {
      return '比较值与两侧算式不一致';
    }
    final relation = p.result > p.compareTarget!
        ? CompareRelation.greaterThan
        : p.result < p.compareTarget!
        ? CompareRelation.lessThan
        : CompareRelation.equal;
    return p.compareRelation == relation ? null : '比较关系与两侧算式不一致';
  }

  static bool _isTableFact(List<NumberValue> values, List<Operator> ops) {
    if (values.length != 2 ||
        ops.length != 1 ||
        values.any((n) => !n.isInteger || n.asInteger <= 0)) {
      return false;
    }
    final a = values[0].asInteger;
    final b = values[1].asInteger;
    return switch (ops.single) {
      Operator.multiply => a <= 9 && b <= 9,
      Operator.divide => b <= 9 && a % b == 0 && a ~/ b <= 9,
      _ => false,
    };
  }
}

/// 难度评估器。
class DifficultyScorer {
  const DifficultyScorer._();

  /// 同一知识点内挑题用的细分分数；不改变历史题目保存的 1–5 评分。
  /// 数位、进退位和推理模式增加计算量，0/1 捷径降低计算量。
  static int selectionScore(MathProblem problem) {
    var score = 0;
    for (final value in problem.operands) {
      score += value.asInteger.abs().toString().length * 2;
      if (!value.isInteger) {
        score += 3 + value.asFraction.denominator.toString().length;
      }
      if (value.asDouble == 0) score -= 12;
    }
    if (MathSkill.hasRegrouping(problem)) score += 8;
    final denominators = problem.operands
        .where((value) => !value.isInteger)
        .map((value) => value.asFraction.denominator)
        .toSet();
    if (denominators.length > 1) score += 4;
    score += (problem.operators.length - 1) * 5;
    if (problem.bracketRange != null) score += 3;
    if (problem.mode == ProblemMode.findMissing ||
        problem.mode == ProblemMode.compare) {
      score += 2;
    }
    if (problem.operators.length == 1) {
      final a = problem.operands[0];
      final b = problem.operands[1];
      final op = problem.operators.single;
      final value = problem.expressionResult ?? problem.result;
      if ((op == Operator.multiply &&
              (a.asDouble.abs() == 1 || b.asDouble.abs() == 1)) ||
          (op == Operator.divide &&
              (b.asDouble.abs() == 1 || value.asDouble.abs() == 1)) ||
          (op == Operator.subtract && a == b)) {
        score -= 16;
      }
      if (op == Operator.multiply &&
          a.asDouble.abs() >= 6 &&
          b.asDouble.abs() >= 6) {
        score += 4;
      }
      if (op == Operator.divide &&
          b.asDouble.abs() >= 6 &&
          value.asDouble.abs() >= 6) {
        score += 4;
      }
    }
    return score;
  }

  /// 评估题目难度（1-5）。
  static int score(MathProblem problem) {
    var s = 1;

    // 操作数位数
    for (final op in problem.operands) {
      final digits = op.asInteger.abs().toString().length;
      if (digits >= 4) {
        s += 2;
      } else if (digits >= 2) {
        s++;
      }
    }

    // 运算类型
    if (problem.operators.contains(Operator.multiply) ||
        problem.operators.contains(Operator.divide)) {
      s++;
    }

    // 运算步数
    if (problem.operators.length > 1) s++;
    if (problem.operators.length > 2) s++;

    // 分数/小数
    if (problem.resultForm == ResultForm.fraction) s++;
    if (problem.resultForm == ResultForm.decimal) s++;

    // 括号
    if (problem.mode == ProblemMode.withBrackets) s++;

    // findMissing
    if (problem.mode == ProblemMode.findMissing) s++;

    return s.clamp(1, 5);
  }
}
