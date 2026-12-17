import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/poem_practice_details.dart';

void main() {
  test('单字识别允许完整的排版标记，保留多字和相互矛盾的答案', () {
    for (final text in [
      '知。',
      '**知**',
      r'$$ 知 $$',
      r'$\text{知}$',
      r'\mathrm{知}',
    ]) {
      expect(normalizePoemOcrText(text), '知');
    }
    for (final text in ['知。知', r'$$ 知道 $$', '知\n日', '识别为知', '知 + 1']) {
      expect(normalizePoemOcrText(text).length, greaterThan(1));
    }
  });

  test('诗词听写仅精确答案且所有手写字均已核验时通过', () {
    expect(
      poemDictationLinePasses(
        expectedCharacters: ['床', '前', '明'],
        answerCharacters: ['床', '前', '明'],
      ),
      isTrue,
    );
    expect(
      poemDictationLinePasses(
        expectedCharacters: ['床', '前', '明'],
        answerCharacters: ['床', '店', '明'],
      ),
      isFalse,
    );
    expect(
      poemDictationLinePasses(
        expectedCharacters: ['床'],
        answerCharacters: ['床'],
        hasUnverifiedCharacters: true,
      ),
      isFalse,
    );
    expect(
      poemDictationLinePasses(
        expectedCharacters: ['床'],
        answerCharacters: ['床'],
        hasManuallyContinuedCharacters: true,
      ),
      isFalse,
    );
  });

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

  test('手写未核验字位可往返保存，旧诗句明细默认为空列表', () {
    const details = PoemPracticeDetails(
      mode: 'dictation',
      lines: [
        PoemLineResult(
          lineIndex: 2,
          lineText: '床前明月光',
          expected: '床前明月光',
          answer: '',
          passed: false,
          unverifiedCharacterIndices: [0, 4],
          manuallyContinuedCharacterIndices: [4],
        ),
      ],
    );

    final decoded = PoemPracticeDetails.decode(details.encode())!;
    expect(decoded.lines.single.answer, isEmpty);
    expect(decoded.lines.single.passed, isFalse);
    expect(decoded.lines.single.unverifiedCharacterIndices, [0, 4]);
    expect(decoded.lines.single.manuallyContinuedCharacterIndices, [4]);

    final oldLine = PoemLineResult.fromJson({
      'lineIndex': 0,
      'lineText': '床前明月光',
      'expected': '床前明月光',
      'answer': '床前明月光',
      'passed': true,
      'wholeLine': true,
      'hintUsed': false,
      'wrongAttempts': 0,
      'wrongAnswers': <String>[],
    });
    expect(oldLine.unverifiedCharacterIndices, isEmpty);
    expect(oldLine.manuallyContinuedCharacterIndices, isEmpty);
  });

  test('手写未核验字位拒绝负数和重复项', () {
    final line = {
      'lineIndex': 0,
      'lineText': '床前',
      'expected': '床前',
      'answer': '',
      'passed': false,
      'wholeLine': true,
      'hintUsed': false,
      'wrongAttempts': 0,
      'wrongAnswers': <String>[],
    };
    for (final indices in [
      [-1],
      [0, 0],
    ]) {
      expect(
        () => PoemLineResult.fromJson({
          ...line,
          'unverifiedCharacterIndices': indices,
        }),
        throwsFormatException,
      );
    }
  });
}
