import 'dart:convert';

/// 作答快照的唯一编解码入口。旧活动没有明细，不能据总分补造错句。
class PoemPracticeDetails {
  static const choiceQuizType = 'multipleChoice';

  const PoemPracticeDetails({
    required this.mode,
    required this.lines,
    this.targeted = false,
    this.quizType,
    this.score,
    this.rawAnswer,
  });

  final String mode;
  final List<PoemLineResult> lines;
  final bool targeted;
  final String? quizType;
  final double? score;
  final String? rawAnswer;

  String encode() => jsonEncode(toJson());

  Map<String, dynamic> toJson() => {
    'v': 2,
    'mode': mode,
    'targeted': targeted,
    'quizType': quizType,
    'score': score,
    'rawAnswer': rawAnswer,
    'lines': lines.map((line) => line.toJson()).toList(),
  };

  static PoemPracticeDetails? decode(String? json) {
    if (json == null) return null;
    final value = jsonDecode(json);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('诗词作答明细必须是对象');
    }
    return PoemPracticeDetails.fromJson(value);
  }

  factory PoemPracticeDetails.fromJson(Map<String, dynamic> json) {
    final score = json['score'];
    if ((json['v'] != 1 && json['v'] != 2) ||
        json['mode'] is! String ||
        (json['mode'] as String).isEmpty ||
        json['targeted'] is! bool ||
        json['lines'] is! List ||
        (json['quizType'] != null &&
            (json['quizType'] is! String ||
                (json['quizType'] as String).isEmpty)) ||
        (score != null &&
            (score is! num || !score.isFinite || score < 0 || score > 1)) ||
        (json['rawAnswer'] != null && json['rawAnswer'] is! String)) {
      throw const FormatException('无效的诗词作答明细');
    }
    return PoemPracticeDetails(
      mode: json['mode'] as String,
      targeted: json['targeted'] as bool,
      quizType: json['quizType'] as String?,
      score: (score as num?)?.toDouble(),
      rawAnswer: json['rawAnswer'] as String?,
      lines: (json['lines'] as List<dynamic>).map((value) {
        if (value is! Map<String, dynamic>) {
          throw const FormatException('无效的诗句作答');
        }
        return PoemLineResult.fromJson(value);
      }).toList(),
    );
  }
}

class PoemLineResult {
  const PoemLineResult({
    required this.lineIndex,
    required this.lineText,
    required this.expected,
    required this.answer,
    required this.passed,
    this.wholeLine = true,
    this.hintUsed = false,
    this.wrongAttempts = 0,
    this.wrongAnswers = const [],
    this.unverifiedCharacterIndices = const [],
    this.manuallyContinuedCharacterIndices = const [],
  });

  final int lineIndex;
  final String lineText;
  final String expected;
  final String answer;
  final bool passed;
  final bool wholeLine;
  final bool hintUsed;
  final int wrongAttempts;
  final List<String> wrongAnswers;

  /// Handwritten character slots that could not be verified from their strokes.
  /// The answer string is empty for these snapshots because no OCR result exists.
  final List<int> unverifiedCharacterIndices;

  /// Character slots explicitly advanced with “就这样” after failed checking.
  final List<int> manuallyContinuedCharacterIndices;

  Map<String, dynamic> toJson() => {
    'lineIndex': lineIndex,
    'lineText': lineText,
    'expected': expected,
    'answer': answer,
    'passed': passed,
    'wholeLine': wholeLine,
    'hintUsed': hintUsed,
    'wrongAttempts': wrongAttempts,
    'wrongAnswers': wrongAnswers,
    'unverifiedCharacterIndices': unverifiedCharacterIndices,
    'manuallyContinuedCharacterIndices': manuallyContinuedCharacterIndices,
  };

  factory PoemLineResult.fromJson(Map<String, dynamic> json) {
    final unverifiedCharacterIndices =
        json.containsKey('unverifiedCharacterIndices')
        ? json['unverifiedCharacterIndices']
        : const <int>[];
    final manuallyContinuedCharacterIndices =
        json.containsKey('manuallyContinuedCharacterIndices')
        ? json['manuallyContinuedCharacterIndices']
        : const <int>[];
    if (json['lineIndex'] is! int ||
        (json['lineIndex'] as int) < 0 ||
        json['lineText'] is! String ||
        json['expected'] is! String ||
        json['answer'] is! String ||
        json['passed'] is! bool ||
        json['wholeLine'] is! bool ||
        json['hintUsed'] is! bool ||
        json['wrongAttempts'] is! int ||
        (json['wrongAttempts'] as int) < 0 ||
        json['wrongAnswers'] is! List ||
        !(json['wrongAnswers'] as List<dynamic>).every(
          (value) => value is String,
        ) ||
        unverifiedCharacterIndices is! List ||
        !unverifiedCharacterIndices.every(
          (value) => value is int && value >= 0,
        ) ||
        unverifiedCharacterIndices.toSet().length !=
            unverifiedCharacterIndices.length ||
        manuallyContinuedCharacterIndices is! List ||
        !manuallyContinuedCharacterIndices.every(
          (value) => value is int && value >= 0,
        ) ||
        manuallyContinuedCharacterIndices.toSet().length !=
            manuallyContinuedCharacterIndices.length) {
      throw const FormatException('无效的诗句作答');
    }
    return PoemLineResult(
      lineIndex: json['lineIndex'] as int,
      lineText: json['lineText'] as String,
      expected: json['expected'] as String,
      answer: json['answer'] as String,
      passed: json['passed'] as bool,
      wholeLine: json['wholeLine'] as bool,
      hintUsed: json['hintUsed'] as bool,
      wrongAttempts: json['wrongAttempts'] as int,
      wrongAnswers: (json['wrongAnswers'] as List<dynamic>).cast<String>(),
      unverifiedCharacterIndices: unverifiedCharacterIndices.cast<int>(),
      manuallyContinuedCharacterIndices: manuallyContinuedCharacterIndices
          .cast<int>(),
    );
  }
}

/// 所有练习共用非空行编号；保留纯标点行的位置，避免索引移位。
List<String> poemPracticeLines(String content) => content
    .split('\n')
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty)
    .toList();

String normalizePoemAnswer(String text) =>
    text.replaceAll(RegExp(r'[\s\p{P}]', unicode: true), '');

/// 仅去掉包围整个识别结果的排版标记，不提取候选字或猜测答案。
String normalizePoemOcrText(String raw) {
  var text = raw.trim();
  for (final delimiter in [r'$$', r'$', '\x60']) {
    if (text.length >= delimiter.length * 2 &&
        text.startsWith(delimiter) &&
        text.endsWith(delimiter)) {
      text = text
          .substring(delimiter.length, text.length - delimiter.length)
          .trim();
      break;
    }
  }
  final wrapper = RegExp(r'^\\(?:text|mathrm|mathbf|textbf)\{([^{}]*)\}$')
      .firstMatch(text);
  return normalizePoemAnswer(wrapper?.group(1) ?? text);
}

/// A dictation line passes only on an exact answer with no unverified ink or
/// manually continued character.
bool poemDictationLinePasses({
  required List<String> expectedCharacters,
  required List<String> answerCharacters,
  bool hasUnverifiedCharacters = false,
  bool hasManuallyContinuedCharacters = false,
}) {
  if (hasUnverifiedCharacters || hasManuallyContinuedCharacters) return false;
  if (expectedCharacters.length != answerCharacters.length) return false;
  for (var i = 0; i < expectedCharacters.length; i++) {
    if (expectedCharacters[i] != answerCharacters[i]) return false;
  }
  return true;
}

/// 仅完整逐句听写通过可清除旧错句；部分填空答对不证明整句已掌握。
List<PoemLineResult> unresolvedPoemLines(
  Iterable<PoemPracticeDetails> history,
) {
  final unresolved = <int, PoemLineResult>{};
  for (final details in history) {
    for (final line in details.lines) {
      if (!line.passed || line.hintUsed || line.wrongAttempts > 0) {
        unresolved[line.lineIndex] = line;
      } else if (line.wholeLine && details.mode == 'dictation') {
        unresolved.remove(line.lineIndex);
      }
    }
  }
  return unresolved.values.toList()
    ..sort((a, b) => a.lineIndex.compareTo(b.lineIndex));
}
