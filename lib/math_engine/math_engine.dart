// lib/math_engine/math_engine.dart
//
// 口算引擎统一入口。
// 无 Flutter 依赖，纯 Dart 实现。

import 'dart:math';

import 'models/answer_judgement.dart';
import 'models/difficulty_level.dart';
import 'models/grade_config.dart';
import 'models/math_problem.dart';
import 'models/math_skill.dart';
import 'models/vertical_attempt.dart';
import 'models/number_value.dart';
import 'models/operation_counts.dart';
import 'models/practice_modes.dart';
import 'generators/base_generator.dart';
import 'generators/addition_subtraction_gen.dart';
import 'generators/multiplication_table_gen.dart';
import 'generators/remainder_division_gen.dart';
import 'generators/multi_digit_mul_div_gen.dart';
import 'generators/mixed_operation_gen.dart';
import 'generators/oral_arithmetic_gen.dart';
import 'generators/law_of_operation_gen.dart';
import 'generators/decimal_gen.dart';
import 'generators/fraction_gen.dart';
import 'generators/percentage_gen.dart';
import 'generators/simple_equation_gen.dart';
import 'generators/ratio_proportion_gen.dart';
import 'generators/negative_number_gen.dart';
import 'diagnostics/mistake_rule.dart';
import 'step_solver/step_solver.dart';
import 'presets/grade_presets.dart';
import 'presets/difficulty_adjuster.dart';
import 'validators/constraint_checker.dart';

/// 口算引擎：生成 → 判定 → 诊断 → 解释。
class MathEngine {
  const MathEngine._();

  /// 综合专项（mode=null）的能力目录，不使用随机试生成决定可用性。
  static List<MathSkill> supportedSkills({
    required int grade,
    required String semester,
    required DifficultyLevel difficulty,
  }) {
    final config = DifficultyAdjuster.adjust(
      GradePresets.get(grade, semester),
      difficulty,
    );
    final supported = <MathSkill>{};
    for (final generator in _buildGenerators(config)) {
      for (final skill in _generatorSkills(generator)) {
        final available = switch (skill) {
          MathSkill.addition => config.allowedOperators.contains(Operator.add),
          MathSkill.additionCarry =>
            config.allowCarry && config.allowedOperators.contains(Operator.add),
          MathSkill.subtraction => config.allowedOperators.contains(
            Operator.subtract,
          ),
          MathSkill.subtractionBorrow =>
            config.allowBorrow &&
                config.allowedOperators.contains(Operator.subtract),
          MathSkill.multiplicationTable || MathSkill.multiplication =>
            config.allowedOperators.contains(Operator.multiply),
          MathSkill.division => config.allowedOperators.contains(
            Operator.divide,
          ),
          // 加减生成器目前只生成单步；混合生成器原生为 chain。
          MathSkill.operationOrder =>
            (generator is MixedOperationGen &&
                    config.allowedModes.contains(ProblemMode.chain)) ||
                (generator is OralArithmeticGen &&
                    generator.mode.isMixedArithmetic),
          MathSkill.equation => config.allowedModes.contains(
            ProblemMode.findMissing,
          ),
          _ => true,
        };
        if (available) supported.add(skill);
      }
    }
    return List.unmodifiable(MathSkill.values.where(supported.contains));
  }

  /// UI 与生成器共享年级、难度对应的模式白名单。
  static Set<ProblemMode> supportedModes({
    required int grade,
    required String semester,
    DifficultyLevel? difficulty,
    bool explicitOperationCounts = false,
  }) {
    final base = GradePresets.get(grade, semester);
    final config = difficulty == null
        ? base
        : DifficultyAdjuster.adjust(base, difficulty);
    return Set.unmodifiable({
      ...config.allowedModes,
      if (explicitOperationCounts) ProblemMode.chain,
    });
  }

  /// 生成一道题目。
  ///
  /// [grade] 年级（1-6），[semester] 学期（'上' 或 '下'）。
  /// [mode] 可选的题目模式，默认随机。
  /// [difficulty] 可选的难度级别，默认使用年级原始配置。
  /// [random] 可选的随机数生成器（用于测试）。
  static MathProblem generate({
    required int grade,
    required String semester,
    ProblemMode? mode,
    DifficultyLevel? difficulty,
    Random? random,
    String? skillId,
    bool verticalProcessOnly = false,
    GradeConfig? curriculum,
    int? operationCount,
  }) {
    if (operationCount != null &&
        (!OperationCounts.supportedForMode(mode).contains(operationCount) ||
            mode == ProblemMode.vertical ||
            skillId != null ||
            curriculum != null ||
            verticalProcessOnly)) {
      throw ArgumentError('运算次数与当前练习范围不兼容');
    }
    if (verticalProcessOnly && mode != ProblemMode.vertical) {
      throw ArgumentError('逐列过程练习必须使用竖式模式');
    }
    final rng = random ?? Random();
    final candidateCount = difficulty == DifficultyLevel.hard ? 8 : 1;
    if (curriculum != null &&
        (curriculum.grade != grade || curriculum.semester != semester)) {
      throw ArgumentError('本课约束与教材册次不匹配');
    }
    var config = curriculum ?? GradePresets.get(grade, semester);
    if (difficulty != null && curriculum == null) {
      config = DifficultyAdjuster.adjust(config, difficulty);
    }
    if (operationCount != null) {
      config = config.withAllowed(
        modes: {...config.allowedModes, ProblemMode.chain},
      );
    }
    if (mode != null && !config.allowedModes.contains(mode)) {
      throw ArgumentError.value(mode, 'mode', '该学期不支持此练习模式');
    }
    final requestedSkill = MathSkill.fromId(skillId);
    if (skillId != null && requestedSkill == null) {
      throw ArgumentError.value(skillId, 'skillId', '未知知识点');
    }
    final generators =
        (mode != null && mode.isOralPractice
                ? <BaseGenerator>[
                    OralArithmeticGen(
                      config,
                      random: rng,
                      mode: mode,
                      operationCount: operationCount,
                    ),
                  ]
                : operationCount != null && operationCount > 1
                ? <BaseGenerator>[
                    MixedOperationGen(
                      config,
                      random: rng,
                      operationCount: operationCount,
                      requestedMode: mode,
                    ),
                  ]
                : _buildGenerators(
                    config,
                    random: rng,
                    includeOralPractice: mode == null && operationCount == null,
                  ))
            .where(
              (g) =>
                  requestedSkill == null ||
                  _generatorSkills(g).contains(requestedSkill),
            )
            .toList();
    if (generators.isEmpty) throw ArgumentError('当前册次不支持此知识点');

    MathProblem? best;
    BaseGenerator? selectedGenerator;
    var candidates = 0;

    // 约束检查，不通过则重新生成（最多 100 次）
    for (
      var i = 0;
      i < (requestedSkill == null && !verticalProcessOnly ? 100 : 1000);
      i++
    ) {
      final generator =
          selectedGenerator ?? generators[rng.nextInt(generators.length)];
      final problem = generator.generate();

      // 若指定了模式，强制转换
      final converted = _applyMode(problem, mode, config, generator);
      if (converted == null) continue; // 模式不兼容，重试
      if (operationCount != null &&
          converted.operationCount != operationCount) {
        continue;
      }
      // 综合属于普通方案；竖式只能由用户明确选择后进入。
      if (mode == null && converted.mode == ProblemMode.vertical) continue;
      if (verticalProcessOnly && !VerticalAttempt.supportsProcess(converted)) {
        continue;
      }
      final skill = _classifySkill(generator, converted);
      if (requestedSkill != null && skill != requestedSkill) continue;

      final violation = ConstraintChecker.check(converted, config);
      if (violation == null) {
        final candidate = converted.withContext(
          skillId: skill.id,
          semester: semester,
        );
        if (candidateCount == 1) return candidate;
        // 先选生成器，再在同类的合法候选中挑选，避免难题筛选挤掉其他知识点。
        selectedGenerator = generator;
        if (best == null ||
            DifficultyScorer.selectionScore(candidate) >
                DifficultyScorer.selectionScore(best)) {
          best = candidate;
        }
        if (++candidates == candidateCount) return best;
      }
    }

    if (best != null) return best;

    if (requestedSkill != null ||
        (mode?.isOralPractice ?? false) ||
        verticalProcessOnly ||
        (operationCount != null && operationCount > 1)) {
      throw StateError('无法生成满足当前册次、模式和知识点的专项题，请调整选择');
    }

    // 兜底也必须兑现请求模式，并通过与常规生成相同的约束。
    final fallback = AdditionSubtractionGen(config, random: rng);
    for (var i = 0; i < 100; i++) {
      final seed = mode == ProblemMode.chain || mode == ProblemMode.withBrackets
          ? MathProblem(
              operands: List.generate(3, (_) => NumberValue.fromInt(1)),
              operators: const [Operator.add, Operator.add],
              result: NumberValue.fromInt(3),
              mode: mode!,
              grade: grade,
              bracketRange: mode == ProblemMode.withBrackets ? (0, 2) : null,
            )
          : fallback.generate();
      final converted = _applyMode(seed, mode, config, fallback);
      if (converted != null &&
          (mode != null || converted.mode != ProblemMode.vertical) &&
          ConstraintChecker.check(converted, config) == null) {
        return converted.withContext(
          skillId: _classifySkill(fallback, converted).id,
          semester: semester,
        );
      }
    }
    throw StateError('无法生成满足所选模式和学期约束的题目');
  }

  /// 将题目转换为指定模式。返回 null 表示不兼容需重试。
  static MathProblem? _applyMode(
    MathProblem problem,
    ProblemMode? mode,
    GradeConfig config,
    BaseGenerator generator,
  ) {
    if (mode == null) return problem;

    // 已经是目标模式
    if (problem.mode == mode) return problem;
    if (problem.mode.isOralPractice) return null;

    // 专题题面和未知数是所学内容的一部分，不能转成普通求值后继续贴专题标签。
    if (problem.displayText != null || generator is SimpleEquationGen) {
      return null;
    }

    switch (mode) {
      case ProblemMode.compare:
        if (!config.allowedModes.contains(ProblemMode.compare)) return null;
        // 余数题答案为「商…余」混合格式，比较/挖空模式无法表达，
        // 不兼容返回 null 重试（与 vertical 仅支持 findResult 的先例同构）。
        if (problem.resultForm == ResultForm.withRemainder) return null;
        return generator.toCompare(problem);
      case ProblemMode.vertical:
        if (!config.allowedModes.contains(ProblemMode.vertical)) return null;
        // 竖式只支持 findResult 模式的加减乘法
        if (problem.mode != ProblemMode.findResult) return null;
        final converted = generator.toVertical(problem);
        return converted.mode == mode ? converted : null;
      case ProblemMode.findMissing:
        if (!config.allowedModes.contains(ProblemMode.findMissing)) return null;
        // 同 compare：余数题转 findMissing 后答案变成「缺失项…余数」
        // 混合格式（如 38…2），孩子无法作答。
        if (problem.resultForm == ResultForm.withRemainder) return null;
        return generator.toFindMissing(problem);
      case ProblemMode.findResult:
        final value = problem.expressionResult ?? problem.result;
        return MathProblem(
          operands: problem.operands,
          operators: problem.operators,
          result: value,
          mode: mode,
          grade: problem.grade,
          difficulty: problem.difficulty,
          resultForm: problem.resultForm == ResultForm.withRemainder
              ? ResultForm.withRemainder
              : MathProblem.formFor(value),
          remainder: problem.remainder,
          bracketRange: problem.bracketRange,
        );
      case ProblemMode.chain:
      case ProblemMode.withBrackets:
      case ProblemMode.mixedArithmetic:
      case ProblemMode.bracketArithmetic:
      case ProblemMode.tableFill:
      case ProblemMode.tableCompare:
      case ProblemMode.maxMissing:
      case ProblemMode.minMissing:
        return null;
    }
  }

  /// 批量生成题目。
  static List<MathProblem> generateBatch({
    required int grade,
    required String semester,
    int count = 10,
    ProblemMode? mode,
    PracticeModes? modes,
    DifficultyLevel? difficulty,
    Random? random,
    String? skillId,
    bool verticalProcessOnly = false,
    GradeConfig? curriculum,
    OperationCounts? operationCounts,
  }) {
    if (count < 0) throw RangeError.value(count, 'count');
    final rng = random ?? Random();
    if (modes != null &&
        (mode != null ||
            skillId != null ||
            curriculum != null ||
            verticalProcessOnly)) {
      throw ArgumentError('多选题型仅适用于普通口算练习');
    }
    if (modes != null &&
        !modes.values.every(
          supportedModes(
            grade: grade,
            semester: semester,
            difficulty: difficulty,
            explicitOperationCounts: operationCounts != null,
          ).contains,
        )) {
      throw ArgumentError('所选题型不适用于当前年级或难度');
    }
    if (operationCounts == null && modes == null) {
      return _generateBatch(
        grade: grade,
        semester: semester,
        count: count,
        mode: mode,
        difficulty: difficulty,
        random: rng,
        skillId: skillId,
        verticalProcessOnly: verticalProcessOnly,
        curriculum: curriculum,
      );
    }
    if (operationCounts != null &&
        (skillId != null ||
            curriculum != null ||
            verticalProcessOnly ||
            mode == ProblemMode.vertical ||
            operationCounts !=
                (modes == null
                    ? operationCounts.forMode(mode)
                    : operationCounts.forModes(modes)))) {
      throw ArgumentError('运算次数与当前练习范围不兼容');
    }
    final List<ProblemMode?> selectedModes = modes?.values.toList() ?? [mode];
    if (modes != null) selectedModes.shuffle(rng);
    final problems = <MathProblem>[];
    final compareCounts = <CompareRelation, int>{};
    final expressions = <String>{};
    final questions = <String>{};
    for (var i = 0; i < selectedModes.length; i++) {
      final selectedMode = selectedModes[i];
      final quota =
          count ~/ selectedModes.length +
          (i < count % selectedModes.length ? 1 : 0);
      final List<int?> counts = operationCounts == null
          ? [null]
          : (operationCounts.values
                .where(OperationCounts.supportedForMode(selectedMode).contains)
                .toList()
              ..shuffle(rng));
      for (var j = 0; j < counts.length; j++) {
        final countQuota =
            quota ~/ counts.length + (j < quota % counts.length ? 1 : 0);
        problems.addAll(
          _generateBatch(
            grade: grade,
            semester: semester,
            count: countQuota,
            mode: selectedMode,
            difficulty: difficulty,
            random: rng,
            operationCount: counts[j],
            compareCounts: compareCounts,
            expressionKeys: expressions,
            questionTexts: questions,
          ),
        );
      }
    }
    return problems..shuffle(rng);
  }

  static List<MathProblem> _generateBatch({
    required int grade,
    required String semester,
    int count = 10,
    ProblemMode? mode,
    DifficultyLevel? difficulty,
    Random? random,
    String? skillId,
    bool verticalProcessOnly = false,
    GradeConfig? curriculum,
    int? operationCount,
    Map<CompareRelation, int>? compareCounts,
    Set<String>? expressionKeys,
    Set<String>? questionTexts,
  }) {
    if (count < 0) throw RangeError.value(count, 'count');
    if (count == 0) return [];
    final rng = random ?? Random();
    final config =
        curriculum ??
        DifficultyAdjuster.adjust(
          GradePresets.get(grade, semester),
          difficulty ?? DifficultyLevel.medium,
        );
    final converter = AdditionSubtractionGen(config, random: rng);
    final tableConverter = OralArithmeticGen(
      config,
      random: rng,
      mode: ProblemMode.tableCompare,
    );
    final pool = <String, MathProblem>{};
    for (var i = 0; i < count * 3 + 12; i++) {
      final problem = generate(
        grade: grade,
        semester: semester,
        mode: mode,
        difficulty: difficulty,
        random: rng,
        skillId: skillId,
        verticalProcessOnly: verticalProcessOnly,
        curriculum: curriculum,
        operationCount: operationCount,
      );
      pool.putIfAbsent(_expressionKey(problem), () => problem);
    }
    final result = <MathProblem>[];
    final skills = <String?, int>{};
    final modes = <ProblemMode, int>{};
    final relations = compareCounts ?? <CompareRelation, int>{};
    final seenQuestions = questionTexts ?? <String>{};
    final seenExpressions = expressionKeys ?? <String>{};
    var remaining = pool.entries
        .where((entry) => !seenExpressions.contains(entry.key))
        .map((entry) => entry.value)
        .toList();
    for (var i = 0; i < count; i++) {
      // 小范围题库耗尽后才允许重复；重试始终有界，不能扩大课程范围补题。
      if (remaining.isEmpty) remaining = pool.values.toList();
      var selected = 0;
      int load(MathProblem p) =>
          (skills[p.skillId] ?? 0) * 4 +
          (modes[p.mode] ?? 0) +
          (mode == ProblemMode.tableCompare
              ? (relations[p.compareRelation] ?? 0) * 100
              : 0);
      for (var j = 1; j < remaining.length; j++) {
        if (load(remaining[j]) < load(remaining[selected])) selected = j;
      }
      var problem = remaining.removeAt(selected);
      if (problem.mode == ProblemMode.compare) {
        // 算式去重和知识点选择完成后再平衡答案，避免候选池缺少某种关系。
        problem = converter.toCompare(problem, relationCounts: relations);
      } else if (problem.mode == ProblemMode.tableCompare) {
        problem = tableConverter.balanceComparison(
          problem,
          relations,
          usedQuestions: seenQuestions,
        );
      }
      result.add(problem);
      seenQuestions.add(problem.problemText);
      seenExpressions.add(_expressionKey(problem));
      skills[problem.skillId] = (skills[problem.skillId] ?? 0) + 1;
      modes[problem.mode] = (modes[problem.mode] ?? 0) + 1;
      if (problem.mode.isComparison && problem.compareRelation != null) {
        final relation = problem.compareRelation!;
        relations[relation] = (relations[relation] ?? 0) + 1;
      }
    }
    // 平衡后的答案不能按固定的三题循环展示。
    if (result.any((p) => p.mode.isComparison)) result.shuffle(rng);
    return result;
  }

  // 挖空位置/比较目标不同仍属于同一道计算结构，不用换题型掩盖重复。
  static String _expressionKey(MathProblem p) =>
      '${p.displayText ?? p.operands.join(',')}|${p.operators.join(',')}|'
      '${p.bracketRange}|${p.remainder}|${p.mode == ProblemMode.tableCompare
          ? '${p.rightOperands}|${p.rightOperators}'
          : p.mode.isExtremum
          ? '${p.mode.name}|${p.compareTarget}|${p.missingIndex}'
          : ''}';

  /// 判定用户答案。
  static AnswerJudgement judge(MathProblem problem, String userAnswer) {
    final steps = StepSolver.solve(problem);

    // 解析用户答案
    if (problem.mode.isComparison) {
      final isCorrect =
          _normalizeComparison(userAnswer.trim()) == problem.answerText;
      return AnswerJudgement(
        isCorrect: isCorrect,
        diagnosis: isCorrect
            ? null
            : const MistakeDiagnosis(
                category: MistakeDiagnosis.compareCategory,
                template: '比较大小时要先算出左边的值，再和右边比较。',
              ),
        correctSteps: steps,
      );
    }

    if (problem.resultForm == ResultForm.withRemainder) {
      // 解析 "3…2" 格式
      final isCorrect = userAnswer.trim() == problem.answerText;
      return AnswerJudgement(
        isCorrect: isCorrect,
        diagnosis: isCorrect
            ? null
            : MistakeDiagnoser.diagnose(
                problem,
                parseAnswer(userAnswer.split('…').first) ??
                    NumberValue.fromInt(-1),
              ),
        correctSteps: steps,
      );
    }

    final userValue = parseAnswer(userAnswer);
    final isCorrect = userValue != null && userValue == problem.result;

    return AnswerJudgement(
      isCorrect: isCorrect,
      diagnosis: isCorrect || userValue == null
          ? null
          : problem.mode.isExtremum
          ? const MistakeDiagnosis(
              category: MistakeDiagnosis.extremumCategory,
              template: '空格与除法的商都必须是正整数；既要满足不等式和整除要求，也要检验能否继续增大或减小。',
            )
          : problem.mode == ProblemMode.tableFill
          ? const MistakeDiagnosis(
              category: MistakeDiagnosis.tableFillCategory,
              template: '用乘除法的关系求出空格中的数，再代回原算式验算。',
            )
          : MistakeDiagnoser.diagnose(problem, userValue),
      correctSteps: steps,
    );
  }

  /// 生成分步解答。
  static List<SolutionStep> explain(MathProblem problem) {
    return StepSolver.solve(problem);
  }

  // ============ 内部方法 ============

  static Set<MathSkill> _generatorSkills(BaseGenerator generator) =>
      switch (generator) {
        AdditionSubtractionGen() => {
          MathSkill.addition,
          MathSkill.additionCarry,
          MathSkill.subtraction,
          MathSkill.subtractionBorrow,
          MathSkill.operationOrder,
        },
        MultiplicationTableGen() => {
          MathSkill.multiplicationTable,
          MathSkill.division,
        },
        RemainderDivisionGen() => {MathSkill.remainderDivision},
        MultiDigitMulDivGen() => {MathSkill.multiplication, MathSkill.division},
        MixedOperationGen() => {MathSkill.operationOrder},
        OralArithmeticGen(:final mode) => {
          switch (mode) {
            ProblemMode.tableFill => MathSkill.tableFill,
            ProblemMode.tableCompare => MathSkill.tableCompare,
            ProblemMode.maxMissing ||
            ProblemMode.minMissing => MathSkill.integerInequality,
            _ => MathSkill.operationOrder,
          },
        },
        LawOfOperationGen() => {MathSkill.operationLaw},
        DecimalGen() => {MathSkill.decimal},
        FractionGen() => {MathSkill.fraction},
        PercentageGen() => {MathSkill.percentage},
        SimpleEquationGen() => {MathSkill.equation},
        RatioProportionGen() => {MathSkill.ratio},
        NegativeNumberGen() => {MathSkill.negative},
        _ => throw StateError('生成器缺少知识点映射'),
      };

  static MathSkill _classifySkill(BaseGenerator generator, MathProblem p) {
    if (generator is AdditionSubtractionGen) {
      if (p.operators.length > 1) return MathSkill.operationOrder;
      final regrouping = MathSkill.hasRegrouping(p);
      return p.operators.single == Operator.add
          ? (regrouping ? MathSkill.additionCarry : MathSkill.addition)
          : (regrouping ? MathSkill.subtractionBorrow : MathSkill.subtraction);
    }
    if (generator is MultiplicationTableGen) {
      return p.operators.single == Operator.multiply
          ? MathSkill.multiplicationTable
          : MathSkill.division;
    }
    if (generator is MultiDigitMulDivGen) {
      return p.operators.single == Operator.multiply
          ? MathSkill.multiplication
          : MathSkill.division;
    }
    return _generatorSkills(generator).single;
  }

  static List<BaseGenerator> _buildGenerators(
    GradeConfig config, {
    Random? random,
    bool includeOralPractice = true,
  }) {
    final generators = <BaseGenerator>[];

    if (includeOralPractice) {
      for (final mode in config.allowedModes.where(
        (mode) => mode.isOralPractice,
      )) {
        generators.add(OralArithmeticGen(config, random: random, mode: mode));
      }
    }

    // 加减法（所有年级都有）
    if (config.allowedOperators.contains(Operator.add) ||
        config.allowedOperators.contains(Operator.subtract)) {
      generators.add(AdditionSubtractionGen(config, random: random));
    }

    // 乘法口诀与表内除法（2年级）
    if (config.grade == 2 &&
        config.allowedOperators.contains(Operator.multiply)) {
      generators.add(MultiplicationTableGen(config, random: random));
    }

    // 有余数除法（2年级下）
    if (config.grade == 2 && config.semester == '下' && config.allowRemainder) {
      generators.add(RemainderDivisionGen(config, random: random));
    }

    // 多位数乘除法（3年级及以上）
    if (config.grade >= 3 &&
        (config.allowedOperators.contains(Operator.multiply) ||
            config.allowedOperators.contains(Operator.divide))) {
      generators.add(MultiDigitMulDivGen(config, random: random));
    }

    // 混合运算（3年级及以上，允许乘除法时即可生成两步混合）
    if (config.grade >= 3 && config.allowedOperators.length >= 3) {
      generators.add(MixedOperationGen(config, random: random));
    }

    // 运算律（4年级）
    if (config.grade == 4 && config.semester == '上') {
      generators.add(LawOfOperationGen(config, random: random));
    }

    // 小数（4-5年级）
    if (config.allowDecimal) {
      generators.add(DecimalGen(config, random: random));
    }

    // 分数（5-6年级）
    if (config.allowFraction) {
      generators.add(FractionGen(config, random: random));
    }

    // 百分数（6年级上）
    if (config.grade == 6 && config.semester == '上') {
      generators.add(PercentageGen(config, random: random));
    }

    // 简易方程（5-6年级）
    if (config.grade >= 5) {
      generators.add(SimpleEquationGen(config, random: random));
    }

    // 比例（6年级下）
    if (config.grade == 6 && config.semester == '下') {
      generators.add(RatioProportionGen(config, random: random));
    }

    // 正负数（6年级下）
    if (config.allowNegative) {
      generators.add(NegativeNumberGen(config, random: random));
    }

    return generators;
  }

  /// 无效输入返回 null；数字按文本精确解析，不将错误输入或舍入误差视为零。
  static NumberValue? parseAnswer(String answer) {
    final trimmed = answer.trim();
    if (trimmed.isEmpty || trimmed.length > 64) return null;

    // 带分数格式 "a b/c"（如 '1 1/2'，支持负数 '-1 1/2'）
    final spaced = trimmed.split(RegExp(r'\s+'));
    if (spaced.length == 2 && spaced[1].contains('/')) {
      final whole = _parseInteger(spaced[0]);
      final fracParts = spaced[1].split('/');
      if (whole != null && fracParts.length == 2) {
        final n = _parseInteger(fracParts[0]);
        final d = _parseInteger(fracParts[1]);
        if (n != null && d != null && d > BigInt.zero && n >= BigInt.zero) {
          final numerator = whole.abs() * d + n;
          return _boundedFraction(
            spaced[0].startsWith('-') ? -numerator : numerator,
            d,
          );
        }
      }
    }

    // 分数格式 "a/b"
    if (trimmed.contains('/')) {
      final parts = trimmed.split('/');
      if (parts.length == 2) {
        final n = _parseInteger(parts[0].trim());
        final d = _parseInteger(parts[1].trim());
        if (n != null && d != null && d != BigInt.zero) {
          return _boundedFraction(n, d);
        }
      }
    }

    final integer = _parseInteger(trimmed);
    if (integer != null) return _boundedFraction(integer, BigInt.one);
    if (!RegExp(r'^[+-]?(?:\d{1,8}\.\d{0,8}|\.\d{1,8})$').hasMatch(trimmed)) {
      return null;
    }
    final parts = trimmed.replaceFirst(RegExp(r'^[+-]'), '').split('.');
    final denominator = BigInt.from(10).pow(parts[1].length);
    final numerator = BigInt.tryParse(
      '${parts[0].isEmpty ? '0' : parts[0]}${parts[1]}',
    );
    if (numerator == null) return null;
    return _boundedFraction(
      trimmed.startsWith('-') ? -numerator : numerator,
      denominator,
    );
  }

  static BigInt? _parseInteger(String text) =>
      RegExp(r'^[+-]?\d+$').hasMatch(text) ? BigInt.tryParse(text) : null;

  static NumberValue? _boundedFraction(BigInt numerator, BigInt denominator) {
    final gcd = numerator.gcd(denominator);
    numerator ~/= gcd;
    denominator ~/= gcd;
    // 保证原生与 Web 的整数表示均精确，避免带分数乘积和 abs 回绕。
    final max = BigInt.from(9007199254740991);
    if (numerator.abs() > max || denominator.abs() > max) return null;
    return NumberValue.fromFraction(numerator.toInt(), denominator.toInt());
  }

  /// 用于只有答案快照的历史错题，保持与正式练习的数值判分一致。
  static String _normalizeComparison(String value) =>
      value.replaceAll('＞', '>').replaceAll('＜', '<').replaceAll('＝', '=');

  static bool answersEquivalent(String actual, String expected) {
    final a = _normalizeComparison(actual.trim().replaceAll('−', '-'));
    final b = _normalizeComparison(expected.trim().replaceAll('−', '-'));
    if (const ['<', '=', '>'].contains(b) || b.contains('…')) return a == b;
    final value = parseAnswer(a);
    final correct = parseAnswer(b);
    return value != null && correct != null && value == correct;
  }
}
