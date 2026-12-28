import 'dart:convert';

import 'package:poemath/core/services/backup/backup_field_validation.dart'
    as fields;
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/models/math_textbook_session_context.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/models/review_schedule.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/math_mistake_repository.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/domain/poem_review_history.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';

// 学习记录的业务约束：诗词、数学、活动与奖励事实。

void validatePoemProgress(Map<String, dynamic> item, String path) {
  fields.validateAppliedActivityIds(item, path);
  fields.requiredString(item, 'poemId', path);
  fields.requiredString(item, 'profileId', path);
  fields.optionalInt(
    item,
    'status',
    path,
    min: 0,
    max: LearningStatus.values.length - 1,
  );
  fields.optionalInt(item, 'masteryLevel', path, min: 0, max: 5);
  fields.optionalNonNegativeInt(item, 'studyCount', path);
  fields.optionalNonNegativeInt(item, 'stars', path);
  fields.validateOptionalDate(item, 'lastStudiedAt', path);
  fields.validateOptionalDate(item, 'firstStudiedAt', path);
  fields.validateOptionalDate(item, 'firstMasteredAt', path);
}

void validatePoemFavorite(Map<String, dynamic> item, String path) {
  fields.requiredString(item, 'poemId', path);
  fields.requiredString(item, 'profileId', path);
  fields.validateOptionalDate(item, 'createdAt', path);
}

void validateReviewSchedule(Map<String, dynamic> item, String path) {
  fields.optionalNullableString(item, 'historyJson', path);
  try {
    PoemReviewHistory.decode(item['historyJson'] as String?);
  } on FormatException {
    fields.invalidField('$path.historyJson', '复习历史格式无效');
  }
  fields.requiredString(item, 'poemId', path);
  fields.requiredString(item, 'profileId', path);
  fields.optionalInt(
    item,
    'currentRound',
    path,
    min: 0,
    max: ReviewSchedule.intervals.length,
  );
  fields.validateOptionalDate(item, 'nextReviewDate', path);
  fields.validateOptionalDate(item, 'lastReviewedAt', path);
  fields.optionalBool(item, 'isCompleted', path);
  fields.optionalScore(item, 'lastScore', path);
}

void validateMathMistake(Map<String, dynamic> item, String path) {
  fields.validateAppliedActivityIds(item, path);
  for (final key in <String>[
    'id',
    'profileId',
    'problemText',
    'correctAnswer',
    'userAnswer',
    'problemType',
  ]) {
    fields.requiredString(item, key, path);
  }
  fields.requiredInt(item, 'grade', path);
  fields.optionalNullableString(item, 'errorType', path);
  fields.optionalNullableString(item, 'solutionStepsJson', path);
  fields.validateOptionalDate(item, 'createdAt', path);
  fields.optionalBool(item, 'isResolved', path);
  fields.optionalNonNegativeInt(item, 'retryCount', path);
  fields.optionalNonNegativeInt(item, 'wrongCount', path);
  fields.validateOptionalDate(item, 'lastWrongAt', path);
  fields.optionalInt(
    item,
    'consolidationRound',
    path,
    min: 0,
    max: MathMistakeRepository.consolidationIntervals.length,
  );
  fields.validateOptionalDate(item, 'nextConsolidationDate', path);
  for (final key in ['skillId', 'semester', 'problemJson', 'attemptJson']) {
    fields.optionalNullableString(item, key, path);
  }
  fields.optionalNullableString(item, 'repracticeHistoryJson', path);
  fields.optionalNullableString(item, 'textbookSourcesJson', path);
  fields.optionalNullableString(item, 'worksheetSourcesJson', path);
  fields.optionalBool(item, 'answerConfirmed', path);
  try {
    MathMistake.decodeTextbookSources(
      item['textbookSourcesJson'] as String? ?? '[]',
    );
  } on Object {
    fields.invalidField('$path.textbookSourcesJson', '教材错题来源快照无效');
  }
  try {
    MathMistake.decodeWorksheetSources(
      item['worksheetSourcesJson'] as String? ?? '[]',
    );
  } on Object {
    fields.invalidField('$path.worksheetSourcesJson', '练习卷错题来源快照无效');
  }
  try {
    final rawHistory = jsonDecode(
      item['repracticeHistoryJson'] as String? ?? '[]',
    );
    if (rawHistory is! List || rawHistory.length > 20000) {
      fields.invalidField('$path.repracticeHistoryJson', '重练历史必须是有限数组');
    }
    for (final result in rawHistory) {
      MathRepracticeResult.fromJson(result);
    }
  } on Object {
    fields.invalidField('$path.repracticeHistoryJson', '重练历史格式无效');
  }
  if (item['semester'] != null) {
    fields.optionalEnumString(item, 'semester', path, const {'上', '下'});
  }
  if (item['problemJson'] != null) {
    try {
      MathProblem.fromJson(
        jsonDecode(item['problemJson'] as String) as Map<String, dynamic>,
      );
    } catch (_) {
      fields.invalidField('$path.problemJson', '题目快照无效');
    }
  }
  if (item['attemptJson'] != null) {
    try {
      if (jsonDecode(item['attemptJson'] as String) is! Map<String, dynamic>) {
        fields.invalidField('$path.attemptJson', '过程作答必须为对象');
      }
    } catch (_) {
      fields.invalidField('$path.attemptJson', '过程作答无效');
    }
  }
}

void validateMathSession(Map<String, dynamic> item, String path) {
  fields.optionalBool(item, 'isComplete', path);
  for (final key in <String>['id', 'profileId', 'problemType']) {
    fields.requiredString(item, key, path);
  }
  fields.requiredInt(item, 'grade', path);
  fields.requiredNonNegativeInt(item, 'totalProblems', path);
  fields.optionalNonNegativeInt(item, 'correctCount', path);
  fields.optionalNonNegativeInt(item, 'durationSeconds', path);
  fields.optionalNonNegativeInt(item, 'starsEarned', path);
  fields.validateOptionalDate(item, 'startedAt', path);
  fields.validateOptionalDate(item, 'finishedAt', path);
  fields.optionalNullableString(item, 'semester', path);
  fields.optionalNullableString(item, 'difficulty', path);
  if (item['semester'] != null) {
    fields.optionalEnumString(item, 'semester', path, const <String>{'上', '下'});
  }
  if (item['difficulty'] != null) {
    fields.optionalEnumString(item, 'difficulty', path, const <String>{
      'easy',
      'medium',
      'hard',
    });
  }
  fields.optionalNullableString(item, 'problemsJson', path);
  final details = item['problemsJson'] as String?;
  if (details != null && details.contains('"scratchpad"')) {
    try {
      if (utf8.encode(details).length > 8 * 1024 * 1024) {
        throw const FormatException('草稿练习记录超过容量');
      }
      final records = jsonDecode(details);
      if (records is! List || records.length > 1000) {
        throw const FormatException('草稿题目数量无效');
      }
      for (final raw in records) {
        if (raw is! Map<String, dynamic>) {
          throw const FormatException('草稿题目记录必须为对象');
        }
        if (raw.containsKey('scratchpad')) {
          if (item['isComplete'] == false) {
            throw const FormatException('未完成练习不能包含草稿画布');
          }
          MathScratchpadDocument.fromJson(raw['scratchpad']);
        }
      }
    } on Object {
      fields.invalidField('$path.problemsJson', '数学草稿画布数据无效');
    }
  }
  if (details != null &&
      (item['problemType'] == 'textbook' ||
          details.contains('"textbookContext"'))) {
    try {
      if (utf8.encode(details).length > 8 * 1024 * 1024) {
        throw const FormatException('练习快照超过容量');
      }
      final records = jsonDecode(details);
      if (records is! List || records.length > 1000) {
        throw const FormatException('题目数量无效');
      }
      var correct = 0;
      for (final raw in records) {
        if (raw is! Map<String, dynamic>) {
          throw const FormatException('题目须为对象');
        }
        final context = MathTextbookSessionContext.fromJson(
          raw['textbookContext'],
        );
        final answer = context.item.exercise.fields
            .map((field) => context.answers[field.id]!)
            .join('；');
        if (raw['c'] != context.correct || raw['u'] != answer) {
          throw const FormatException('作答与快照判分不一致');
        }
        if (context.correct) correct++;
      }
      if (records.length != item['totalProblems'] ||
          correct != (item['correctCount'] ?? 0)) {
        throw const FormatException('题目快照与统计不一致');
      }
    } on Object {
      fields.invalidField('$path.problemsJson', '数学教材练习快照无效');
    }
  }
}

void validateFormulaFavorite(Map<String, dynamic> item, String path) {
  fields.requiredString(item, 'formulaId', path);
  fields.requiredString(item, 'profileId', path);
  fields.validateOptionalDate(item, 'createdAt', path);
}

void validateAchievement(Map<String, dynamic> item, String path) {
  fields.requiredString(item, 'id', path);
  fields.requiredString(item, 'profileId', path);
  fields.requiredString(item, 'title', path);
  fields.optionalNullableString(item, 'description', path);
  fields.optionalNullableString(item, 'iconName', path);
  fields.optionalBool(item, 'isUnlocked', path);
  fields.validateOptionalDate(item, 'unlockedAt', path);
  final progress = item['progress'];
  if (progress != null && (progress is! num || progress < 0 || progress > 1)) {
    fields.invalidField('$path.progress', '必须是 0 到 1 之间的数字');
  }
}

void validateCheckIn(Map<String, dynamic> item, String path) {
  fields.validateAppliedActivityIds(item, path);
  fields.requiredString(item, 'profileId', path);
  fields.requiredString(item, 'date', path);
  for (final key in <String>[
    'poemCount',
    'mathTotalCount',
    'mathCorrectCount',
    'starsEarned',
    'durationSeconds',
  ]) {
    fields.optionalNonNegativeInt(item, key, path);
  }
  fields.optionalBool(item, 'isCheckedIn', path);
  fields.optionalBool(item, 'isMakeUp', path);
  fields.optionalBool(item, 'usedMakeUpCard', path);
  fields.optionalBool(item, 'isParentMakeUp', path);
  if (item['isParentMakeUp'] == true &&
      (item['isMakeUp'] != true ||
          item['isCheckedIn'] == false ||
          item['usedMakeUpCard'] == true)) {
    fields.invalidField('$path.isParentMakeUp', '家长补卡须已补签且未消耗补签卡');
  }
  fields.optionalBool(item, 'streakCardRewardGranted', path);
  final sources = item['activitySources'];
  if (sources != null &&
      (sources is! int || sources < 0 || (sources & ~3) != 0)) {
    fields.invalidField('$path.activitySources', '包含未知来源标记');
  }
}

void validateUserStats(Map<String, dynamic> item, String path) {
  fields.validateAppliedActivityIds(item, path);
  final profileId = fields.requiredString(item, 'profileId', path);
  for (final key in <String>[
    'totalStars',
    'currentStreak',
    'longestStreak',
    'poemsLearned',
    'poemsMastered',
    'mathTotalProblems',
    'mathTotalCorrect',
    'mathBestStreak',
  ]) {
    fields.optionalNonNegativeInt(item, key, path);
  }
  fields.optionalInt(
    item,
    'level',
    path,
    min: 0,
    max: UserStats.levelNames.length - 1,
  );
  fields.validateOptionalDate(item, 'createdAt', path);
  if (item.containsKey('petCollectionJson')) {
    final raw = item['petCollectionJson'];
    if (raw is! String) {
      fields.invalidField('$path.petCollectionJson', '必须是字符串');
    }
    final petState = PetCollectionState.fromJsonString(raw);
    if (petState.rewards.any(
      (receipt) => receipt.intent.profileId != profileId,
    )) {
      fields.invalidField('$path.petCollectionJson', '奖励回执属于其他用户档案');
    }
  }
}

void validateChallengeRecord(Map<String, dynamic> item, String path) {
  fields.optionalEnumString(item, 'calculationMode', path, const {
    'normal',
    'vertical',
  });
  for (final key in <String>[
    'id',
    'profileId',
    'mode',
    'semester',
    'difficulty',
  ]) {
    fields.requiredString(item, key, path);
  }
  fields.optionalEnumString(item, 'mode', path, const <String>{
    'fixed',
    'extending',
  });
  fields.optionalEnumString(item, 'semester', path, const <String>{'上', '下'});
  fields.optionalEnumString(item, 'difficulty', path, const <String>{
    'easy',
    'medium',
    'hard',
  });
  for (final key in <String>[
    'score',
    'totalAnswered',
    'correctCount',
    'bestCombo',
    'grade',
    'durationSeconds',
  ]) {
    fields.requiredNonNegativeInt(item, key, path);
  }
  fields.optionalNonNegativeInt(item, 'starsEarned', path);
  fields.validateOptionalDate(item, 'createdAt', path);
}

void validateLearningActivity(Map<String, dynamic> item, String path) {
  fields.optionalNullableString(item, 'detailsJson', path);
  fields.optionalNullableString(item, 'petRewardIntentJson', path);
  try {
    PoemPracticeDetails.decode(item['detailsJson'] as String?);
  } on FormatException {
    fields.invalidField('$path.detailsJson', '诗词练习明细格式无效');
  }
  fields.requiredString(item, 'id', path);
  fields.requiredString(item, 'profileId', path);
  final activityType = fields.requiredString(item, 'activityType', path);
  final allowedTypes = LearningActivityType.values
      .map((type) => type.name)
      .toSet();
  if (!allowedTypes.contains(activityType)) {
    fields.invalidField('$path.activityType', '不是受支持的枚举值');
  }

  final totalItems = fields.requiredInt(item, 'totalItems', path);
  final successfulItems = fields.requiredInt(item, 'successfulItems', path);
  final starsEarned = fields.requiredInt(item, 'starsEarned', path);
  final durationSeconds = fields.requiredInt(item, 'durationSeconds', path);
  if (totalItems < 0) {
    fields.invalidField('$path.totalItems', '不能为负数');
  }
  if (successfulItems < 0 || successfulItems > totalItems) {
    fields.invalidField('$path.successfulItems', '必须介于 0 和总数之间');
  }
  if (starsEarned < 0 || starsEarned > 3) {
    fields.invalidField('$path.starsEarned', '必须介于 0 和 3 之间');
  }
  if (durationSeconds < 0) {
    fields.invalidField('$path.durationSeconds', '不能为负数');
  }

  fields.optionalNullableString(item, 'poemId', path);
  final poemId = item['poemId'];
  if (poemId is String && poemId.isEmpty) {
    fields.invalidField('$path.poemId', '不能是空字符串');
  }
  final requiresPoem =
      activityType == LearningActivityType.poemRecitation.name ||
      activityType == LearningActivityType.poemQuiz.name ||
      activityType == LearningActivityType.poemDictation.name ||
      activityType == LearningActivityType.readAlong.name;
  if (requiresPoem && poemId is! String) {
    fields.invalidField('$path.poemId', '诗词活动必须提供诗词 ID');
  }

  final completedAt = item['completedAt'];
  if (completedAt is! String || DateTime.tryParse(completedAt) == null) {
    fields.invalidField('$path.completedAt', '必须是有效的 ISO 日期字符串');
  }
  final petRewardIntentJson = item['petRewardIntentJson'];
  if (petRewardIntentJson is String) {
    try {
      final intent = PetRewardIntent.fromJson(jsonDecode(petRewardIntentJson));
      if (!intent.evidence.qualifies ||
          intent.activityId != item['id'] ||
          intent.profileId != item['profileId'] ||
          intent.activityType.name != activityType ||
          !intent.completedAt.isAtSameMomentAs(DateTime.parse(completedAt))) {
        fields.invalidField('$path.petRewardIntentJson', '与活动事实不匹配');
      }
    } on FormatException catch (error) {
      fields.invalidField('$path.petRewardIntentJson', error.message);
    }
  }
}

void validateLlmProblem(Map<String, dynamic> item, String path) {
  fields.validateAppliedActivityIds(item, path);
  for (final key in <String>[
    'id',
    'profileId',
    'questionText',
    'unit',
    'batchId',
    'semester',
    'topic',
  ]) {
    fields.requiredString(item, key, path);
  }
  final answer = fields.requiredInt(item, 'answer', path);
  fields.requiredInt(item, 'grade', path);
  fields.requiredInt(item, 'difficulty', path);
  fields.optionalNonNegativeInt(item, 'attempts', path);
  fields.optionalNonNegativeInt(item, 'correctCount', path);
  fields.optionalBool(item, 'done', path);
  fields.validateOptionalDate(item, 'createdAt', path);
  fields.validateOptionalDate(item, 'lastDoneAt', path);

  // 运算符类型检查：非空字符串数组
  final operators = item['operators'];
  if (operators is! List<Object?> ||
      operators.any((op) => op is! String || op.isEmpty)) {
    fields.invalidField('$path.operators', '必须是非空字符串数组');
  }
  // 操作数类型检查：非负整数
  final operands = item['operands'];
  if (operands is! List<Object?> || operands.any((v) => v is! int || v < 0)) {
    fields.invalidField('$path.operands', '必须是非负整数数组');
  }

  // ---- 语义校验：与生成侧 WordProblemValidator 同一信任标准 ----
  // 校验失败抛 FormatException，发生在任何 Box clear 之前。
  // 运算符白名单：symbol → Operator 映射，白名单即 Operator.symbol
  //（+、-、×、÷），映射不到即拒。
  final bySymbol = <String, Operator>{
    for (final op in Operator.values) op.symbol: op,
  };
  final mappedOperators = <Operator>[];
  for (final symbol in operators.cast<String>()) {
    final mapped = bySymbol[symbol];
    if (mapped == null) {
      fields.invalidField('$path.operators', '包含未知运算符: $symbol');
    }
    mappedOperators.add(mapped);
  }
  // 结构约束：operands 非空且数量 = 运算符数 + 1
  //（消除 expressionText 直接取 operands.first/[i+1] 的越界数据面风险）。
  final operandValues = operands.cast<int>();
  if (operandValues.isEmpty ||
      operandValues.length != mappedOperators.length + 1) {
    fields.invalidField('$path.operands', '与运算符数量不匹配');
  }
  // answer 非负：骨架全为非负整数，负 answer 是脏数据
  //（如 [4,12] + '-' 求值恰为 -8，仅靠求值一致性拦不住显式负数）。
  if (answer < 0) {
    fields.invalidField('$path.answer', '不能为负数');
  }
  // 求值一致性：ExpressionEvaluator 复算必须等于 answer（整数结果）。
  final evaluated = ExpressionEvaluator.evaluate(
    operandValues.map(NumberValue.fromInt).toList(),
    mappedOperators,
  );
  if (evaluated == null ||
      !evaluated.isInteger ||
      evaluated.asInteger != answer) {
    fields.invalidField('$path.answer', '与算式求值不一致');
  }
  final rawMetadata = item['generationMetadataJson'];
  if (rawMetadata != null && rawMetadata is! String) {
    fields.invalidField('$path.generationMetadataJson', '必须是字符串');
  }
  if (rawMetadata is String && rawMetadata.isNotEmpty) {
    try {
      final metadata = WordProblemMetadata.decode(rawMetadata);
      if (metadata != null &&
              !metadata.matches(
                text: item['questionText'] as String,
                explanation: item['explanation'] as String? ?? '',
                operands: operandValues,
                operators: operators.cast<String>(),
                answer: answer,
                unit: item['unit'] as String,
                difficulty: item['difficulty'] as int,
              ) ||
          metadata != null &&
              !metadata.matchesContext(
                grade: item['grade'] as int,
                semester: item['semester'] as String,
                topic: item['topic'] as String,
              )) {
        fields.invalidField('$path.generationMetadataJson', '与题面、讲解、答案或单位不一致');
      }
    } on FormatException {
      fields.invalidField('$path.generationMetadataJson', '题意快照格式或数量关系无效');
    }
  }
}

void validateUniqueLearningActivityIds(Map<String, dynamic> data) {
  final activities = data['learningActivities'];
  if (activities is! List<Object?>) return;

  final keys = <String>{};
  for (var index = 0; index < activities.length; index++) {
    final activity = activities[index] as Map<Object?, Object?>;
    final key = '${activity['profileId']}\u0000${activity['id']}';
    if (!keys.add(key)) {
      fields.invalidField('learningActivities[$index].id', '同一用户下活动 ID 重复');
    }
  }
}
