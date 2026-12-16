import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

void main() {
  final oralModes = ProblemMode.values
      .where((mode) => mode.isOralPractice)
      .toList();

  test('题型集合冻结输入、去除顺序差异并兼容旧单项编码', () {
    final input = [ProblemMode.tableFill, ProblemMode.mixedArithmetic];
    final modes = PracticeModes(input);
    input.clear();
    expect(modes.toJson(), ['mixedArithmetic', 'tableFill']);
    expect(modes, PracticeModes.decode('tableFill,mixedArithmetic'));
    expect(PracticeModes.decode('compare').singleMode, ProblemMode.compare);
    expect(() => modes.values.clear(), throwsUnsupportedError);
    expect(
      modes.retaining({ProblemMode.tableFill})!.singleMode,
      ProblemMode.tableFill,
    );
    expect(modes.retaining({ProblemMode.findResult}), isNull);
    for (final raw in [
      '',
      'tableFill,',
      ',tableFill',
      'tableFill,,compare',
      'tableFill,tableFill',
      'vertical',
      'compare,vertical',
      'unknown',
      ' compare',
    ]) {
      expect(
        () => PracticeModes.decode(raw),
        throwsFormatException,
        reason: raw,
      );
    }
    for (final raw in <Object>[
      <String>[],
      ['compare', 1],
      [1],
      ['compare', 'compare'],
    ]) {
      expect(() => PracticeModes.fromJson(raw), throwsFormatException);
    }
  });

  test('计算步数只约束可变题型，固定题型不补选步数', () {
    final modes = PracticeModes([
      ProblemMode.tableFill,
      ProblemMode.bracketArithmetic,
    ]);
    expect(OperationCounts.supportedForModes(modes), {1, 2, 3, 4});
    expect(OperationCounts.configurableForModes(modes), {2, 3, 4});
    expect(OperationCounts([3]).forModes(modes).values, [3]);
    expect(OperationCounts([1]).forModes(modes).values, [2]);
    expect(OperationCounts([3]).isCompatibleWithModes(modes), isTrue);
    expect(OperationCounts([1, 3]).isCompatibleWithModes(modes), isTrue);
    expect(OperationCounts([1]).isCompatibleWithModes(modes), isFalse);
    final fixed = PracticeModes([
      ProblemMode.tableFill,
      ProblemMode.tableCompare,
    ]);
    expect(OperationCounts([3]).forModes(fixed).values, [1, 2]);
    expect(OperationCounts([1, 2, 3]).forModes(fixed).values, [1, 2]);
    expect(OperationCounts.configurableForModes(fixed), isEmpty);
    expect(OperationCounts([3]).valuesForMode(ProblemMode.tableFill), [1]);
    expect(OperationCounts([3]).valuesForMode(ProblemMode.tableCompare), [2]);
    expect(
      OperationCounts.configurableForModes(
        PracticeModes([ProblemMode.findResult, ProblemMode.bracketArithmetic]),
      ),
      {2, 3, 4},
    );
  });

  test('三步选择与固定题型混选时，可变题均为三步且固定题型不丢失', () {
    final modes = PracticeModes([
      ProblemMode.findResult,
      ProblemMode.bracketArithmetic,
      ProblemMode.tableFill,
      ProblemMode.tableCompare,
      ProblemMode.maxMissing,
      ProblemMode.minMissing,
    ]);
    final problems = MathEngine.generateBatch(
      grade: 3,
      semester: '上',
      count: 60,
      modes: modes,
      operationCounts: OperationCounts([3]),
      random: Random(37),
    );
    expect(problems, hasLength(60));
    for (final mode in modes.values) {
      final selected = problems.where((p) => p.mode == mode).toList();
      expect(selected, hasLength(10));
      final allowed = OperationCounts.supportedForMode(mode);
      expect(
        selected.every(
          (p) => p.operationCount == (allowed.length == 1 ? allowed.single : 3),
        ),
        isTrue,
        reason: mode.name,
      );
    }
  });

  for (final explicitCounts in [false, true]) {
    test('六类多选按题型均匀出题，次数兼容，答案讲解正确，次数显式=$explicitCounts', () {
      final modes = PracticeModes(oralModes);
      for (var seed = 0; seed < 20; seed++) {
        List<MathProblem> generate() => MathEngine.generateBatch(
          grade: 2,
          semester: '上',
          count: 60,
          modes: modes,
          operationCounts: explicitCounts ? OperationCounts([1, 2, 3]) : null,
          random: Random(seed),
        );
        final problems = generate();
        expect(problems, hasLength(60));
        expect(
          problems.map((p) => p.toJson()),
          generate().map((p) => p.toJson()),
        );
        for (final mode in oralModes) {
          final selected = problems.where((p) => p.mode == mode).toList();
          expect(selected, hasLength(10), reason: mode.name);
          for (final p in selected) {
            expect(
              OperationCounts.supportedForMode(mode),
              contains(p.operationCount),
            );
            expect(
              MathEngine.judge(p, p.answerText).isCorrect,
              isTrue,
              reason: p.problemText,
            );
            expect(MathEngine.explain(p), isNotEmpty);
            expect(MathProblem.fromJson(p.toJson()).toJson(), p.toJson());
          }
          if (explicitCounts && mode.isMixedArithmetic) {
            expect(selected.where((p) => p.operationCount == 2), hasLength(5));
            expect(selected.where((p) => p.operationCount == 3), hasLength(5));
          }
        }
      }
    });
  }

  test('题量少于所选题型时不固定舍弃列表末项，不生成额外题型', () {
    final modes = PracticeModes(oralModes);
    final observed = <ProblemMode>{};
    for (var seed = 0; seed < 20; seed++) {
      final problems = MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        count: 5,
        modes: modes,
        random: Random(seed),
      );
      final actual = problems.map((p) => p.mode).toSet();
      expect(actual, hasLength(5));
      expect(actual.every(modes.contains), isTrue);
      observed.addAll(actual);
    }
    expect(observed, oralModes.toSet());
  });

  test('普通计算、求未知与比较可混选，比较答案跨题型共同平衡', () {
    final modes = PracticeModes([
      ProblemMode.findResult,
      ProblemMode.findMissing,
      ProblemMode.compare,
      ProblemMode.tableCompare,
    ]);
    final problems = MathEngine.generateBatch(
      grade: 3,
      semester: '下',
      count: 60,
      modes: modes,
      random: Random(71),
    );
    for (final mode in modes.values) {
      expect(problems.where((p) => p.mode == mode), hasLength(15));
    }
    for (final relation in CompareRelation.values) {
      expect(
        problems.where(
          (p) => p.mode.isComparison && p.compareRelation == relation,
        ),
        hasLength(10),
      );
    }
    expect(
      problems.every((p) => MathEngine.judge(p, p.answerText).isCorrect),
      isTrue,
    );
  });

  test('跨题型优先使用未出现的计算结构', () {
    final problems = MathEngine.generateBatch(
      grade: 3,
      semester: '下',
      count: 60,
      modes: PracticeModes([
        ProblemMode.findResult,
        ProblemMode.findMissing,
        ProblemMode.compare,
      ]),
      operationCounts: OperationCounts([1]),
      random: Random(103),
    );
    final expressions = problems
        .map((p) => '${p.operands}|${p.operators}|${p.bracketRange}')
        .toSet();
    expect(expressions, hasLength(60));
  });

  test('多选不能混入专项、竖式或不支持的题型，次数不能静默丢弃所选题型', () {
    final modes = PracticeModes([
      ProblemMode.tableFill,
      ProblemMode.tableCompare,
    ]);
    expect(
      () => MathEngine.generateBatch(grade: 1, semester: '上', modes: modes),
      throwsArgumentError,
    );
    expect(
      () => MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        modes: modes,
        mode: ProblemMode.compare,
      ),
      throwsArgumentError,
    );
    expect(
      () => MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        modes: modes,
        skillId: 'division',
      ),
      throwsArgumentError,
    );
    expect(
      () => MathEngine.generateBatch(
        grade: 2,
        semester: '上',
        modes: PracticeModes([
          ProblemMode.tableFill,
          ProblemMode.bracketArithmetic,
        ]),
        operationCounts: OperationCounts([1]),
      ),
      throwsArgumentError,
    );
    expect(
      MathEngine.generateBatch(grade: 2, semester: '上', count: 0, modes: modes),
      isEmpty,
    );
  });
}
