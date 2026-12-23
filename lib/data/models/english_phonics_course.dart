import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/textbook_course.dart'
    show textbookContentDigest, textbookTextDigest;

/// Built-in curriculum identity is independent of any imported PDF.
final englishPhonicsCourseId = textbookTextDigest(
  'poemath:builtin:english-phonics',
);
const englishPhonicsEdition = 'phonics-v1';

class PhonicsRule {
  PhonicsRule.fromJson(Map<String, dynamic> json)
    : id = englishString(json['id'], max: 80),
      letters = englishString(json['letters'], max: 12),
      ipa = englishString(json['ipa'], empty: true, max: 30),
      phones = englishList(json['phones'], (v) => englishString(v, max: 8)),
      note = englishString(json['note'], max: 300);
  final String id, letters, ipa, note;
  final List<String> phones;
}

class PhonicsWord {
  PhonicsWord.fromJson(Map<String, dynamic> json)
    : text = englishString(json['text'], max: 30),
      meaning = englishString(json['meaning'], max: 100),
      segments = englishList(
        json['segments'],
        (v) => englishString(v, max: 80),
      ),
      pronunciation = englishList(
        json['pronunciation'],
        (v) => englishString(v, max: 8),
      );
  final String text, meaning;
  final List<String> segments;
  final List<String> pronunciation;
  String get fingerprint => textbookContentDigest({
    'text': text,
    'meaning': meaning,
    'segments': segments,
  });
}

class PhonicsLesson {
  PhonicsLesson.fromJson(Map<String, dynamic> json)
    : id = englishString(json['id'], max: 80),
      unitId = englishString(json['unitId'], max: 80),
      unitTitle = englishString(json['unitTitle'], max: 100),
      title = englishString(json['title'], max: 100),
      goal = englishString(json['goal'], max: 500),
      review = json['review'] == true,
      introduces = englishList(
        json['introduces'],
        (v) => englishString(v, max: 80),
      ),
      prerequisites = englishList(
        json['prerequisites'],
        (v) => englishString(v, max: 80),
      ),
      words = englishList(
        json['words'],
        (v) => PhonicsWord.fromJson(englishObject(v)),
      ),
      soundPrompt = englishString(json['soundPrompt'], max: 500),
      soundOptions = englishList(
        json['soundOptions'],
        (v) => englishString(v, max: 50),
      ),
      soundAnswer = englishString(json['soundAnswer'], max: 50),
      soundExplanation = englishString(json['soundExplanation'], max: 500),
      reading = englishString(json['reading'], max: 1000),
      readingMeaning = englishString(json['readingMeaning'], max: 500),
      supportWords = englishObject(json['supportWords'])
          .map((k, v) => MapEntry(k, englishString(v, max: 100))),
      readingPrompt = englishString(json['readingPrompt'], max: 500),
      readingOptions = englishList(
        json['readingOptions'],
        (v) => englishString(v, max: 100),
      ),
      readingAnswer = englishString(json['readingAnswer'], max: 100),
      readingExplanation = englishString(json['readingExplanation'], max: 500);

  final String id, unitId, unitTitle, title, goal;
  final bool review;
  final List<String> introduces, prerequisites;
  final List<PhonicsWord> words;
  final String soundPrompt, soundAnswer, soundExplanation;
  final List<String> soundOptions;
  final String reading,
      readingMeaning,
      readingPrompt,
      readingAnswer,
      readingExplanation;
  final List<String> readingOptions;
  final Map<String, String> supportWords;
  PhonicsWord? word(String? text) =>
      words.where((w) => w.text == text).firstOrNull;
}

class EnglishPhonicsCourse {
  EnglishPhonicsCourse.fromJson(Object? raw) {
    final json = englishObject(raw);
    if (json['schemaVersion'] != 1 ||
        json['editionId'] != englishPhonicsEdition) {
      throw const FormatException('拼读课程版本无效');
    }
    version = englishInt(json['contentVersion'], min: 1);
    final entries = englishList(
      json['rules'],
      (v) => PhonicsRule.fromJson(englishObject(v)),
    );
    rules = Map.unmodifiable({for (final rule in entries) rule.id: rule});
    lessons = englishList(
      json['lessons'],
      (v) => PhonicsLesson.fromJson(englishObject(v)),
      max: 200,
    );
    if (rules.length != entries.length || lessons.isEmpty) {
      throw const FormatException('拼读课程规则重复或课时为空');
    }
    final seenLessons = <String>{},
        seenRules = <String>{},
        seenWords = <String>{};
    for (final lesson in lessons) {
      if (seenLessons.contains(lesson.id) ||
          lesson.prerequisites.any((id) => !seenLessons.contains(id)) ||
          lesson.introduces.any(
            (id) => !rules.containsKey(id) || seenRules.contains(id),
          ) ||
          lesson.words.length < 4 ||
          lesson.words.map((w) => w.text).toSet().length !=
              lesson.words.length) {
        throw FormatException('拼读课时依赖或词表无效：${lesson.id}');
      }
      seenLessons.add(lesson.id);
      seenRules.addAll(lesson.introduces);
      for (final word in lesson.words) {
        if (!RegExp(r'^[a-z]+$').hasMatch(word.text) ||
            word.segments.isEmpty ||
            word.segments.any((id) => !seenRules.contains(id)) ||
            word.segments.map((id) => rules[id]!.letters).join() != word.text ||
            word.segments.expand((id) => rules[id]!.phones).join(' ') !=
                word.pronunciation.join(' ')) {
          throw FormatException('拼读分段或先修无效：${lesson.id}/${word.text}');
        }
        if (lesson.review && !seenWords.contains(word.text)) {
          throw FormatException('复习课引入未学词：${word.text}');
        }
      }
      if (lesson.review && lesson.introduces.isNotEmpty) {
        throw const FormatException('复习课不能引入新规则');
      }
      seenWords.addAll(lesson.words.map((w) => w.text));
      void choice(List<String> options, String answer) {
        if (options.length < 2 ||
            options.toSet().length != options.length ||
            !options.contains(answer)) {
          throw FormatException('拼读练习选项或答案无效：${lesson.id}');
        }
      }

      choice(lesson.soundOptions, lesson.soundAnswer);
      choice(lesson.readingOptions, lesson.readingAnswer);
      final readingWords = RegExp(r'[A-Za-z]+')
          .allMatches(lesson.reading)
          .map((m) => m[0]!.toLowerCase())
          .toSet();
      if (readingWords.any(
            (word) =>
                !seenWords.contains(word) &&
                !lesson.supportWords.containsKey(word),
          ) ||
          lesson.supportWords.keys.any(
            (word) => !readingWords.contains(word),
          )) {
        throw FormatException('短句中的辅助词未标注：${lesson.id}');
      }
    }
    if (seenRules.length != rules.length) {
      throw const FormatException('存在未安排教学的拼读规则');
    }
  }
  late final int version;
  late final Map<String, PhonicsRule> rules;
  late final List<PhonicsLesson> lessons;
  PhonicsLesson? lesson(String? id) =>
      lessons.where((l) => l.id == id).firstOrNull;
  String fingerprint(PhonicsLesson lesson, PhonicsWord word) =>
      textbookContentDigest({
        'edition': englishPhonicsEdition,
        'word': word.fingerprint,
        'rules': [
          for (final id in word.segments)
            {
              'id': id,
              'letters': rules[id]!.letters,
              'ipa': rules[id]!.ipa,
              'phones': rules[id]!.phones,
              'note': rules[id]!.note,
            },
        ],
      });
}
