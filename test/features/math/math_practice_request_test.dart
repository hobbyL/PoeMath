import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

void main() {
  const legacy = MathPracticeRequest(
    grade: 3,
    semester: '下',
    count: 10,
    difficulty: DifficultyLevel.medium,
  );
  test('旧请求保持自动，新次数往返且冻结调用方集合', () {
    expect(
      MathPracticeRequest.fromJson(legacy.toJson()).operationCounts,
      isNull,
    );
    final values = [3, 2];
    final request = MathPracticeRequest(
      grade: 3,
      semester: '下',
      count: 10,
      difficulty: DifficultyLevel.medium,
      operationCounts: OperationCounts(values),
    );
    values.clear();
    expect(request.toJson()['operationCounts'], [2, 3]);
    expect(
      MathPracticeRequest.fromJson(request.toJson()).toJson(),
      request.toJson(),
    );
  });

  test('坏次数和专项冲突的请求不能恢复', () {
    for (final counts in <Object>[
      [],
      [1, 1],
      [5],
      ['2'],
      [2.0],
    ]) {
      expect(
        () => MathPracticeRequest.fromJson({
          ...legacy.toJson(),
          'operationCounts': counts,
        }),
        throwsFormatException,
      );
    }
    for (final extra in <Map<String, dynamic>>[
      {'skillId': 'operation_order'},
      {'mode': 'vertical'},
      {'verticalProcessOnly': true},
      {'mode': 'withBrackets'},
      {'mode': 'chain'},
    ]) {
      expect(
        () => MathPracticeRequest.fromJson({
          ...legacy.toJson(),
          'operationCounts': [1],
          ...extra,
        }),
        throwsFormatException,
      );
    }
  });

  test('多选题型请求往返并冻结组合，拒绝专项冲突与不能覆盖题型的次数', () {
    final values = [ProblemMode.tableCompare, ProblemMode.tableFill];
    final request = MathPracticeRequest(
      grade: 2,
      semester: '上',
      count: 10,
      difficulty: DifficultyLevel.medium,
      modes: PracticeModes(values),
      operationCounts: OperationCounts([1, 2]),
    );
    values.clear();
    expect(request.toJson()['modes'], ['tableFill', 'tableCompare']);
    expect(
      MathPracticeRequest.fromJson(request.toJson()).toJson(),
      request.toJson(),
    );
    final fourStep = MathPracticeRequest(
      grade: 3,
      semester: '下',
      count: 10,
      difficulty: DifficultyLevel.medium,
      operationCounts: OperationCounts([4]),
    );
    expect(
      MathPracticeRequest.fromJson(fourStep.toJson()).operationCounts?.values,
      [4],
    );
    for (final extra in <Map<String, dynamic>>[
      {'mode': 'compare'},
      {'mode': 'vertical'},
      {'skillId': 'division'},
      {'verticalProcessOnly': true},
      {'adventure': <String, dynamic>{}},
      {
        'operationCounts': [3],
      },
      {'modes': <String>[]},
      {
        'modes': ['vertical'],
      },
      {
        'modes': ['tableFill', 'tableFill'],
      },
    ]) {
      expect(
        () => MathPracticeRequest.fromJson({...request.toJson(), ...extra}),
        throwsFormatException,
      );
    }
  });

  test('可变步数请求与固定题型共存，旧草稿包含固定步数时仍原样恢复', () {
    for (final counts in [
      [3],
      [1, 3],
    ]) {
      final request = MathPracticeRequest(
        grade: 2,
        semester: '上',
        count: 10,
        difficulty: DifficultyLevel.medium,
        modes: PracticeModes([
          ProblemMode.tableFill,
          ProblemMode.bracketArithmetic,
        ]),
        operationCounts: OperationCounts(counts),
      );
      expect(
        MathPracticeRequest.fromJson(request.toJson()).toJson(),
        request.toJson(),
      );
    }
    expect(
      () => MathPracticeRequest.fromJson({
        ...legacy.toJson(),
        'modes': ['tableFill', 'bracketArithmetic'],
        'operationCounts': [1],
      }),
      throwsFormatException,
    );
  });

  test('六种新题型请求往返，比较两侧合计两次，填空和极值仅一次', () {
    for (final mode in ProblemMode.values.where((m) => m.isOralPractice)) {
      final request = MathPracticeRequest(
        grade: 2,
        semester: '上',
        count: 20,
        difficulty: DifficultyLevel.medium,
        mode: mode,
        operationCounts: OperationCounts(
          OperationCounts.supportedForMode(mode),
        ),
      );
      expect(
        MathPracticeRequest.fromJson(request.toJson()).toJson(),
        request.toJson(),
      );
      for (final count in [
        1,
        2,
        3,
      ].where((n) => !OperationCounts.supportedForMode(mode).contains(n))) {
        expect(
          () => MathPracticeRequest.fromJson({
            ...request.toJson(),
            'operationCounts': [count],
          }),
          throwsFormatException,
        );
      }
    }
  });
}
