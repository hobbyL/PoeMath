import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/models/formula_favorite.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/poem_favorite.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/models/review_schedule.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';

/// 逐类学习记录的备份映射与 Hive 读写；每次调用读取当前 Box，不缓存句柄。
///
/// 恢复写入由 BackupService 在完整校验和授权后调用。主服务负责恢复队列、
/// 各集合的写入顺序、诗词别名合并及失败回滚，本模块传播所有写入错误。
class BackupRecordTransfer {
  BackupRecordTransfer._();

  static List<Map<String, dynamic>> exportPoemProgress() {
    return HiveBoxes.poemProgress.values.map((p) {
      return <String, dynamic>{
        'poemId': p.poemId,
        'profileId': p.profileId,
        'status': p.status.index,
        'masteryLevel': p.masteryLevel,
        'studyCount': p.studyCount,
        'lastStudiedAt': p.lastStudiedAt?.toIso8601String(),
        'firstStudiedAt': p.firstStudiedAt?.toIso8601String(),
        'firstMasteredAt': p.firstMasteredAt?.toIso8601String(),
        'appliedActivityIds': p.appliedActivityIds,
        'stars': p.stars,
      };
    }).toList();
  }

  static Future<int> restorePoemProgress(List<dynamic> items) async {
    final box = HiveBoxes.poemProgress;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = PoemProgress(
        poemId: m['poemId'] as String,
        profileId: m['profileId'] as String,
        status: LearningStatus.values[m['status'] as int? ?? 0],
        masteryLevel: m['masteryLevel'] as int? ?? 0,
        studyCount: m['studyCount'] as int? ?? 0,
        lastStudiedAt: _parseDateTime(m['lastStudiedAt']),
        firstStudiedAt: _parseDateTime(m['firstStudiedAt']),
        firstMasteredAt: m['firstMasteredAt'] == null
            ? null
            : _parseDateTime(m['firstMasteredAt']),
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        stars: m['stars'] as int? ?? 0,
      );
      await box.put('${obj.profileId}_${obj.poemId}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportPoemFavorites() {
    return HiveBoxes.poemFavorites.values.map((f) {
      return <String, dynamic>{
        'poemId': f.poemId,
        'profileId': f.profileId,
        'createdAt': f.createdAt.toIso8601String(),
      };
    }).toList();
  }

  static Future<int> restorePoemFavorites(List<dynamic> items) async {
    final box = HiveBoxes.poemFavorites;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = PoemFavorite(
        poemId: m['poemId'] as String,
        profileId: m['profileId'] as String,
        createdAt: _parseDateTime(m['createdAt']),
      );
      await box.put('${obj.profileId}_${obj.poemId}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportReviewSchedules() {
    return HiveBoxes.reviewSchedules.values.map((r) {
      return <String, dynamic>{
        'poemId': r.poemId,
        'profileId': r.profileId,
        'currentRound': r.currentRound,
        'nextReviewDate': r.nextReviewDate.toIso8601String(),
        'lastReviewedAt': r.lastReviewedAt?.toIso8601String(),
        'isCompleted': r.isCompleted,
        'lastScore': r.lastScore,
        'historyJson': r.historyJson,
      };
    }).toList();
  }

  static Future<int> restoreReviewSchedules(List<dynamic> items) async {
    final box = HiveBoxes.reviewSchedules;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = ReviewSchedule(
        poemId: m['poemId'] as String,
        profileId: m['profileId'] as String,
        currentRound: m['currentRound'] as int? ?? 0,
        nextReviewDate: _parseDateTime(m['nextReviewDate']) ?? DateTime.now(),
        lastReviewedAt: _parseDateTime(m['lastReviewedAt']),
        isCompleted: m['isCompleted'] as bool? ?? false,
        lastScore: (m['lastScore'] as num?)?.toDouble(),
        historyJson: m['historyJson'] as String?,
      );
      await box.put('${obj.profileId}_${obj.poemId}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportMathMistakes() {
    return HiveBoxes.mathMistakes.values.map(exportMathMistake).toList();
  }

  static Map<String, dynamic> exportMathMistake(MathMistake m) =>
      <String, dynamic>{
        'appliedActivityIds': m.appliedActivityIds,
        'id': m.id,
        'profileId': m.profileId,
        'problemText': m.problemText,
        'correctAnswer': m.correctAnswer,
        'userAnswer': m.userAnswer,
        'problemType': m.problemType,
        'grade': m.grade,
        'errorType': m.errorType,
        'solutionStepsJson': m.solutionStepsJson,
        'createdAt': m.createdAt.toIso8601String(),
        'isResolved': m.isResolved,
        'retryCount': m.retryCount,
        'wrongCount': m.wrongCount,
        'lastWrongAt': m.lastWrongAt?.toIso8601String(),
        'consolidationRound': m.consolidationRound,
        'nextConsolidationDate': m.nextConsolidationDate?.toIso8601String(),
        'skillId': m.skillId,
        'semester': m.semester,
        'problemJson': m.problemJson,
        'attemptJson': m.attemptJson,
        'repracticeHistoryJson': m.repracticeHistoryJson,
        'textbookSourcesJson': m.textbookSourcesJson,
        'worksheetSourcesJson': m.worksheetSourcesJson,
        'answerConfirmed': m.answerConfirmed,
      };

  static Future<int> restoreMathMistakes(List<dynamic> items) async {
    final box = HiveBoxes.mathMistakes;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = MathMistake(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        problemText: m['problemText'] as String,
        correctAnswer: m['correctAnswer'] as String,
        userAnswer: m['userAnswer'] as String,
        problemType: m['problemType'] as String,
        grade: m['grade'] as int,
        errorType: m['errorType'] as String?,
        solutionStepsJson: m['solutionStepsJson'] as String?,
        createdAt: _parseDateTime(m['createdAt']),
        isResolved: m['isResolved'] as bool? ?? false,
        retryCount: m['retryCount'] as int? ?? 0,
        wrongCount: m['wrongCount'] as int? ?? 1,
        lastWrongAt: _parseDateTime(m['lastWrongAt']),
        consolidationRound: m['consolidationRound'] as int? ?? 0,
        nextConsolidationDate: _parseDateTime(m['nextConsolidationDate']),
        skillId: m['skillId'] as String?,
        semester: m['semester'] as String?,
        problemJson: m['problemJson'] as String?,
        attemptJson: m['attemptJson'] as String?,
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        repracticeHistoryJson: m['repracticeHistoryJson'] as String? ?? '[]',
        textbookSourcesJson: m['textbookSourcesJson'] as String? ?? '[]',
        worksheetSourcesJson: m['worksheetSourcesJson'] as String? ?? '[]',
        answerConfirmed: m['answerConfirmed'] as bool? ?? true,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportMathSessions() {
    return HiveBoxes.mathSessions.values.map((s) {
      return <String, dynamic>{
        'id': s.id,
        'profileId': s.profileId,
        'grade': s.grade,
        'problemType': s.problemType,
        'totalProblems': s.totalProblems,
        'correctCount': s.correctCount,
        'durationSeconds': s.durationSeconds,
        'starsEarned': s.starsEarned,
        'startedAt': s.startedAt.toIso8601String(),
        'finishedAt': s.finishedAt?.toIso8601String(),
        'semester': s.semester,
        'difficulty': s.difficulty,
        'problemsJson': s.problemsJson,
        'isComplete': s.isComplete,
      };
    }).toList();
  }

  static Future<int> restoreMathSessions(List<dynamic> items) async {
    final box = HiveBoxes.mathSessions;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = MathSession(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        grade: m['grade'] as int,
        problemType: m['problemType'] as String,
        totalProblems: m['totalProblems'] as int,
        correctCount: m['correctCount'] as int? ?? 0,
        durationSeconds: m['durationSeconds'] as int? ?? 0,
        starsEarned: m['starsEarned'] as int? ?? 0,
        startedAt: _parseDateTime(m['startedAt']),
        finishedAt: _parseDateTime(m['finishedAt']),
        semester: m['semester'] as String?,
        difficulty: m['difficulty'] as String?,
        problemsJson: m['problemsJson'] as String?,
        isComplete: m['isComplete'] as bool? ?? true,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportFormulaFavorites() {
    return HiveBoxes.formulaFavorites.values.map((f) {
      return <String, dynamic>{
        'formulaId': f.formulaId,
        'profileId': f.profileId,
        'createdAt': f.createdAt.toIso8601String(),
      };
    }).toList();
  }

  static Future<int> restoreFormulaFavorites(List<dynamic> items) async {
    final box = HiveBoxes.formulaFavorites;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = FormulaFavorite(
        formulaId: m['formulaId'] as String,
        profileId: m['profileId'] as String,
        createdAt: _parseDateTime(m['createdAt']),
      );
      await box.put('${obj.profileId}_${obj.formulaId}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportAchievements() {
    return HiveBoxes.achievements.values.map((a) {
      return <String, dynamic>{
        'id': a.id,
        'profileId': a.profileId,
        'title': a.title,
        'description': a.description,
        'iconName': a.iconName,
        'isUnlocked': a.isUnlocked,
        'unlockedAt': a.unlockedAt?.toIso8601String(),
        'progress': a.progress,
      };
    }).toList();
  }

  static Future<int> restoreAchievements(List<dynamic> items) async {
    final box = HiveBoxes.achievements;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = Achievement(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        title: m['title'] as String,
        description: m['description'] as String? ?? '',
        iconName: m['iconName'] as String? ?? 'trophy',
        isUnlocked: m['isUnlocked'] as bool? ?? false,
        unlockedAt: _parseDateTime(m['unlockedAt']),
        progress: (m['progress'] as num?)?.toDouble() ?? 0.0,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportCheckIns() {
    return HiveBoxes.checkIns.values.map((c) {
      return <String, dynamic>{
        'appliedActivityIds': c.appliedActivityIds,
        'profileId': c.profileId,
        'date': c.date,
        'poemCount': c.poemCount,
        'mathTotalCount': c.mathTotalCount,
        'mathCorrectCount': c.mathCorrectCount,
        'starsEarned': c.starsEarned,
        'durationSeconds': c.durationSeconds,
        'isCheckedIn': c.isCheckedIn,
        'activitySources': c.activitySources,
        'isMakeUp': c.isMakeUp,
        'isParentMakeUp': c.isParentMakeUp,
        'usedMakeUpCard': c.usedMakeUpCard,
        'streakCardRewardGranted': c.streakCardRewardGranted,
      };
    }).toList();
  }

  static Future<int> restoreCheckIns(List<dynamic> items) async {
    final box = HiveBoxes.checkIns;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = CheckIn(
        profileId: m['profileId'] as String,
        date: m['date'] as String,
        poemCount: m['poemCount'] as int? ?? 0,
        mathTotalCount: m['mathTotalCount'] as int? ?? 0,
        mathCorrectCount: m['mathCorrectCount'] as int? ?? 0,
        starsEarned: m['starsEarned'] as int? ?? 0,
        durationSeconds: m['durationSeconds'] as int? ?? 0,
        isCheckedIn: m['isCheckedIn'] as bool? ?? true,
        activitySources: m['activitySources'] as int? ?? 0,
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        isMakeUp: m['isMakeUp'] as bool? ?? false,
        isParentMakeUp: m['isParentMakeUp'] as bool? ?? false,
        usedMakeUpCard: m['usedMakeUpCard'] as bool? ?? false,
        streakCardRewardGranted: m['streakCardRewardGranted'] as bool? ?? false,
      );
      await box.put('${obj.profileId}_${obj.date}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportUserStats() {
    return HiveBoxes.userStats.values.map((s) {
      return <String, dynamic>{
        'appliedActivityIds': s.appliedActivityIds,
        'profileId': s.profileId,
        'totalStars': s.totalStars,
        'currentStreak': s.currentStreak,
        'longestStreak': s.longestStreak,
        'poemsLearned': s.poemsLearned,
        'poemsMastered': s.poemsMastered,
        'mathTotalProblems': s.mathTotalProblems,
        'mathTotalCorrect': s.mathTotalCorrect,
        'level': s.level,
        'createdAt': s.createdAt.toIso8601String(),
        'mathBestStreak': s.mathBestStreak,
        'petCollectionJson': s.petCollectionJson,
      };
    }).toList();
  }

  static Future<int> restoreUserStats(List<dynamic> items) async {
    final box = HiveBoxes.userStats;
    final localPetStateByProfile = <String, String>{
      for (final stats in box.values) stats.profileId: stats.petCollectionJson,
    };
    final restored = <UserStats>[];
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final profileId = m['profileId'] as String;
      // Backups created before pet support do not carry this field. Keep the
      // device's pet/purchase history in that case; an explicit empty string
      // in a current backup means the profile has no pet state to restore.
      final petCollectionJson = m.containsKey('petCollectionJson')
          ? m['petCollectionJson'] as String
          : localPetStateByProfile[profileId] ?? '';
      final petState = PetCollectionState.fromJsonString(petCollectionJson);
      if (petState.rewards.any(
        (receipt) => receipt.intent.profileId != profileId,
      )) {
        throw const FormatException('宠物奖励回执与用户档案不匹配');
      }
      final obj = UserStats(
        profileId: profileId,
        totalStars: m['totalStars'] as int? ?? 0,
        currentStreak: m['currentStreak'] as int? ?? 0,
        longestStreak: m['longestStreak'] as int? ?? 0,
        poemsLearned: m['poemsLearned'] as int? ?? 0,
        poemsMastered: m['poemsMastered'] as int? ?? 0,
        mathTotalProblems: m['mathTotalProblems'] as int? ?? 0,
        mathTotalCorrect: m['mathTotalCorrect'] as int? ?? 0,
        level: m['level'] as int? ?? 0,
        createdAt: _parseDateTime(m['createdAt']),
        mathBestStreak: m['mathBestStreak'] as int? ?? 0,
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        petCollectionJson: petCollectionJson,
      );
      restored.add(obj);
    }
    await box.clear();
    for (final obj in restored) {
      await box.put('${obj.profileId}_stats', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportChallengeRecords() {
    return HiveBoxes.challengeRecords.values.map((r) {
      return <String, dynamic>{
        'id': r.id,
        'profileId': r.profileId,
        'mode': r.mode,
        'calculationMode': r.calculationMode,
        'score': r.score,
        'totalAnswered': r.totalAnswered,
        'correctCount': r.correctCount,
        'bestCombo': r.bestCombo,
        'grade': r.grade,
        'semester': r.semester,
        'difficulty': r.difficulty,
        'durationSeconds': r.durationSeconds,
        'createdAt': r.createdAt.toIso8601String(),
        'starsEarned': r.starsEarned,
      };
    }).toList();
  }

  static Future<int> restoreChallengeRecords(List<dynamic> items) async {
    final box = HiveBoxes.challengeRecords;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = ChallengeRecord(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        mode: m['mode'] as String,
        calculationMode: m['calculationMode'] as String? ?? 'normal',
        score: m['score'] as int,
        totalAnswered: m['totalAnswered'] as int,
        correctCount: m['correctCount'] as int,
        bestCombo: m['bestCombo'] as int? ?? 0,
        grade: m['grade'] as int,
        semester: m['semester'] as String,
        difficulty: m['difficulty'] as String,
        durationSeconds: m['durationSeconds'] as int? ?? 0,
        createdAt: _parseDateTime(m['createdAt']),
        starsEarned: m['starsEarned'] as int? ?? 0,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportLearningActivities() {
    return HiveBoxes.learningActivities.values.map((activity) {
      return <String, dynamic>{
        'id': activity.id,
        'profileId': activity.profileId,
        'activityType': activity.activityType,
        'totalItems': activity.totalItems,
        'successfulItems': activity.successfulItems,
        'poemId': activity.poemId,
        'starsEarned': activity.starsEarned,
        'durationSeconds': activity.durationSeconds,
        'completedAt': activity.completedAt.toIso8601String(),
        'detailsJson': activity.detailsJson,
        if (activity.petRewardIntentJson != null)
          'petRewardIntentJson': activity.petRewardIntentJson,
      };
    }).toList();
  }

  static Future<int> restoreLearningActivities(
    List<dynamic> items, {
    bool canonicalize = true,
  }) async {
    final box = HiveBoxes.learningActivities;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final activity = LearningActivity(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        activityType: m['activityType'] as String,
        totalItems: m['totalItems'] as int,
        successfulItems: m['successfulItems'] as int,
        poemId: m['poemId'] == null
            ? null
            : canonicalize
            ? PoemIdentity.canonical(m['poemId'] as String)
            : m['poemId'] as String,
        starsEarned: m['starsEarned'] as int,
        durationSeconds: m['durationSeconds'] as int,
        completedAt: DateTime.parse(m['completedAt'] as String),
        detailsJson: m['detailsJson'] as String?,
        petRewardIntentJson: m['petRewardIntentJson'] as String?,
      );
      await box.put('${activity.profileId}_${activity.id}', activity);
    }
    return items.length;
  }

  static List<Map<String, dynamic>> exportLlmProblems() {
    return HiveBoxes.llmProblems.values.map((p) {
      return <String, dynamic>{
        'appliedActivityIds': p.appliedActivityIds,
        'generationMetadataJson': p.generationMetadataJson,
        'id': p.id,
        'profileId': p.profileId,
        'questionText': p.questionText,
        'unit': p.unit,
        'operands': p.operands,
        'operators': p.operators,
        'answer': p.answer,
        'explanation': p.explanation,
        'batchId': p.batchId,
        'createdAt': p.createdAt.toIso8601String(),
        'grade': p.grade,
        'semester': p.semester,
        'topic': p.topic,
        'difficulty': p.difficulty,
        'done': p.done,
        'attempts': p.attempts,
        'correctCount': p.correctCount,
        'lastDoneAt': p.lastDoneAt?.toIso8601String(),
      };
    }).toList();
  }

  static Future<int> restoreLlmProblems(List<dynamic> items) async {
    final box = HiveBoxes.llmProblems;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = LlmProblem(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        questionText: m['questionText'] as String,
        unit: m['unit'] as String,
        operands: (m['operands'] as List<dynamic>).cast<int>(),
        operators: (m['operators'] as List<dynamic>).cast<String>(),
        answer: m['answer'] as int,
        explanation: m['explanation'] as String? ?? '',
        batchId: m['batchId'] as String,
        createdAt: _parseDateTime(m['createdAt']) ?? DateTime.now(),
        grade: m['grade'] as int,
        semester: m['semester'] as String,
        topic: m['topic'] as String,
        difficulty: m['difficulty'] as int,
        done: m['done'] as bool? ?? false,
        attempts: m['attempts'] as int? ?? 0,
        correctCount: m['correctCount'] as int? ?? 0,
        lastDoneAt: _parseDateTime(m['lastDoneAt']),
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        generationMetadataJson: m['generationMetadataJson'] as String? ?? '',
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  static DateTime? _parseDateTime(dynamic value) {
    if (value == null) return null;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}
