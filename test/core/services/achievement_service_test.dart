import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/review_schedule.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/achievement_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/achievement_checker.dart';

import '../../helpers/hive_test_helper.dart';

class _HeldAchievements extends AchievementRepository {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> save(Achievement achievement) async {
    await super.save(achievement);
    if (!entered.isCompleted) {
      entered.complete();
      await release.future;
    }
  }
}

void main() {
  setUp(() async {
    ProfileScope.reset();
    await setUpHiveForTesting();
  });
  tearDown(tearDownHiveForTesting);

  test('聚合当前档案的复习、困难练习和挑战，重复检查不重复解锁', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    for (final profile in ['default', 'other']) {
      await HiveBoxes.reviewSchedules.put(
        '${profile}_poem',
        ReviewSchedule(
          poemId: 'poem',
          profileId: profile,
          currentRound: profile == 'default' ? 5 : 100,
          nextReviewDate: DateTime(2026, 12, 8),
        ),
      );
      await HiveBoxes.mathSessions.put(
        '${profile}_session',
        MathSession(
          id: 'session',
          profileId: profile,
          grade: 1,
          problemType: 'mixed',
          totalProblems: profile == 'default' ? 60 : 1000,
          difficulty: 'hard',
        ),
      );
      await HiveBoxes.challengeRecords.put(
        '${profile}_challenge',
        ChallengeRecord(
          id: 'challenge',
          profileId: profile,
          mode: 'fixed',
          score: 0,
          totalAnswered: profile == 'default' ? 40 : 1000,
          correctCount: 0,
          bestCombo: 0,
          grade: 1,
          semester: '上',
          difficulty: 'hard',
          durationSeconds: 60,
        ),
      );
    }
    final service = container.read(achievementServiceProvider);
    final mutation = PracticeDraftRepository();
    final unlocked = await service.check(mutation: mutation);
    final achievements = container.read(achievementRepositoryProvider);
    expect(
      unlocked.map((item) => item.id),
      unorderedEquals(['review_complete_5', 'math_hard_100']),
    );
    expect(achievements.getById('review_complete_20')!.progress, 0.25);
    expect(achievements.getById('math_hard_500')!.progress, 0.2);
    expect(achievements.getById('math_hard_perfect')!.isUnlocked, isFalse);
    expect(achievements.getAll(), hasLength(AchievementDefinitions.all.length));
    expect(await service.check(mutation: mutation), isEmpty);
    expect(achievements.getById('review_complete_5')!.isUnlocked, isTrue);
  });

  test('单次成就只使用显式传入的会话，不额外保存挑战映射的会话', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final unlocked = await container
        .read(achievementServiceProvider)
        .check(
          mutation: PracticeDraftRepository(),
          latestSession: MathSession(
            id: 'challenge-only',
            profileId: 'default',
            grade: 1,
            problemType: 'mixed',
            totalProblems: 10,
            correctCount: 10,
            difficulty: 'hard',
          ),
        );
    expect(unlocked.map((item) => item.id), contains('math_hard_perfect'));
    expect(HiveBoxes.mathSessions.values, isEmpty);
  });

  test('恢复期间以及恢复完成后，旧调用屏障都不能写入成就', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final mutation = PracticeDraftRepository();
    final service = container.read(achievementServiceProvider);
    await PracticeDraftRepository.whileRestoring(() async {
      await expectLater(service.check(mutation: mutation), throwsStateError);
      await PracticeDraftRepository.clearAll();
    });
    await expectLater(service.check(mutation: mutation), throwsStateError);
    expect(HiveBoxes.achievements.values, isEmpty);
  });

  test('恢复等待已经进入的整个成就批次，旧页面不能获得可用结果', () async {
    final repository = _HeldAchievements();
    final container = ProviderContainer(
      overrides: [achievementRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
    final check = container
        .read(achievementServiceProvider)
        .check(mutation: PracticeDraftRepository());
    final rejected = expectLater(check, throwsStateError);
    await repository.entered.future;
    int? snapshotCount;
    final restoring = PracticeDraftRepository.whileRestoring(() async {
      snapshotCount = HiveBoxes.achievements.length;
    });
    expect(snapshotCount, isNull);
    repository.release.complete();
    await rejected;
    await restoring;
    expect(snapshotCount, AchievementDefinitions.all.length);
  });

  test('异步保存后所有权失效，立即停止后续成就写入', () async {
    final repository = _HeldAchievements();
    final container = ProviderContainer(
      overrides: [achievementRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
    var current = true;
    final check = container
        .read(achievementServiceProvider)
        .check(
          mutation: PracticeDraftRepository(),
          ensureCurrent: () {
            if (!current) throw StateError('旧页面租约失效');
          },
        );
    final rejected = expectLater(check, throwsStateError);
    await repository.entered.future;
    current = false;
    repository.release.complete();
    await rejected;
    expect(HiveBoxes.achievements.length, 1);
  });
}
