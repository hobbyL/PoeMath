import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup/backup_content_validation.dart';
import 'package:poemath/core/services/backup/backup_textbook_transfer.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_initiation_progress.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_initiation_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/domain/english_practice.dart';

import '../../../helpers/english_fixture.dart';
import '../../../helpers/hive_test_helper.dart';

void main() {
  late EnglishInitiationCourse course;
  late EnglishInitiationRepository repo;
  setUp(() async {
    await setUpHiveForTesting();
    course = EnglishInitiationCourse.fromJson(
      jsonDecode(
        File('assets/data/english_initiation.json').readAsStringSync(),
      ),
    );
    repo = EnglishInitiationRepository();
  });
  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });
  Future<void> reachQuestions() async {
    final l = course.lessons.first;
    for (final s in l.steps.take(l.steps.length - 1)) {
      await repo.completeStep(course, l.id, s.id);
    }
  }

  EnglishAnswer answer(
    InitiationQuestion q, {
    bool hinted = false,
    bool wrong = false,
  }) {
    final canonical = initiationQuestion(
      course,
      q,
      voiceKey: englishTestVoiceKey,
    );
    return EnglishAnswer(
      question: canonical,
      answer: jsonEncode(
        wrong
            ? [
                q.options.keys.firstWhere(
                  (id) => !q.answerOptionIds.contains(id),
                ),
              ]
            : q.answerOptionIds,
      ),
      correct: true,
      hinted: hinted,
    );
  }

  EnglishAttempt attempt(
    List<EnglishAnswer> answers, {
    String id = 'attempt-1',
    DateTime? at,
  }) => EnglishAttempt(
    id: id,
    lessonId: course.lessons.first.id,
    title: '外部传入标题',
    kind: 'practice',
    completedAt: at ?? DateTime(2026, 12, 23),
    durationSeconds: 10,
    answers: answers,
  );

  test('步骤及深链不可跳跃，重复完成幂等，完成全部96课无越界', () async {
    final first = course.lessons.first;
    await expectLater(
      repo.completeStep(course, first.id, first.steps[1].id),
      throwsFormatException,
    );
    expect(
      () => repo.assertLesson(course, course.lessons[1]),
      throwsFormatException,
    );
    expect(
      () => repo.assertLesson(course, first, practice: true),
      throwsFormatException,
    );
    await repo.visit(course, first.id, first.study.first.id);
    expect(initiationCompleted(course, repo.load(course)), 0);
    expect(repo.load(course).studyItems.values.single.heardAt, isNull);
    for (final (index, l) in course.lessons.indexed) {
      expect(initiationContinue(course, repo.load(course))?.id, l.id);
      for (final (n, s) in l.steps.indexed) {
        await Future.wait([
          repo.completeStep(course, l.id, s.id),
          repo.completeStep(course, l.id, s.id),
        ]);
        expect(initiationCompletedSteps(course, repo.load(course), l), n + 1);
      }
      expect(initiationCompleted(course, repo.load(course)), index + 1);
    }
    expect(initiationContinue(course, repo.load(course)), isNull);
    expect(repo.load(course).attempts, hasLength(96));
    expect(repo.load(course).reviews, isEmpty);
    expect(HiveBoxes.learningActivities, isEmpty);
    await repo.completeStep(course, first.id, first.steps.last.id);
    expect(repo.load(course).attempts, hasLength(96));
  });

  test('未听不判错，提示不记独立正确，保存重判且同会话不重复写入', () async {
    await reachQuestions();
    final qs = course.lessons.first.questions;
    final a = attempt([
      answer(qs.first),
      answer(qs[1], hinted: true),
      answer(qs[2], wrong: true),
    ]);
    await Future.wait([
      repo.completePractice(
        course,
        a,
        heardIds: {},
        voiceKey: englishTestVoiceKey,
      ),
      repo.completePractice(
        course,
        a,
        heardIds: {},
        voiceKey: englishTestVoiceKey,
      ),
    ]);
    final p = repo.load(course);
    expect(p.attempts, hasLength(1));
    expect(p.attempts.single.title, course.lessons.first.title);
    expect(p.attempts.single.correct, 0);
    expect(p.attempts.single.answers.first.skipped, isTrue);
    expect(p.attempts.single.answers[2].correct, isFalse);
    expect(p.reviews, hasLength(2));
    expect(HiveBoxes.learningActivities.length, 1);
    await expectLater(
      repo.completePractice(
        course,
        attempt([answer(qs[1])]),
        heardIds: {},
        voiceKey: englishTestVoiceKey,
      ),
      throwsFormatException,
    );
    final tampered = EnglishQuestion.fromJson({
      ...initiationQuestion(course, qs[1]).toJson(),
      'prompt': '篡改题干',
    });
    await expectLater(
      repo.completePractice(
        course,
        attempt([
          EnglishAnswer(
            question: tampered,
            answer: tampered.answers.single,
            correct: true,
          ),
        ], id: 'forged'),
        heardIds: {},
        voiceKey: englishTestVoiceKey,
      ),
      throwsFormatException,
    );
  });

  test('听辨依赖完整播放和相同音色，复习遵循跨日规则', () async {
    await reachQuestions();
    final q = course.lessons.first.questions.first;
    await repo.completePractice(
      course,
      attempt([answer(q)]),
      heardIds: {q.id},
      voiceKey: englishTestVoiceKey,
    );
    var p = repo.load(course);
    final key = initiationQuestion(course, q).recordKey;
    expect(p.reviews[key]!.correct, 1);
    expect(
      initiationReviewKeys(
        course,
        p,
        DateTime(2026, 12, 24),
        voiceKey: englishTestVoiceKey,
      ),
      {key},
    );
    expect(
      initiationReviewKeys(
        course,
        p,
        DateTime(2026, 12, 24),
        voiceKey: 'changed',
      ),
      isEmpty,
    );
    await repo.completePractice(
      course,
      attempt([answer(q)], id: 'same-day'),
      heardIds: {q.id},
      voiceKey: englishTestVoiceKey,
    );
    expect(repo.load(course).reviews[key]!.stage, 0);
    await repo.completePractice(
      course,
      attempt([answer(q)], id: 'next-day', at: DateTime(2026, 12, 24)),
      heardIds: {q.id},
      voiceKey: englishTestVoiceKey,
    );
    p = repo.load(course);
    expect(p.reviews[key]!.stage, 1);
  });

  test('口语绑定真实台词和文件，便携备份去除录音，删除只移除本机文件', () async {
    final l = course.lessons.first;
    await repo.completeStep(course, l.id, l.steps.first.id);
    final item = course.blocks[l.dialogueIds.first]!.items.first;
    final root = await Directory.systemTemp.createTemp('initiation-recording-');
    try {
      final store = EnglishRecordingStore(directory: () async => root);
      repo = EnglishInitiationRepository(recordings: store);
      final a = EnglishAttempt(
        id: 'spoken-1',
        lessonId: l.id,
        title: l.title,
        kind: 'speaking',
        completedAt: DateTime(2026, 12, 23),
        durationSeconds: 2,
        spokenItems: [
          EnglishSpokenItem(
            targetId: item.id,
            text: item.text,
            fingerprint: item.fingerprint,
            recordedAt: DateTime(2026, 12, 23),
            recordingId: 'local-take',
          ),
        ],
      );
      await expectLater(
        repo.completeSpeaking(course, a),
        throwsFormatException,
      );
      await store.save(
        repo.profileId,
        'local-take',
        Uint8List(3200),
        repo.check,
        bookId: englishInitiationCourseId,
      );
      await repo.completeSpeaking(course, a);
      await repo.completeSpeaking(course, a);
      await repo.setSpeakingQueue(course, l.id, item.id, true);
      expect(repo.load(course).attempts, hasLength(1));
      expect(repo.load(course).reviews, isEmpty);
      final exported = BackupTextbookTransfer.exportLearning();
      expect(BackupTextbookTransfer.englishVersion(exported), 2);
      validateTextbookLearning({
        'englishProgressVersion': 2,
        'textbookLearning': exported,
      });
      expect(jsonEncode(exported), isNot(contains('local-take')));
      final expected = repo.load(course).toJson(portable: true);
      await BackupTextbookTransfer.restoreLearning(
        exported,
        replaceMath: false,
        replaceEnglish: true,
      );
      expect(
        repo.load(course).attempts.single.spokenItems.single.recordingId,
        'local-take',
      );
      await HiveBoxes.settings.delete(repo.keyFor(course));
      await BackupTextbookTransfer.restoreLearning(
        exported,
        replaceMath: false,
        replaceEnglish: true,
      );
      expect(repo.load(course).toJson(portable: true), expected);
      expect(
        repo.load(course).attempts.single.spokenItems.single.recordingId,
        isNull,
      );
      await repo.removeSpeakingQueue(course, item.id);
      expect(repo.load(course).speakingQueue, isEmpty);
      // Restore the local association to exercise the real deletion path.
      await HiveBoxes.settings.put(
        repo.keyFor(course),
        jsonEncode({
          ...expected,
          'attempts': [a.toJson()],
        }),
      );
      await repo.deleteRecording(course, a.id, item.id);
      expect(
        await store.path(
          repo.profileId,
          'local-take',
          bookId: englishInitiationCourseId,
        ),
        isNull,
      );
      expect(
        repo.load(course).attempts.single.spokenItems.single.text,
        item.text,
      );
      expect(
        repo.load(course).attempts.single.spokenItems.single.recordingId,
        isNull,
      );
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('切换档案和恢复代际后旧仓储禁止写入，原数据保持', () async {
    final first = course.lessons.first;
    await repo.visit(course, first.id, first.study.first.id);
    ProfileScope.switchTo('child-two');
    expect(EnglishInitiationRepository().load(course).studyItems, isEmpty);
    await expectLater(
      repo.completeStep(course, first.id, first.steps.first.id),
      throwsStateError,
    );
    ProfileScope.reset();
    repo = EnglishInitiationRepository();
    expect(repo.load(course).studyItems, hasLength(1));
    await PracticeDraftRepository.clearAll();
    await expectLater(
      repo.completeStep(course, first.id, first.steps.first.id),
      throwsStateError,
    );
  });

  test('新版本只继承兼容证据，旧历史保留，回退课程不能覆盖新进度', () async {
    await reachQuestions();
    final l = course.lessons.first;
    await repo.completePractice(
      course,
      attempt([answer(l.questions.first)]),
      heardIds: {l.questions.first.id},
      voiceKey: englishTestVoiceKey,
    );
    await repo.completeStep(course, l.id, l.steps.last.id);
    final originalRaw = HiveBoxes.settings.get(repo.keyFor(course));
    final source = jsonDecode(
      File('assets/data/english_initiation.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    source['editionId'] = 'initiation-v2';
    final unchanged = EnglishInitiationCourse.fromJson(source);
    expect(initiationCompleted(unchanged, repo.load(unchanged)), 1);
    expect(repo.load(unchanged).reviews, hasLength(1));
    source['blocks'][0]['items'][0]['text'] = 'Hi, Sam!';
    final changed = EnglishInitiationCourse.fromJson(source);
    expect(initiationCompleted(changed, repo.load(changed)), 0);
    expect(repo.load(changed).reviews, isEmpty);
    expect(repo.load(changed).attempts, isEmpty);
    await repo.completeStep(changed, l.id, l.steps.first.id);
    expect(repo.savedEditions().map((p) => p.editionId).toSet(), {
      'initiation-v1',
      'initiation-v2',
    });
    expect(HiveBoxes.settings.get(repo.keyFor(course)), originalRaw);
    await expectLater(
      repo.completeStep(course, l.id, l.steps.first.id),
      throwsFormatException,
    );
  });

  test('备份版本与夹带字段校验不丢弃非法内容后假装通过', () async {
    final l = course.lessons.first;
    await repo.visit(course, l.id, l.study.first.id);
    final exported = BackupTextbookTransfer.exportLearning();
    for (final version in [0, 1, 3]) {
      expect(
        () => validateTextbookLearning({
          'englishProgressVersion': version,
          'textbookLearning': exported,
        }),
        throwsFormatException,
      );
    }
    final key = repo.keyFor(course);
    final invalid = {
      ...exported,
      key: jsonEncode({
        ...jsonDecode(exported[key]!) as Map<String, dynamic>,
        'secret': 'unexpected',
      }),
    };
    expect(
      () => validateTextbookLearning({
        'englishProgressVersion': 2,
        'textbookLearning': invalid,
      }),
      throwsFormatException,
    );
    final unknown = {...repo.load(course).toJson(), 'version': 3};
    expect(() => EnglishProgress.fromJson(unknown), throwsFormatException);
  });
}
