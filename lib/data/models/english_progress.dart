import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/data/models/english_initiation_progress.dart';
import 'package:poemath/data/models/english_initiation_course.dart';

class EnglishAttempt {
  EnglishAttempt({
    required this.id,
    this.petRewardIntentJson,
    required this.lessonId,
    required this.title,
    required this.kind,
    required this.completedAt,
    required this.durationSeconds,
    List<EnglishAnswer> answers = const [],
    List<String> spokenTexts = const [],
    List<String> recordingIds = const [],
    Map<String, String> spokenFingerprints = const {},
    List<EnglishSpokenItem> spokenItems = const [],
  }) : answers = List.unmodifiable(answers),
       spokenTexts = List.unmodifiable(spokenTexts),
       recordingIds = List.unmodifiable(recordingIds),
       spokenFingerprints = Map.unmodifiable(spokenFingerprints),
       spokenItems = List.unmodifiable(spokenItems);
  final List<EnglishSpokenItem> spokenItems;
  final String? petRewardIntentJson;
  final String id, lessonId, title, kind;
  final DateTime completedAt;
  final int durationSeconds;
  final List<EnglishAnswer> answers;
  final List<String> spokenTexts, recordingIds;
  final Map<String, String> spokenFingerprints;
  int get correct =>
      answers.where((a) => !a.hinted && !a.skipped && a.correct == true).length;
  int get graded => answers
      .where((a) => !a.skipped && (a.correct != null || a.parentPassed != null))
      .length;
  Map<String, dynamic> toJson({bool portable = false}) => {
    'id': id,
    if (petRewardIntentJson != null) 'petRewardIntentJson': petRewardIntentJson,
    'lessonId': lessonId,
    'title': title,
    'kind': kind,
    'completedAt': completedAt.toIso8601String(),
    'durationSeconds': durationSeconds,
    'answers': answers.map((a) => a.toJson()).toList(),
    'spokenTexts': spokenTexts,
    'spokenFingerprints': spokenFingerprints,
    // Opaque ids only; no filesystem path is ever serialized in progress.
    'recordingIds': portable ? <String>[] : recordingIds,
    if (spokenItems.isNotEmpty)
      'spokenItems': spokenItems
          .map((s) => s.toJson(portable: portable))
          .toList(),
  };
  factory EnglishAttempt.fromJson(Object? raw) {
    final j = englishObject(raw);
    final date = DateTime.tryParse(englishString(j['completedAt'], max: 80));
    final kind = englishString(j['kind'], max: 40);
    if (date == null || !['practice', 'speaking', 'study'].contains(kind)) {
      throw const FormatException('英语记录类型无效');
    }
    final ids = englishList(
      j['recordingIds'],
      (v) => englishString(v, max: 100),
      max: 500,
    );
    if (ids.any((id) => !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id))) {
      throw const FormatException('录音身份无效');
    }
    return EnglishAttempt(
      id: englishString(j['id'], max: 160),
      petRewardIntentJson: PetRewardIntent.validateCompletionJson(
        j['petRewardIntentJson'],
        completedAt: date,
        activityType: kind == 'speaking'
            ? LearningActivityType.englishSpeaking
            : LearningActivityType.englishPractice,
      ),
      lessonId: englishString(j['lessonId'], max: 160),
      title: englishString(j['title'], max: 500),
      kind: kind,
      completedAt: date,
      durationSeconds: englishInt(j['durationSeconds'], max: 86400),
      answers: englishList(j['answers'], EnglishAnswer.fromJson, max: 200),
      spokenTexts: englishList(
        j['spokenTexts'],
        (v) => englishString(v),
        max: 500,
      ),
      recordingIds: ids,
      spokenItems: englishList(
        j['spokenItems'] ?? <dynamic>[],
        EnglishSpokenItem.fromJson,
        max: 500,
      ),
      spokenFingerprints:
          englishObject(j['spokenFingerprints'] ?? <String, dynamic>{})
              .map((k, v) {
                if (!Textbook.isValidId(v is String ? v : '')) {
                  throw const FormatException('跟读内容版本无效');
                }
                return MapEntry(englishString(k, max: 160), v as String);
              }),
    );
  }
}

class EnglishProgress {
  EnglishProgress({
    required this.profileId,
    required this.bookId,
    required this.editionId,
    this.lastLessonId,
    this.lastTargetId,
    Map<String, EnglishReviewRecord> reviews = const {},
    List<EnglishAttempt> attempts = const [],
    this.version = 1,
    Map<String, EnglishStudyItem> studyItems = const {},
    Map<String, EnglishLessonState> lessonStates = const {},
    Map<String, EnglishSpeakingTarget> speakingQueue = const {},
  }) : reviews = Map.unmodifiable(reviews),
       attempts = List.unmodifiable(attempts),
       studyItems = Map.unmodifiable(studyItems),
       lessonStates = Map.unmodifiable(lessonStates),
       speakingQueue = Map.unmodifiable(speakingQueue);
  final int version;
  final Map<String, EnglishStudyItem> studyItems;
  final Map<String, EnglishLessonState> lessonStates;
  final Map<String, EnglishSpeakingTarget> speakingQueue;
  static const prefix = 'textbook_english_v1:';
  final String profileId, bookId, editionId;
  final String? lastLessonId, lastTargetId;
  final Map<String, EnglishReviewRecord> reviews;
  final List<EnglishAttempt> attempts;
  Map<String, dynamic> toJson({bool portable = false}) => {
    'version': version,
    if (version == 2) ...{
      'courseKind': 'builtinInitiation',
      'studyItems': studyItems.map((k, v) => MapEntry(k, v.toJson())),
      'lessonStates': lessonStates.map((k, v) => MapEntry(k, v.toJson())),
      'speakingQueue': speakingQueue.map((k, v) => MapEntry(k, v.toJson())),
    },
    'profileId': profileId,
    'bookId': bookId,
    'editionId': editionId,
    'lastLessonId': lastLessonId,
    'lastTargetId': lastTargetId,
    'reviews': reviews.map((k, v) => MapEntry(k, v.toJson())),
    'attempts': attempts.map((a) => a.toJson(portable: portable)).toList(),
  };
  factory EnglishProgress.fromJson(Object? raw) {
    final j = englishObject(raw);
    final id = englishString(j['bookId']);
    if (![1, 2].contains(j['version']) ||
        !Textbook.isValidId(id) ||
        (j['version'] == 2 &&
            (id != englishInitiationCourseId ||
                j['courseKind'] != 'builtinInitiation'))) {
      throw const FormatException('英语进度版本或原书无效');
    }
    final records = englishObject(j['reviews']);
    if (records.length > 20000) throw const FormatException('英语复习记录过多');
    final attempts = englishList(
      j['attempts'],
      EnglishAttempt.fromJson,
      max: 5000,
    );
    final v2 = j['version'] == 2;
    for (final attempt in attempts) {
      if ((!v2 && attempt.spokenItems.isNotEmpty) ||
          attempt.answers.any(
            (a) => (a.question.target.origin == 'builtinInitiation') != v2,
          ) ||
          (v2 &&
              (attempt.spokenTexts.isNotEmpty ||
                  attempt.recordingIds.isNotEmpty ||
                  attempt.spokenFingerprints.isNotEmpty ||
                  (attempt.kind != 'practice' && attempt.answers.isNotEmpty) ||
                  attempt.spokenItems.map((s) => s.targetId).toSet().length !=
                      attempt.spokenItems.length ||
                  (attempt.kind == 'speaking') !=
                      attempt.spokenItems.isNotEmpty))) {
        throw const FormatException('英语录音记录与进度版本不匹配');
      }
    }
    Map<String, T> decode<T>(String key, T Function(Object?) parse, int max) {
      if (!v2) return {};
      final map = englishObject(j[key]);
      if (map.length > max) throw const FormatException('启蒙进度条目过多');
      return map.map((k, v) => MapEntry(englishString(k, max: 500), parse(v)));
    }

    if (attempts.map((a) => a.id).toSet().length != attempts.length) {
      throw const FormatException('英语记录重复');
    }
    for (final attempt in attempts) {
      PetRewardIntent.validateCompletionJson(
        attempt.petRewardIntentJson,
        completedAt: attempt.completedAt,
        activityType: attempt.kind == 'speaking'
            ? LearningActivityType.englishSpeaking
            : LearningActivityType.englishPractice,
        profileId: englishString(j['profileId'], max: 160),
        activityId: 'english:$id:${attempt.id}',
      );
    }
    return EnglishProgress(
      profileId: englishString(j['profileId'], max: 160),
      bookId: id,
      editionId: englishString(j['editionId'], max: 160),
      lastLessonId: j['lastLessonId'] == null
          ? null
          : englishString(j['lastLessonId'], max: 160),
      lastTargetId: j['lastTargetId'] == null
          ? null
          : englishString(j['lastTargetId'], max: 160),
      reviews: records.map(
        (k, v) => MapEntry(
          englishString(k, max: 500),
          EnglishReviewRecord.fromJson(v),
        ),
      ),
      attempts: attempts,
      version: j['version'] as int,
      studyItems: decode('studyItems', EnglishStudyItem.fromJson, 20000),
      lessonStates: decode('lessonStates', EnglishLessonState.fromJson, 500),
      speakingQueue: decode(
        'speakingQueue',
        EnglishSpeakingTarget.fromJson,
        4000,
      ),
    );
  }
}
