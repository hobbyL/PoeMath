import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/validators/integer_inequality.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';

const _modes = [
  ProblemMode.mixedArithmetic,
  ProblemMode.bracketArithmetic,
  ProblemMode.tableFill,
  ProblemMode.tableCompare,
  ProblemMode.maxMissing,
  ProblemMode.minMissing,
];
const _add = Operator.add;
const _sub = Operator.subtract;
const _mul = Operator.multiply;
const _div = Operator.divide;

MathProblem _calculation(
  List<int> numbers,
  List<Operator> operators,
  int answer, {
  (int, int)? brackets,
}) => MathProblem(
  operands: numbers.map(NumberValue.fromInt).toList(),
  operators: operators,
  result: NumberValue.fromInt(answer),
  mode: brackets == null
      ? ProblemMode.mixedArithmetic
      : ProblemMode.bracketArithmetic,
  grade: 2,
  bracketRange: brackets,
);

MathProblem _extremum(
  int a,
  Operator operator,
  int b,
  CompareRelation relation,
  int target, {
  required int missing,
  required bool maximum,
}) => MathProblem(
  operands: [NumberValue.fromInt(a), NumberValue.fromInt(b)],
  operators: [operator],
  result: NumberValue.fromInt(missing == 0 ? a : b),
  grade: 2,
  mode: maximum ? ProblemMode.maxMissing : ProblemMode.minMissing,
  missingIndex: missing,
  compareRelation: relation,
  compareTarget: NumberValue.fromInt(target),
);

// 独立递归下降计算题面，区别于生产代码的 Fraction 逐步折叠。
double _reference(MathProblem p) {
  final tokens = <Object>[];
  for (var n = 0; n < p.operands.length; n++) {
    if (n > 0) tokens.add(p.operators[n - 1]);
    if (n == p.bracketRange?.$1) tokens.add('(');
    tokens.add(p.operands[n].asDouble);
    if (n + 1 == p.bracketRange?.$2) tokens.add(')');
  }
  var i = 0;
  late double Function() expression;
  double atom() {
    final token = tokens[i++];
    if (token == '(') {
      final result = expression();
      expect(tokens[i++], ')');
      return result;
    }
    return token as double;
  }

  double product() {
    var result = atom();
    while (i < tokens.length && (tokens[i] == _mul || tokens[i] == _div)) {
      final op = tokens[i++];
      final right = atom();
      result = op == _mul ? result * right : result / right;
    }
    return result;
  }

  expression = () {
    var result = product();
    while (i < tokens.length && (tokens[i] == _add || tokens[i] == _sub)) {
      final op = tokens[i++];
      final right = product();
      result = op == _add ? result + right : result - right;
    }
    return result;
  };
  final result = expression();
  expect(i, tokens.length);
  return result;
}

void _verify(MathProblem p, GradeConfig config) {
  expect(ConstraintChecker.check(p, config), isNull, reason: p.problemText);
  expect(
    MathEngine.judge(p, p.answerText).isCorrect,
    isTrue,
    reason: p.problemText,
  );
  expect(MathEngine.explain(p), isNotEmpty);
  final restored = MathProblem.fromJson(
    jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
  );
  expect(restored.problemText, p.problemText);
  expect(restored.answerText, p.answerText);
  expect(restored.operationCount, p.operationCount);
  expect(restored.toJson(), p.toJson());
  expect(MathEngine.judge(restored, p.answerText).isCorrect, isTrue);
  if (p.mode.isExtremum) {
    final index = p.missingIndex!;
    final known = p.operands[1 - index].asInteger;
    bool satisfies(int n) {
      final a = index == 0 ? n : known;
      final b = index == 0 ? known : n;
      if (p.operators.single == _div && a % b != 0) return false;
      final value = p.operators.single == _mul ? a * b : a ~/ b;
      return value > 0 &&
          (p.compareRelation == CompareRelation.lessThan
              ? value < p.compareTarget!.asInteger
              : value > p.compareTarget!.asInteger);
    }

    // 生成范围的真实极值不超过 9 × (81 + 1)，穷举独立核对所有解。
    final solutions = [
      for (var n = 1; n <= 1000; n++)
        if (satisfies(n)) n,
    ];
    expect(solutions, isNotEmpty);
    expect(
      p.result.asInteger,
      p.mode == ProblemMode.maxMissing ? solutions.last : solutions.first,
    );
  } else if (p.mode == ProblemMode.tableCompare) {
    final right = p.rightOperators.single == _mul
        ? p.rightOperands[0].asInteger * p.rightOperands[1].asInteger
        : p.rightOperands[0].asInteger ~/ p.rightOperands[1].asInteger;
    expect(_reference(p), p.result.asDouble);
    expect(right, p.compareTarget!.asInteger);
    expect(
      p.answerText,
      p.result.asInteger > right
          ? '>'
          : p.result.asInteger < right
          ? '<'
          : '=',
    );
  } else {
    expect(
      _reference(p),
      closeTo((p.expressionResult ?? p.result).asDouble, 1e-9),
    );
  }
}

bool _hasOnlyNonUnitDivisionSteps(
  List<NumberValue> operands,
  List<Operator> operators, {
  (int, int)? bracketRange,
}) {
  final trace = ExpressionEvaluator.evaluateWithSteps(
    operands,
    operators,
    bracketRange: bracketRange,
  );
  return trace != null &&
      trace.steps
          .where((step) => step.operator == _div)
          .every(
            (step) =>
                step.right != const Fraction(1) && step.left != step.right,
          );
}

bool _generatedProblemHasOnlyNonUnitDivisions(MathProblem problem) {
  if (!_hasOnlyNonUnitDivisionSteps(
    problem.operands,
    problem.operators,
    bracketRange: problem.bracketRange,
  )) {
    return false;
  }
  return problem.rightOperators.isEmpty ||
      _hasOnlyNonUnitDivisionSteps(
        problem.rightOperands,
        problem.rightOperators,
      );
}

void main() {
  final config = GradePresets.grade2a;
  test('用户给出的八道混合运算，含非表内商与右侧括号', () {
    for (final p in [
      _calculation([5, 6, 25], [_mul, _sub], 5),
      _calculation([54, 9, 28], [_div, _add], 34),
      _calculation([46, 2, 5], [_sub, _mul], 36),
      _calculation([19, 10, 5], [_add, _div], 21),
      _calculation([76, 62, 2], [_sub, _div], 7, brackets: (0, 2)),
      _calculation([43, 7, 2], [_sub, _div], 18, brackets: (0, 2)),
      _calculation([10, 23, 3], [_add, _div], 11, brackets: (0, 2)),
      _calculation([9, 2, 4], [_mul, _add], 54, brackets: (1, 3)),
    ]) {
      _verify(p, config);
    }
  });

  test('用户给出的八道最大最小题要求整除与正整数商', () {
    for (final p in [
      _extremum(
        40,
        _div,
        5,
        CompareRelation.lessThan,
        9,
        missing: 0,
        maximum: true,
      ),
      _extremum(
        14,
        _div,
        7,
        CompareRelation.greaterThan,
        1,
        missing: 1,
        maximum: true,
      ),
      _extremum(
        7,
        _mul,
        9,
        CompareRelation.lessThan,
        67,
        missing: 1,
        maximum: true,
      ),
      _extremum(
        10,
        _div,
        5,
        CompareRelation.lessThan,
        3,
        missing: 0,
        maximum: true,
      ),
      _extremum(
        32,
        _div,
        4,
        CompareRelation.lessThan,
        9,
        missing: 1,
        maximum: false,
      ),
      _extremum(
        42,
        _div,
        6,
        CompareRelation.lessThan,
        8,
        missing: 1,
        maximum: false,
      ),
      _extremum(
        2,
        _mul,
        7,
        CompareRelation.greaterThan,
        13,
        missing: 1,
        maximum: false,
      ),
      _extremum(
        12,
        _div,
        3,
        CompareRelation.greaterThan,
        3,
        missing: 0,
        maximum: false,
      ),
    ]) {
      _verify(p, config);
    }
    for (final p in [
      _extremum(
        44,
        _div,
        5,
        CompareRelation.lessThan,
        9,
        missing: 0,
        maximum: true,
      ),
      _extremum(
        14,
        _div,
        13,
        CompareRelation.greaterThan,
        1,
        missing: 1,
        maximum: true,
      ),
      _extremum(
        10,
        _div,
        3,
        CompareRelation.greaterThan,
        3,
        missing: 0,
        maximum: false,
      ),
      _extremum(
        35,
        _div,
        5,
        CompareRelation.lessThan,
        9,
        missing: 0,
        maximum: true,
      ),
    ]) {
      expect(ConstraintChecker.check(p, config), isNotNull);
    }
  });

  test('正整数不等式规则与有限定义域穷举一致，严格区分无解和无界', () {
    for (final op in [_mul, _div]) {
      for (var index = 0; index < 2; index++) {
        for (var known = 1; known <= 36; known++) {
          for (var target = 1; target <= 12; target++) {
            for (final relation in [
              CompareRelation.lessThan,
              CompareRelation.greaterThan,
            ]) {
              final solutions = <int>[];
              for (var n = 1; n <= 500; n++) {
                final a = index == 0 ? n : known;
                final b = index == 1 ? n : known;
                if (op == _div && a % b != 0) continue;
                final value = op == _mul ? a * b : a ~/ b;
                if (value > 0 &&
                    (relation == CompareRelation.lessThan
                        ? value < target
                        : value > target)) {
                  solutions.add(n);
                }
              }
              for (final maximum in [false, true]) {
                final unbounded =
                    maximum &&
                    relation == CompareRelation.greaterThan &&
                    (op == _mul || index == 0);
                final expected = unbounded || solutions.isEmpty
                    ? null
                    : maximum
                    ? solutions.last
                    : solutions.first;
                expect(
                  IntegerInequality.extremum(
                    operator: op,
                    missingIndex: index,
                    known: known,
                    target: target,
                    relation: relation,
                    maximum: maximum,
                  ),
                  expected,
                  reason: '$op/$index/$known/$target/$relation/$maximum',
                );
              }
            }
          }
        }
      }
    }
  });

  for (final mode in _modes) {
    test('${mode.name} 500种子：出题、独立验算、判分、解释与快照一致', () {
      final structures = <String>{};
      for (var seed = 0; seed < 500; seed++) {
        final p = MathEngine.generate(
          grade: 2,
          semester: '上',
          mode: mode,
          random: Random(seed),
        );
        expect(p.mode, mode);
        structures.add(
          '${p.missingIndex}|${p.operators}|${p.bracketRange}|${p.rightOperators}',
        );
        _verify(p, config);
        final wrong = mode.isComparison
            ? (p.answerText == '=' ? '<' : '=')
            : '${p.result.asInteger + 1}';
        expect(MathEngine.judge(p, wrong).isCorrect, isFalse);
      }
      expect(structures.length, greaterThan(1));
    });
  }

  test('表内填空覆盖三种位置、乘除与1乘几，算式比较支持全角符号', () {
    for (final sample in [
      (8, _mul, 5, 40, 1),
      (1, _mul, 3, 3, 1),
      (6, _div, 1, 6, 0),
      (9, _mul, 5, 45, 2),
    ]) {
      final p = MathProblem(
        operands: [
          NumberValue.fromInt(sample.$1),
          NumberValue.fromInt(sample.$3),
        ],
        operators: [sample.$2],
        result: NumberValue.fromInt(
          sample.$5 == 2
              ? sample.$4
              : sample.$5 == 0
              ? sample.$1
              : sample.$3,
        ),
        mode: ProblemMode.tableFill,
        grade: 2,
        missingIndex: sample.$5 == 2 ? null : sample.$5,
        expressionResult: sample.$5 == 2
            ? null
            : NumberValue.fromInt(sample.$4),
      );
      _verify(p, config);
    }
    for (final sample in [
      (16, _div, 8, 3, _mul, 6, '<'),
      (2, _mul, 6, 3, _div, 3, '>'),
      (12, _div, 4, 8, _mul, 6, '<'),
      (6, _mul, 1, 54, _div, 9, '='),
    ]) {
      final left = sample.$2 == _mul
          ? sample.$1 * sample.$3
          : sample.$1 ~/ sample.$3;
      final right = sample.$5 == _mul
          ? sample.$4 * sample.$6
          : sample.$4 ~/ sample.$6;
      final p = MathProblem(
        operands: [
          NumberValue.fromInt(sample.$1),
          NumberValue.fromInt(sample.$3),
        ],
        operators: [sample.$2],
        result: NumberValue.fromInt(left),
        rightOperands: [
          NumberValue.fromInt(sample.$4),
          NumberValue.fromInt(sample.$6),
        ],
        rightOperators: [sample.$5],
        compareTarget: NumberValue.fromInt(right),
        grade: 2,
        mode: ProblemMode.tableCompare,
        compareRelation: CompareRelation.values.firstWhere(
          (r) => r.symbol == sample.$7,
        ),
      );
      _verify(p, config);
      expect(
        MathEngine.judge(
          p,
          {'<': '＜', '>': '＞', '=': '＝'}[sample.$7]!,
        ).isCorrect,
        isTrue,
      );
    }
  });

  test('新增题型的次数兼容与题组关系均衡', () {
    for (final mode in _modes) {
      final counts = OperationCounts(OperationCounts.supportedForMode(mode));
      final problems = MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        count: 30,
        mode: mode,
        operationCounts: counts,
        random: Random(42),
      );
      for (final p in problems) {
        expect(counts.contains(p.operationCount), isTrue);
        _verify(p, config);
      }
      if (mode.isMixedArithmetic) {
        for (final count in [2, 3, 4]) {
          expect(
            problems.where((p) => p.operationCount == count),
            hasLength(10),
          );
        }
      }
      if (mode == ProblemMode.tableCompare) {
        for (final relation in CompareRelation.values) {
          expect(
            problems.where((p) => p.compareRelation == relation),
            hasLength(10),
          );
        }
      }
    }
  });

  test('册次与难度白名单不跨越原有乘除边界', () {
    for (final base in GradePresets.all) {
      for (final level in DifficultyLevel.values) {
        final supported = MathEngine.supportedModes(
          grade: base.grade,
          semester: base.semester,
          difficulty: level,
        );
        if (base.grade == 1 ||
            !base.allowedOperators.contains(_mul) ||
            level == DifficultyLevel.easy) {
          expect(supported.intersection(_modes.toSet()), isEmpty);
          expect(
            () => MathEngine.generate(
              grade: base.grade,
              semester: base.semester,
              difficulty: level,
              mode: ProblemMode.tableFill,
            ),
            throwsArgumentError,
          );
        } else {
          expect(supported.containsAll(_modes), isTrue);
          for (final mode in _modes) {
            for (var seed = 0; seed < 20; seed++) {
              final p = MathEngine.generate(
                grade: base.grade,
                semester: base.semester,
                difficulty: level,
                mode: mode,
                random: Random(seed),
              );
              expect(
                _generatedProblemHasOnlyNonUnitDivisions(p),
                isTrue,
                reason: '$mode seed=$seed ${base.label}: ${p.problemText}',
              );
              _verify(p, base);
            }
          }
        }
      }
    }
  });

  test('快照拒绝缺失或非比较题混入右侧算式', () {
    final p = MathEngine.generate(
      grade: 2,
      semester: '上',
      mode: ProblemMode.tableCompare,
      random: Random(1),
    );
    expect(
      () => MathProblem.fromJson({...p.toJson()}..remove('rightOperands')),
      throwsFormatException,
    );
    expect(
      () => MathProblem.fromJson({
        ...p.toJson(),
        'mode': ProblemMode.findResult.name,
      }),
      throwsFormatException,
    );
    expect(
      MathProblem.fromJson(_calculation([5, 6, 25], [_mul, _sub], 5).toJson())
          .rightOperands,
      isEmpty,
    );
    final extremum = _extremum(
      40,
      _div,
      5,
      CompareRelation.lessThan,
      9,
      missing: 0,
      maximum: true,
    ).toJson();
    for (final missingKey in [
      'missingIndex',
      'compareTarget',
      'compareRelation',
    ]) {
      expect(
        () => MathProblem.fromJson({...extremum}..remove(missingKey)),
        throwsFormatException,
      );
    }
    expect(
      () => MathProblem.fromJson({
        ...extremum,
        'result': {'n': 0, 'd': 1},
      }),
      throwsFormatException,
    );
  });

  test('算式比较平衡右侧后仍无重复题，随机种子可复现', () {
    for (var seed = 0; seed < 20; seed++) {
      List<MathProblem> batch() => MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        count: 60,
        mode: ProblemMode.tableCompare,
        random: Random(seed),
      );
      final first = batch();
      expect(first.map((p) => p.problemText).toSet(), hasLength(60));
      expect(first.map((p) => p.toJson()), batch().map((p) => p.toJson()));
    }
  });
}
