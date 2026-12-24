import 'dart:async';
import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_initiation_progress.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/data/repositories/english_progress_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/domain/english_practice.dart';

class EnglishInitiationRepository {
  EnglishInitiationRepository({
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
  String keyFor(EnglishInitiationCourse c) => EnglishProgressRepository.keyFor(
    profileId,
    englishInitiationCourseId,
    c.editionId,
  );
  int _edition(String id) =>
      int.tryParse(
        RegExp(r'^initiation-v([1-9][0-9]*)$').firstMatch(id)?.group(1) ?? '',
      ) ??
      0;

  List<EnglishProgress> savedEditions() {
    check();
    return [
      for (final key in _box.keys.whereType<String>())
        if (key.startsWith(EnglishProgress.prefix))
          for (final raw in [_box.get(key)])
            if (raw is String) ..._ownedProgress(key, raw),
    ];
  }

  List<EnglishProgress> _ownedProgress(String key, String raw) {
    try {
      final p = EnglishProgress.fromJson(jsonDecode(raw));
      if (p.profileId == profileId &&
          p.bookId == englishInitiationCourseId &&
          p.version == 2 &&
          key ==
              EnglishProgressRepository.keyFor(
                p.profileId,
                p.bookId,
                p.editionId,
              )) {
        return [p];
      }
    } on Object {
      // Never infer ownership of an unreadable record or overwrite its bytes.
    }
    return [];
  }

  EnglishProgress _inherit(EnglishInitiationCourse c) {
    final previous =
        savedEditions()
            .where(
              (p) =>
                  _edition(p.editionId) > 0 &&
                  _edition(p.editionId) < _edition(c.editionId),
            )
            .toList()
          ..sort(
            (a, b) => _edition(b.editionId).compareTo(_edition(a.editionId)),
          );
    final old = previous.firstOrNull;
    if (old == null) {
      return EnglishProgress(
        profileId: profileId,
        bookId: englishInitiationCourseId,
        editionId: c.editionId,
        version: 2,
      );
    }
    final questions = {
      for (final l in c.lessons)
        for (final q in l.questions) q.id: q,
    };
    bool compatible(EnglishAttempt a) {
      if (a.kind == 'study') {
        final l = c.lesson(a.lessonId);
        return l != null &&
            old.lessonStates[l.id]?.fingerprint == c.fingerprint(l);
      }
      if (a.kind == 'speaking') {
        return a.spokenItems.every(
          (s) => c.items[s.targetId]?.fingerprint == s.fingerprint,
        );
      }
      return a.answers.every((answer) {
        final q = questions[answer.question.id];
        return q != null &&
            textbookContentDigest(
                  initiationQuestion(
                    c,
                    q,
                    voiceKey: answer.question.voiceKey,
                  ).toJson(),
                ) ==
                textbookContentDigest(answer.question.toJson());
      });
    }

    final attempts = old.attempts.where(compatible).toList();
    final fingerprints = {
      for (final a in attempts)
        for (final answer in a.answers)
          answer.question.recordKey: answer.question.target.fingerprint,
    };
    return EnglishProgress(
      profileId: profileId,
      bookId: englishInitiationCourseId,
      editionId: c.editionId,
      version: 2,
      attempts: attempts,
      studyItems: {
        for (final e in old.studyItems.entries)
          if (c.items[e.key]?.fingerprint == e.value.fingerprint)
            e.key: e.value,
      },
      lessonStates: {
        for (final e in old.lessonStates.entries)
          if (c.lesson(e.key) case final l?
              when c.fingerprint(l) == e.value.fingerprint)
            e.key: e.value,
      },
      speakingQueue: {
        for (final e in old.speakingQueue.entries)
          if (c.items[e.key]?.fingerprint == e.value.fingerprint)
            e.key: e.value,
      },
      reviews: {
        for (final e in old.reviews.entries)
          if (fingerprints[e.key] == e.value.fingerprint) e.key: e.value,
      },
    );
  }

  void check() {
    _guard.assertCurrent();
    if (profileId != ProfileScope.currentId ||
        revision != ProfileScope.revision) {
      throw StateError('学习档案已变化，请重新进入启蒙课程');
    }
  }

  EnglishProgress load(EnglishInitiationCourse c) {
    check();
    final raw = _box.get(keyFor(c));
    final progress = raw == null
        ? _inherit(c)
        : EnglishProgress.fromJson(jsonDecode(raw as String));
    if (progress.profileId != profileId ||
        progress.bookId != englishInitiationCourseId ||
        progress.editionId != c.editionId ||
        progress.version != 2) {
      throw const FormatException('启蒙进度归属或版本无效');
    }
    return progress;
  }

  Future<T> _serial<T>(
    EnglishInitiationCourse c,
    Future<T> Function() action,
  ) => _guard.guard(() async {
    final key = keyFor(c), previous = _tails[key];
    final work = () async {
      await previous;
      check();
      if (savedEditions().any(
        (p) => _edition(p.editionId) > _edition(c.editionId),
      )) {
        throw const FormatException('已有更新版本的启蒙记录，请使用新版课程；历史记录仍保留。');
      }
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
  Future<void> _save(
    EnglishInitiationCourse c,
    EnglishProgress old,
    Map<String, dynamic> fields,
  ) async {
    check();
    final value = {...old.toJson(), ...fields};
    EnglishProgress.fromJson(value);
    await _box.put(keyFor(c), jsonEncode(value));
    check();
  }

  void assertLesson(
    EnglishInitiationCourse c,
    InitiationLesson l, {
    bool practice = false,
    int? step,
  }) {
    final p = load(c);
    if (!initiationUnlocked(c, p, l)) throw const FormatException('请先完成前一课');
    final frontier = initiationCompletedSteps(c, p, l);
    if (step != null &&
        (step < 0 || step >= l.steps.length || step > frontier)) {
      throw const FormatException('请按顺序完成当前步骤');
    }
    if (practice &&
        frontier < l.steps.indexWhere((s) => s.kind == 'questions')) {
      throw const FormatException('先完成本课前面的学习步骤');
    }
  }

  Future<void> completeStep(
    EnglishInitiationCourse c,
    String lessonId,
    String stepId, {
    DateTime? now,
  }) => _serial(c, () async {
    final l = c.lesson(lessonId);
    if (l == null) throw const FormatException('课时不存在');
    final step = l.steps.indexWhere((s) => s.id == stepId);
    assertLesson(c, l, step: step);
    final old = load(c), completed = initiationCompletedSteps(c, load(c), l);
    if (step < completed) return;
    final date = now ?? DateTime.now();
    final state = EnglishLessonState(
      fingerprint: c.fingerprint(l),
      completedSteps: l.steps.take(completed + 1).map((s) => s.id).toList(),
      finishedAt: completed + 1 == l.steps.length ? date : null,
    );
    final states = {...old.lessonStates, l.id: state};
    final attempts = [...old.attempts];
    if (state.finishedAt != null) {
      if (attempts.length >= 5000) throw const FormatException('记录已达上限，请先备份');
      attempts.add(
        EnglishAttempt(
          id: newEnglishId(),
          lessonId: l.id,
          title: l.title,
          kind: 'study',
          completedAt: date,
          durationSeconds: 0,
        ),
      );
    }
    await _save(c, old, {
      'lessonStates': states.map((k, v) => MapEntry(k, v.toJson())),
      'attempts': attempts.map((a) => a.toJson()).toList(),
      'lastLessonId': l.id,
      'lastTargetId': stepId,
    });
  });

  /// Item must belong to a reached step; merely opening a lesson is not learning.
  Future<void> visit(
    EnglishInitiationCourse c,
    String lessonId,
    String targetId, {
    bool heard = false,
    String? voiceKey,
  }) => _serial(c, () async {
    final l = c.lesson(lessonId), item = c.items[targetId];
    if (l == null || item == null) throw const FormatException('学习内容已变化');
    assertItem(c, l, targetId);
    if (heard && (!item.canSpeak || voiceKey == null)) {
      throw const FormatException('缺少有效英语播放结果');
    }
    final old = load(c),
        previous = old.studyItems[targetId],
        now = DateTime.now();
    final compatible = previous?.fingerprint == item.fingerprint;
    final items = {
      ...old.studyItems,
      targetId: EnglishStudyItem(
        fingerprint: item.fingerprint,
        visitedAt: compatible ? previous!.visitedAt : now,
        heardAt: heard
            ? now
            : compatible
            ? previous!.heardAt
            : null,
        voiceKey: heard
            ? voiceKey
            : compatible
            ? previous!.voiceKey
            : null,
      ),
    };
    await _save(c, old, {
      'studyItems': items.map((k, v) => MapEntry(k, v.toJson())),
    });
  });

  void assertItem(EnglishInitiationCourse c, InitiationLesson l, String id) {
    assertLesson(c, l);
    final index = l.steps.indexWhere(
      (s) =>
          s.contentRefs.contains(id) ||
          s.contentRefs.any(
            (r) => c.blocks[r]?.items.any((t) => t.id == id) ?? false,
          ),
    );
    if (index < 0) throw const FormatException('目标不属于本课');
    assertLesson(c, l, step: index);
  }

  Future<void> setSpeakingQueue(
    EnglishInitiationCourse c,
    String lessonId,
    String targetId,
    bool included,
  ) => _serial(c, () async {
    final l = c.lesson(lessonId), item = c.items[targetId];
    if (l == null || item == null || !item.canSpeak) {
      throw const FormatException('口语目标已变化');
    }
    assertItem(c, l, targetId);
    final old = load(c), queue = {...load(c).speakingQueue};
    if (included) {
      queue[targetId] = EnglishSpeakingTarget(
        lessonId: lessonId,
        targetId: targetId,
        fingerprint: item.fingerprint,
        addedAt: DateTime.now(),
      );
    } else {
      queue.remove(targetId);
    }
    await _save(c, old, {
      'speakingQueue': queue.map((k, v) => MapEntry(k, v.toJson())),
    });
  });

  Future<void> completeSpeaking(
    EnglishInitiationCourse c,
    EnglishAttempt submitted,
  ) => _serial(c, () async {
    final l = c.lesson(submitted.lessonId);
    if (l == null ||
        submitted.kind != 'speaking' ||
        submitted.spokenItems.length != 1 ||
        submitted.answers.isNotEmpty ||
        submitted.recordingIds.isNotEmpty ||
        submitted.spokenTexts.isNotEmpty) {
      throw const FormatException('口语练习记录无效');
    }
    final spoken = submitted.spokenItems.single,
        item = c.items[submitted.spokenItems.single.targetId];
    assertItem(c, l, spoken.targetId);
    if (item == null ||
        spoken.text != item.text ||
        spoken.fingerprint != item.fingerprint ||
        spoken.recordingId == null ||
        await _recordings.path(
              profileId,
              spoken.recordingId!,
              bookId: englishInitiationCourseId,
            ) ==
            null) {
      throw const FormatException('请先保存对应台词的本机录音');
    }
    check();
    final canonical = EnglishAttempt(
      id: submitted.id,
      lessonId: l.id,
      title: l.title,
      kind: 'speaking',
      completedAt: submitted.completedAt,
      durationSeconds: submitted.durationSeconds,
      spokenItems: [spoken],
      petRewardIntentJson: '',
    );
    await _append(c, canonical);
    await _activity(canonical);
  });

  Future<void> removeSpeakingQueue(
    EnglishInitiationCourse c,
    String targetId,
  ) => _serial(c, () async {
    final old = load(c), queue = {...load(c).speakingQueue}..remove(targetId);
    await _save(c, old, {
      'speakingQueue': queue.map((k, v) => MapEntry(k, v.toJson())),
    });
  });

  /// Removing local audio preserves the fact and text of the speaking attempt.
  Future<void> deleteRecording(
    EnglishInitiationCourse c,
    String attemptId,
    String targetId,
  ) => _serial(c, () async {
    final current = load(c);
    final editions = {
      for (final old in savedEditions()) old.editionId: old,
      current.editionId: current,
    };
    final attempt =
        current.attempts.where((a) => a.id == attemptId).firstOrNull ??
        editions.values
            .expand((p) => p.attempts)
            .where((a) => a.id == attemptId)
            .firstOrNull;
    final spoken = attempt?.spokenItems
        .where((s) => s.targetId == targetId)
        .firstOrNull;
    if (spoken == null) throw const FormatException('未找到这段口语记录');
    final recordingId = spoken.recordingId;
    if (recordingId == null) return;
    await _recordings.deleteRecording(
      profileId,
      recordingId,
      check,
      bookId: englishInitiationCourseId,
    );
    final updates = <String, String>{};
    for (final old in editions.values) {
      if (!old.attempts.any(
        (a) => a.spokenItems.any((s) => s.recordingId == recordingId),
      )) {
        continue;
      }
      final value = {
        ...old.toJson(),
        'attempts': [
          for (final a in old.attempts)
            {
              ...a.toJson(),
              if (a.spokenItems.isNotEmpty)
                'spokenItems': [
                  for (final s in a.spokenItems)
                    s.toJson(portable: s.recordingId == recordingId),
                ],
            },
        ],
      };
      EnglishProgress.fromJson(value);
      updates[EnglishProgressRepository.keyFor(
        profileId,
        englishInitiationCourseId,
        old.editionId,
      )] = jsonEncode(
        value,
      );
    }
    check();
    await _box.putAll(updates);
    check();
  });

  Future<void> completePractice(
    EnglishInitiationCourse c,
    EnglishAttempt submitted, {
    required Set<String> heardIds,
    required String? voiceKey,
  }) => _serial(c, () async {
    final l = c.lesson(submitted.lessonId);
    if (l == null ||
        submitted.kind != 'practice' ||
        submitted.answers.isEmpty ||
        submitted.spokenItems.isNotEmpty ||
        submitted.spokenTexts.isNotEmpty ||
        submitted.recordingIds.isNotEmpty) {
      throw const FormatException('启蒙练习记录无效');
    }
    assertLesson(c, l, practice: true);
    final answers = <EnglishAnswer>[], seen = <String>{};
    for (final a in submitted.answers) {
      final q = l.questions.where((q) => q.id == a.question.id).firstOrNull;
      if (q == null || !seen.add(q.id)) throw const FormatException('题目重复或已失效');
      final expected = initiationQuestion(c, q, voiceKey: voiceKey);
      if (textbookContentDigest(a.question.toJson()) !=
          textbookContentDigest(expected.toJson())) {
        throw const FormatException('题目或规范答案已变化，请重新开始');
      }
      final skipped =
          a.skipped || (q.audioRequired && !heardIds.contains(q.id));
      if (!skipped) {
        final selected = englishList(
          jsonDecode(a.answer),
          (v) => englishString(v, max: 160),
          max: 30,
        );
        if (selected.toSet().length != selected.length ||
            selected.any((id) => !q.options.containsKey(id)) ||
            (q.sequence
                ? selected.length != q.options.length
                : selected.length != 1)) {
          throw const FormatException('作答选项无效');
        }
      }
      answers.add(
        EnglishAnswer(
          question: expected,
          answer: skipped ? '' : a.answer,
          correct: skipped ? null : expected.accepts(a.answer),
          hinted: a.hinted,
          skipped: skipped,
        ),
      );
    }
    final canonical = EnglishAttempt(
      id: submitted.id,
      lessonId: l.id,
      title: l.title,
      kind: 'practice',
      completedAt: submitted.completedAt,
      durationSeconds: submitted.durationSeconds,
      answers: answers,
      petRewardIntentJson: '',
    );
    await _append(c, canonical);
    await _activity(canonical);
  });

  Future<void> _append(
    EnglishInitiationCourse c,
    EnglishAttempt attempt,
  ) async {
    final old = load(c),
        previous = load(c).attempts
            .where((a) => a.id == attempt.id)
            .firstOrNull;
    if (previous != null) {
      if (textbookContentDigest(previous.toJson()) !=
          textbookContentDigest(attempt.toJson())) {
        throw const FormatException('同一记录身份已被不同内容使用');
      }
      return;
    }
    if (old.attempts.length >= 5000) throw const FormatException('记录已达上限，请先备份');
    final reviews = {...old.reviews};
    for (final a in attempt.answers) {
      if (!a.skipped) {
        reviews[a.question.recordKey] = updateEnglishReview(
          reviews[a.question.recordKey],
          a,
          attempt.completedAt,
        );
      }
    }
    await _save(c, old, {
      'attempts': [...old.attempts, attempt].map((a) => a.toJson()).toList(),
      'reviews': reviews.map((k, v) => MapEntry(k, v.toJson())),
    });
  }

  Future<void> _activity(EnglishAttempt attempt) async {
    try {
      await _activities.recordEnglishCompletion(
        englishInitiationCourseId,
        attempt,
      );
    } on Object catch (e, st) {
      AppLogger.e(
        '启蒙活动补录待重试',
        tag: 'EnglishInitiation',
        error: e,
        stackTrace: st,
      );
    }
  }
}
