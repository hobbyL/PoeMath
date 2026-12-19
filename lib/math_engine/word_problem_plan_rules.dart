import 'models/math_problem.dart';
import 'models/difficulty_level.dart';
import 'models/number_value.dart';
import 'models/problem_skeleton.dart';
import 'models/word_problem_plan.dart';
import 'validators/constraint_checker.dart';
import 'validators/expression_evaluator.dart';
import 'word_problem_catalog.dart';
import 'word_problem_skeleton.dart';

/// 关系的数量绑定和依赖步骤只有此处生成，渲染/存储共用。
class WordProblemPlanRules {
  const WordProblemPlanRules._();

  static List<WordProblemRelation> relationsFor(List<Operator> operators) {
    if (operators.length == 1) {
      return switch (operators.single) {
        Operator.add => [
          WordProblemRelation.merge,
          WordProblemRelation.increase,
          WordProblemRelation.more,
          WordProblemRelation.restoreInitial,
          WordProblemRelation.inverseLess,
        ],
        Operator.subtract => [
          WordProblemRelation.decrease,
          WordProblemRelation.less,
          WordProblemRelation.difference,
          WordProblemRelation.findAdded,
          WordProblemRelation.inverseMore,
        ],
        Operator.multiply => [WordProblemRelation.equalGroups],
        Operator.divide => [
          WordProblemRelation.equalShare,
          WordProblemRelation.groupCount,
        ],
      };
    }
    if (operators.length == 3) {
      if (operators.every(
        (operator) => operator == Operator.add || operator == Operator.subtract,
      )) {
        return [WordProblemRelation.sequentialThree];
      }
      if ([Operator.add, Operator.subtract].contains(operators.first) &&
          [Operator.multiply, Operator.divide].contains(operators[1]) &&
          [Operator.add, Operator.subtract].contains(operators.last)) {
        if (operators[1] == Operator.multiply) {
          return [WordProblemRelation.groupedChangeThree];
        }
        // 两次变化分别由各自的加减运算决定题面和解题步骤。
        // 末步方向不依赖首步方向，允许先增加后取出或先取出后增加。
        return [WordProblemRelation.sharedChangeThree];
      }
      return [];
    }
    if (operators.length != 2 ||
        ![Operator.add, Operator.subtract].contains(operators.first)) {
      return [];
    }
    return [
      switch (operators.last) {
        Operator.add || Operator.subtract => WordProblemRelation.sequential,
        Operator.multiply => WordProblemRelation.groupedChange,
        Operator.divide => WordProblemRelation.sharedChange,
      },
    ];
  }

  static bool isInverse(WordProblemRelation relation) => switch (relation) {
    WordProblemRelation.restoreInitial ||
    WordProblemRelation.findAdded ||
    WordProblemRelation.inverseMore ||
    WordProblemRelation.inverseLess => true,
    _ => false,
  };

  static String answerUnit(
    WordProblemRelation relation,
    WordProblemScene scene,
  ) =>
      relation == WordProblemRelation.groupCount ||
          relation == WordProblemRelation.buyNGetM
      ? scene.group
      : scene.unit;

  static bool supportsPromotionCurriculum(int grade, String semester) {
    if (grade < 2 || grade > 6 || !['上', '下'].contains(semester)) {
      return false;
    }
    final config = WordProblemSkeletonGenerator.configuration(
      grade: grade,
      semester: semester,
    );
    final remainderLearned = grade > 2 || semester == '下';
    return remainderLearned &&
        WordProblemSkeletonGenerator.isTopicAvailable(
          config,
          WordProblemTopic.mixed,
          difficulty: DifficultyLevel.hard,
        ) &&
        config.allowedOperators.containsAll({
          Operator.add,
          Operator.multiply,
          Operator.divide,
        });
  }

  /// 生成、确认和恢复共用学期合同，避免正确题意挂到错误知识点。
  static WordProblemValidationResult validateContext(
    WordProblemPlan plan, {
    required int grade,
    required String semester,
    required String topic,
  }) {
    final structural = validate(plan);
    if (!structural.canSave) return structural;
    final issues = <WordProblemIssue>[];
    void fail(String message) =>
        issues.add(WordProblemIssue('curriculum', message, field: 'topic'));
    final parsed = WordProblemTopic.tryParse(topic);
    if (grade < 1 ||
        grade > 6 ||
        !['上', '下'].contains(semester) ||
        parsed == null) {
      fail('年级、学期或知识点无效');
    } else {
      final config = WordProblemSkeletonGenerator.configuration(
        grade: grade,
        semester: semester,
      );
      final skeleton = plan.skeleton;
      if (grade == 2 && skeleton.operators.length == 2 && plan.version < 2) {
        fail('二年级两步题需要新版题意快照');
      }
      final hasAddSub = skeleton.operators.any(
        (operator) => operator == Operator.add || operator == Operator.subtract,
      );
      final hasMulDiv = skeleton.operators.any(
        (operator) =>
            operator == Operator.multiply || operator == Operator.divide,
      );
      // 兼容历史二年级版本 2：当时 mixed 题可由两步加减组成。
      final legacyGradeTwoAddSubMixed =
          grade == 2 &&
          plan.version == 2 &&
          skeleton.operators.length == 2 &&
          hasAddSub &&
          !hasMulDiv;
      final containsTopicOperator = switch (parsed) {
        WordProblemTopic.addition => skeleton.operators.contains(Operator.add),
        WordProblemTopic.subtraction => skeleton.operators.contains(
          Operator.subtract,
        ),
        WordProblemTopic.multiplication => skeleton.operators.contains(
          Operator.multiply,
        ),
        WordProblemTopic.division => skeleton.operators.contains(
          Operator.divide,
        ),
        WordProblemTopic.mixed =>
          plan.relation == WordProblemRelation.buyNGetM ||
              hasAddSub && (hasMulDiv || legacyGradeTwoAddSubMixed),
      };
      // 存储校验依据实际课程结构，不依赖家长之后可能修改的难度设置。
      if (!WordProblemSkeletonGenerator.isTopicAvailable(
            config,
            parsed,
            difficulty: DifficultyLevel.hard,
          ) ||
          skeleton.operators.any(
            (op) => !config.allowedOperators.contains(op),
          ) ||
          skeleton.operators.isEmpty ||
          skeleton.operators.length > 3 ||
          !containsTopicOperator) {
        fail('数量关系与本学期知识点不一致');
      }
      if (plan.relation == WordProblemRelation.buyNGetM &&
          (parsed != WordProblemTopic.mixed ||
              !supportsPromotionCurriculum(grade, semester))) {
        fail('本学期尚未开放买赠题所需的混合运算或余数除法');
      }
      if (plan.relation == WordProblemRelation.buyNGetM) {
        final promotion = plan.promotionTerms!;
        final factorLimit = grade == 2 || semester == '上' ? 9 : 99;
        if (promotion.totalCost > config.maxOperand ||
            promotion.totalCost > config.maxDividend ||
            promotion.unitPrice > factorLimit ||
            promotion.buyCount > factorLimit ||
            promotion.giftCount > factorLimit ||
            promotion.purchasedCount > config.maxResult ||
            promotion.completeGroups > config.maxMultiplier ||
            promotion.giftQuantity > config.maxResult ||
            promotion.totalQuantity > config.maxResult) {
          fail('买赠题数量超出本学期范围');
        }
      }
      final violation = ConstraintChecker.check(
        MathProblem(
          operands: skeleton.operands.map(NumberValue.fromInt).toList(),
          operators: skeleton.operators,
          result: NumberValue.fromInt(skeleton.answer),
          mode: parsed == WordProblemTopic.mixed
              ? ProblemMode.chain
              : ProblemMode.findResult,
          grade: grade,
          semester: semester,
          difficulty: skeleton.difficulty,
        ),
        config,
      );
      if (violation != null) fail(violation);
      final trace = ExpressionEvaluator.evaluateWithSteps(
        skeleton.operands.map(NumberValue.fromInt).toList(),
        skeleton.operators,
      );
      final stepViolation = ConstraintChecker.checkIntegerSteps(
        trace,
        config,
        tableDivisionOnly: grade == 2,
      );
      if (stepViolation != null) fail(stepViolation);
      final quantityValues = {
        for (final quantity in quantities(plan)) quantity.id: quantity.value,
      };
      for (final step in steps(plan)) {
        final left = quantityValues[step.inputs[0]]!;
        final right = quantityValues[step.inputs[1]]!;
        final factorLimit = grade == 2 || semester == '上' ? 9 : 99;
        if (step.operator == Operator.multiply &&
            (left > config.maxMultiplier ||
                right > config.maxMultiplier ||
                right > factorLimit)) {
          fail('乘法因数超出本学期范围');
        }
        if (step.operator == Operator.divide &&
            (left > config.maxDividend ||
                right > factorLimit ||
                grade == 2 && step.value > 9)) {
          fail('除法数量超出本学期范围');
        }
      }
      if (trace != null &&
          trace.steps.any(
            (step) =>
                step.operator == Operator.divide &&
                (step.right.asInteger <= 1 || step.value.asInteger <= 1),
          )) {
        fail('除数和商必须大于 1');
      }
    }
    return WordProblemValidationResult(
      issues.isEmpty
          ? WordProblemValidationStatus.verified
          : WordProblemValidationStatus.rejected,
      issues,
    );
  }

  static WordProblemValidationResult validate(WordProblemPlan plan) {
    final issues = <WordProblemIssue>[];
    void fail(String code, String message, String field) =>
        issues.add(WordProblemIssue(code, message, field: field));
    final skeleton = plan.skeleton;
    final isPromotion = plan.relation == WordProblemRelation.buyNGetM;
    if (plan.version < 1 ||
        plan.version > 4 ||
        (skeleton.operators.length == 3 && plan.version < 3) ||
        (plan.version == 3 && skeleton.operators.length != 3) ||
        (plan.version == 4 && !isPromotion) ||
        (isPromotion && plan.version != 4) ||
        isInverse(plan.relation) && plan.version < 2) {
      fail('version', '题目计划版本无效', 'planVersion');
    }
    final scene = WordProblemCatalog.find(plan.sceneId);
    if (scene == null ||
        !WordProblemCatalog.forRelation(plan.relation).contains(scene)) {
      fail('scene', '情境素材与数量关系不适配', 'sceneId');
    }
    if (!WordProblemCatalog.variantIds.contains(plan.variantId)) {
      fail('variant', '题目句式无效', 'variantId');
    }
    final promotionTerms = plan.promotionTerms;
    final validPromotionTerms =
        promotionTerms != null &&
        promotionTerms.totalCost > 0 &&
        promotionTerms.unitPrice > 0 &&
        promotionTerms.buyCount > 0 &&
        promotionTerms.giftCount > 0 &&
        promotionTerms.totalCost % promotionTerms.unitPrice == 0 &&
        promotionTerms.purchasedCount > 0;
    final validPromotionSkeleton =
        isPromotion &&
        validPromotionTerms &&
        skeleton.operands.length == 2 &&
        skeleton.operators.length == 1 &&
        skeleton.operators.single == Operator.add &&
        skeleton.operands[0] == promotionTerms.purchasedCount &&
        skeleton.operands[1] == promotionTerms.giftQuantity &&
        skeleton.answer == promotionTerms.totalQuantity;
    if ((isPromotion
            ? !validPromotionSkeleton
            : !relationsFor(skeleton.operators).contains(plan.relation)) ||
        skeleton.operands.length != skeleton.operators.length + 1 ||
        (!isPromotion && plan.promotionTerms != null)) {
      fail('relation', '数量关系与算式结构不一致', 'relation');
    }
    if (skeleton.operands.any((n) => n < 0) || skeleton.answer < 0) {
      fail('negative', '题目数量不能为负数', 'operands');
    }
    if (scene != null &&
        skeleton.unitHint != answerUnit(plan.relation, scene)) {
      fail('unit', '答案单位与所求数量不一致', 'unit');
    }
    if (skeleton.difficulty < 1 || skeleton.difficulty > 5) {
      fail('difficulty', '题目难度无效', 'difficulty');
    }
    final trace = ExpressionEvaluator.evaluateWithSteps(
      skeleton.operands.map(NumberValue.fromInt).toList(),
      skeleton.operators,
    );
    if (trace == null ||
        !trace.value.isInteger ||
        trace.value.asInteger != skeleton.answer) {
      fail('answer', '答案与本地计算不一致', 'answer');
    } else if (trace.steps.any(
      (step) => !step.value.isInteger || step.value.numerator < 0,
    )) {
      fail('event', '分配须整除，增减过程中数量不能为负', 'steps');
    } else if (trace.steps.any(
      (step) =>
          step.operator == Operator.divide &&
          (step.right.asInteger <= 1 || step.value.asInteger <= 1),
    )) {
      fail('division', '除数和商必须大于 1', 'operators');
    }
    if (skeleton.operands.length == 2 &&
        skeleton.operators.length == 1 &&
        (plan.relation == WordProblemRelation.equalGroups &&
                skeleton.operands.last <= 0 ||
            plan.relation == WordProblemRelation.equalShare &&
                skeleton.operands.last <= 0 ||
            plan.relation == WordProblemRelation.groupCount &&
                skeleton.operands.last <= 0)) {
      fail('groups', '份数或每份数量必须大于零', 'operands');
    }
    if (plan.relation == WordProblemRelation.groupedChange &&
        skeleton.operands.length == 3 &&
        skeleton.operands[2] <= 0) {
      fail('groups', '份数必须大于零', 'operands');
    }
    if ((plan.relation == WordProblemRelation.groupedChangeThree ||
            plan.relation == WordProblemRelation.sharedChangeThree) &&
        skeleton.operands[2] <= 0) {
      fail('groups', '份数必须大于零', 'operands');
    }
    return WordProblemValidationResult(
      issues.isEmpty
          ? WordProblemValidationStatus.verified
          : WordProblemValidationStatus.rejected,
      issues,
    );
  }

  static List<WordProblemQuantity> quantities(WordProblemPlan plan) {
    final scene = WordProblemCatalog.find(plan.sceneId)!;
    if (plan.relation == WordProblemRelation.buyNGetM) {
      final promotion = plan.promotionTerms!;
      final itemUnit = scene.group;
      return List.unmodifiable([
        WordProblemQuantity(
          id: 'q0',
          role: 'totalCost',
          entity: 'money',
          unit: '元',
          value: promotion.totalCost,
        ),
        WordProblemQuantity(
          id: 'q1',
          role: 'unitPrice',
          entity: 'money',
          unit: '元',
          perUnit: scene.unit,
          value: promotion.unitPrice,
        ),
        WordProblemQuantity(
          id: 'q2',
          role: 'buyCount',
          entity: scene.id,
          unit: itemUnit,
          perUnit: '组',
          value: promotion.buyCount,
        ),
        WordProblemQuantity(
          id: 'q3',
          role: 'giftCount',
          entity: scene.id,
          unit: itemUnit,
          perUnit: '组',
          value: promotion.giftCount,
        ),
        WordProblemQuantity(
          id: 'paidCount',
          role: 'intermediate',
          entity: scene.id,
          unit: itemUnit,
          value: promotion.purchasedCount,
          known: false,
        ),
        WordProblemQuantity(
          id: 'completeGroups',
          role: 'intermediate',
          entity: 'groups',
          unit: '组',
          value: promotion.completeGroups,
          known: false,
        ),
        WordProblemQuantity(
          id: 'promotionRemainder',
          role: 'remainder',
          entity: scene.id,
          unit: itemUnit,
          value: promotion.remainder,
          known: false,
        ),
        WordProblemQuantity(
          id: 'giftQuantity',
          role: 'intermediate',
          entity: scene.id,
          unit: itemUnit,
          value: promotion.giftQuantity,
          known: false,
        ),
        WordProblemQuantity(
          id: 'target',
          role: 'target',
          entity: scene.id,
          unit: plan.skeleton.unitHint,
          value: promotion.totalQuantity,
          known: false,
        ),
      ]);
    }
    final values = plan.skeleton.operands;
    final relation = plan.relation;
    final roles = switch (relation) {
      WordProblemRelation.merge => ['firstBatch', 'secondBatch'],
      WordProblemRelation.increase => ['initial', 'added'],
      WordProblemRelation.decrease => ['initial', 'removed'],
      WordProblemRelation.more ||
      WordProblemRelation.less => ['reference', 'difference'],
      WordProblemRelation.difference => ['larger', 'smaller'],
      WordProblemRelation.restoreInitial => ['remaining', 'removed'],
      WordProblemRelation.findAdded => ['final', 'initial'],
      WordProblemRelation.inverseMore => ['larger', 'difference'],
      WordProblemRelation.inverseLess => ['smaller', 'difference'],
      WordProblemRelation.equalGroups => ['perGroup', 'groupCount'],
      WordProblemRelation.equalShare => ['total', 'groupCount'],
      WordProblemRelation.groupCount => ['total', 'perGroup'],
      WordProblemRelation.sequential => [
        'initial',
        'firstChange',
        'secondChange',
      ],
      WordProblemRelation.sequentialThree => [
        'initial',
        'firstChange',
        'secondChange',
        'thirdChange',
      ],
      WordProblemRelation.groupedChange => [
        'initial',
        'perGroup',
        'groupCount',
      ],
      WordProblemRelation.groupedChangeThree => [
        'initial',
        'perGroup',
        'groupCount',
        'finalChange',
      ],
      WordProblemRelation.sharedChange => [
        'initial',
        'sharedTotal',
        'groupCount',
      ],
      WordProblemRelation.sharedChangeThree => [
        'initial',
        'sharedTotal',
        'groupCount',
        'finalChange',
      ],
      WordProblemRelation.buyNGetM => throw StateError('买赠关系数量由促销条件绑定'),
    };
    final groupUnit = switch (relation) {
      WordProblemRelation.equalShare => '组',
      WordProblemRelation.sharedChange ||
      WordProblemRelation.sharedChangeThree => '份',
      _ => scene.group,
    };
    final quantities = <WordProblemQuantity>[];
    for (var i = 0; i < values.length; i++) {
      final isGroups = roles[i] == 'groupCount';
      quantities.add(
        WordProblemQuantity(
          id: 'q$i',
          role: roles[i],
          entity: isGroups ? 'groups' : scene.id,
          unit: isGroups ? groupUnit : scene.unit,
          perUnit: roles[i] == 'perGroup' ? groupUnit : null,
          value: values[i],
        ),
      );
    }
    for (final step in steps(plan)) {
      quantities.add(
        WordProblemQuantity(
          id: step.output,
          role: step.output == plan.targetQuantityId
              ? 'target'
              : 'intermediate',
          entity: relation == WordProblemRelation.groupCount
              ? 'groups'
              : scene.id,
          unit: step.output == plan.targetQuantityId
              ? plan.skeleton.unitHint
              : scene.unit,
          perUnit:
              (step.output == plan.targetQuantityId &&
                      relation == WordProblemRelation.equalShare ||
                  relation == WordProblemRelation.sharedChange &&
                      step.output == 'intermediate' ||
                  relation == WordProblemRelation.sharedChangeThree &&
                      step.operator == Operator.divide)
              ? groupUnit
              : null,
          value: step.value,
          known: false,
        ),
      );
    }
    return List.unmodifiable(quantities);
  }

  static List<WordProblemPlanStep> steps(WordProblemPlan plan) {
    if (plan.relation == WordProblemRelation.buyNGetM) {
      final promotion = plan.promotionTerms!;
      return List.unmodifiable([
        WordProblemPlanStep(
          inputs: const ['q0', 'q1'],
          output: 'paidCount',
          operator: Operator.divide,
          value: promotion.purchasedCount,
        ),
        WordProblemPlanStep(
          inputs: const ['paidCount', 'q2'],
          output: 'completeGroups',
          operator: Operator.divide,
          value: promotion.completeGroups,
          remainder: promotion.remainder,
        ),
        WordProblemPlanStep(
          inputs: const ['completeGroups', 'q3'],
          output: 'giftQuantity',
          operator: Operator.multiply,
          value: promotion.giftQuantity,
        ),
        WordProblemPlanStep(
          inputs: const ['paidCount', 'giftQuantity'],
          output: 'target',
          operator: Operator.add,
          value: promotion.totalQuantity,
        ),
      ]);
    }
    final skeleton = plan.skeleton;
    final operators = skeleton.operators;
    final values = skeleton.operands;
    final threeStep = operators.length == 3;
    final highPriority =
        plan.relation == WordProblemRelation.groupedChange ||
        plan.relation == WordProblemRelation.sharedChange ||
        plan.relation == WordProblemRelation.groupedChangeThree ||
        plan.relation == WordProblemRelation.sharedChangeThree;
    final steps = <WordProblemPlanStep>[];
    String outputFor(int index) {
      if (index == operators.length - 1) return 'target';
      if (!threeStep) return 'intermediate';
      return 'intermediate${index + 1}';
    }

    if (highPriority) {
      final grouped = _apply(values[1], values[2], operators[1]);
      final firstOutput = outputFor(0);
      steps.add(
        WordProblemPlanStep(
          inputs: const ['q1', 'q2'],
          output: firstOutput,
          operator: operators[1],
          value: grouped,
        ),
      );
      final changed = _apply(values[0], grouped, operators[0]);
      final secondOutput = threeStep ? outputFor(1) : 'target';
      steps.add(
        WordProblemPlanStep(
          inputs: ['q0', firstOutput],
          output: secondOutput,
          operator: operators[0],
          value: changed,
        ),
      );
      if (threeStep) {
        steps.add(
          WordProblemPlanStep(
            inputs: [secondOutput, 'q3'],
            output: 'target',
            operator: operators[2],
            value: _apply(changed, values[3], operators[2]),
          ),
        );
      }
      return List.unmodifiable(steps);
    }

    var currentId = 'q0';
    var currentValue = values.first;
    for (var i = 0; i < operators.length; i++) {
      final output = outputFor(i);
      final nextValue = _apply(currentValue, values[i + 1], operators[i]);
      steps.add(
        WordProblemPlanStep(
          inputs: [currentId, 'q${i + 1}'],
          output: output,
          operator: operators[i],
          value: nextValue,
        ),
      );
      currentId = output;
      currentValue = nextValue;
    }
    return List.unmodifiable(steps);
  }

  static int _apply(int left, int right, Operator operator) {
    final value = ExpressionEvaluator.evaluate(
      [NumberValue.fromInt(left), NumberValue.fromInt(right)],
      [operator],
    );
    if (value == null || !value.isInteger) {
      throw StateError('应用题步骤不是整数运算');
    }
    return value.asInteger;
  }
}
