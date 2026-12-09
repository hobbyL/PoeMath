import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/features/math/application/math_practice_draft_codec.dart';
import 'package:poemath/features/math/application/math_practice_snapshot.dart';
import 'package:poemath/features/math/application/math_practice_state.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

final _stroke = MathScratchpadStroke(
  id: 'stroke-1',
  points: const [MathScratchpadPoint(1.234, -5.678)],
);
final _document = MathScratchpadDocument(
  strokes: [_stroke],
  scale: 1.23456,
  translateX: 12.345,
  translateY: -67.891,
);
final _problem = MathProblem(
  operands: [NumberValue.fromInt(2), NumberValue.fromInt(3)],
  operators: const [Operator.add],
  result: NumberValue.fromInt(5),
  mode: ProblemMode.findResult,
  grade: 1,
  semester: '上',
  skillId: 'addition',
);

void main() {
  test('笔迹与视口量化后往返，非法坐标和版本被拒绝', () {
    final decoded = MathScratchpadDocument.fromJson(
      jsonDecode(jsonEncode(_document.toJson())),
    );

    expect(decoded.version, MathScratchpadDocument.currentVersion);
    expect(decoded.strokes.single.points.single.x, closeTo(1.23, 0.01));
    expect(decoded.strokes.single.points.single.y, closeTo(-5.68, 0.01));
    expect(decoded.scale, closeTo(1.2346, 0.0001));
    expect(decoded.translateX, closeTo(12.35, 0.01));
    expect(
      () => MathScratchpadDocument.fromJson({'version': 99}),
      throwsFormatException,
    );
    expect(
      () => MathScratchpadDocument.fromJson({
        'version': 1,
        'scale': 1,
        'translateX': 0,
        'translateY': 0,
        'strokes': [
          {
            'id': 'bad',
            'color': 'ink',
            'width': 3,
            'points': [
              <double>[double.infinity, 0],
            ],
          },
        ],
      }),
      throwsFormatException,
    );
  });

  test('单题历史草稿损坏时保留题目记录并标记草稿不可读', () {
    final record = ProblemRecord.fromJson({
      'q': '2 + 3 = ?',
      'a': '5',
      'u': '5',
      'c': true,
      'scratchpad': {'version': 99},
    });
    expect(record.problemText, '2 + 3 = ?');
    expect(record.scratchpad, isNull);
    expect(record.scratchpadInvalid, isTrue);
  });

  test('旧续练草稿可读，新草稿按题号保留笔迹', () {
    final base = <String, dynamic>{
      'sessionId': 'session',
      'startedAt': DateTime(2026).toIso8601String(),
      'elapsedMilliseconds': 100,
      'index': 0,
      'input': '',
      'request': const MathPracticeRequest(
        grade: 1,
        semester: '上',
        count: 2,
        difficulty: DifficultyLevel.medium,
      ).toJson(),
      'problems': [_problem.toJson(), _problem.toJson()],
      'records': <dynamic>[],
    };
    const codec = MathPracticeDraftCodec();
    expect(codec.decode(base, profileId: 'default').state.scratchpads, isEmpty);

    final state = MathPracticeState(
      request: const MathPracticeRequest(
        grade: 1,
        semester: '上',
        count: 2,
        difficulty: DifficultyLevel.medium,
      ),
      sessionId: 'session',
      startedAt: DateTime(2026),
      problems: [_problem, _problem],
      scratchpads: {1: _document},
      ready: true,
    );
    final encoded = codec.encode(state, 100);
    final restored = codec.decode(encoded, profileId: 'default').state;
    expect(restored.scratchpads.keys.toList(), [1]);
    expect(restored.scratchpads[1]!.strokes.single.id, 'stroke-1');
    expect(
      () => codec.decode({
        ...encoded,
        'scratchpads': {'2': _document.toJson()},
      }, profileId: 'default'),
      throwsFormatException,
    );
  });

  test('未完成检查点剔除画布，完成历史才按原题号并入', () {
    final request = const MathPracticeRequest(
      grade: 1,
      semester: '上',
      count: 2,
      difficulty: DifficultyLevel.medium,
    );
    final records = [
      const ProblemRecord(
        problemText: '2 + 3 = ?',
        answerText: '5',
        userAnswer: '5',
        isCorrect: true,
      ),
    ];
    MathPracticeSnapshot snapshot({DateTime? completedAt}) =>
        MathPracticeSnapshot(
          sessionId: 'session',
          profileId: 'default',
          request: request,
          startedAt: DateTime(2026),
          capturedAt: DateTime(2026, 1, 1, 0, 1),
          completedAt: completedAt,
          durationSeconds: 10,
          bestStreak: 1,
          problems: [_problem, _problem],
          records: records,
          scratchpads: {0: _document},
        );

    final checkpoint = snapshot().toSession(isComplete: false);
    expect(checkpoint.problemRecords.single.scratchpad, isNull);
    final completed = snapshot(completedAt: DateTime(2026, 1, 1, 0, 1))
        .toSession(isComplete: true);
    expect(
      completed.problemRecords.single.scratchpad!.strokes.single.id,
      'stroke-1',
    );
  });
}
