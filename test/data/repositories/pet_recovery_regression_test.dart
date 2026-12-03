import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/data/providers/provider_invalidation.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/parent_access_test_helper.dart';

import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/core/constants/hive_keys.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_course_repository.dart';
import 'package:poemath/data/repositories/english_progress_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/features/pet/pet_overlay_host.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/pet_collection_test_support.dart';
import '../../helpers/english_fixture.dart';
import '../../helpers/pet_asset_fixture.dart';

class FailActivities extends Mock implements Box<LearningActivity> {}

class FakeActivity extends Fake implements LearningActivity {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(FakeActivity()));
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);
  test('恢复备份后新仓储可写，旧仓储仍拒绝写入', () async {
    await unlockParentForTesting();
    addTearDown(lockParentForTesting);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final pets = container.read(petRepositoryProvider);
    final checkIns = container.read(checkInRepositoryProvider);
    await selectPetForTest(pets, 'tiger');
    await checkIns.updateToday(addStars: 1);
    final backup = BackupService();
    final raw = await backup.exportToJson();
    await backup.restoreFromJson(raw);
    invalidateAllHiveProviders(container.invalidate);
    expect(identical(container.read(petRepositoryProvider), pets), false);
    expect(
      identical(container.read(checkInRepositoryProvider), checkIns),
      false,
    );
    await expectLater(pets.selectPet('rabbit'), throwsStateError);
    await selectPetForTest(container.read(petRepositoryProvider), 'rabbit');
    expect(
      container.read(petRepositoryProvider).getState().activePetId,
      'rabbit',
    );
    await expectLater(checkIns.updateToday(addStars: 1), throwsStateError);
    await container.read(checkInRepositoryProvider).updateToday(addStars: 1);
    expect(
      container.read(checkInRepositoryProvider).getToday()!.starsEarned,
      2,
    );
    await selectPetForTest(PetCollectionRepository(), 'rabbit');
  });
  test('英语活动保存失败后切换伙伴，重试沿用完成时的伙伴', () async {
    final root = await Directory.systemTemp.createTemp('pet-review-english-');
    addTearDown(() => root.delete(recursive: true));
    final courses = EnglishCourseRepository(
      directoryProvider: () async => root,
    );
    final book = englishBook(), course = englishCourse();
    await courses.seed(book, course, check: () {});
    final progress = EnglishProgressRepository(book, courses);
    final pets = PetCollectionRepository();
    await selectPetForTest(pets, 'tiger');
    final q = buildEnglishQuestions(course, EnglishPracticeKind.meaning).first;
    final attempt = EnglishAttempt(
      id: 'completion-before-failure',
      lessonId: q.lessonId,
      title: '词义练习',
      kind: 'practice',
      completedAt: DateTime(2026, 11, 29, 10),
      durationSeconds: 20,
      answers: [
        EnglishAnswer(question: q, answer: q.answers.first, correct: true),
      ],
    );
    final real = HiveBoxes.learningActivities;
    final fail = FailActivities();
    when(() => fail.get(any<String>()))
        .thenAnswer((i) => real.get(i.positionalArguments.first));
    when(() => fail.put(any<String>(), any<LearningActivity>()))
        .thenAnswer((_) async => throw StateError('simulated disk failure'));
    HiveBoxes.learningActivities = fail;
    try {
      await expectLater(progress.complete(attempt), throwsStateError);
    } finally {
      HiveBoxes.learningActivities = real;
    }
    expect(progress.load().attempts.single.id, attempt.id);
    expect(real.length, 0);
    await selectPetForTest(pets, 'lion');
    await progress.complete(attempt);
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(pets.getState().companions['lion']!.experience, 0);
  });
  testWidgets('伙伴数据损坏时学习页仍可操作且原文保留', (tester) async {
    await tester.runAsync(
      () => HiveBoxes.userStats.put(
        'default_stats',
        UserStats(profileId: 'default', petCollectionJson: '{"version":1}'),
      ),
    );
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: PetOverlayHost(
            child: Scaffold(body: Text('learning-still-available')),
          ),
        ),
      ),
    );
    final error = tester.takeException();
    expect(error, isNull);
    expect(find.text('learning-still-available'), findsOneWidget);
    expect(
      HiveBoxes.userStats.get('default_stats')!.petCollectionJson,
      '{"version":1}',
    );
    await tester.pumpWidget(const SizedBox());
  });
  test('跨时区补偿使用完成时日历日期并保持幂等', () async {
    final pets = PetCollectionRepository();
    await selectPetForTest(pets, 'tiger');
    // Source device was one timezone hour ahead: midnight 30th versus local 23:00 29th.
    final instant = DateTime(2026, 11, 29, 23).toUtc();
    final intent = PetRewardIntent(
      profileId: 'default',
      activityId: 'timezone-retry',
      activityType: LearningActivityType.englishPractice,
      completedAt: instant,
      completedDay: '2026-11-30',
      petId: 'tiger',
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );
    await HiveBoxes.learningActivities.put(
      'default_timezone-retry',
      LearningActivity(
        id: intent.activityId,
        profileId: 'default',
        activityType: intent.activityType.name,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 0,
        durationSeconds: 20,
        completedAt: instant,
        petRewardIntentJson: jsonEncode(intent.toJson()),
      ),
    );
    await LearningActivityRepository().reconcilePendingPetRewards();
    expect(pets.getState().supplementalStarsEarned('2026-11-30'), 0);
    expect(pets.getState().companions['tiger']!.experience, 10);
    expect(HiveBoxes.checkIns.get('default_2026-11-29'), isNull);
    expect(HiveBoxes.checkIns.get('default_2026-11-30'), isNull);
    await LearningActivityRepository().reconcilePendingPetRewards();
    expect(HiveBoxes.checkIns.get('default_2026-11-30'), isNull);
  });

  test('恢复旧 v1 回执时修复缺失的历史每日星星汇总且不重复发奖', () async {
    final instant = DateTime(2026, 11, 29, 23).toUtc();
    final intent = PetRewardIntent(
      profileId: 'default',
      activityId: 'legacy-timezone-retry',
      activityType: LearningActivityType.englishPractice,
      completedAt: instant,
      completedDay: '2026-11-30',
      petId: 'tiger',
      evidence: const PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: true,
      ),
    );
    final legacyReceipt = PetRewardReceipt(
      intent: intent,
      ruleVersion: PetRewardPolicy.legacySupplementalStarRuleVersion,
      experienceGranted: 10,
      experienceQuotaConsumed: 10,
      supplementalStarsGranted: 1,
    );
    final state = PetCollectionState.empty().copyWith(
      activePetId: 'tiger',
      freeClaimedSpeciesId: 'tiger',
      companions: {
        'tiger': const PetCompanionState(speciesId: 'tiger', experience: 10),
      },
      rewards: [legacyReceipt],
    );
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(
        profileId: 'default',
        totalStars: 1,
        petCollectionJson: state.toJsonString(),
      ),
    );
    await HiveBoxes.learningActivities.put(
      'default_${intent.activityId}',
      LearningActivity(
        id: intent.activityId,
        profileId: 'default',
        activityType: intent.activityType.name,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 0,
        durationSeconds: 20,
        completedAt: instant,
        petRewardIntentJson: jsonEncode(intent.toJson()),
      ),
    );

    await LearningActivityRepository().reconcilePendingPetRewards();

    expect(HiveBoxes.userStats.get('default_stats')!.totalStars, 1);
    expect(HiveBoxes.checkIns.get('default_2026-11-30')?.starsEarned, 1);
    expect(HiveBoxes.checkIns.get('default_2026-11-30')?.appliedActivityIds, [
      'pet-supplemental-star:${intent.activityId}',
    ]);
    await LearningActivityRepository().reconcilePendingPetRewards();
    expect(HiveBoxes.userStats.get('default_stats')!.totalStars, 1);
    expect(HiveBoxes.checkIns.get('default_2026-11-30')?.starsEarned, 1);
  });
  test('表达活动写入失败，正文和意图经 Hive 与备份往返后可补发', () async {
    await unlockParentForTesting();
    addTearDown(lockParentForTesting);
    final pets = PetCollectionRepository();
    await selectPetForTest(pets, 'tiger');
    final activities = LearningActivityRepository();
    final completedAt = DateTime(2026, 11, 30, 10);
    final record = PictureStoryPracticeRecord(
      id: 'saved-expression',
      profileId: 'default',
      promptId: 'prompt',
      promptVersion: 1,
      startedAt: completedAt.subtract(const Duration(seconds: 20)),
      completedAt: completedAt,
      status: 'completed',
      segmentsJson: '[]',
      answerText: '小猫在读书',
      totalDurationSeconds: 20,
      petRewardIntentJson: activities.capturePetReward(
        id: 'picture-story:saved-expression',
        activityType: LearningActivityType.pictureStoryExpression,
        completedAt: completedAt,
        petRewardEvidence: const PetRewardEvidence(
          activityCompletedAndSaved: true,
          hasRealParticipation: true,
        ),
      ),
    );
    await HiveBoxes.pictureStoryPractice.put(
      'default_saved-expression',
      record,
    );
    final real = HiveBoxes.learningActivities, failed = FailActivities();
    when(() => failed.get(any<String>()))
        .thenAnswer((i) => real.get(i.positionalArguments.first));
    when(() => failed.put(any<String>(), any<LearningActivity>()))
        .thenAnswer((_) async => throw StateError('activity write failed'));
    HiveBoxes.learningActivities = failed;
    try {
      await expectLater(
        activities.recordExpressionCompletion(record),
        throwsStateError,
      );
    } finally {
      HiveBoxes.learningActivities = real;
    }
    await HiveBoxes.pictureStoryPractice.close();
    HiveBoxes.pictureStoryPractice =
        await Hive.openBox<PictureStoryPracticeRecord>(
          HiveKeys.pictureStoryPracticeBox,
        );
    expect(
      HiveBoxes.pictureStoryPractice.values.single.petRewardIntentJson,
      record.petRewardIntentJson,
    );
    final backup = BackupService();
    final raw = await backup.exportToJson();
    await backup.restoreFromJson(raw);
    expect(
      HiveBoxes.pictureStoryPractice.values.single.petRewardIntentJson,
      record.petRewardIntentJson,
    );
    final restoredPets = PetCollectionRepository();
    await selectPetForTest(restoredPets, 'lion');
    expect(await activities.reconcilePendingPetRewards(), 1);
    expect(await activities.reconcilePendingPetRewards(), 0);
    expect(restoredPets.getState().companions['tiger']!.experience, 10);
    expect(restoredPets.getState().companions['lion']!.experience, 0);
    expect(HiveBoxes.checkIns.values, isEmpty);
  });

  test('大量已结算历史补偿会让出事件循环且不重复发奖', () async {
    const count = 1000;
    final rewards = <PetRewardReceipt>[];
    final activities = <String, LearningActivity>{};
    for (var i = 0; i < count; i++) {
      final intent = PetRewardIntent.capture(
        profileId: 'default',
        activityId: 'bench:$i',
        activityType: LearningActivityType.mathPractice,
        completedAt: DateTime(
          2026,
          1,
          1,
        ).add(Duration(days: i ~/ 6, minutes: i % 6)),
        petId: 'tiger',
        evidence: const PetRewardEvidence(
          activityCompletedAndSaved: true,
          hasRealParticipation: true,
        ),
      );
      rewards.add(
        PetRewardReceipt(
          intent: intent,
          ruleVersion: 1,
          experienceGranted: i < 200 ? 10 : 0,
          experienceQuotaConsumed: 10,
          supplementalStarsGranted: 0,
        ),
      );
      activities['default_${intent.activityId}'] = LearningActivity(
        id: intent.activityId,
        profileId: 'default',
        activityType: intent.activityType.name,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 3,
        durationSeconds: 20,
        completedAt: intent.completedAt,
        petRewardIntentJson: jsonEncode(intent.toJson()),
      );
    }
    final state = PetCollectionState.empty().copyWith(
      activePetId: 'tiger',
      companions: {
        'tiger': const PetCompanionState(speciesId: 'tiger', experience: 2000),
      },
      rewards: rewards,
    );
    await HiveBoxes.userStats.put(
      'default_stats',
      UserStats(profileId: 'default', petCollectionJson: state.toJsonString()),
    );
    await HiveBoxes.learningActivities.putAll(activities);
    var eventTurnRan = false;
    Timer.run(() => eventTurnRan = true);

    final countSettled = await LearningActivityRepository()
        .reconcilePendingPetRewards();
    expect(countSettled, 0);
    expect(eventTurnRan, true);
    expect(PetCollectionRepository().getState().rewards, hasLength(count));
  }, timeout: const Timeout(Duration(seconds: 90)));
  test('下载等待网络时仍可读取旧版离线动画', () async {
    final directory = await Directory.systemTemp.createTemp(
      'pet-review-assets-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final oldFixture = PetAssetFixture();
    final old = PetAssetService(
      manifest: oldFixture.manifest,
      baseUrl: 'https://example.test/',
      directoryProvider: () async => directory,
      clientFactory: () =>
          MockClient((_) async => http.Response.bytes(oldFixture.bytes, 200)),
    );
    await old.download(
      PetAssetFixture.id,
      token: PetDownloadToken(),
      onProgress: (_, _) {},
    );
    old.dispose();
    final fixture = PetAssetFixture(version: 'test-v2');
    final entered = Completer<void>(), response = Completer<http.Response>();
    final service = PetAssetService(
      manifest: fixture.manifest,
      baseUrl: 'https://example.test/',
      directoryProvider: () async => directory,
      clientFactory: () => MockClient((_) {
        entered.complete();
        return response.future;
      }),
    );
    addTearDown(service.dispose);
    final update = service
        .download(
          PetAssetFixture.id,
          token: PetDownloadToken(),
          onProgress: (_, _) {},
        )
        .then((_) => false, onError: (_) => true);
    await entered.future;
    try {
      final local = await service
          .installed(PetAssetFixture.id)
          .timeout(const Duration(seconds: 3));
      expect(local!.pack.version, 'test-v1');
      expect(response.isCompleted, false);
    } finally {
      response.complete(http.Response('unavailable', 503));
      expect(await update, true);
    }
  });
}
