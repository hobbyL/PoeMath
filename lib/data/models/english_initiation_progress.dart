import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/textbook.dart';

DateTime initiationDate(Object? raw) {
  final date = DateTime.tryParse(englishString(raw, max: 80));
  if (date == null) throw const FormatException('启蒙记录日期无效');
  return date;
}

String initiationDigest(Object? raw) {
  final value = englishString(raw, max: 64);
  if (!Textbook.isValidId(value)) throw const FormatException('启蒙内容摘要无效');
  return value;
}

class EnglishStudyItem {
  const EnglishStudyItem({
    required this.fingerprint,
    required this.visitedAt,
    this.heardAt,
    this.voiceKey,
  });
  final String fingerprint;
  final DateTime visitedAt;
  final DateTime? heardAt;
  final String? voiceKey;
  Map<String, dynamic> toJson() => {
    'fingerprint': fingerprint,
    'visitedAt': visitedAt.toIso8601String(),
    'heardAt': heardAt?.toIso8601String(),
    'voiceKey': voiceKey,
  };
  factory EnglishStudyItem.fromJson(Object? raw) {
    final j = englishObject(raw);
    if ((j['heardAt'] == null) != (j['voiceKey'] == null)) {
      throw const FormatException('听过记录缺少音色或完成时间');
    }
    return EnglishStudyItem(
      fingerprint: initiationDigest(j['fingerprint']),
      visitedAt: initiationDate(j['visitedAt']),
      heardAt: j['heardAt'] == null ? null : initiationDate(j['heardAt']),
      voiceKey: j['voiceKey'] == null ? null : englishString(j['voiceKey']),
    );
  }
}

class EnglishLessonState {
  EnglishLessonState({
    required this.fingerprint,
    List<String> completedSteps = const [],
    this.finishedAt,
  }) : completedSteps = List.unmodifiable(completedSteps);
  final String fingerprint;
  final List<String> completedSteps;
  final DateTime? finishedAt;
  Map<String, dynamic> toJson() => {
    'fingerprint': fingerprint,
    'completedSteps': completedSteps,
    'finishedAt': finishedAt?.toIso8601String(),
  };
  factory EnglishLessonState.fromJson(Object? raw) {
    final j = englishObject(raw);
    final steps = englishList(
      j['completedSteps'],
      (v) => englishString(v, max: 160),
      max: 20,
    );
    if (steps.toSet().length != steps.length) {
      throw const FormatException('学习步骤重复');
    }
    return EnglishLessonState(
      fingerprint: initiationDigest(j['fingerprint']),
      completedSteps: steps,
      finishedAt: j['finishedAt'] == null
          ? null
          : initiationDate(j['finishedAt']),
    );
  }
}

class EnglishSpeakingTarget {
  const EnglishSpeakingTarget({
    required this.lessonId,
    required this.targetId,
    required this.fingerprint,
    required this.addedAt,
  });
  final String lessonId, targetId, fingerprint;
  final DateTime addedAt;
  Map<String, dynamic> toJson() => {
    'lessonId': lessonId,
    'targetId': targetId,
    'fingerprint': fingerprint,
    'addedAt': addedAt.toIso8601String(),
  };
  factory EnglishSpeakingTarget.fromJson(Object? raw) {
    final j = englishObject(raw);
    return EnglishSpeakingTarget(
      lessonId: englishString(j['lessonId'], max: 160),
      targetId: englishString(j['targetId'], max: 160),
      fingerprint: initiationDigest(j['fingerprint']),
      addedAt: initiationDate(j['addedAt']),
    );
  }
}

class EnglishSpokenItem {
  const EnglishSpokenItem({
    required this.targetId,
    required this.text,
    required this.fingerprint,
    required this.recordedAt,
    this.recordingId,
  });
  final String targetId, text, fingerprint;
  final DateTime recordedAt;
  final String? recordingId;
  Map<String, dynamic> toJson({bool portable = false}) => {
    'targetId': targetId,
    'text': text,
    'fingerprint': fingerprint,
    'recordedAt': recordedAt.toIso8601String(),
    if (!portable && recordingId != null) 'recordingId': recordingId,
  };
  factory EnglishSpokenItem.fromJson(Object? raw) {
    final j = englishObject(raw), recording = j['recordingId'];
    if (recording != null &&
        (recording is! String ||
            !RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(recording))) {
      throw const FormatException('本机录音身份无效');
    }
    return EnglishSpokenItem(
      targetId: englishString(j['targetId'], max: 160),
      text: englishString(j['text']),
      fingerprint: initiationDigest(j['fingerprint']),
      recordedAt: initiationDate(j['recordedAt']),
      recordingId: recording as String?,
    );
  }
}
