import 'dart:async';
import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/textbook_course.dart'
    show textbookContentDigest, textbookTextDigest;
import 'package:poemath/data/repositories/english_progress_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_phonics.dart';
import 'package:poemath/domain/english_practice.dart';

/// Independent built-in course, sharing the existing portable English record
/// protocol. It never registers a synthetic PDF or calls textbook generation.
class EnglishPhonicsRepository {
  EnglishPhonicsRepository({
    Box<dynamic>? box,
    EnglishRecordingStore? recordings,
    LearningActivityRepository? activities,
  }) : _box = box ?? HiveBoxes.settings,
       _recordings = recordings ?? EnglishRecordingStore(),
       _activities = activities ?? LearningActivityRepository();
  final Box<dynamic> _box;
  final EnglishRecordingStore _recordings;
  final LearningActivityRepository _activities;
  final profileId = ProfileScope.currentId, revision = ProfileScope.revision;
  final _guard = PracticeDraftRepository();
  static final _tails = <String, Future<void>>{};
  String get key => EnglishProgressRepository.keyFor(
    profileId,
    englishPhonicsCourseId,
    englishPhonicsEdition,
  );
  void check() {
    _guard.assertCurrent();
    if (profileId != ProfileScope.currentId ||
        revision != ProfileScope.revision) {
      throw StateError('学习档案已变化，请重新进入拼读课程');
    }
  }

  EnglishProgress load() {
    check();
    final raw = _box.get(key);
    final progress = raw == null
        ? EnglishProgress(
            profileId: profileId,
            bookId: englishPhonicsCourseId,
            editionId: englishPhonicsEdition,
          )
        : EnglishProgress.fromJson(jsonDecode(raw as String));
    if (progress.profileId != profileId ||
        progress.bookId != englishPhonicsCourseId ||
        progress.editionId != englishPhonicsEdition) {
      throw const FormatException('拼读记录归属无效');
    }
    return progress;
  }

  Future<T> _serial<T>(Future<T> Function() action) => _guard.guard(() async {
    final previous = _tails[key];
    final work = () async {
      await previous;
      check();
      return action();
    }();
    final tail = work.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _tails[key] = tail;
    try {
      return await work;
    } finally {
      if (identical(_tails[key], tail)) _tails.remove(key);
    }
  });
  Future<void> _save(EnglishProgress progress) async {
    check();
    EnglishProgress.fromJson(progress.toJson());
    await _box.put(key, jsonEncode(progress.toJson()));
    check();
  }

  Future<void> remember(
    EnglishPhonicsCourse course,
    String lessonId,
    String? wordId,
  ) => _serial(() async {
    final lesson = course.lesson(lessonId);
    if (lesson == null || (wordId != null && lesson.word(wordId) == null)) {
      throw const FormatException('拼读课时或单词已变化');
    }
    final old = load();
    await _save(
      EnglishProgress(
        profileId: profileId,
        bookId: englishPhonicsCourseId,
        editionId: englishPhonicsEdition,
        lastLessonId: lessonId,
        lastTargetId: wordId,
        reviews: old.reviews,
        attempts: old.attempts,
      ),
    );
  });

  Future<void> completePractice(
    EnglishPhonicsCourse course,
    EnglishAttempt submitted, {
    required Set<String> heardKeys,
    String? voiceKey,
  }) => _serial(() async {
    final lesson = course.lesson(submitted.lessonId);
    if (lesson == null || submitted.kind != 'practice') {
      throw const FormatException('拼读练习已变化');
    }
    final canonical = {
      for (final q in buildPhonicsQuestions(
        course,
        lesson,
        listening: voiceKey != null,
        voiceKey: voiceKey,
      ))
        q.recordKey: q,
    };
    final seen = <String>{};
    final answers = <EnglishAnswer>[];
    for (final answer in submitted.answers) {
      final expected = canonical[answer.question.recordKey];
      if (expected == null ||
          !seen.add(expected.recordKey) ||
          expected.target.fingerprint != answer.question.target.fingerprint) {
        throw const FormatException('拼读题目内容已变化，请重新开始');
      }
      final skipped =
          answer.skipped ||
          (expected.audioText != null &&
              !heardKeys.contains(expected.recordKey));
      if (!skipped &&
          expected.kind != EnglishPracticeKind.spelling &&
          !expected.options.contains(answer.answer)) {
        throw const FormatException('拼读作答不在有效选项中');
      }
      answers.add(
        EnglishAnswer(
          question: expected,
          answer: skipped ? '' : answer.answer,
          correct: skipped ? null : expected.accepts(answer.answer),
          hinted: answer.hinted,
          skipped: skipped,
        ),
      );
    }
    if (answers.isEmpty) {
      throw const FormatException('没有可保存的练习记录');
    }
    final attempt = EnglishAttempt(
      id: submitted.id,
      lessonId: lesson.id,
      title: lesson.title,
      kind: 'practice',
      completedAt: submitted.completedAt,
      durationSeconds: submitted.durationSeconds,
      answers: answers,
      petRewardIntentJson: '',
    );
    final old = load();
    final reviews = {...old.reviews};
    for (final answer in answers) {
      if (answer.skipped) continue;
      reviews[answer.question.recordKey] = updateEnglishReview(
        reviews[answer.question.recordKey],
        answer,
        attempt.completedAt,
      );
    }
    await _append(old, attempt, reviews: reviews);
    await _recordActivity(attempt);
  });

  // The durable attempt is the outbox, just like textbook English attempts.
  Future<void> _recordActivity(EnglishAttempt attempt) async {
    try {
      await _activities.recordEnglishCompletion(
        englishPhonicsCourseId,
        attempt,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '拼读活动补录待重试',
        tag: 'EnglishPhonics',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> completeStudy(
    EnglishPhonicsCourse course,
    EnglishAttempt attempt,
  ) => _serial(() async {
    if (attempt.kind != 'study' ||
        course.lesson(attempt.lessonId) == null ||
        attempt.answers.isNotEmpty ||
        attempt.recordingIds.isNotEmpty) {
      throw const FormatException('拼读学习记录无效');
    }
    await _append(load(), attempt);
  });

  Future<void> completeSpeaking(
    EnglishPhonicsCourse course,
    EnglishAttempt attempt,
  ) => _serial(() async {
    final lesson = course.lesson(attempt.lessonId);
    if (lesson == null ||
        attempt.kind != 'speaking' ||
        attempt.spokenTexts.length != 1 ||
        attempt.recordingIds.length != 1 ||
        attempt.answers.isNotEmpty) {
      throw const FormatException('跟读记录无效');
    }
    final text = attempt.spokenTexts.single;
    final word = lesson.word(text);
    final fingerprint = word == null
        ? textbookTextDigest(lesson.reading)
        : course.fingerprint(lesson, word);
    if ((word == null && text != lesson.reading) ||
        attempt.spokenFingerprints[text] != fingerprint ||
        await _recordings.path(
              profileId,
              attempt.recordingIds.single,
              bookId: englishPhonicsCourseId,
            ) ==
            null) {
      throw const FormatException('请先保存本机录音后再记录跟读');
    }
    check();
    final canonical = EnglishAttempt(
      id: attempt.id,
      lessonId: lesson.id,
      title: '${lesson.title} · $text',
      kind: 'speaking',
      completedAt: attempt.completedAt,
      durationSeconds: attempt.durationSeconds,
      spokenTexts: [text],
      recordingIds: attempt.recordingIds,
      spokenFingerprints: {text: fingerprint},
      petRewardIntentJson: '',
    );
    await _append(load(), canonical);
    await _recordActivity(canonical);
  });

  Future<void> _append(
    EnglishProgress old,
    EnglishAttempt attempt, {
    Map<String, EnglishReviewRecord>? reviews,
  }) async {
    final existing = old.attempts.where((a) => a.id == attempt.id).firstOrNull;
    if (existing != null) {
      if (textbookContentDigest(existing.toJson()) !=
          textbookContentDigest(attempt.toJson())) {
        throw const FormatException('同一学习记录已被不同内容使用');
      }
      return;
    }
    if (old.attempts.length >= 5000) {
      throw const FormatException('拼读记录已达上限，请先导出备份');
    }
    await _save(
      EnglishProgress(
        profileId: profileId,
        bookId: englishPhonicsCourseId,
        editionId: englishPhonicsEdition,
        lastLessonId: attempt.lessonId,
        lastTargetId: old.lastLessonId == attempt.lessonId
            ? old.lastTargetId
            : null,
        reviews: reviews ?? old.reviews,
        attempts: [...old.attempts, attempt],
      ),
    );
  }
}

Set<String> phonicsReviewKeys(
  EnglishPhonicsCourse course,
  EnglishProgress progress,
  DateTime now, {
  String? voiceKey,
  bool retry = false,
}) {
  final canonical = {
    for (final lesson in course.lessons)
      for (final q in buildPhonicsQuestions(
        course,
        lesson,
        listening: voiceKey != null,
        voiceKey: voiceKey,
      ))
        q.recordKey: q,
  };
  final lastAnswers = <String, EnglishAnswer>{};
  for (final attempt in progress.attempts) {
    for (final answer in attempt.answers) {
      if (!answer.skipped) lastAnswers[answer.question.recordKey] = answer;
    }
  }
  return {
    for (final entry in progress.reviews.entries)
      if (canonical[entry.key]?.target.fingerprint == entry.value.fingerprint &&
          (retry
              ? lastAnswers[entry.key]?.objectiveCorrect == false
              : entry.value.nextDay != null &&
                    entry.value.nextDay!.compareTo(englishDay(now)) <= 0))
        entry.key,
  };
}
