// lib/math_engine/math_engine_api.dart
//
// 口算引擎公开 API barrel export。
// 外部使用者只需 `import 'package:poemath/math_engine/math_engine_api.dart';`

export 'math_engine.dart';
export 'models/models.dart';
export 'models/math_skill.dart';
export 'presets/grade_presets.dart';
export 'diagnostics/error_cause_labels.dart';
export 'diagnostics/mistake_rule.dart';
export 'step_solver/step_solver.dart';
export 'calculation_work_builder.dart';
export 'validators/constraint_checker.dart';
export 'word_problem_skeleton.dart';
export 'word_problem_catalog.dart';
export 'word_problem_plan_generator.dart';
export 'word_problem_operation_policy.dart';
export 'word_problem_plan_rules.dart';
export 'word_problem_renderer.dart';
export 'word_problem_metadata.dart';
