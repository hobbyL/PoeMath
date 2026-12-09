import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/models/vertical_attempt.dart';

/// 一次练习的唯一答题状态；计数由记录派生，不再另存可写计数器。
class MathPracticeState {
  MathPracticeState({
    this.request,
    this.sessionId,
    this.startedAt,
    this.completedAt,
    this.petRewardIntentJson,
    List<MathProblem> problems = const [],
    List<ProblemRecord> records = const [],
    Map<int, MathScratchpadDocument> scratchpads = const {},
    this.index = 0,
    this.input = '',
    this.verticalAttempt = const VerticalAttempt(),
    this.verticalField = 'ones',
    this.judgement,
    this.consecutiveCorrect = 0,
    this.bestConsecutive = 0,
    this.ready = false,
    this.busy = false,
    this.generationError,
    this.draftSaveError,
  }) : problems = List.unmodifiable(problems),
       records = List.unmodifiable(records),
       scratchpads = Map.unmodifiable(scratchpads);

  final MathPracticeRequest? request;
  final String? sessionId;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final String? petRewardIntentJson;
  final List<MathProblem> problems;
  final List<ProblemRecord> records;
  final Map<int, MathScratchpadDocument> scratchpads;
  final int index;
  final String input;
  final VerticalAttempt verticalAttempt;
  final String verticalField;
  final AnswerJudgement? judgement;
  final int consecutiveCorrect;
  final int bestConsecutive;
  final bool ready;
  final bool busy;
  final String? generationError;
  final String? draftSaveError;

  int get answeredCount => records.length;
  int get correctCount => records.where((record) => record.isCorrect).length;
  MathProblem? get currentProblem =>
      index >= 0 && index < problems.length ? problems[index] : null;
  bool get isLastProblem => index + 1 >= problems.length;
  String? get currentAnswer =>
      index < records.length ? records[index].userAnswer : null;

  MathPracticeState copyWith({
    List<ProblemRecord>? records,
    Map<int, MathScratchpadDocument>? scratchpads,
    int? index,
    String? input,
    VerticalAttempt? verticalAttempt,
    String? verticalField,
    AnswerJudgement? judgement,
    bool clearJudgement = false,
    int? consecutiveCorrect,
    int? bestConsecutive,
    DateTime? completedAt,
    String? petRewardIntentJson,
    bool? ready,
    bool? busy,
    String? generationError,
    String? draftSaveError,
    bool clearDraftSaveError = false,
  }) => MathPracticeState(
    request: request,
    sessionId: sessionId,
    startedAt: startedAt,
    problems: problems,
    records: records ?? this.records,
    scratchpads: scratchpads ?? this.scratchpads,
    index: index ?? this.index,
    input: input ?? this.input,
    verticalAttempt: verticalAttempt ?? this.verticalAttempt,
    verticalField: verticalField ?? this.verticalField,
    judgement: clearJudgement ? null : judgement ?? this.judgement,
    consecutiveCorrect: consecutiveCorrect ?? this.consecutiveCorrect,
    bestConsecutive: bestConsecutive ?? this.bestConsecutive,
    completedAt: completedAt ?? this.completedAt,
    petRewardIntentJson: petRewardIntentJson ?? this.petRewardIntentJson,
    ready: ready ?? this.ready,
    busy: busy ?? this.busy,
    generationError: generationError ?? this.generationError,
    draftSaveError: clearDraftSaveError
        ? null
        : draftSaveError ?? this.draftSaveError,
  );
}
