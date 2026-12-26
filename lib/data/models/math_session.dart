// lib/data/models/math_session.dart
//
// 层级：data/models
// 职责：口算练习会话模型。Profile-scoped。

import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:poemath/data/models/math_scratchpad.dart';

part 'math_session.g.dart';

@HiveType(typeId: 9)
class MathSession extends HiveObject {
  /// 数学地图练习使用独立类型，避免进入每日口算目标。
  static const String mathAdventureProblemType = 'math_adventure';

  @HiveField(0)
  final String id;

  @HiveField(1)
  final String profileId;

  /// 年级
  @HiveField(2)
  final int grade;

  /// 题型标识
  @HiveField(3)
  final String problemType;

  /// 总题数
  @HiveField(4)
  final int totalProblems;

  /// 正确数
  @HiveField(5)
  int correctCount;

  /// 用时（秒）
  @HiveField(6)
  int durationSeconds;

  /// 获得的星星
  @HiveField(7)
  int starsEarned;

  /// 开始时间
  @HiveField(8)
  final DateTime startedAt;

  /// 结束时间
  @HiveField(9)
  DateTime? finishedAt;

  /// 学期（'上' 或 '下'）
  @HiveField(10)
  String? semester;

  /// 难度（'easy' / 'medium' / 'hard'）
  @HiveField(11)
  String? difficulty;

  /// 每道题的详细记录（JSON 序列化）
  /// 格式：[{"q":"1+2=?","a":"3","u":"3","c":true}, ...]
  @HiveField(12)
  String? problemsJson;

  /// 是否已完成结算；false 是逐题保存的运行中检查点。
  @HiveField(13, defaultValue: true)
  final bool isComplete;

  MathSession({
    required this.id,
    required this.profileId,
    required this.grade,
    required this.problemType,
    required this.totalProblems,
    this.correctCount = 0,
    this.durationSeconds = 0,
    this.starsEarned = 0,
    DateTime? startedAt,
    this.finishedAt,
    this.semester,
    this.difficulty,
    this.problemsJson,
    this.isComplete = true,
  }) : startedAt = startedAt ?? DateTime.now();

  double get accuracy => totalProblems > 0 ? correctCount / totalProblems : 0.0;

  /// 已结算的一组口算/竖式；挑战、地图、逐题检查点、应用题及教材练习
  /// 不计入每日口算组数。
  bool get countsAsOralPracticeGroup =>
      isComplete &&
      finishedAt != null &&
      totalProblems > 0 &&
      problemType != 'llm_word_problem' &&
      problemType != 'textbook' &&
      problemType != mathAdventureProblemType;

  /// 解析每道题的详细记录。
  List<ProblemRecord> get problemRecords {
    if (problemsJson == null || problemsJson!.isEmpty) return [];
    try {
      final list = jsonDecode(problemsJson!) as List<dynamic>;
      return list
          .map((e) => ProblemRecord.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }
}

/// 单道题的作答记录。
class ProblemRecord {
  /// 题目文本
  final String problemText;

  /// 正确答案
  final String answerText;

  /// 用户作答
  final String userAnswer;

  /// 是否正确
  final bool isCorrect;
  final String? skillId;
  final Map<String, dynamic>? problem;
  final Map<String, dynamic>? attempt;
  final Map<String, dynamic>? textbookContext;
  final MathScratchpadDocument? scratchpad;
  final bool scratchpadInvalid;

  const ProblemRecord({
    required this.problemText,
    required this.answerText,
    required this.userAnswer,
    required this.isCorrect,
    this.skillId,
    this.problem,
    this.attempt,
    this.textbookContext,
    this.scratchpad,
    this.scratchpadInvalid = false,
  });

  ProblemRecord withScratchpad(MathScratchpadDocument? value) => ProblemRecord(
    problemText: problemText,
    answerText: answerText,
    userAnswer: userAnswer,
    isCorrect: isCorrect,
    skillId: skillId,
    problem: problem,
    attempt: attempt,
    textbookContext: textbookContext,
    scratchpad: value,
  );

  Map<String, dynamic> toJson() => {
    'q': problemText,
    'a': answerText,
    'u': userAnswer,
    'c': isCorrect,
    if (skillId != null) 'skillId': skillId,
    if (problem != null) 'problem': problem,
    if (attempt != null) 'attempt': attempt,
    if (textbookContext != null) 'textbookContext': textbookContext,
    if (scratchpad != null && !scratchpad!.isEmpty)
      'scratchpad': scratchpad!.toJson(),
  };

  factory ProblemRecord.fromJson(Map<String, dynamic> json) {
    MathScratchpadDocument? scratchpad;
    var scratchpadInvalid = false;
    if (json.containsKey('scratchpad') && json['scratchpad'] != null) {
      try {
        scratchpad = MathScratchpadDocument.fromJson(json['scratchpad']);
      } on Object {
        // Keep the rest of this historical question readable if one drawing
        // is damaged. Backup validation uses the strict parser separately.
        scratchpadInvalid = true;
      }
    }
    return ProblemRecord(
      problemText: json['q'] as String? ?? '',
      answerText: json['a'] as String? ?? '',
      userAnswer: json['u'] as String? ?? '',
      isCorrect: json['c'] as bool? ?? false,
      skillId: json['skillId'] as String?,
      problem: json['problem'] as Map<String, dynamic>?,
      attempt: json['attempt'] as Map<String, dynamic>?,
      textbookContext: json['textbookContext'] as Map<String, dynamic>?,
      scratchpad: scratchpad,
      scratchpadInvalid: scratchpadInvalid,
    );
  }
}
