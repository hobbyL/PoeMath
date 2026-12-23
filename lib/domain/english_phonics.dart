import 'dart:convert';
import 'dart:math';

import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/textbook_course.dart'
    show textbookTextDigest;
import 'package:poemath/domain/english_practice.dart';

/// Canonical questions are reconstructed before saving; page results are not trusted.
List<EnglishQuestion> buildPhonicsQuestions(
  EnglishPhonicsCourse course,
  PhonicsLesson lesson, {
  bool listening = false,
  String? voiceKey,
  Set<String>? keys,
}) {
  final result = <EnglishQuestion>[];
  void add({
    required String id,
    required EnglishPracticeKind kind,
    required String prompt,
    required List<String> options,
    required String answer,
    required String explanation,
    required String contentFingerprint,
    String? audio,
  }) {
    final target = EnglishTarget(
      id: 'phonics-$id',
      kind: EnglishTargetKind.exercise,
      text: prompt,
      meaning: explanation,
      role: contentFingerprint,
      sources: const [],
      origin: 'builtinPhonics',
      options: kind == EnglishPracticeKind.spelling ? const [] : options,
      answers: [answer],
      exerciseKind: kind == EnglishPracticeKind.spelling
          ? EnglishExerciseKind.fillBlank
          : EnglishExerciseKind.choice,
    ).approve();
    final shuffled = [...options]
      ..shuffle(
        Random('$id/${lesson.id}'.codeUnits.fold<int>(0, (a, b) => a * 31 + b)),
      );
    final question = EnglishQuestion(
      id: '${lesson.id}/$id',
      lessonId: lesson.id,
      target: target,
      kind: kind,
      prompt: prompt,
      options: shuffled,
      answers: [answer],
      audioText: audio,
      voiceKey: audio == null ? null : voiceKey,
    );
    if (keys == null || keys.contains(question.recordKey)) result.add(question);
  }

  add(
    id: 'sound',
    kind: EnglishPracticeKind.original,
    prompt: lesson.soundPrompt,
    options: lesson.soundOptions,
    answer: lesson.soundAnswer,
    explanation: lesson.soundExplanation,
    contentFingerprint: textbookTextDigest(
      jsonEncode([
        lesson.soundPrompt,
        lesson.soundOptions,
        lesson.soundAnswer,
        lesson.soundExplanation,
      ]),
    ),
  );
  for (final word in lesson.words) {
    final fingerprint = course.fingerprint(lesson, word);
    add(
      id: '${word.text}-meaning',
      kind: EnglishPracticeKind.meaning,
      prompt: word.text,
      options: [
        word.meaning,
        ...lesson.words
            .where((w) => w.meaning != word.meaning)
            .map((w) => w.meaning)
            .toSet()
            .take(3),
      ],
      answer: word.meaning,
      explanation: '${word.text}：${word.meaning}。',
      contentFingerprint: fingerprint,
    );
    add(
      id: '${word.text}-spelling',
      kind: EnglishPracticeKind.spelling,
      prompt: word.meaning,
      options: word.text.split(''),
      answer: word.text,
      explanation:
          '${word.segments.map((id) => course.rules[id]!.letters).join(' + ')} → ${word.text}（${word.meaning}）。',
      contentFingerprint: fingerprint,
    );
    if (listening && voiceKey != null) {
      add(
        id: '${word.text}-listening',
        kind: EnglishPracticeKind.listening,
        prompt: '听示范，选出听到的单词。',
        options: lesson.words.map((w) => w.text).toList(),
        answer: word.text,
        explanation: '听到的是 ${word.text}（${word.meaning}）。',
        contentFingerprint: textbookTextDigest(
          jsonEncode([fingerprint, voiceKey]),
        ),
        audio: word.text,
      );
    }
  }
  add(
    id: 'reading',
    kind: EnglishPracticeKind.original,
    prompt: lesson.readingPrompt,
    options: lesson.readingOptions,
    answer: lesson.readingAnswer,
    explanation: lesson.readingExplanation,
    contentFingerprint: textbookTextDigest(
      jsonEncode([
        lesson.reading,
        lesson.readingMeaning,
        lesson.readingPrompt,
        lesson.readingOptions,
        lesson.readingAnswer,
        lesson.readingExplanation,
        lesson.supportWords,
      ]),
    ),
  );
  return List.unmodifiable(result);
}

String phonicsQuestionLabel(EnglishQuestion question) =>
    switch (question.kind) {
      EnglishPracticeKind.original =>
        question.target.id == 'phonics-reading' ? '短句理解' : '字音辨认',
      _ => question.kind.label,
    };
