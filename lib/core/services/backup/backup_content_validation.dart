import 'dart:convert';

import 'package:poemath/core/services/backup/backup_field_validation.dart'
    as fields;
import 'package:poemath/data/models/assistant_message.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/math_textbook_progress.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/data/models/textbook_exercise_progress.dart';
import 'package:poemath/data/models/textbook_recognition_progress.dart';
import 'package:poemath/data/models/textbook_writing_progress.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';

// 教材进度、看图表达与助手会话的嵌套内容及关联关系。

const String textbookReadingPrefix = 'textbook_reading_v1:';
const String textbookRecognitionPrefix = 'textbook_recognition_v1:';
const String textbookWritingPrefix = 'textbook_writing_v1:';
const String textbookExercisePrefix = 'textbook_exercise_v1:';
const String textbookMathPrefix = MathTextbookProgress.prefix;
const String textbookEnglishPrefix = EnglishProgress.prefix;

void validateAssistantData(Map<String, dynamic> data) {
  if (!data.containsKey('conversations') && !data.containsKey('messages')) {
    return;
  }
  if (!data.containsKey('conversations') || !data.containsKey('messages')) {
    fields.invalidField('conversations/messages', '会话和消息须一起提供');
  }
  final conversations = <String, int>{};
  final boundaries = <String, int>{};
  fields.validateList(data, 'conversations', (m, path) {
    for (final key in ['id', 'profileId', 'title', 'createdAt', 'updatedAt']) {
      fields.requiredString(m, key, path);
    }
    fields.validateOptionalDate(m, 'createdAt', path);
    fields.validateOptionalDate(m, 'updatedAt', path);
    fields.optionalNonNegativeInt(m, 'contextBaseIndex', path);
    final key = '${m['profileId']}_${m['id']}';
    if (conversations.containsKey(key)) fields.invalidField(path, '会话 ID 重复');
    conversations[key] = 0;
    boundaries[key] = m['contextBaseIndex'] as int? ?? 0;
  });
  final ids = <String>{};
  fields.validateList(data, 'messages', (m, path) {
    for (final key in [
      'id',
      'profileId',
      'conversationId',
      'role',
      'createdAt',
    ]) {
      fields.requiredString(m, key, path);
    }
    if (m['content'] is! String) fields.invalidField(path, '消息内容类型无效');
    if (!MessageRole.values.map((r) => r.name).contains(m['role'])) {
      fields.invalidField(path, '消息角色无效');
    }
    for (final key in ['toolName', 'toolCallId']) {
      if (m[key] != null && m[key] is! String) {
        fields.invalidField(path, '工具字段类型无效');
      }
    }
    fields.validateOptionalDate(m, 'createdAt', path);
    if (!ids.add('${m['profileId']}_${m['id']}')) {
      fields.invalidField(path, '消息 ID 重复');
    }
    final parent = '${m['profileId']}_${m['conversationId']}';
    if (!conversations.containsKey(parent)) {
      fields.invalidField(path, '消息对应会话不存在');
    }
    conversations[parent] = conversations[parent]! + 1;
  });
  for (final entry in boundaries.entries) {
    if (entry.value > conversations[entry.key]!) {
      fields.invalidField('contextBaseIndex', '超出消息范围');
    }
  }
}

void validateTextbookLearning(Map<String, dynamic> data) {
  if (data.containsKey('englishProgressVersion') &&
      (![1, 2].contains(data['englishProgressVersion']) ||
          !data.containsKey('textbookLearning'))) {
    fields.invalidField('englishProgressVersion', '英语进度版本或数据段无效');
  }
  if (data.containsKey('mathTextbookProgressVersion') &&
      (data['mathTextbookProgressVersion'] != 1 ||
          !data.containsKey('textbookLearning'))) {
    fields.invalidField('mathTextbookProgressVersion', '数学教材进度版本或数据段无效');
  }
  if (!data.containsKey('textbookLearning')) return;
  final learning = data['textbookLearning'];
  if (learning is! Map<String, dynamic>) {
    fields.invalidField('textbookLearning', '必须是 JSON 对象');
  }
  if (learning.length > 10000) {
    fields.invalidField('textbookLearning', '教材进度条目超过范围');
  }
  for (final entry in learning.entries) {
    _validateTextbookProgressEntry(entry.key, entry.value);
  }
  final hasV2 = learning.entries.any(
    (e) =>
        e.key.startsWith(textbookEnglishPrefix) &&
        EnglishProgress.fromJson(jsonDecode(e.value as String)).version == 2,
  );
  if ((hasV2 ? 2 : 1) != (data['englishProgressVersion'] ?? 1)) {
    fields.invalidField('englishProgressVersion', '英语进度版本与内容不一致');
  }
}

void _validateTextbookProgressEntry(String key, Object? value) {
  final path = 'textbookLearning.$key';
  final maxBytes = key.startsWith(textbookWritingPrefix)
      ? WritingProgress.maxEncodedBytes
      : 4 * 1024 * 1024;
  if (value is! String || utf8.encode(value).length > maxBytes) {
    fields.invalidField(path, '进度必须是有效的 JSON 字符串');
  }
  final parsed = jsonDecode(value);
  if (parsed is! Map<String, dynamic>) {
    fields.invalidField(path, '进度必须是 JSON 对象');
  }
  try {
    if (key.startsWith(textbookReadingPrefix)) {
      final match = RegExp(r'^textbook_reading_v1:([^:]+):([a-f0-9]{64})$')
          .firstMatch(key);
      if (match == null || Uri.decodeComponent(match.group(1)!).isEmpty) {
        fields.invalidField(path, '阅读进度键无效');
      }
      final page = parsed['page'];
      final matchValue = parsed['match'];
      if (page is! int ||
          page < 1 ||
          matchValue is! String ||
          !TextbookMatch.values.any((item) => item.name == matchValue)) {
        fields.invalidField(path, '阅读进度内容无效');
      }
      TextbookReading.fromJson(parsed);
      return;
    }

    final prefix = <String>[
      textbookRecognitionPrefix,
      textbookWritingPrefix,
      textbookExercisePrefix,
      textbookMathPrefix,
      textbookEnglishPrefix,
    ].where(key.startsWith).firstOrNull;
    if (prefix == null ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(key.substring(prefix.length))) {
      fields.invalidField(path, '教材学习进度键无效');
    }
    final profileId = parsed['profileId'];
    final bookId = parsed['bookId'];
    final editionId = parsed['editionId'];
    if (profileId is! String ||
        profileId.isEmpty ||
        bookId is! String ||
        !Textbook.isValidId(bookId) ||
        editionId is! String ||
        editionId.isEmpty ||
        key !=
            '$prefix${textbookTextDigest(jsonEncode([profileId, bookId, editionId]))}') {
      fields.invalidField(path, '进度与教材或档案标识不匹配');
    }
    switch (prefix) {
      case textbookRecognitionPrefix:
        RecognitionProgress.fromJson(parsed);
      case textbookWritingPrefix:
        WritingProgress.fromJson(parsed);
      case textbookExercisePrefix:
        TextbookExerciseProgress.fromJson(parsed);
      case textbookMathPrefix:
        MathTextbookProgress.fromJson(parsed);
      case textbookEnglishPrefix:
        final english = EnglishProgress.fromJson(parsed);
        if (textbookContentDigest(parsed) !=
            textbookContentDigest(english.toJson(portable: true))) {
          fields.invalidField(path, '英语备份只允许文字进度，不得含录音文件或额外字段');
        }
    }
  } on Object {
    fields.invalidField(path, '教材学习进度内容无效');
  }
}

void validatePictureStoryPractice(Map<String, dynamic> data) {
  if (!data.containsKey('pictureStoryPractice')) return;
  final ids = <String>{};
  fields.validateList(data, 'pictureStoryPractice', (item, path) {
    for (final key in ['id', 'profileId', 'promptId', 'status']) {
      fields.requiredString(item, key, path);
    }
    if (item['status'] != 'completed') {
      fields.invalidField('$path.status', '只允许已完成的表达记录');
    }
    final identity = '${item['profileId']}_${item['id']}';
    if (!ids.add(identity)) fields.invalidField(path, '表达记录 ID 重复');
    final promptVersion = fields.requiredInt(item, 'promptVersion', path);
    if (promptVersion < 1) fields.invalidField('$path.promptVersion', '题目版本无效');
    final startedAt = item['startedAt'];
    if (startedAt is! String || DateTime.tryParse(startedAt) == null) {
      fields.invalidField('$path.startedAt', '必须是有效的 ISO 日期字符串');
    }
    final completedAt = item['completedAt'];
    if (completedAt is! String || DateTime.tryParse(completedAt) == null) {
      fields.invalidField('$path.completedAt', '必须是有效的 ISO 日期字符串');
    }
    for (final key in [
      'segmentsJson',
      'answerText',
      'feedbackJson',
      'revisionsJson',
    ]) {
      if (item[key] is! String) fields.invalidField('$path.$key', '必须是字符串');
    }
    fields.requiredNonNegativeInt(item, 'totalDurationSeconds', path);
    fields.requiredNonNegativeInt(item, 'feedbackRevision', path);
    if (item['usedHints'] is! bool) {
      fields.invalidField('$path.usedHints', '必须是布尔值');
    }
    fields.optionalNullableString(item, 'revisionDraft', path);
    fields.optionalNullableString(item, 'petRewardIntentJson', path);
    if (item['petRewardIntentJson'] case final String intent
        when intent.isNotEmpty) {
      final frozen = PetRewardIntent.fromJson(jsonDecode(intent));
      if (frozen.profileId != item['profileId'] ||
          frozen.activityId != 'picture-story:${item['id']}' ||
          frozen.activityType != LearningActivityType.pictureStoryExpression ||
          !frozen.completedAt.isAtSameMomentAs(
            DateTime.parse(item['completedAt'] as String),
          )) {
        fields.invalidField('$path.petRewardIntentJson', '奖励意图与表达记录不匹配');
      }
    }
    if (item['retellingState'] case final state?) {
      PictureStoryRetellingState.fromJson(state, portable: true);
    }

    final rawSegments = jsonDecode(item['segmentsJson'] as String);
    if (rawSegments is! List || rawSegments.length > 2000) {
      fields.invalidField('$path.segmentsJson', '分段必须是有限数组');
    }
    for (var index = 0; index < rawSegments.length; index++) {
      final segment = rawSegments[index];
      final segmentPath = '$path.segmentsJson[$index]';
      if (segment is! Map<String, dynamic>) {
        fields.invalidField(segmentPath, '分段必须是 JSON 对象');
      }
      fields.requiredString(segment, 'id', segmentPath);
      fields.optionalNonNegativeInt(segment, 'position', segmentPath);
      fields.optionalNonNegativeInt(segment, 'questionIndex', segmentPath);
      fields.optionalNonNegativeInt(segment, 'durationSeconds', segmentPath);
      for (final key in ['transcript', 'recognitionMode']) {
        if (segment[key] != null && segment[key] is! String) {
          fields.invalidField('$segmentPath.$key', '必须是字符串');
        }
      }
      fields.optionalNullableString(segment, 'editedText', segmentPath);
      if (segment.containsKey('audioPath') && segment['audioPath'] != '') {
        fields.invalidField('$segmentPath.audioPath', '备份不得包含录音路径');
      }
    }
    final feedbackJson = item['feedbackJson'] as String;
    if (feedbackJson.isNotEmpty && jsonDecode(feedbackJson) is! Map) {
      fields.invalidField('$path.feedbackJson', '反馈必须是 JSON 对象');
    }
    final revisions = jsonDecode(item['revisionsJson'] as String);
    if (revisions is! List || revisions.length > 2000) {
      fields.invalidField('$path.revisionsJson', '表达修改记录必须是有限数组');
    }
    for (var index = 0; index < revisions.length; index++) {
      final revision = revisions[index];
      final revisionPath = '$path.revisionsJson[$index]';
      if (revision is! Map<String, dynamic>) {
        fields.invalidField(revisionPath, '表达修改记录必须是 JSON 对象');
      }
      if (revision['answer'] is! String ||
          revision['feedbackJson'] is! String) {
        fields.invalidField(revisionPath, '表达修改记录内容无效');
      }
      final revisionFeedback = revision['feedbackJson'] as String;
      if (revisionFeedback.isNotEmpty && jsonDecode(revisionFeedback) is! Map) {
        fields.invalidField('$revisionPath.feedbackJson', '反馈必须是 JSON 对象');
      }
      final createdAt = revision['createdAt'];
      if (createdAt is! String || DateTime.tryParse(createdAt) == null) {
        fields.invalidField('$revisionPath.createdAt', '必须是有效的 ISO 日期字符串');
      }
    }
  });
}
