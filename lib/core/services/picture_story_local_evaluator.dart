import 'package:poemath/core/utils/picture_story_answer_validation.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';
import 'package:poemath/data/models/picture_story_prompt.dart';

/// 只使用题目已保存的画面事实和答案文字，不读取图片或调用网络。
class PictureStoryLocalEvaluator {
  const PictureStoryLocalEvaluator._();

  static const _legacyStopPhrases = {
    '一个',
    '一只',
    '一个人',
    '孩子',
    '小朋友',
    '人物',
    '画面',
    '图片',
    '东西',
    '正在',
    '这里',
    '那里',
    '他们',
    '我们',
    '什么',
    '哪里',
    '然后',
  };

  static final _negationAtEnd = RegExp(
    r'(?:没有(?:把|在|被)?|并不是|不是|并非|无法|不在|没在|未|不|没)$',
  );
  static final _negationAtStart = RegExp(
    r'^(?:并不是|不是|并非|没有(?:把|在|被)?|不是真的|是假的|不在|没在|未|不|没)',
  );
  static final _negationBeforeOccurrence = RegExp(
    r'(?:并不是|不是|并非|没有(?:把|在|被)?|无法|不在|没在|未|不|没)[^。！？!?；;，,\n]{0,8}$',
  );
  static final _clauseNegation = RegExp(r'(?:并不是|不是|并非|没有|没在|不在|未|不|没)');
  static final _sentenceSeparators = RegExp(r'[。！？!?；;\n]+');
  static const _factSynonyms = <String, List<String>>{
    '女孩': ['小女孩', '小姑娘', '女孩子'],
    '男孩': ['小男孩儿', '小男孩', '男孩子'],
    '袋子': ['绿色购物袋', '购物袋', '手提袋'],
    '拿着': ['举起', '举着', '拿起', '提着', '拎着', '抱着'],
    '给': ['递给', '送给', '交给'],
    '接': ['接过', '接住', '在接'],
    '旁边': ['一旁', '身边'],
    '妈妈': ['母亲'],
    '爸爸': ['父亲'],
  };

  static String evaluate({
    required PictureStoryPrompt prompt,
    required String answer,
  }) {
    final validation = PictureStoryAnswerValidation.inspect(answer);
    if (validation.readiness == PictureStoryAnswerReadiness.empty ||
        validation.readiness == PictureStoryAnswerReadiness.tooLong) {
      return _encode(
        prompt: prompt,
        answer: answer,
        status: PictureStoryAchievementStatus.notMet,
        summary: validation.readiness == PictureStoryAnswerReadiness.empty
            ? '还没有可检查的表达。请先写下或录入一段内容。'
            : '表达超过 6000 字，请精简后再完成练习。',
        evidence: '',
        reason: '本地验收需要一段有效长度的文字。',
      );
    }

    final facts = _factsFor(prompt);
    if (facts.isEmpty) {
      return _encode(
        prompt: prompt,
        answer: answer,
        status: PictureStoryAchievementStatus.pending,
        summary: '这道题没有保存足够的画面事实，暂时无法进行本地验收。',
        evidence: '',
        reason: '请补充观察提示或重新生成这道题后再完成。',
      );
    }

    final repetitive = _isMechanicalRepetition(answer);
    final match = repetitive ? null : _findMatch(answer, facts);
    if (match != null) {
      return _encode(
        prompt: prompt,
        answer: answer,
        status: PictureStoryAchievementStatus.met,
        summary: '你说到了题图中的具体内容，符合达标要求。漏答其他引导题不会影响达标。',
        evidence: _evidenceFor(answer, match),
        reason: '匹配到题目保存的画面事实或动作“${match.fact}”。',
      );
    }

    return _encode(
      prompt: prompt,
      answer: answer,
      status: PictureStoryAchievementStatus.notMet,
      summary: repetitive
          ? '回答里有明显重复，暂时无法据此确认画面内容。可以补充一条题目事实，例如：“${facts.first.fact}”。'
          : '本地规则暂时没能把你的说法和题目事实对应起来。题目记录的一条具体事实是：“${facts.first.fact}”。可以核对题图后补充一句更明确的描述。漏答其他引导题不会影响达标。',
      evidence: '',
      reason: repetitive ? '重复内容不能作为画面事实依据。' : '本地规则未在表达中找到对应的画面事实或动作。',
    );
  }

  static String _encode({
    required PictureStoryPrompt prompt,
    required String answer,
    required PictureStoryAchievementStatus status,
    required String summary,
    required String evidence,
    required String reason,
  }) {
    final pictureStatus = status == PictureStoryAchievementStatus.met
        ? PictureStoryAssessment.met
        : status == PictureStoryAchievementStatus.notMet
        ? PictureStoryAssessment.developing
        : PictureStoryAssessment.uncertain;
    final evaluation = PictureStoryEvaluation(
      summary: summary,
      dimensions: [
        PictureStoryFeedbackItem(
          id: 'picture',
          status: pictureStatus,
          evidence: evidence,
          reason: reason,
        ),
        const PictureStoryFeedbackItem(
          id: 'response',
          status: PictureStoryAssessment.uncertain,
          evidence: '',
          reason: '本地验收只判断是否说到具体画面事实或动作。',
        ),
        const PictureStoryFeedbackItem(
          id: 'expression',
          status: PictureStoryAssessment.uncertain,
          evidence: '',
          reason: '本地规则不评价表达流畅度。',
        ),
      ],
      questions: [
        for (var index = 0; index < prompt.questions.length; index++)
          PictureStoryFeedbackItem(
            id: '${index + 1}',
            status: PictureStoryAssessment.uncertain,
            evidence: '',
            reason: '引导题允许漏答，不参与整体达标判定。',
            coverage: PictureStoryQuestionCoverage.uncertain,
          ),
      ],
      suggestions: const [],
      achievementStatusOverride: status,
    );
    return evaluation.encode(
      answer: answer,
      prompts: prompt.questions,
      source: 'local',
    );
  }

  static List<_Fact> _factsFor(PictureStoryPrompt prompt) {
    if (prompt.localEvaluationFacts.isNotEmpty) {
      return [
        for (final fact in prompt.localEvaluationFacts)
          _Fact(fact.fact, fact.phrases, explicit: true),
      ];
    }
    final legacySources = <String>[
      ...prompt.sceneFacts,
      ...prompt.reference.split(RegExp(r'[。！？!?；;\n]+')),
    ].map((line) => line.trim()).where((line) => line.isNotEmpty);
    return [
      for (final fact in legacySources)
        _Fact(fact, _legacyPhrases(fact), explicit: false),
    ];
  }

  static List<String> _legacyPhrases(String fact) {
    final normalized = _normalize(fact);
    if (normalized.runes.length < 2) return const [];
    final runes = normalized.runes.toList(growable: false);
    final phrases = <String>{normalized};
    // Existing generated prompts predate explicit variants. Requiring two
    // matching, non-generic chunks limits false positives from one shared word.
    for (var length = 2; length <= 5 && length <= runes.length; length++) {
      for (var start = 0; start + length <= runes.length; start++) {
        final phrase = String.fromCharCodes(runes, start, start + length);
        if (!_legacyStopPhrases.contains(phrase)) phrases.add(phrase);
      }
    }
    return phrases.toList(growable: false);
  }

  static _Match? _findMatch(String answer, List<_Fact> facts) {
    final normalizedAnswer = _normalize(answer);
    for (final fact in facts) {
      final phrases = fact.phrases.map(_normalize).where((p) => p.isNotEmpty);
      final matches = <(String, int)>[];
      for (final phrase in phrases) {
        final position = _affirmedOccurrence(normalizedAnswer, phrase);
        if (position != null) matches.add((phrase, position));
      }
      if (matches.isEmpty) continue;
      if (fact.explicit) {
        return _Match(fact.fact, matches.first.$1, matches.first.$2);
      }
      // A full canonical fact from an old prompt is sufficiently specific on
      // its own. A single short fragment from a legacy fact is not.
      final canonical = _normalize(fact.fact);
      final canonicalMatch = matches
          .where((match) => match.$1 == canonical)
          .firstOrNull;
      if (canonical.runes.length >= 5 && canonicalMatch != null) {
        return _Match(fact.fact, canonicalMatch.$1, canonicalMatch.$2);
      }
      final specificFragments = matches
          .where((match) => match.$1.runes.length >= 2)
          .toList(growable: false);
      if (specificFragments.length >= 2) {
        return _Match(
          fact.fact,
          specificFragments.first.$1,
          specificFragments.first.$2,
        );
      }
    }

    // 口述常会插入量词或换一种说法，完整短语可能不连续。新题的
    // canonical fact 和旧题 sceneFacts 都允许由两个互不重叠的具体片段佐证，
    // 仍按事实逐条匹配。
    for (final fact in facts) {
      for (final sentence in answer.split(_sentenceSeparators)) {
        final normalizedSentence = _normalizeFactText(sentence);
        if (normalizedSentence.isEmpty ||
            _clauseNegation.hasMatch(normalizedSentence)) {
          continue;
        }
        final fragments = <(String, int)>[];
        for (final phrase in _legacyPhrases(_normalizeFactText(fact.fact))) {
          if (phrase.runes.length < 2) continue;
          final position = normalizedSentence.indexOf(phrase);
          if (position >= 0) fragments.add((phrase, position));
        }
        if (fragments.length < 2) continue;

        fragments.sort((left, right) {
          final lengthOrder = right.$1.runes.length.compareTo(
            left.$1.runes.length,
          );
          return lengthOrder != 0 ? lengthOrder : left.$2.compareTo(right.$2);
        });
        final distinctFragments = <(String, int)>[];
        for (final fragment in fragments) {
          final end = fragment.$2 + fragment.$1.length;
          final overlaps = distinctFragments.any((selected) {
            final selectedEnd = selected.$2 + selected.$1.length;
            return fragment.$2 < selectedEnd && selected.$2 < end;
          });
          if (!overlaps) distinctFragments.add(fragment);
          if (distinctFragments.length == 2) break;
        }
        if (distinctFragments.length >= 2) {
          final selected = distinctFragments.first;
          return _Match(
            fact.fact,
            selected.$1,
            selected.$2,
            evidenceText: sentence.trim(),
          );
        }
      }
    }
    return null;
  }

  static int? _affirmedOccurrence(String answer, String phrase) {
    if (phrase.runes.length <= 3 && answer != phrase) return null;
    var start = answer.indexOf(phrase);
    while (start >= 0) {
      final before = answer.substring(start > 12 ? start - 12 : 0, start);
      final end = start + phrase.length;
      final after = answer.substring(
        end,
        end + 4 > answer.length ? answer.length : end + 4,
      );
      if (!_negationAtEnd.hasMatch(before) &&
          !_negationBeforeOccurrence.hasMatch(before) &&
          !_negationAtStart.hasMatch(after)) {
        return start;
      }
      start = answer.indexOf(phrase, start + phrase.length);
    }
    return null;
  }

  static String _evidenceFor(String answer, _Match match) {
    if (match.evidenceText != null) {
      return String.fromCharCodes(match.evidenceText!.runes.take(1000));
    }
    final trimmed = answer.trim();
    if (trimmed.runes.length <= 1000) return trimmed;

    final starts = <int>[];
    final ends = <int>[];
    final normalized = StringBuffer();
    var sourceOffset = 0;
    for (final rune in answer.runes) {
      final character = String.fromCharCode(rune);
      final normalizedCharacter = _normalize(character);
      normalized.write(normalizedCharacter);
      for (var index = 0; index < normalizedCharacter.length; index++) {
        starts.add(sourceOffset);
        ends.add(sourceOffset + character.length);
      }
      sourceOffset += character.length;
    }
    final phrase = _normalize(match.phrase);
    final start = normalized.toString().indexOf(phrase, match.normalizedStart);
    if (start < 0 || start + phrase.length > ends.length) {
      return String.fromCharCodes(trimmed.runes.take(1000));
    }
    return answer.substring(starts[start], ends[start + phrase.length - 1]);
  }

  static bool _isMechanicalRepetition(String answer) {
    final runes = _normalize(answer).runes.toList(growable: false);
    if (runes.length < 4) return false;
    for (var size = 1; size <= 8 && size * 2 <= runes.length; size++) {
      if (runes.length % size != 0 || runes.length ~/ size < 2) continue;
      final prefix = runes.take(size).toList(growable: false);
      var repeated = true;
      for (
        var offset = size;
        offset < runes.length && repeated;
        offset += size
      ) {
        for (var index = 0; index < size; index++) {
          if (runes[offset + index] != prefix[index]) {
            repeated = false;
            break;
          }
        }
      }
      if (repeated) return true;
    }
    return false;
  }

  static String _normalize(String value) => value.toLowerCase().replaceAll(
    RegExp(r'[\s，。！？、；：,.!?;:（）()【】\[\]{}“”‘’"「」『』《》…—\-]+'),
    '',
  );

  static String _normalizeFactText(String value) {
    var result = _normalize(value);
    for (final entry in _factSynonyms.entries) {
      final variants = [...entry.value]
        ..sort((left, right) => right.length.compareTo(left.length));
      for (final variant in variants) {
        result = result.replaceAll(variant, entry.key);
      }
    }
    return result.replaceAll(RegExp(r'(?:一个|一只|一位|正在)'), '');
  }
}

class _Fact {
  const _Fact(this.fact, this.phrases, {required this.explicit});
  final String fact;
  final List<String> phrases;
  final bool explicit;
}

class _Match {
  const _Match(
    this.fact,
    this.phrase,
    this.normalizedStart, {
    this.evidenceText,
  });
  final String fact;
  final String phrase;
  final int normalizedStart;
  final String? evidenceText;
}
