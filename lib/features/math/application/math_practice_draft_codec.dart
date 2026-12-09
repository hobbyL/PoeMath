import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/application/math_practice_progress_writer.dart';
import 'package:poemath/features/math/application/math_practice_state.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/models/vertical_attempt.dart';

/// 保持既有草稿格式；完整解析成功后，调用者才能发布可保存的练习状态。
class MathPracticeDraftCodec {
  const MathPracticeDraftCodec();

  ({MathPracticeState state, int elapsedMilliseconds}) decode(
    Map<String, dynamic> draft, {
    MathAdventureNode? adventureNode,
    required String profileId,
  }) {
    final problems = (draft['problems'] as List<dynamic>)
        .map((p) => MathProblem.fromJson(p as Map<String, dynamic>))
        .toList();
    final records = (draft['records'] as List<dynamic>)
        .map((r) => ProblemRecord.fromJson(r as Map<String, dynamic>))
        .toList();
    final index = draft['index'] as int;
    if (problems.isEmpty ||
        index < 0 ||
        index >= problems.length ||
        records.length < index ||
        records.length > index + 1) {
      throw const FormatException('草稿答题位置无效');
    }
    final request = MathPracticeRequest.fromJson(
      draft['request'] as Map<String, dynamic>,
    );
    final modes = request.modes;
    final operationCounts = request.operationCounts;
    if (operationCounts != null &&
        (problems.length != request.count ||
            problems.any(
              (p) => modes == null
                  ? !operationCounts.contains(p.operationCount)
                  : !operationCounts
                        .valuesForMode(p.mode)
                        .contains(p.operationCount),
            ))) {
      throw const FormatException('草稿题目与运算次数不一致');
    }
    if (modes != null &&
        (problems.length != request.count ||
            problems.any((p) => !modes.contains(p.mode)))) {
      throw const FormatException('草稿题目与所选题型不一致');
    }
    if (adventureNode != null) {
      if (request.adventureProfileId != profileId ||
          request.adventureNode?.scope != adventureNode.scope) {
        throw const FormatException('草稿与探险节点不一致');
      }
      if (problems.length != request.count ||
          problems.any(
            (p) =>
                p.skillId != adventureNode.skillId ||
                p.grade != request.grade ||
                p.semester != request.semester,
          )) {
        throw const FormatException('探险题组与节点不一致');
      }
    }
    var input = draft['input'] as String? ?? '';
    var attempt = const VerticalAttempt();
    if (draft['verticalAttempt'] case final Map<String, dynamic> data) {
      attempt = VerticalAttempt.fromJson(data);
    }
    final problem = problems[index];
    if (VerticalAttempt.supports(problem) &&
        !VerticalAttempt.supportsProcess(problem)) {
      final fields = VerticalAttempt.fieldsFor(problem);
      // 兼容旧乘法等竖式的完整答案框。
      if (fields.every((entry) => attempt.field(entry.$1).isEmpty) &&
          RegExp(r'^\d+$').hasMatch(input) &&
          input.length <= fields.length) {
        final digits = input.padLeft(fields.length, '0');
        for (var i = 0; i < fields.length; i++) {
          attempt = attempt.withField(fields[i].$1, digits[i]);
        }
        input = '';
      }
    }
    final savedField = draft['verticalField'] as String?;
    final field =
        VerticalAttempt.supports(problem) &&
            VerticalAttempt.fieldsFor(problem)
                .any((entry) => entry.$1 == savedField)
        ? savedField!
        : 'ones';
    final completedAt = DateTime.tryParse(
      draft['completedAt'] as String? ?? '',
    );
    final scratchpads = <int, MathScratchpadDocument>{};
    final rawScratchpads = draft['scratchpads'];
    if (rawScratchpads != null) {
      if (rawScratchpads is! Map<String, dynamic>) {
        throw const FormatException('草稿画布索引无效');
      }
      for (final entry in rawScratchpads.entries) {
        final problemIndex = int.tryParse(entry.key);
        if (problemIndex == null ||
            problemIndex < 0 ||
            problemIndex >= problems.length) {
          throw const FormatException('草稿画布题号无效');
        }
        final document = MathScratchpadDocument.fromJson(entry.value);
        if (!document.isEmpty) scratchpads[problemIndex] = document;
      }
    }
    return (
      elapsedMilliseconds: draft['elapsedMilliseconds'] as int,
      state: MathPracticeState(
        request: request,
        sessionId: draft['sessionId'] as String,
        startedAt: DateTime.parse(draft['startedAt'] as String),
        completedAt: completedAt,
        // 老完成态草稿不追补宠物奖励。
        petRewardIntentJson:
            draft['petRewardIntentJson'] as String? ??
            (completedAt == null ? null : ''),
        problems: problems,
        records: records,
        scratchpads: scratchpads,
        index: index,
        input: input,
        verticalAttempt: attempt,
        verticalField: field,
        consecutiveCorrect: draft['consecutiveCorrect'] as int? ?? 0,
        bestConsecutive: draft['bestConsecutive'] as int? ?? 0,
        judgement: records.length > index
            ? judgeRecordedMathAnswer(problem, records[index])
            : null,
        ready: true,
      ),
    );
  }

  Map<String, dynamic> encode(
    MathPracticeState state,
    int elapsedMilliseconds,
  ) => {
    'sessionId': state.sessionId,
    'startedAt': state.startedAt!.toIso8601String(),
    'completedAt': state.completedAt?.toIso8601String(),
    'petRewardIntentJson': state.petRewardIntentJson,
    'elapsedMilliseconds': elapsedMilliseconds,
    'request': state.request!.toJson(),
    'index': state.index,
    'input': state.input,
    'verticalAttempt': state.verticalAttempt.toJson(),
    'verticalField': state.verticalField,
    'problems': state.problems.map((p) => p.toJson()).toList(),
    'records': state.records.map((r) => r.toJson()).toList(),
    'scratchpads': {
      for (final entry in state.scratchpads.entries)
        if (!entry.value.isEmpty) '${entry.key}': entry.value.toJson(),
    },
    'consecutiveCorrect': state.consecutiveCorrect,
    'bestConsecutive': state.bestConsecutive,
  };
}
