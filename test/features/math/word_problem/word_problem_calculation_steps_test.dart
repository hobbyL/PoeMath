import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';
import 'package:poemath/features/math/word_problem/word_problem_calculation_steps.dart';

LlmProblem _problem({
  required List<int> operands,
  required List<String> operators,
  required int answer,
  String metadata = '',
  String explanation = '关系说明：按计划计算。',
  String question = '应用题',
  String unit = '个',
  int difficulty = 2,
}) => LlmProblem(
  id: 'word-work',
  profileId: 'default',
  questionText: question,
  unit: unit,
  operands: operands,
  operators: operators,
  answer: answer,
  explanation: explanation,
  batchId: 'batch',
  createdAt: DateTime(2026),
  grade: 3,
  semester: '上',
  topic: 'mixed',
  difficulty: difficulty,
  generationMetadataJson: metadata,
);

void main() {
  test('可信题意 metadata 按数量计划顺序生成每一步列式', () {
    final plan = WordProblemPlanGenerator.withScene(
      const ProblemSkeleton(
        operands: [18, 3],
        operators: [Operator.divide],
        answer: 6,
        unitHint: '个',
        difficulty: 2,
      ),
      WordProblemRelation.equalShare,
      'water',
    );
    final rendered = WordProblemRenderer.render(plan);
    final metadata = WordProblemMetadata(
      plan: plan,
      source: WordProblemSource.localTemplate,
    );
    final problem = _problem(
      operands: [18, 3],
      operators: ['÷'],
      answer: 6,
      metadata: metadata.encode(),
      explanation: rendered.explanation,
      question: rendered.text,
      unit: '个',
    );

    final steps = WordProblemCalculationSteps.build(problem);
    expect(steps, hasLength(1));
    expect(steps.single.work.lines, contains('3⟌18'));
    expect(steps.single.work.lines.any((line) => line.trim() == '-18'), isTrue);
    expect(steps.single.work.lines.last, contains('商 6，余 0'));
  });

  test('无 metadata 的旧题按求值器顺序复算并生成过程', () {
    final problem = _problem(
      operands: [2, 3, 4],
      operators: ['+', '×'],
      answer: 14,
    );

    final steps = WordProblemCalculationSteps.build(problem);
    expect(steps, hasLength(2));
    expect(steps.first.work.lines.any((line) => line.trim() == '12'), isTrue);
    expect(steps.last.work.lines.take(4).join('\n'), '  2\n+12\n---\n 14');
    expect(
      WordProblemCalculationSteps.explanationWithWork(problem),
      contains('关系说明：按计划计算。\n\n第1步计算：'),
    );
  });

  test('旧题复算结果与已存答案不一致时不追加计算过程', () {
    final problem = _problem(
      operands: [2, 3, 4],
      operators: ['+', '×'],
      answer: 20,
    );

    expect(WordProblemCalculationSteps.build(problem), isEmpty);
    expect(
      WordProblemCalculationSteps.explanationWithWork(problem),
      problem.explanation,
    );
  });

  test('买赠计划保留第二步余数并列出所有四步运算', () {
    const terms = WordProblemPromotionTerms(
      totalCost: 24,
      unitPrice: 3,
      buyCount: 3,
      giftCount: 1,
    );
    final plan = WordProblemPlan(
      skeleton: const ProblemSkeleton(
        operands: [8, 2],
        operators: [Operator.add],
        answer: 10,
        unitHint: '个',
        difficulty: 2,
      ),
      relation: WordProblemRelation.buyNGetM,
      sceneId: 'breadPrice',
      promotionTerms: terms,
      version: 4,
    );
    final metadata = WordProblemMetadata(
      plan: plan,
      source: WordProblemSource.localTemplate,
    );
    final rendered = WordProblemRenderer.render(plan);
    final problem = _problem(
      operands: [8, 2],
      operators: ['+'],
      answer: 10,
      metadata: metadata.encode(),
      explanation: rendered.explanation,
      question: rendered.text,
      unit: '个',
    );

    final steps = WordProblemCalculationSteps.build(problem);
    expect(steps, hasLength(4));
    expect(steps[1].remainder, 2);
    expect(steps[1].work.lines.last, contains('商 2，余 2'));
    expect(
      WordProblemCalculationSteps.explanationWithWork(problem),
      contains('余 2'),
    );
  });

  test('无效运算符不会生成过程', () {
    final trace = ExpressionEvaluator.evaluateWithSteps(
      [NumberValue.fromInt(18), NumberValue.fromInt(3)],
      const [Operator.divide],
    );
    expect(trace?.value, const Fraction(6));
    final problem = _problem(operands: [18, 3], operators: ['//'], answer: 6);

    expect(WordProblemCalculationSteps.build(problem), isEmpty);
  });
}
