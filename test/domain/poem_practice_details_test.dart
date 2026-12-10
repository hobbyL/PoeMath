import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/poem_practice_details.dart';

void main() {
  test('版本 2 保存并还原 quiz subtype', () {
    const details = PoemPracticeDetails(
      mode: 'quiz',
      quizType: PoemPracticeDetails.choiceQuizType,
      lines: [],
    );

    final encoded = details.encode();
    final json = jsonDecode(encoded) as Map<String, dynamic>;
    final decoded = PoemPracticeDetails.decode(encoded)!;

    expect(json['v'], 2);
    expect(json['quizType'], 'multipleChoice');
    expect(decoded.mode, 'quiz');
    expect(decoded.quizType, PoemPracticeDetails.choiceQuizType);
  });

  test('旧版本 1 明细仍可读取，但题型信息保持未知', () {
    final decoded = PoemPracticeDetails.decode(
      jsonEncode({
        'v': 1,
        'mode': 'quiz',
        'targeted': false,
        'score': 0.5,
        'rawAnswer': null,
        'lines': <dynamic>[],
      }),
    )!;

    expect(decoded.mode, 'quiz');
    expect(decoded.quizType, isNull);
    expect(decoded.score, 0.5);
  });

  test('非字符串或空 quiz subtype 视为损坏明细', () {
    for (final quizType in [3, '']) {
      expect(
        () => PoemPracticeDetails.fromJson({
          'v': 2,
          'mode': 'quiz',
          'targeted': false,
          'quizType': quizType,
          'score': null,
          'rawAnswer': null,
          'lines': <dynamic>[],
        }),
        throwsFormatException,
      );
    }
  });
}
