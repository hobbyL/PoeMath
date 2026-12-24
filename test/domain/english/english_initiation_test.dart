import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/domain/english_practice.dart';

void main() {
  Map<String, dynamic> source() =>
      jsonDecode(File('assets/data/english_initiation.json').readAsStringSync())
          as Map<String, dynamic>;

  test('完整课程包含 24 单元、96 课和全部可判分的 528 道次', () {
    final c = EnglishInitiationCourse.fromJson(source());
    expect(c.units, hasLength(24));
    expect(c.lessons, hasLength(96));
    expect(c.lessons.where((l) => l.kind == 'learn'), hasLength(72));
    expect(c.lessons.where((l) => l.kind == 'review'), hasLength(24));
    expect(c.blocks, hasLength(144));
    expect(c.lessons.expand((l) => l.questions), hasLength(528));
    expect(c.publication['status'], 'draft');
    expect(c.publication['reviewer'], isNull);
    for (final l in c.lessons) {
      expect(l.dialogueIds, isNotEmpty);
      expect(l.readingIds, isNotEmpty);
      expect(l.activities, isNotEmpty);
      for (final q in l.questions) {
        final canonical = initiationQuestion(c, q, voiceKey: 'test-voice');
        expect(
          canonical.accepts(jsonEncode(q.answerOptionIds)),
          isTrue,
          reason: q.id,
        );
        expect(q.explanation, isNotEmpty);
        final restored = EnglishQuestion.fromJson(
          jsonDecode(jsonEncode(canonical.toJson())),
        );
        final snapshot = InitiationQuestionSnapshot.read(restored)!;
        expect(snapshot.question.explanation, q.explanation);
        expect(
          snapshot.answerText(restored, restored.answers.single),
          [for (final id in q.answerOptionIds) q.options[id]!].join(' → '),
        );
      }
    }
    final empty = EnglishProgress(
      profileId: 'child',
      bookId: englishInitiationCourseId,
      editionId: c.editionId,
      version: 2,
    );
    expect(initiationContinue(c, empty), c.lessons.first);
    expect(c.lessons.where((l) => initiationUnlocked(c, empty, l)), [
      c.lessons.first,
    ]);
  });

  test('历史快照不随课程更新变化，缺失旧快照时不编造解释', () {
    final original = EnglishInitiationCourse.fromJson(source());
    final saved = initiationQuestion(
      original,
      original.lessons.first.questions.first,
    );
    final oldSnapshot = InitiationQuestionSnapshot.read(saved)!;
    final updated = source();
    updated['blocks'][0]['items'][0]['text'] = 'Hi, Sam!';
    final changed = EnglishInitiationCourse.fromJson(updated);
    final current = initiationQuestion(
      changed,
      changed.lessons.first.questions.first,
    );
    expect(saved.target.fingerprint, isNot(current.target.fingerprint));
    expect(oldSnapshot.materials.first.text, 'Hello, Sam!');
    expect(
      InitiationQuestionSnapshot.read(saved)!.materials.first.text,
      'Hello, Sam!',
    );
    final legacy = EnglishQuestion.fromJson({
      ...saved.toJson(),
      'target': {...saved.target.toJson(), 'meaning': 'old-draft-digest'},
    });
    expect(InitiationQuestionSnapshot.read(legacy), isNull);
  });

  test('复习题与来源目标共用证据键，听辨和其他题分开', () {
    final c = EnglishInitiationCourse.fromJson(source());
    for (final lesson in c.lessons.where((l) => l.kind == 'review')) {
      for (final q in lesson.questions) {
        final original = c
            .lesson(q.sourceLessonId)!
            .questions
            .firstWhere((v) => v.id == q.evidenceKey);
        expect(
          initiationQuestion(c, q).recordKey,
          initiationQuestion(c, original).recordKey,
        );
      }
    }
  });

  test('重复身份、跨课解锁、角色错配和修改复习答案均拒绝', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (j) => j['lessons'][1]['id'] = j['lessons'][0]['id'],
      (j) => j['lessons'][2]['unlockAfterLessonId'] = j['lessons'][0]['id'],
      (j) => j['blocks'][0]['items'][0]['role'] = 'unknown',
      (j) => j['lessons'][3]['questions'][0]['explanationZh'] = '伪造解释',
      (j) => j['lessons'][0]['steps'][1]['contentRefs'] = ['missing'],
      (j) => j['publication']['status'] = 'published',
      (j) => j['lessons'][0]['study'][0]['text'] = 'Hello, {name}!',
    ];
    for (final mutate in mutations) {
      final j = source();
      mutate(j);
      expect(() => EnglishInitiationCourse.fromJson(j), throwsFormatException);
    }
  });
}
