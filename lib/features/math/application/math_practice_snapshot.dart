import 'dart:convert';

import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

/// 在进入异步写入前捕获一轮练习，后续页面变化不能改变待写题组。
class MathPracticeSnapshot {
  MathPracticeSnapshot({
    required this.sessionId,
    required this.profileId,
    required this.request,
    required this.startedAt,
    required this.capturedAt,
    required this.durationSeconds,
    required this.bestStreak,
    required List<MathProblem> problems,
    required List<ProblemRecord> records,
    Map<int, MathScratchpadDocument> scratchpads = const {},
    this.completedAt,
  }) : problems = List.unmodifiable(problems),
       records = List.unmodifiable(records),
       scratchpads = Map.unmodifiable(scratchpads);

  final String sessionId;
  final String profileId;
  final MathPracticeRequest request;
  final DateTime startedAt;
  final DateTime capturedAt;
  final DateTime? completedAt;
  final int durationSeconds;
  final int bestStreak;
  final List<MathProblem> problems;
  final List<ProblemRecord> records;
  final Map<int, MathScratchpadDocument> scratchpads;

  int get correctCount => records.where((record) => record.isCorrect).length;
  String get activityId => 'math_practice:$sessionId';

  MathSession toSession({required bool isComplete, int starsEarned = 0}) {
    if (isComplete && completedAt == null) {
      throw StateError('结算前必须冻结完成时间');
    }
    return MathSession(
      id: sessionId,
      profileId: profileId,
      grade: request.grade,
      problemType: request.adventureNode == null
          ? 'mixed'
          : MathSession.mathAdventureProblemType,
      totalProblems: isComplete ? problems.length : records.length,
      correctCount: correctCount,
      durationSeconds: durationSeconds,
      starsEarned: starsEarned,
      startedAt: startedAt,
      finishedAt: isComplete ? completedAt : capturedAt,
      isComplete: isComplete,
      semester: request.semester,
      difficulty: request.difficulty.name,
      problemsJson: jsonEncode(
        records.indexed.map((entry) {
          final (index, record) = entry;
          if (!isComplete) return record.withScratchpad(null).toJson();
          return record
              .withScratchpad(scratchpads[index] ?? record.scratchpad)
              .toJson();
        }).toList(),
      ),
    );
  }
}
