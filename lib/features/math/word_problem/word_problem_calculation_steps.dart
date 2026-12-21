import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/math_engine/calculation_work_builder.dart';
import 'package:poemath/math_engine/models/calculation_work.dart';
import 'package:poemath/math_engine/models/math_problem.dart';
import 'package:poemath/math_engine/models/number_value.dart';
import 'package:poemath/math_engine/models/word_problem_plan.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';
import 'package:poemath/math_engine/word_problem_metadata.dart';
import 'package:poemath/math_engine/word_problem_plan_rules.dart';

class WordProblemCalculationStep {
  const WordProblemCalculationStep({required this.work, this.remainder});

  final CalculationWork work;
  final int? remainder;
}

/// 为应用题既有的计算顺序补充列式过程。
class WordProblemCalculationSteps {
  const WordProblemCalculationSteps._();

  static List<WordProblemCalculationStep> build(LlmProblem problem) {
    final metadata = _matchingMetadata(problem);
    if (metadata != null) {
      return _fromPlan(metadata.plan);
    }
    return _fromSavedExpression(problem);
  }

  static String explanationWithWork(LlmProblem problem) {
    final steps = build(problem);
    if (steps.isEmpty) return problem.explanation;
    final buffer = StringBuffer(problem.explanation.trimRight());
    for (var i = 0; i < steps.length; i++) {
      buffer
        ..write('\n\n第${i + 1}步计算：\n')
        ..write(steps[i].work.readableText);
    }
    return buffer.toString();
  }

  static WordProblemMetadata? _matchingMetadata(LlmProblem problem) {
    if (problem.generationMetadataJson.isEmpty) return null;
    try {
      final metadata = WordProblemMetadata.decode(
        problem.generationMetadataJson,
      );
      if (metadata == null ||
          !metadata.matches(
            text: problem.questionText,
            explanation: problem.explanation,
            operands: problem.operands,
            operators: problem.operators,
            answer: problem.answer,
            unit: problem.unit,
            difficulty: problem.difficulty,
          )) {
        return null;
      }
      return metadata;
    } on Object {
      return null;
    }
  }

  static List<WordProblemCalculationStep> _fromPlan(WordProblemPlan plan) {
    final quantities = {
      for (final quantity in WordProblemPlanRules.quantities(plan))
        quantity.id: quantity.value,
    };
    return [
      for (final step in WordProblemPlanRules.steps(plan))
        WordProblemCalculationStep(
          work: CalculationWorkBuilder.build(
            left: NumberValue.fromInt(quantities[step.inputs[0]]!),
            operator: step.operator,
            right: NumberValue.fromInt(quantities[step.inputs[1]]!),
            result: Fraction(step.value),
            remainder: step.remainder,
          ),
          remainder: step.remainder,
        ),
    ];
  }

  static List<WordProblemCalculationStep> _fromSavedExpression(
    LlmProblem problem,
  ) {
    if (problem.operands.length != problem.operators.length + 1 ||
        problem.operands.isEmpty) {
      return const [];
    }
    try {
      final operators = problem.operators
          .map(
            (symbol) => Operator.values.firstWhere((op) => op.symbol == symbol),
          )
          .toList(growable: false);
      final operands = problem.operands.map(NumberValue.fromInt).toList();
      final trace = ExpressionEvaluator.evaluateWithSteps(operands, operators);
      if (trace == null || trace.value != Fraction(problem.answer)) {
        return const [];
      }
      return [
        for (final step in trace.steps)
          WordProblemCalculationStep(
            work: CalculationWorkBuilder.build(
              left: NumberValue.fromFractionObj(step.left),
              operator: step.operator,
              right: NumberValue.fromFractionObj(step.right),
              result: step.value,
            ),
          ),
      ];
    } on Object {
      return const [];
    }
  }
}
