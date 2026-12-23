import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup/backup_content_validation.dart';
import 'package:poemath/core/services/backup/backup_textbook_transfer.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_phonics_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_phonics.dart';
import 'package:poemath/domain/english_practice.dart';

import '../../../helpers/english_fixture.dart';
import '../../../helpers/hive_test_helper.dart';

void main() {
  late EnglishPhonicsCourse course;
  late EnglishPhonicsRepository repository;
  setUp(() async {
    await setUpHiveForTesting();
    course = EnglishPhonicsCourse.fromJson(
      jsonDecode(File('assets/data/english_phonics.json').readAsStringSync()),
    );
    repository = EnglishPhonicsRepository();
  });
  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });
  EnglishQuestion q(String id, {String? voice}) => buildPhonicsQuestions(
    course,
    course.lessons.first,
    listening: voice != null,
    voiceKey: voice,
  ).firstWhere((q) => q.target.id == 'phonics-$id');
  EnglishAttempt attempt(
    List<EnglishAnswer> answers, {
    String id = 'attempt-1',
    DateTime? date,
  }) => EnglishAttempt(
    id: id,
    lessonId: course.lessons.first.id,
    title: '页面传来的标题',
    kind: 'practice',
    completedAt: date ?? DateTime(2026, 12, 22, 10),
    durationSeconds: 60,
    answers: answers,
  );
  EnglishAnswer answer(
    EnglishQuestion q, {
    String? text,
    bool hinted = false,
    bool skipped = false,
  }) => EnglishAnswer(
    question: q,
    answer: text ?? q.answers.single,
    correct: true,
    hinted: hinted,
    skipped: skipped,
  );

  test('仓储重新判分、幂等保存，并沿用跨日复习而非同日刷次数', () async {
    final question = q('cat-meaning');
    final a = attempt([answer(question)]);
    await Future.wait([
      repository.completePractice(course, a, heardKeys: {}),
      repository.completePractice(course, a, heardKeys: {}),
    ]);
    var progress = repository.load();
    expect(progress.attempts.length, 1);
    expect(progress.attempts.single.title, course.lessons.first.title);
    expect(progress.reviews[question.recordKey]!.correct, 1);
    expect(progress.reviews[question.recordKey]!.nextDay, '2026-12-23');
    await repository.completePractice(
      course,
      attempt([answer(question)], id: 'same-day'),
      heardKeys: {},
    );
    expect(repository.load().reviews[question.recordKey]!.stage, 0);
    await repository.completePractice(
      course,
      attempt([answer(question)], id: 'next-day', date: DateTime(2026, 12, 23)),
      heardKeys: {},
    );
    progress = repository.load();
    expect(progress.reviews[question.recordKey]!.stage, 1);
    expect(progress.reviews[question.recordKey]!.nextDay, '2026-12-26');
    expect(HiveBoxes.learningActivities.length, 3);
    final wrong = question.options.firstWhere(
      (v) => v != question.answers.single,
    );
    await repository.completePractice(
      course,
      attempt([answer(question, text: wrong)], id: 'wrong'),
      heardKeys: {},
    );
    expect(repository.load().attempts.last.answers.single.correct, isFalse);
    expect(repository.load().reviews[question.recordKey]!.incorrect, 1);
    expect(
      phonicsReviewKeys(
        course,
        repository.load(),
        DateTime(2026, 12, 22),
        retry: true,
      ),
      contains(question.recordKey),
    );
  });
  test('未播放成功的听辨、跳过与提示不伪造独立答对', () async {
    final meaning = q('cat-meaning'),
        listening = q('cat-listening', voice: englishTestVoiceKey),
        spelling = q('cat-spelling');
    await repository.completePractice(
      course,
      attempt([
        answer(meaning, hinted: true),
        answer(listening),
        answer(spelling, skipped: true),
      ]),
      heardKeys: {},
      voiceKey: englishTestVoiceKey,
    );
    final progress = repository.load();
    expect(progress.attempts.single.correct, 0);
    expect(progress.attempts.single.answers.map((a) => a.skipped), [
      false,
      true,
      true,
    ]);
    expect(progress.reviews.keys.toList(), [meaning.recordKey]);
    expect(progress.reviews[meaning.recordKey]!.correct, 0);
  });
  test('播放证据与音色绑定，听辨不混入词义或拼写复习', () async {
    final listening = q('cat-listening', voice: englishTestVoiceKey);
    await repository.completePractice(
      course,
      attempt([answer(listening)]),
      heardKeys: {listening.recordKey},
      voiceKey: englishTestVoiceKey,
    );
    final progress = repository.load();
    expect(progress.reviews.keys.toList(), [listening.recordKey]);
    expect(
      phonicsReviewKeys(course, progress, DateTime(2026, 12, 23)),
      isEmpty,
    );
    expect(
      phonicsReviewKeys(
        course,
        progress,
        DateTime(2026, 12, 23),
        voiceKey: englishTestVoiceKey,
      ),
      {listening.recordKey},
    );
    expect(
      phonicsReviewKeys(
        course,
        progress,
        DateTime(2026, 12, 23),
        voiceKey: 'changed',
      ),
      isEmpty,
    );
  });
  test('伪造题目、重复答案和同 ID 不同内容均拒绝，保存旧事实不变', () async {
    final question = q('cat-spelling');
    await expectLater(
      repository.completePractice(
        course,
        attempt([answer(question), answer(question)]),
        heardKeys: {},
      ),
      throwsFormatException,
    );
    final json = question.toJson();
    json['target'] = {...question.target.toJson(), 'meaning': '伪造的答案解释'};
    await expectLater(
      repository.completePractice(
        course,
        attempt([answer(EnglishQuestion.fromJson(json))]),
        heardKeys: {},
      ),
      throwsFormatException,
    );
    await repository.completePractice(
      course,
      attempt([answer(question)]),
      heardKeys: {},
    );
    await expectLater(
      repository.completePractice(
        course,
        attempt([answer(question, text: 'act')]),
        heardKeys: {},
      ),
      throwsFormatException,
    );
    expect(repository.load().attempts.single.answers.single.answer, 'cat');
  });
  test('进度按档案隔离，切档案和恢复后旧会话失效', () async {
    await repository.remember(course, course.lessons.first.id, 'map');
    ProfileScope.switchTo('child-two');
    final second = EnglishPhonicsRepository();
    expect(second.load().lastLessonId, isNull);
    await expectLater(
      repository.remember(course, course.lessons.first.id, 'cat'),
      throwsStateError,
    );
    ProfileScope.reset();
    final current = EnglishPhonicsRepository();
    expect(current.load().lastTargetId, 'map');
    await PracticeDraftRepository.clearAll();
    await expectLater(
      current.remember(course, course.lessons.first.id, 'cat'),
      throwsStateError,
    );
  });
  test('内置课程文字进度通过真实备份导出、校验与恢复，无教材依赖', () async {
    final question = q('cat-meaning');
    await repository.remember(course, course.lessons.first.id, 'mat');
    await repository.completePractice(
      course,
      attempt([answer(question)]),
      heardKeys: {},
    );
    final exported = BackupTextbookTransfer.exportLearning();
    validateTextbookLearning({
      'englishProgressVersion': 1,
      'textbookLearning': exported,
    });
    final expected = repository.load().toJson(portable: true);
    await HiveBoxes.settings.delete(repository.key);
    await BackupTextbookTransfer.restoreLearning(
      exported,
      replaceMath: false,
      replaceEnglish: true,
    );
    expect(repository.load().toJson(portable: true), expected);
    expect(repository.load().lastTargetId, 'mat');
  });
  test('跟读必须有真实本机录音，既不制造客观答对也不写复习阶段', () async {
    final word = course.lessons.first.words.first;
    final recording = EnglishAttempt(
      id: 'speak-1',
      lessonId: course.lessons.first.id,
      title: 'cat',
      kind: 'speaking',
      completedAt: DateTime(2026, 12, 22),
      durationSeconds: 3,
      spokenTexts: ['cat'],
      recordingIds: ['missing'],
      spokenFingerprints: {
        'cat': course.fingerprint(course.lessons.first, word),
      },
    );
    final root = await Directory.systemTemp.createTemp(
      'phonics-recording-test-',
    );
    try {
      final store = EnglishRecordingStore(directory: () async => root);
      final repo = EnglishPhonicsRepository(recordings: store);
      await expectLater(
        repo.completeSpeaking(course, recording),
        throwsFormatException,
      );
      expect(repo.load().attempts, isEmpty);
      await store.save(
        repo.profileId,
        'missing',
        Uint8List(3200),
        repo.check,
        bookId: englishPhonicsCourseId,
      );
      await repo.completeSpeaking(course, recording);
      await repo.completeSpeaking(course, recording);
      final progress = repo.load();
      expect(progress.attempts, hasLength(1));
      expect(progress.attempts.single.correct, 0);
      expect(progress.reviews, isEmpty);
      expect(HiveBoxes.learningActivities.length, 1);
      final portable = EnglishProgress.fromJson(
        progress.toJson(portable: true),
      );
      expect(portable.attempts.single.recordingIds, isEmpty);
      expect(portable.attempts.single.spokenTexts, ['cat']);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
