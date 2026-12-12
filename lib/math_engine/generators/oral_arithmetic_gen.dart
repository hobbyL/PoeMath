import 'dart:math';

import '../models/math_problem.dart';
import '../models/number_value.dart';
import '../validators/constraint_checker.dart';
import '../validators/integer_inequality.dart';
import 'base_generator.dart';
import 'mixed_operation_gen.dart';

typedef _TableFact = ({
  List<NumberValue> operands,
  Operator operator,
  int value,
});

/// 六种定向口算题。复用已有精确求值、整数步骤约束和有界重试。
class OralArithmeticGen extends BaseGenerator {
  OralArithmeticGen(
    super.config, {
    super.random,
    required this.mode,
    this.operationCount,
  });

  final ProblemMode mode;
  final int? operationCount;

  late final List<_TableFact> _facts = [
    for (var a = 1; a <= 9 && a <= config.maxMultiplier; a++)
      for (var b = 1; b <= 9 && b <= config.maxMultiplier; b++) ...[
        if (config.allowedOperators.contains(Operator.multiply) &&
            a * b <= config.maxResult &&
            a <= config.maxOperand &&
            b <= config.maxOperand)
          (
            operands: [NumberValue.fromInt(a), NumberValue.fromInt(b)],
            operator: Operator.multiply,
            value: a * b,
          ),
        if (config.allowedOperators.contains(Operator.divide) &&
            a >= 2 &&
            b >= 2 &&
            a * b <= config.maxDividend &&
            a * b <= config.maxOperand &&
            a <= config.maxResult)
          (
            operands: [NumberValue.fromInt(a * b), NumberValue.fromInt(b)],
            operator: Operator.divide,
            value: a,
          ),
      ],
  ];

  @override
  MathProblem generate() {
    if (!mode.isOralPractice) throw ArgumentError.value(mode, 'mode');
    if (_facts.isEmpty) throw StateError('当前范围不支持表内乘除口算');
    return generateWithRetries(() {
      final candidate = mode.isMixedArithmetic
          ? _mixed()
          : mode.isExtremum
          ? _extremum()
          : mode == ProblemMode.tableFill
          ? _fill()
          : _compare();
      return candidate != null &&
              ConstraintChecker.check(candidate, config) == null
          ? candidate
          : null;
    });
  }

  MathProblem _mixed() {
    final bracket = mode == ProblemMode.bracketArithmetic;
    final source = MixedOperationGen(
      config.withAllowed(
        modes: {
          ...config.allowedModes,
          ProblemMode.chain,
          ProblemMode.withBrackets,
        },
        brackets: bracket,
      ),
      random: _bridgeRandom,
      operationCount: operationCount ?? 2,
      requestedMode: bracket ? ProblemMode.withBrackets : ProblemMode.chain,
      tableDivisionOnly: false,
    ).generate();
    return MathProblem(
      operands: source.operands,
      operators: source.operators,
      result: source.result,
      mode: mode,
      grade: config.grade,
      difficulty: source.difficulty,
      bracketRange: source.bracketRange,
    );
  }

  // 子生成器使用同一随机源的派生种子，保留 Random(seed) 的可复现性。
  late final _bridgeRandom = Random(randomInt(0, 0x7fffffff));

  MathProblem _fill() {
    final fact = randomChoice(_facts);
    final position = randomInt(0, 2);
    return MathProblem(
      operands: fact.operands,
      operators: [fact.operator],
      result: position == 2
          ? NumberValue.fromInt(fact.value)
          : fact.operands[position],
      mode: mode,
      grade: config.grade,
      difficulty: 2,
      missingIndex: position == 2 ? null : position,
      expressionResult: position == 2 ? null : NumberValue.fromInt(fact.value),
    );
  }

  MathProblem? _compare() {
    final left = randomChoice(_facts);
    final relation = randomChoice(CompareRelation.values);
    final rights = _facts
        .where(
          (r) => switch (relation) {
            CompareRelation.greaterThan => left.value > r.value,
            CompareRelation.lessThan => left.value < r.value,
            CompareRelation.equal => left.value == r.value,
          },
        )
        .toList();
    if (rights.isEmpty) return null;
    final right = randomChoice(rights);
    return MathProblem(
      operands: left.operands,
      operators: [left.operator],
      result: NumberValue.fromInt(left.value),
      mode: mode,
      grade: config.grade,
      difficulty: 2,
      rightOperands: right.operands,
      rightOperators: [right.operator],
      compareTarget: NumberValue.fromInt(right.value),
      compareRelation: relation,
    );
  }

  /// 算式去重后才平衡比较答案；只替换右侧合法表内算式，保留左侧与快照背景。
  MathProblem balanceComparison(
    MathProblem p,
    Map<CompareRelation, int> counts, {
    Set<String> usedQuestions = const {},
  }) {
    var candidates = <CompareRelation, List<MathProblem>>{
      for (final relation in CompareRelation.values)
        relation: _facts
            .where(
              (r) => switch (relation) {
                CompareRelation.lessThan => p.result.asInteger < r.value,
                CompareRelation.greaterThan => p.result.asInteger > r.value,
                CompareRelation.equal => p.result.asInteger == r.value,
              },
            )
            .map(
              (right) => MathProblem(
                operands: p.operands,
                operators: p.operators,
                result: p.result,
                mode: p.mode,
                grade: p.grade,
                difficulty: p.difficulty,
                rightOperands: right.operands,
                rightOperators: [right.operator],
                compareTarget: NumberValue.fromInt(right.value),
                compareRelation: relation,
                skillId: p.skillId,
                semester: p.semester,
              ),
            )
            .toList(),
    }..removeWhere((_, facts) => facts.isEmpty);
    final unseen = <CompareRelation, List<MathProblem>>{
      for (final entry in candidates.entries)
        entry.key: entry.value
            .where(
              (candidate) => !usedQuestions.contains(candidate.problemText),
            )
            .toList(),
    }..removeWhere((_, facts) => facts.isEmpty);
    if (unseen.isNotEmpty) candidates = unseen;
    final least = candidates.keys.map((r) => counts[r] ?? 0).reduce(min);
    final relation = randomChoice(
      candidates.keys.where((r) => (counts[r] ?? 0) == least).toList(),
    );
    return randomChoice(candidates[relation]!);
  }

  MathProblem? _extremum() {
    final op = randomChoice(
      config.allowedOperators
          .where((o) => o == Operator.multiply || o == Operator.divide)
          .toList(),
    );
    final index = randomInt(0, 1);
    final maximum = mode == ProblemMode.maxMissing;
    final decreasing = op == Operator.divide && index == 1;
    final relation = maximum != decreasing
        ? CompareRelation.lessThan
        : CompareRelation.greaterThan;
    final known = randomInt(
      1,
      decreasing
          ? config.maxDividend.clamp(1, 81)
          : config.maxMultiplier.clamp(1, 9),
    );
    final target = randomInt(1, decreasing ? 9 : config.maxResult.clamp(1, 81));
    final answer = IntegerInequality.extremum(
      operator: op,
      missingIndex: index,
      known: known,
      target: target,
      relation: relation,
      maximum: maximum,
    );
    if (answer == null) return null;
    final operands = [NumberValue.fromInt(known), NumberValue.fromInt(known)]
      ..[index] = NumberValue.fromInt(answer);
    if (op == Operator.divide &&
        (operands[1].asInteger == 1 ||
            operands[0].asInteger == operands[1].asInteger)) {
      return null;
    }
    return MathProblem(
      operands: operands,
      operators: [op],
      result: NumberValue.fromInt(answer),
      mode: mode,
      grade: config.grade,
      difficulty: 3,
      missingIndex: index,
      compareTarget: NumberValue.fromInt(target),
      compareRelation: relation,
    );
  }
}
