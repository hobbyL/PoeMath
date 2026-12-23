import 'dart:convert';

import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/domain/english_practice.dart';

/// Only the continuously completed, compatible prefix unlocks later lessons.
int initiationCompleted(
  EnglishInitiationCourse course,
  EnglishProgress progress,
) {
  var count = 0;
  for (final lesson in course.lessons) {
    if (!initiationLessonFinished(course, progress, lesson)) break;
    count++;
  }
  return count;
}

int initiationCompletedSteps(
  EnglishInitiationCourse course,
  EnglishProgress progress,
  InitiationLesson lesson,
) {
  final state = progress.lessonStates[lesson.id];
  if (state == null || state.fingerprint != course.fingerprint(lesson)) {
    return 0;
  }
  var count = 0;
  for (final step in lesson.steps) {
    if (count >= state.completedSteps.length ||
        state.completedSteps[count] != step.id) {
      break;
    }
    count++;
  }
  return count;
}

bool initiationLessonFinished(
  EnglishInitiationCourse course,
  EnglishProgress progress,
  InitiationLesson lesson,
) =>
    progress.lessonStates[lesson.id]?.finishedAt != null &&
    initiationCompletedSteps(course, progress, lesson) == lesson.steps.length;

bool initiationUnlocked(
  EnglishInitiationCourse course,
  EnglishProgress progress,
  InitiationLesson lesson,
) => course.lessons.indexOf(lesson) <= initiationCompleted(course, progress);

InitiationLesson? initiationContinue(
  EnglishInitiationCourse course,
  EnglishProgress progress,
) {
  final index = initiationCompleted(course, progress);
  return index == course.lessons.length ? null : course.lessons[index];
}

EnglishQuestion initiationQuestion(
  EnglishInitiationCourse course,
  InitiationQuestion question, {
  String? voiceKey,
}) {
  final original = course
      .lesson(question.sourceLessonId)!
      .questions
      .firstWhere((q) => q.id == question.evidenceKey);
  final snapshot = jsonEncode({
    'version': 1,
    'question': original.toJson(),
    'materials': [
      for (final id in original.sourceRefs) course.items[id]!.toJson(),
    ],
    if (question.audioRequired) 'voiceKey': voiceKey,
  });
  final target = EnglishTarget(
    id: original.id,
    kind: EnglishTargetKind.activity,
    text: original.prompt,
    meaning: snapshot,
    sources: const [],
    origin: 'builtinInitiation',
  );
  return EnglishQuestion(
    id: question.id,
    lessonId: question.sourceLessonId,
    target: target,
    kind: question.audioRequired
        ? EnglishPracticeKind.listening
        : question.sequence
        ? EnglishPracticeKind.sentence
        : EnglishPracticeKind.original,
    prompt: question.prompt,
    options: question.options.keys.toList(),
    answers: [jsonEncode(question.answerOptionIds)],
    audioText: question.audioRequired
        ? question.sourceRefs.map((r) => course.items[r]!.text).join(' ')
        : null,
    voiceKey: question.audioRequired ? voiceKey : null,
  );
}

/// Portable evidence from the time of answering, independent of current assets.
class InitiationQuestionSnapshot {
  InitiationQuestionSnapshot._(this.question, this.materials);
  final InitiationQuestion question;
  final List<InitiationText> materials;

  static InitiationQuestionSnapshot? read(EnglishQuestion saved) {
    if (saved.target.origin != 'builtinInitiation') return null;
    try {
      final j = englishObject(jsonDecode(saved.target.meaning));
      if (j['version'] != 1) return null;
      final question = InitiationQuestion.fromJson(j['question']);
      final materials = englishList(
        j['materials'],
        InitiationText.fromJson,
        max: 100,
      );
      if (question.id != saved.target.id ||
          question.prompt != saved.prompt ||
          question.options.length != saved.options.length ||
          materials.length != question.sourceRefs.length ||
          materials.indexed.any((e) => e.$2.id != question.sourceRefs[e.$1])) {
        return null;
      }
      return InitiationQuestionSnapshot._(question, materials);
    } on FormatException {
      // Earlier draft records stored a digest rather than readable evidence.
      return null;
    }
  }

  /// Review copies have different option IDs but keep the original order.
  String? answerText(EnglishQuestion saved, String raw) {
    try {
      final ids = englishList(jsonDecode(raw), englishString, max: 30);
      if (ids.isEmpty || ids.any((id) => !saved.options.contains(id))) {
        return null;
      }
      final texts = question.options.values.toList();
      return ids.map((id) => texts[saved.options.indexOf(id)]).join(' → ');
    } on FormatException {
      return null;
    }
  }
}

Set<String> initiationReviewKeys(
  EnglishInitiationCourse course,
  EnglishProgress progress,
  DateTime now, {
  bool retry = false,
  String? voiceKey,
}) {
  final latest = <String, EnglishAnswer>{};
  for (final attempt in progress.attempts) {
    for (final answer in attempt.answers) {
      if (!answer.skipped) latest[answer.question.recordKey] = answer;
    }
  }
  return {
    for (final lesson in course.lessons)
      if (initiationUnlocked(course, progress, lesson))
        for (final q in lesson.questions.where((q) => q.evidenceKey == q.id))
          if (!q.audioRequired || voiceKey != null)
            for (final canonical in [
              initiationQuestion(course, q, voiceKey: voiceKey),
            ])
              if (progress.reviews[canonical.recordKey]?.fingerprint ==
                      canonical.target.fingerprint &&
                  (!q.audioRequired ||
                      latest[canonical.recordKey]?.question.voiceKey ==
                          voiceKey) &&
                  (retry
                      ? latest[canonical.recordKey]?.correct == false
                      : progress.reviews[canonical.recordKey]?.nextDay !=
                                null &&
                            progress.reviews[canonical.recordKey]!.nextDay!
                                    .compareTo(englishDay(now)) <=
                                0))
                canonical.recordKey,
  };
}
