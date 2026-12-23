import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/domain/english_phonics.dart';
import 'package:poemath/domain/english_practice.dart';

import '../../helpers/english_fixture.dart';

Map<String, dynamic> _json() =>
    jsonDecode(File('assets/data/english_phonics.json').readAsStringSync())
        as Map<String, dynamic>;
void main() {
  test('整套课程可加载，单元、课时、词表与已核对发音序列完整', () {
    final course = EnglishPhonicsCourse.fromJson(_json());
    expect(course.lessons.map((l) => l.unitId).toSet().length, 9);
    expect(course.lessons.length, 52);
    expect(course.lessons.expand((l) => l.words).length, 210);
    expect(
      course.lessons.expand((l) => l.words).map((w) => w.text).toSet().length,
      188,
    );
    expect(course.lessons.first.words.map((w) => w.text), [
      'cat',
      'mat',
      'sat',
      'map',
    ]);
    expect(
      course.lessons.last.reading,
      'The boat is floating. The moon is shining.',
    );
    for (final lesson in course.lessons) {
      for (final word in lesson.words) {
        expect(
          word.segments.expand((id) => course.rules[id]!.phones).toList(),
          word.pronunciation,
          reason: '${lesson.id}/${word.text}',
        );
      }
    }
  });
  test('全部正式练习可序列化，并有唯一有效答案和解释', () {
    final course = EnglishPhonicsCourse.fromJson(_json());
    final offline = <EnglishQuestion>[], online = <EnglishQuestion>[];
    for (final lesson in course.lessons) {
      offline.addAll(buildPhonicsQuestions(course, lesson));
      online.addAll(
        buildPhonicsQuestions(
          course,
          lesson,
          listening: true,
          voiceKey: englishTestVoiceKey,
        ),
      );
    }
    expect(offline.length, 524);
    expect(online.length, 734);
    expect(online.map((q) => q.recordKey).toSet().length, 734);
    for (final q in online) {
      expect(EnglishQuestion.fromJson(q.toJson()).toJson(), q.toJson());
      expect(q.target.meaning, isNotEmpty);
      expect(q.target.sources, isEmpty);
      expect(q.target.picture, isNull);
      expect(q.accepts(q.answers.single), isTrue);
      if (q.kind == EnglishPracticeKind.spelling) {
        final actual = q.options.toList()..sort();
        final expected = q.answers.single.split('')..sort();
        expect(actual, expected);
      } else {
        expect(q.options.where(q.accepts).toList(), [q.answers.single]);
      }
    }
    expect(offline.where((q) => q.audioText != null), isEmpty);
  });
  test('课时不得越过先修、重复 ID、伪造可解码词或遗漏辅助词', () {
    for (final mutate in <void Function(Map<String, dynamic>)>[
      (j) => (j['lessons'] as List).first['prerequisites'] = ['u09-l06'],
      (j) => (j['lessons'] as List)[1]['id'] = 'u01-l01',
      (j) => (j['lessons'] as List).first['words'][0]['segments'] = [
        'c',
        'e',
        't',
      ],
      (j) => (j['lessons'] as List).first['words'][0]['segments'] = [
        'c',
        'ai',
        't',
      ],
      (j) => (j['lessons'] as List).first['supportWords'] = <String, dynamic>{},
      (j) => (j['lessons'] as List).first['soundAnswer'] = '不存在的选项',
      (j) => (j['rules'] as List).first['phones'] = ['ZZ'],
    ]) {
      final json = _json();
      mutate(json);
      expect(() => EnglishPhonicsCourse.fromJson(json), throwsFormatException);
    }
  });
  test('辅音双写可重复选字母，不把字母去重成无法完成的题目', () {
    final course = EnglishPhonicsCourse.fromJson(_json());
    final lesson = course.lessons.firstWhere(
      (l) => l.words.any((w) => w.text == 'sitting'),
    );
    final question = buildPhonicsQuestions(
      course,
      lesson,
    ).firstWhere((q) => q.target.id == 'phonics-sitting-spelling');
    expect(question.options.where((letter) => letter == 't').length, 2);
    expect(question.options.where((letter) => letter == 'i').length, 2);
    expect(question.accepts('sitting'), isTrue);
  });
  test('复习指纹绑定音形内容，音色变化只使听辨证据失效', () {
    final a = EnglishPhonicsCourse.fromJson(_json());
    final json = _json();
    (json['rules'] as List).first['note'] = '经修订的发音提示';
    final b = EnglishPhonicsCourse.fromJson(json);
    final qa = buildPhonicsQuestions(
      a,
      a.lessons.first,
      listening: true,
      voiceKey: 'voice-a',
    );
    final qb = buildPhonicsQuestions(
      b,
      b.lessons.first,
      listening: true,
      voiceKey: 'voice-a',
    );
    expect(
      qa
          .firstWhere((q) => q.target.id == 'phonics-cat-spelling')
          .target
          .fingerprint,
      isNot(
        qb
            .firstWhere((q) => q.target.id == 'phonics-cat-spelling')
            .target
            .fingerprint,
      ),
    );
    final qc = buildPhonicsQuestions(
      a,
      a.lessons.first,
      listening: true,
      voiceKey: 'voice-b',
    );
    for (final q in qa) {
      final other = qc.firstWhere((x) => x.recordKey == q.recordKey);
      expect(
        q.target.fingerprint == other.target.fingerprint,
        q.kind != EnglishPracticeKind.listening,
      );
    }
  });
  test('内置目标快照可备份，但不得混入教材课时', () {
    final course = EnglishPhonicsCourse.fromJson(_json());
    final target = buildPhonicsQuestions(
      course,
      course.lessons.first,
    ).first.target;
    expect(EnglishTarget.fromJson(target.toJson()).origin, 'builtinPhonics');
    final lesson = englishLesson(targets: [target]);
    expect(
      () => EnglishLesson.fromJson(lesson.toJson()),
      throwsFormatException,
    );
  });
}
