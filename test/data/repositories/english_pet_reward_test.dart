import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_course_repository.dart';
import 'package:poemath/data/repositories/english_progress_repository.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/domain/english_practice.dart';

import '../../helpers/english_fixture.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/pet_collection_test_support.dart';

void main() {
  late Directory root;
  late EnglishCourseRepository courses;

  setUp(() async {
    await setUpHiveForTesting();
    ProfileScope.reset();
    root = await Directory.systemTemp.createTemp('english-pet-reward-');
    courses = EnglishCourseRepository(directoryProvider: () async => root);
  });

  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
    await root.delete(recursive: true);
  });

  test('英语真实作答和已保存跟读发奖励，全跳过不发奖励', () async {
    final book = englishBook();
    final course = englishCourse(book: book);
    await courses.seed(book, course, check: () {});
    final progress = EnglishProgressRepository(book, courses);
    final pets = PetCollectionRepository();
    await selectPetForTest(pets, 'tiger');
    final question = buildEnglishQuestions(
      course,
      EnglishPracticeKind.meaning,
    ).first;
    final completedAt = DateTime(2026, 11, 29, 10);

    await progress.complete(
      EnglishAttempt(
        id: 'practice-answered',
        lessonId: question.lessonId,
        title: '词义练习',
        kind: 'practice',
        completedAt: completedAt,
        durationSeconds: 20,
        answers: [
          EnglishAnswer(
            question: question,
            answer: question.answers.first,
            correct: true,
          ),
        ],
      ),
    );
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(pets.availableStars, 0);

    await progress.complete(
      EnglishAttempt(
        id: 'practice-skipped',
        lessonId: question.lessonId,
        title: '词义练习',
        kind: 'practice',
        completedAt: completedAt.add(const Duration(minutes: 1)),
        durationSeconds: 10,
        answers: [
          EnglishAnswer(
            question: question,
            answer: '',
            correct: null,
            skipped: true,
          ),
        ],
      ),
    );
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(pets.availableStars, 0);

    final spokenTarget = course.lessons.single.targets.first;
    await progress.complete(
      EnglishAttempt(
        id: 'speaking-saved',
        lessonId: course.lessons.single.id,
        title: '跟读',
        kind: 'speaking',
        completedAt: completedAt.add(const Duration(minutes: 2)),
        durationSeconds: 30,
        spokenTexts: [spokenTarget.text],
        recordingIds: ['recording-1'],
        spokenFingerprints: {spokenTarget.id: spokenTarget.fingerprint},
      ),
    );
    expect(pets.getState().companions['tiger']!.experience, 20);
    expect(pets.availableStars, 0);

    final storedActivity = HiveBoxes.learningActivities.values
        .where((activity) => activity.id.endsWith(':speaking-saved'))
        .single;
    expect(storedActivity.petRewardIntentJson, isNotNull);
    expect(storedActivity.starsEarned, 0);
  });
}
