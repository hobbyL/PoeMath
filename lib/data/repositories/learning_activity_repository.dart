// lib/data/repositories/learning_activity_repository.dart
//
// 层级：data/repositories
// 职责：学习活动事件写入和历史查询。Profile-scoped。

import 'dart:async';
import 'dart:convert';

import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/data/models/textbook_writing_attempt.dart';
import 'package:poemath/data/models/textbook_writing_progress.dart';
import 'package:poemath/data/models/textbook_recognition_progress.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/poem_practice_details.dart';

class LearningActivityRepository {
  static final Map<String, Future<void>> _inFlight = {};

  LearningActivity? getById(String id) {
    return HiveBoxes.learningActivities.get(ProfileScope.key(id));
  }

  List<LearningActivity> getAll() {
    final activities = {
      for (final activity in HiveBoxes.learningActivities.values)
        if (activity.profileId == ProfileScope.currentId) activity.id: activity,
    };
    // 表达正文先保存，活动事件随后写入。进程中断或第二次写入失败时，
    // 用已持久化的完成事实补齐查询；不改写记录，也不补造未知完成时间。
    for (final record in HiveBoxes.pictureStoryPractice.values) {
      final id = 'picture-story:${record.id}', completedAt = record.completedAt;
      if (record.profileId != ProfileScope.currentId ||
          record.status != 'completed' ||
          completedAt == null ||
          activities.containsKey(id)) {
        continue;
      }
      final int duration;
      try {
        // 重讲仍是同一次活动，沿用首遍时长和首次完成日期。
        duration =
            record.retellingState?.archived.firstOrNull?.totalDurationSeconds ??
            record.totalDurationSeconds;
      } on FormatException {
        // 损坏的重讲快照不能用最新一遍伪造首遍数据。
        continue;
      }
      if (duration < 0) continue;
      activities[id] = LearningActivity(
        id: id,
        profileId: record.profileId,
        activityType: LearningActivityType.pictureStoryExpression.name,
        totalItems: 1,
        successfulItems: 1,
        starsEarned: 0,
        durationSeconds: duration,
        completedAt: completedAt,
      );
    }
    return activities.values.toList()
      ..sort((a, b) => b.completedAt.compareTo(a.completedAt));
  }

  List<LearningActivity> completedBetween(
    DateTime startInclusive,
    DateTime endExclusive,
  ) {
    if (!startInclusive.isBefore(endExclusive)) {
      throw ArgumentError('startInclusive 必须早于 endExclusive');
    }
    return getAll()
        .where(
          (activity) =>
              !activity.completedAt.isBefore(startInclusive) &&
              activity.completedAt.isBefore(endExclusive),
        )
        .toList();
  }

  List<LearningActivity> forPoem(String poemId) => getAll()
      .where(
        (activity) =>
            activity.poemId != null &&
            PoemIdentity.canonical(activity.poemId!) ==
                PoemIdentity.canonical(poemId),
      )
      .toList();

  List<PoemLineResult> unresolvedLines(String poemId) {
    final history = <PoemPracticeDetails>[];
    for (final activity in forPoem(poemId).reversed) {
      final details = PoemPracticeDetails.decode(activity.detailsJson);
      if (details != null) history.add(details);
    }
    return unresolvedPoemLines(history);
  }

  /// Empty means completion was observed but no reward could be captured.
  /// Persist this value with the completed work; null is reserved for legacy.
  String capturePetReward({
    required String id,
    required LearningActivityType activityType,
    required DateTime completedAt,
    required PetRewardEvidence? petRewardEvidence,
  }) {
    String? captured;
    if (petRewardEvidence != null && petRewardEvidence.qualifies) {
      try {
        captured = jsonEncode(
          PetCollectionRepository()
              .captureCompletion(
                activityId: id,
                activityType: activityType,
                completedAt: completedAt,
                evidence: petRewardEvidence,
              )
              .toJson(),
        );
      } on Object catch (error, stackTrace) {
        // Keep the completed learning event even if optional pet state is
        // unreadable; this must never block the existing learning settlement.
        AppLogger.e(
          '宠物奖励意图捕获失败，学习活动仍会保存',
          tag: 'LearningActivity',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
    return captured ?? '';
  }

  /// 写入一次活动。相同 ID 和内容重放返回 false，不同内容复用 ID 时抛错。
  Future<bool> record({
    required String id,
    required LearningActivityType activityType,
    required int totalItems,
    required int successfulItems,
    required int starsEarned,
    required int durationSeconds,
    required DateTime completedAt,
    String? poemId,
    String? detailsJson,
    PetRewardEvidence? petRewardEvidence,
    String? petRewardIntentJson,
  }) async {
    final captured =
        petRewardIntentJson ??
        capturePetReward(
          id: id,
          activityType: activityType,
          completedAt: completedAt,
          petRewardEvidence: petRewardEvidence,
        );
    final activity = LearningActivity(
      id: id,
      profileId: ProfileScope.currentId,
      activityType: activityType.name,
      totalItems: totalItems,
      successfulItems: successfulItems,
      poemId: poemId == null ? null : PoemIdentity.canonical(poemId),
      starsEarned: starsEarned,
      durationSeconds: durationSeconds,
      completedAt: completedAt,
      detailsJson: detailsJson,
      petRewardIntentJson: captured.isEmpty ? null : captured,
    );
    _validate(activity);

    final key = ProfileScope.key(activity.id);
    final savedAndIntent = await PracticeDraftRepository().guard(() async {
      var saved = false;
      String? storedIntentJson;
      while (true) {
        final pending = _inFlight[key];
        if (pending != null) {
          await pending;
          continue;
        }

        final completer = Completer<void>();
        _inFlight[key] = completer.future;
        try {
          final existing = HiveBoxes.learningActivities.get(key);
          if (existing != null) {
            if (!_hasSamePayload(existing, activity)) {
              throw StateError('活动 ID ${activity.id} 已被不同内容使用');
            }
            storedIntentJson = existing.petRewardIntentJson;
          } else {
            await HiveBoxes.learningActivities.put(key, activity);
            saved = true;
            storedIntentJson = activity.petRewardIntentJson;
          }
        } finally {
          _inFlight.remove(key);
          completer.complete();
        }
        break;
      }
      return (saved, storedIntentJson);
    });
    final (saved, storedIntentJson) = savedAndIntent;
    if (storedIntentJson != null) {
      await _settlePetRewardSafely(storedIntentJson);
    }
    return saved;
  }

  Future<bool> recordEnglishCompletion(String bookId, EnglishAttempt attempt) =>
      record(
        id: 'english:$bookId:${attempt.id}',
        activityType: attempt.kind == 'speaking'
            ? LearningActivityType.englishSpeaking
            : LearningActivityType.englishPractice,
        totalItems: attempt.kind == 'speaking'
            ? attempt.spokenTexts.length + attempt.spokenItems.length
            : attempt.answers.length,
        successfulItems: attempt.kind == 'speaking' ? 0 : attempt.correct,
        starsEarned: 0,
        durationSeconds: attempt.durationSeconds,
        completedAt: attempt.completedAt,
        petRewardIntentJson: attempt.petRewardIntentJson ?? '',
      );

  Future<bool> recordWritingCompletion(WritingAttempt attempt) => record(
    id: 'textbook-writing:${attempt.id}',
    activityType: LearningActivityType.textbookWriting,
    totalItems: 1,
    successfulItems: 1,
    starsEarned: 0,
    durationSeconds: attempt.durationSeconds,
    completedAt: attempt.completedAt,
    petRewardIntentJson: attempt.petRewardIntentJson ?? '',
  );

  Future<bool> recordExpressionCompletion(
    PictureStoryPracticeRecord completed,
  ) => record(
    id: 'picture-story:${completed.id}',
    activityType: LearningActivityType.pictureStoryExpression,
    totalItems: 1,
    successfulItems: 1,
    starsEarned: 0,
    durationSeconds:
        completed.retellingState?.archived.firstOrNull?.totalDurationSeconds ??
        completed.totalDurationSeconds,
    completedAt: completed.completedAt!,
    petRewardIntentJson: completed.petRewardIntentJson ?? '',
  );

  Future<bool> recordRecognitionCompletion(RecognitionSession session) {
    final completedAt = DateTime.parse(session.completedAt!);
    final elapsed = completedAt
        .difference(DateTime.parse(session.startedAt))
        .inSeconds;
    return record(
      id: 'textbook-recognition:${session.id}',
      activityType: LearningActivityType.textbookRecognition,
      totalItems: 1,
      successfulItems: 1,
      starsEarned: 0,
      durationSeconds: elapsed < 0 ? 0 : elapsed,
      completedAt: completedAt,
      petRewardIntentJson: session.petRewardIntentJson ?? '',
    );
  }

  /// Completed source records are the durable outbox. Legacy records without
  /// a completion snapshot must never acquire rewards from today's selection.
  Future<void> _reconcileMissingActivities(void Function() check) async {
    Future<void> repair(
      String id,
      String? intent,
      Future<bool> Function() save,
    ) async {
      check();
      if (intent == null || getById(id) != null) return;
      try {
        await save();
      } on Object catch (error, stack) {
        AppLogger.e(
          '完成活动补录失败：$id',
          tag: 'LearningActivity',
          error: error,
          stackTrace: stack,
        );
      }
    }

    final settings = HiveBoxes.settings;
    for (final key in settings.keys.whereType<String>().toList()) {
      if (!key.startsWith(EnglishProgress.prefix) &&
          !key.startsWith('textbook_writing_v1:') &&
          !key.startsWith('textbook_recognition_v1:')) {
        continue;
      }
      await Future<void>.delayed(Duration.zero);
      check();
      try {
        final raw =
            jsonDecode(settings.get(key) as String) as Map<String, dynamic>;
        if (raw['profileId'] != ProfileScope.currentId) continue;
        final digest = textbookTextDigest(
          jsonEncode([raw['profileId'], raw['bookId'], raw['editionId']]),
        );
        if (!key.endsWith(':$digest')) throw const FormatException('完成记录归属不匹配');
        if (key.startsWith(EnglishProgress.prefix)) {
          final progress = EnglishProgress.fromJson(raw);
          for (final attempt in progress.attempts) {
            await repair(
              'english:${progress.bookId}:${attempt.id}',
              attempt.petRewardIntentJson,
              () => recordEnglishCompletion(progress.bookId, attempt),
            );
          }
        } else if (key.startsWith('textbook_writing_v1:')) {
          final progress = WritingProgress.fromJson(raw);
          for (final entry in progress.records.values) {
            for (final attempt in entry.attempts) {
              await repair(
                'textbook-writing:${attempt.id}',
                attempt.petRewardIntentJson,
                () => recordWritingCompletion(attempt),
              );
            }
          }
        } else {
          final session = RecognitionProgress.fromJson(raw).session;
          if (session != null &&
              session.finished &&
              session.completedAt != null) {
            await repair(
              'textbook-recognition:${session.id}',
              session.petRewardIntentJson,
              () => recordRecognitionCompletion(session),
            );
          }
        }
      } on Object catch (error, stack) {
        AppLogger.e(
          '完成记录补偿读取失败',
          tag: 'LearningActivity',
          error: error,
          stackTrace: stack,
        );
      }
    }
    for (final completed in HiveBoxes.pictureStoryPractice.values.toList()) {
      check();
      if (completed.profileId != ProfileScope.currentId ||
          completed.status != 'completed' ||
          completed.completedAt == null) {
        continue;
      }
      await repair(
        'picture-story:${completed.id}',
        completed.petRewardIntentJson,
        () => recordExpressionCompletion(completed),
      );
    }
  }

  /// Retries only rewards whose completion-time intent was saved with the
  /// activity. Legacy history without an intent is deliberately ignored.
  Future<int> reconcilePendingPetRewards() async {
    final guard = PracticeDraftRepository();
    final profile = ProfileScope.currentId;
    final revision = ProfileScope.revision;
    void check() {
      guard.assertCurrent();
      if (profile != ProfileScope.currentId ||
          revision != ProfileScope.revision) {
        throw StateError('档案已切换，停止伙伴奖励补偿');
      }
    }

    return guard.guard(() async {
      final before = PetCollectionRepository().getState().rewards.length;
      await _reconcileMissingActivities(check);
      check();
      // Parse and validate the journal once, including already-settled history.
      final receipts = {
        for (final receipt in PetCollectionRepository().getState().rewards)
          receipt.intent.activityId: receipt,
      };
      final summarized = {
        for (final day in HiveBoxes.checkIns.values)
          if (day.profileId == profile) ...day.appliedActivityIds,
      };
      var settledCount = receipts.length - before, visited = 0;
      final activities = HiveBoxes.learningActivities.values.toList();
      for (final activity in activities) {
        // Yield an event turn, not just another microtask, during long scans.
        if (++visited % 32 == 0) await Future<void>.delayed(Duration.zero);
        check();
        final intentJson = activity.petRewardIntentJson;
        if (activity.profileId != profile || intentJson == null) continue;
        try {
          final intent = PetRewardIntent.fromJson(jsonDecode(intentJson));
          final receipt = receipts[intent.activityId];
          if (receipt != null) {
            if (!receipt.intent.hasSameFacts(intent)) {
              throw StateError('活动奖励事实与回执不一致');
            }
            if (!summarized.contains(
              'pet-supplemental-star:${intent.activityId}',
            )) {
              await _summarizePetReward(receipt);
            }
          } else {
            final result = await _settlePetReward(intent);
            if (result != null) {
              receipts[intent.activityId] = result.receipt;
              if (!result.wasReplayed) settledCount++;
            }
          }
        } on Object catch (error, stackTrace) {
          AppLogger.e(
            '宠物奖励补偿失败：${activity.id}',
            tag: 'LearningActivity',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      return settledCount;
    });
  }

  Future<void> _settlePetRewardSafely(String intentJson) async {
    try {
      await _settlePetReward(PetRewardIntent.fromJson(jsonDecode(intentJson)));
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '宠物奖励结算失败，保留已保存的活动回执供补偿',
        tag: 'LearningActivity',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<PetRewardSettlement?> _settlePetReward(PetRewardIntent intent) async {
    final result = await PetCollectionRepository().settleReward(intent);
    if (ProfileScope.currentId != intent.profileId) return result;
    if (result != null) await _summarizePetReward(result.receipt);
    return result;
  }

  Future<void> _summarizePetReward(PetRewardReceipt receipt) async {
    // Only version 1 created supplemental stars. Keep this repair path for old
    // receipts; current receipts use rule v2 and never alter learning stars.
    if (receipt.ruleVersion !=
            PetRewardPolicy.legacySupplementalStarRuleVersion ||
        receipt.supplementalStarsGranted <= 0) {
      return;
    }
    final intent = receipt.intent;
    await CheckInRepository().updateForDate(
      // A calendar date belongs to the source device, not the retry timezone.
      DateTime.parse(intent.completedDay),
      activityId: 'pet-supplemental-star:${intent.activityId}',
      addStars: receipt.supplementalStarsGranted,
    );
  }

  void _validate(LearningActivity activity) {
    PoemPracticeDetails.decode(activity.detailsJson);
    if (activity.petRewardIntentJson case final intentJson?) {
      final intent = PetRewardIntent.fromJson(jsonDecode(intentJson));
      if (!intent.evidence.qualifies ||
          intent.activityId != activity.id ||
          intent.profileId != activity.profileId ||
          intent.activityType != activity.type ||
          !intent.completedAt.isAtSameMomentAs(activity.completedAt)) {
        throw const FormatException('宠物奖励意图与学习活动不匹配');
      }
    }
    if (activity.id.trim().isEmpty) {
      throw ArgumentError.value(activity.id, 'id', '不能为空');
    }
    if (activity.totalItems < 0) {
      throw RangeError.range(activity.totalItems, 0, null, 'totalItems');
    }
    if (activity.successfulItems < 0 ||
        activity.successfulItems > activity.totalItems) {
      throw RangeError.range(
        activity.successfulItems,
        0,
        activity.totalItems,
        'successfulItems',
      );
    }
    if (activity.starsEarned < 0 || activity.starsEarned > 3) {
      throw RangeError.range(activity.starsEarned, 0, 3, 'starsEarned');
    }
    if (activity.durationSeconds < 0) {
      throw RangeError.range(
        activity.durationSeconds,
        0,
        null,
        'durationSeconds',
      );
    }

    final requiresPoem = switch (activity.type) {
      LearningActivityType.poemRecitation ||
      LearningActivityType.poemQuiz ||
      LearningActivityType.poemDictation ||
      LearningActivityType.readAlong => true,
      _ => false,
    };
    if (requiresPoem &&
        (activity.poemId == null || activity.poemId!.trim().isEmpty)) {
      throw ArgumentError.value(activity.poemId, 'poemId', '诗词活动不能为空');
    }
    if (activity.poemId != null && activity.poemId!.trim().isEmpty) {
      throw ArgumentError.value(activity.poemId, 'poemId', '不能为空字符串');
    }
  }

  bool _hasSamePayload(LearningActivity left, LearningActivity right) {
    return left.id == right.id &&
        left.profileId == right.profileId &&
        left.activityType == right.activityType &&
        left.totalItems == right.totalItems &&
        left.successfulItems == right.successfulItems &&
        (left.poemId == null ? null : PoemIdentity.canonical(left.poemId!)) ==
            (right.poemId == null
                ? null
                : PoemIdentity.canonical(right.poemId!)) &&
        left.starsEarned == right.starsEarned &&
        left.durationSeconds == right.durationSeconds &&
        left.completedAt == right.completedAt &&
        left.detailsJson == right.detailsJson;
  }
}
