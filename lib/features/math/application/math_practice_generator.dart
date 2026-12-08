import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

class MathPracticeGeneration {
  const MathPracticeGeneration({
    required this.request,
    this.problems = const [],
    this.messages = const [],
    this.clearPreferredMode = false,
    this.error,
  });

  final MathPracticeRequest request;
  final List<MathProblem> problems;
  final List<String> messages;
  final bool clearPreferredMode;
  final String? error;
}

/// 请求兼容和生成只返回结果；提示及入口偏好更新由页面决定。
MathPracticeGeneration generateMathPractice(MathPracticeRequest request) {
  var mode = request.mode;
  var modes = request.modes;
  var operationCounts = request.operationCounts;
  var clearPreferredMode = false;
  final messages = <String>[];
  final supported = MathEngine.supportedModes(
    grade: request.grade,
    semester: request.semester,
    difficulty: request.difficulty,
    explicitOperationCounts: operationCounts != null,
  );
  if (modes != null) {
    final kept = modes.retaining(supported);
    if (kept != modes) {
      modes = kept;
      operationCounts = operationCounts?.forModes(kept);
      messages.add(
        kept == null ? '所选题型不适用于当前年级或难度，已切换为综合练习' : '已移除当前年级或难度不支持的题型',
      );
    }
  }
  if (mode != null && !supported.contains(mode)) {
    if (request.skillId != null) {
      return MathPracticeGeneration(
        request: request,
        error: '当前年级或难度不支持此专项模式，请返回选择其他练习',
      );
    }
    mode = null;
    operationCounts = operationCounts?.forMode(null);
    clearPreferredMode = true;
    messages.add('所选模式不适用于当前年级或难度，已切换为综合练习');
  }
  final effective = MathPracticeRequest(
    grade: request.grade,
    semester: request.semester,
    count: request.count,
    difficulty: request.difficulty,
    mode: mode,
    modes: modes,
    skillId: request.skillId,
    verticalProcessOnly: request.verticalProcessOnly,
    adventureProfileId: request.adventureProfileId,
    operationCounts: operationCounts,
  );
  try {
    return MathPracticeGeneration(
      request: effective,
      problems: MathEngine.generateBatch(
        grade: effective.grade,
        semester: effective.semester,
        count: effective.count,
        mode: effective.mode,
        modes: effective.modes,
        difficulty: effective.difficulty,
        skillId: effective.skillId,
        verticalProcessOnly: effective.verticalProcessOnly,
        operationCounts: effective.operationCounts,
      ),
      messages: messages,
      clearPreferredMode: clearPreferredMode,
    );
  } catch (_) {
    return MathPracticeGeneration(
      request: effective,
      messages: messages,
      clearPreferredMode: clearPreferredMode,
      error: '当前册次或模式无法生成这一专项，请返回调整选择',
    );
  }
}
