// lib/math_engine/step_solver/step_solver.dart
//
// 分步解答生成器：为每道题生成面向小学生的自然语言解题步骤。

import '../calculation_work_builder.dart';
import '../models/answer_judgement.dart';
import '../models/calculation_work.dart';
import '../models/math_problem.dart';
import '../models/number_value.dart';
import '../validators/expression_evaluator.dart';
import '../validators/integer_inequality.dart';

/// 分步解答生成器。
class StepSolver {
  const StepSolver._();

  /// 为给定题目生成分步解答。
  static List<SolutionStep> solve(MathProblem problem) {
    if (problem.mode.isExtremum) return _solveExtremum(problem);
    if (problem.mode == ProblemMode.tableCompare) {
      return _solveTableCompare(problem);
    }
    if (problem.mode == ProblemMode.tableFill) {
      return [
        ..._solveSingleOp(problem),
        SolutionStep(
          description: '把 ${problem.answerText} 填入空格，代回算式验算。',
          expression: problem.problemText.replaceFirst('?', problem.answerText),
          resultHint: problem.answerText,
        ),
      ];
    }
    if (problem.operators.length == 1) {
      return _solveSingleOp(problem);
    }
    return _solveMultiOp(problem);
  }

  static List<SolutionStep> _solveTableCompare(MathProblem p) {
    final left =
        '${p.operands[0]} ${p.operators.single.symbol} ${p.operands[1]}';
    final right =
        '${p.rightOperands[0]} ${p.rightOperators.single.symbol} ${p.rightOperands[1]}';
    return [
      SolutionStep(
        description: '先算左边',
        expression: '$left = ${p.result}',
        calculationWork: CalculationWorkBuilder.build(
          left: p.operands[0],
          operator: p.operators.single,
          right: p.operands[1],
          result: p.result.asFraction,
          resultForm: p.resultForm,
        ),
      ),
      SolutionStep(
        description: '再算右边',
        expression: '$right = ${p.compareTarget}',
        calculationWork: CalculationWorkBuilder.build(
          left: p.rightOperands[0],
          operator: p.rightOperators.single,
          right: p.rightOperands[1],
          result: p.compareTarget!.asFraction,
          resultForm: p.resultForm,
        ),
      ),
      SolutionStep(
        description: '比较两边的结果',
        expression: '${p.result} ${p.answerText} ${p.compareTarget}',
        resultHint: p.answerText,
      ),
    ];
  }

  static List<SolutionStep> _solveExtremum(MathProblem p) {
    final index = p.missingIndex!;
    final known = p.operands[1 - index].asFraction;
    final target = p.compareTarget!.asFraction;
    final decreasing = p.operators.single == Operator.divide && index == 1;
    final threshold = p.operators.single == Operator.multiply
        ? target / known
        : decreasing
        ? known / target
        : target * known;
    final less = (p.compareRelation == CompareRelation.lessThan) != decreasing;
    final sign = less ? '<' : '>';
    final maximum = p.mode == ProblemMode.maxMissing;
    final neighbor = IntegerInequality.adjacent(
      operator: p.operators.single,
      missingIndex: index,
      known: known.asInteger,
      answer: p.result.asInteger,
      larger: maximum,
    );
    String format(Fraction f) =>
        f.isInteger ? '${f.asInteger}' : f.toImproperString();
    String expression(int n) {
      final values = List<NumberValue>.of(p.operands)
        ..[index] = NumberValue.fromInt(n);
      final value = ExpressionEvaluator.evaluate(values, p.operators)!;
      return '${values[0]} ${p.operators.single.symbol} ${values[1]} = ${format(value)}';
    }

    CalculationWork calculationFor(int n) {
      final values = List<NumberValue>.of(p.operands)
        ..[index] = NumberValue.fromInt(n);
      final result = ExpressionEvaluator.evaluate(values, p.operators)!;
      return CalculationWorkBuilder.build(
        left: values[0],
        operator: p.operators.single,
        right: values[1],
        result: result,
        resultForm: p.resultForm,
      );
    }

    final thresholdLeft = p.operators.single == Operator.multiply
        ? p.compareTarget!
        : decreasing
        ? p.operands[0]
        : p.compareTarget!;
    final thresholdOperator = p.operators.single == Operator.multiply
        ? Operator.divide
        : decreasing
        ? Operator.divide
        : Operator.multiply;
    final thresholdRight = p.operators.single == Operator.multiply
        ? p.operands[1]
        : decreasing
        ? p.compareTarget!
        : p.operands[0];

    return [
      const SolutionStep(
        description: '空格填正整数；除法必须整除，商也必须是正整数。',
        expression: '空格与商都取正整数',
      ),
      SolutionStep(
        description: decreasing
            ? '未知数作除数，用乘除法的关系确定范围，比较方向反转。'
            : '用乘除法的关系确定空格的取值范围。',
        expression: '空格 $sign ${format(threshold)}',
        calculationWork: CalculationWorkBuilder.build(
          left: thresholdLeft,
          operator: thresholdOperator,
          right: thresholdRight,
          result: threshold,
          resultForm: p.resultForm,
        ),
      ),
      SolutionStep(
        description: '代入 ${p.answerText}，满足原不等式。',
        expression: expression(p.result.asInteger),
        calculationWork: calculationFor(p.result.asInteger),
      ),
      if (neighbor != null)
        SolutionStep(
          description:
              '检验${maximum ? '下一个更大' : '上一个更小'}的${p.operators.single == Operator.divide ? '可整除的' : ''}正整数 $neighbor，已经不满足不等式；所以${maximum ? '最大' : '最小'}填 ${p.answerText}。',
          expression: expression(neighbor),
          resultHint: p.answerText,
          calculationWork: calculationFor(neighbor),
        )
      else
        SolutionStep(
          description:
              '满足${p.operators.single == Operator.divide ? '整除与正整数商' : '正整数'}要求的数中，已没有${maximum ? '更大' : '更小'}的可选值，所以${maximum ? '最大' : '最小'}填 ${p.answerText}。',
          expression: '${maximum ? '最大' : '最小'}填 ${p.answerText}',
          resultHint: p.answerText,
        ),
    ];
  }

  static List<SolutionStep> _solveSingleOp(MathProblem problem) {
    final a = problem.operands[0];
    final b = problem.operands[1];
    final op = problem.operators[0];
    // findMissing 模式下 result 是答案(缺失项)，需要用 expressionResult 做解题步骤
    final exprResult = problem.expressionResult ?? problem.result;
    final steps = <SolutionStep>[];
    final hasExistingColumnSteps =
        a.isInteger &&
        b.isInteger &&
        a.asInteger >= 0 &&
        b.asInteger >= 0 &&
        a.asInteger < 100 &&
        b.asInteger < 100 &&
        (op == Operator.add || a.asInteger >= b.asInteger);

    switch (op) {
      case Operator.add:
        final aInt = a.asInteger;
        final bInt = b.asInteger;
        if (a.isInteger &&
            b.isInteger &&
            aInt >= 0 &&
            bInt >= 0 &&
            aInt < 100 &&
            bInt < 100) {
          // 个位相加
          final unitsSum = (aInt % 10) + (bInt % 10);
          if (unitsSum >= 10) {
            steps.add(
              SolutionStep(
                description:
                    '个位：${aInt % 10} + ${bInt % 10} = $unitsSum，写${unitsSum % 10}进1',
                expression: '${aInt % 10} + ${bInt % 10} = $unitsSum',
                resultHint: '写${unitsSum % 10}，进1',
              ),
            );
          } else {
            steps.add(
              SolutionStep(
                description: '个位：${aInt % 10} + ${bInt % 10} = $unitsSum',
                expression: '${aInt % 10} + ${bInt % 10} = $unitsSum',
              ),
            );
          }
          // 十位相加
          final tensSum =
              (aInt ~/ 10) + (bInt ~/ 10) + (unitsSum >= 10 ? 1 : 0);
          steps.add(
            SolutionStep(
              description:
                  '十位：${aInt ~/ 10} + ${bInt ~/ 10}${unitsSum >= 10 ? " + 进位1" : ""} = $tensSum',
              expression: '十位 = $tensSum',
            ),
          );
        }
        steps.add(
          SolutionStep(
            description: '所以 $a + $b = $exprResult',
            expression: '$a + $b = $exprResult',
            resultHint: '$exprResult',
            calculationWork: CalculationWorkBuilder.build(
              left: a,
              operator: op,
              right: b,
              result: exprResult.asFraction,
              resultForm: problem.resultForm,
              includePlaceSteps: !hasExistingColumnSteps,
            ),
          ),
        );

      case Operator.subtract:
        final aInt = a.asInteger;
        final bInt = b.asInteger;
        if (a.isInteger &&
            b.isInteger &&
            aInt >= bInt &&
            aInt < 100 &&
            bInt < 100 &&
            aInt >= 0 &&
            bInt >= 0) {
          final aUnits = aInt % 10;
          final bUnits = bInt % 10;
          if (aUnits < bUnits) {
            steps.add(
              SolutionStep(
                description: '个位：$aUnits < $bUnits，不够减，从十位借1当10',
                expression:
                    '${aUnits + 10} - $bUnits = ${aUnits + 10 - bUnits}',
                resultHint: '写${aUnits + 10 - bUnits}',
              ),
            );
            final aTens = aInt ~/ 10 - 1;
            final bTens = bInt ~/ 10;
            steps.add(
              SolutionStep(
                description: '十位：$aTens - $bTens = ${aTens - bTens}',
                expression: '十位 = ${aTens - bTens}',
              ),
            );
          } else {
            steps.add(
              SolutionStep(
                description: '个位：$aUnits - $bUnits = ${aUnits - bUnits}',
                expression: '$aUnits - $bUnits = ${aUnits - bUnits}',
              ),
            );
          }
        }
        steps.add(
          SolutionStep(
            description: '所以 $a - $b = $exprResult',
            expression: '$a - $b = $exprResult',
            resultHint: '$exprResult',
            calculationWork: CalculationWorkBuilder.build(
              left: a,
              operator: op,
              right: b,
              result: exprResult.asFraction,
              resultForm: problem.resultForm,
              includePlaceSteps: !hasExistingColumnSteps,
            ),
          ),
        );

      case Operator.multiply:
        steps.add(
          SolutionStep(
            description: '计算 $a × $b',
            expression: '$a × $b = $exprResult',
            resultHint: '$exprResult',
            calculationWork: CalculationWorkBuilder.build(
              left: a,
              operator: op,
              right: b,
              result: exprResult.asFraction,
              resultForm: problem.resultForm,
            ),
          ),
        );

      case Operator.divide:
        if (problem.resultForm == ResultForm.withRemainder) {
          final dividend = a.asInteger;
          final divisor = b.asInteger;
          final quotient = exprResult.asInteger;
          final remainder = problem.remainder ?? 0;
          steps.add(
            SolutionStep(
              description: '$dividend ÷ $divisor = $quotient…$remainder',
              expression: '$divisor × $quotient = ${divisor * quotient}',
              resultHint: '余 $remainder',
              calculationWork: CalculationWorkBuilder.build(
                left: a,
                operator: op,
                right: b,
                result: exprResult.asFraction,
                resultForm: problem.resultForm,
                remainder: remainder,
              ),
            ),
          );
          steps.add(
            SolutionStep(
              description: '验算：$divisor × $quotient + $remainder = $dividend',
              expression: '${divisor * quotient} + $remainder = $dividend',
            ),
          );
        } else {
          steps.add(
            SolutionStep(
              description: '计算 $a ÷ $b',
              expression: '$a ÷ $b = $exprResult',
              resultHint: '$exprResult',
              calculationWork: CalculationWorkBuilder.build(
                left: a,
                operator: op,
                right: b,
                result: exprResult.asFraction,
                resultForm: problem.resultForm,
              ),
            ),
          );
        }
    }

    return steps;
  }

  static List<SolutionStep> _solveMultiOp(MathProblem problem) {
    final steps = <SolutionStep>[];
    final isBracket = problem.bracketRange != null;
    final hasHighPriority = problem.operators.any(
      (op) => op == Operator.multiply || op == Operator.divide,
    );
    final hasLowPriority = problem.operators.any(
      (op) => op == Operator.add || op == Operator.subtract,
    );

    if (isBracket) {
      steps.add(const SolutionStep(description: '先算括号里的', expression: '先算括号'));
    } else if (hasHighPriority && hasLowPriority) {
      steps.add(
        const SolutionStep(description: '先算乘除，后算加减', expression: '先乘除后加减'),
      );
    }

    // 逐步计算（复用 ExpressionEvaluator 的精确折叠序列，
    // 中间值为 Fraction 精确数值，无 double 截断）
    final trace = ExpressionEvaluator.evaluateWithSteps(
      problem.operands,
      problem.operators,
      bracketRange: problem.bracketRange,
    );
    if (trace == null) {
      // 除零等极端情况：至少给出最终结果
      steps.add(
        SolutionStep(
          description: '最终结果',
          expression: problem.problemText,
          resultHint: problem.answerText,
        ),
      );
      return steps;
    }

    for (final step in trace.steps) {
      final text = _formatFraction(step.value);
      steps.add(
        SolutionStep(
          description: '${step.expression} = $text',
          expression: '${step.expression} = $text',
          resultHint: text,
          calculationWork: CalculationWorkBuilder.build(
            left: NumberValue.fromFractionObj(step.left),
            operator: step.operator,
            right: NumberValue.fromFractionObj(step.right),
            result: step.value,
            resultForm: problem.resultForm,
          ),
        ),
      );
    }

    steps.add(
      SolutionStep(
        description: '最终结果',
        expression: problem.problemText,
        resultHint: problem.answerText,
      ),
    );

    return steps;
  }

  /// 精确数值格式化：整数直接输出，分数用假分数形态。
  static String _formatFraction(Fraction v) =>
      v.isInteger ? v.asInteger.toString() : v.toImproperString();
}
