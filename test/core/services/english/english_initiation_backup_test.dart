import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:mocktail/mocktail.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/repositories/english_initiation_repository.dart';

import '../../../helpers/hive_test_helper.dart';
import '../../../helpers/parent_access_test_helper.dart';

class _FailingProblems extends Mock implements Box<LlmProblem> {}

void main() {
  late EnglishInitiationCourse course;
  late EnglishInitiationRepository repo;
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    course = EnglishInitiationCourse.fromJson(
      jsonDecode(
        File('assets/data/english_initiation.json').readAsStringSync(),
      ),
    );
    repo = EnglishInitiationRepository();
    final l = course.lessons.first;
    await repo.visit(
      course,
      l.id,
      l.study.first.id,
      heard: true,
      voiceKey: 'test-voice',
    );
    await repo.completeStep(course, l.id, l.steps.first.id);
    await repo.setSpeakingQueue(
      course,
      l.id,
      course.blocks[l.dialogueIds.first]!.items.first.id,
      true,
    );
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  test('实际整包备份声明v2，恢复步骤、逐项听过与口语队列', () async {
    final expected = repo.load(course).toJson(portable: true),
        key = repo.keyFor(course);
    final service = BackupService(), raw = await BackupService().exportToJson();
    final json = jsonDecode(raw) as Map<String, dynamic>;
    expect(json['englishProgressVersion'], 2);
    service.inspectJson(raw);
    await HiveBoxes.settings.delete(key);
    await service.restoreFromJson(raw);
    repo = EnglishInitiationRepository();
    expect(repo.load(course).toJson(portable: true), expected);
    expect(repo.load(course).studyItems.values.single.heardAt, isNotNull);
    expect(repo.load(course).speakingQueue, hasLength(1));
    expect(
      repo.load(course).lessonStates.values.single.completedSteps,
      hasLength(1),
    );
  });

  test('未知版本在写入前拒绝；事务后段失败会回滚全部v2进度', () async {
    final service = BackupService(), raw = await BackupService().exportToJson();
    final json = jsonDecode(raw) as Map<String, dynamic>,
        key = repo.keyFor(course);
    final original = HiveBoxes.settings.get(key);
    await expectLater(
      service.restoreFromJson(
        jsonEncode({...json, 'englishProgressVersion': 3}),
      ),
      throwsFormatException,
    );
    expect(HiveBoxes.settings.get(key), original);
    final normal = HiveBoxes.llmProblems, failing = _FailingProblems();
    var calls = 0;
    when(() => failing.values).thenReturn([]);
    when(() => failing.clear()).thenAnswer((_) async {
      if (++calls == 1) throw StateError('late write failed');
      return 0;
    });
    HiveBoxes.llmProblems = failing;
    try {
      await expectLater(
        service.restoreFromJson(
          jsonEncode({
            ...json,
            'englishProgressVersion': 1,
            'textbookLearning': <String, dynamic>{},
          }),
        ),
        throwsStateError,
      );
      expect(
        jsonDecode(HiveBoxes.settings.get(key) as String),
        jsonDecode(original as String),
      );
      expect(
        EnglishProgress.fromJson(
          jsonDecode(HiveBoxes.settings.get(key) as String),
        ).version,
        2,
      );
    } finally {
      HiveBoxes.llmProblems = normal;
    }
  });
}
