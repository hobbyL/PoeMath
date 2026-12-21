import 'dart:convert';

import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/repositories/math_mistake_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/features/math/application/math_practice_mutation.dart';
import 'package:poemath/features/math/application/math_practice_snapshot.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/models/vertical_attempt.dart';

/// 按固定题组和题序写入检查点，恢复或失败重试时允许幂等重放。
class MathPracticeProgressWriter {
  const MathPracticeProgressWriter({
    required this.sessions,
    required this.stats,
    required this.mistakes,
  });

  final MathSessionRepository sessions;
  final UserStatsRepository stats;
  final MathMistakeRepository mistakes;

  Future<void> persist(
    MathPracticeSnapshot snapshot, {
    required MathPracticeMutation mutation,
  }) => mutation.run(() async {
    // 已冻结完成时间的草稿只补逐题统计，不能降级已结算的会话。
    if (snapshot.completedAt == null) {
      await sessions.save(snapshot.toSession(isComplete: false));
    }
    for (var i = 0; i < snapshot.records.length; i++) {
      mutation.ensureCurrent();
      final record = snapshot.records[i];
      await stats.recordMathAttempt(
        isCorrect: record.isCorrect,
        bestStreak: snapshot.bestStreak,
        activityId: 'math_attempt:${snapshot.sessionId}:$i',
      );
      if (!record.isCorrect) {
        mutation.ensureCurrent();
        final problem = snapshot.problems[i];
        final judgement = judgeRecordedMathAnswer(problem, record);
        await mistakes.recordWrong(
          problemText: problem.problemText,
          correctAnswer: problem.answerText,
          userAnswer: record.userAnswer,
          problemType: _problemTypeLabel(problem),
          grade: problem.grade,
          errorType: judgement.diagnosis?.category,
          solutionStepsJson: _stepsToJson(judgement.correctSteps),
          skillId: problem.skillId,
          semester: problem.semester,
          problemJson: jsonEncode(problem.toJson()),
          attemptJson: record.attempt == null
              ? null
              : jsonEncode(record.attempt),
          activityId: 'math_mistake_attempt:${snapshot.sessionId}:$i',
        );
      }
    }
  });
}

/// 续练反馈与错题入库共用历史判定，避免竖式规则更新改写原结果。
AnswerJudgement judgeRecordedMathAnswer(
  MathProblem problem,
  ProblemRecord record,
) {
  if (!VerticalAttempt.supports(problem) || record.attempt == null) {
    return MathEngine.judge(problem, record.userAnswer);
  }
  final judgement = VerticalAttempt.fromJson(record.attempt!).judge(problem);
  if (judgement.isCorrect == record.isCorrect) return judgement;
  return AnswerJudgement(
    isCorrect: record.isCorrect,
    diagnosis: record.isCorrect
        ? null
        : const MistakeDiagnosis(
            category: VerticalAttempt.errorCategory,
            template: '这道题按原练习规则记录为答错；重新练习只检查结果各数位。',
          ),
    correctSteps: judgement.correctSteps,
  );
}

String _problemTypeLabel(MathProblem problem) {
  if (problem.resultForm == ResultForm.fraction) return 'fraction';
  if (problem.resultForm == ResultForm.decimal) return 'decimal';
  if (problem.resultForm == ResultForm.withRemainder) return 'remainder';
  if (problem.operators.length > 1) return 'mixed';
  return switch (problem.operators.first) {
    Operator.add => 'addition',
    Operator.subtract => 'subtraction',
    Operator.multiply => 'multiplication',
    Operator.divide => 'division',
  };
}

String? _stepsToJson(List<SolutionStep> steps) => steps.isEmpty
    ? null
    : steps
          .map(
            (step) =>
                '${step.description}|||${step.expression}|||${step.resultHint}|||'
                '${step.calculationWork?.readableText.replaceAll('\n', r'\n') ?? ''}',
          )
          .join('\n');
