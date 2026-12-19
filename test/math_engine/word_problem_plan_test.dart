import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';

WordProblemPlan plan(
  List<int> operands,
  List<Operator> operators,
  WordProblemRelation relation, {
  String scene = 'pencils',
  int? version,
}) {
  final answer = ExpressionEvaluator.evaluate(
    operands.map(NumberValue.fromInt).toList(),
    operators,
  )!.asInteger;
  return WordProblemPlanGenerator.withScene(
    ProblemSkeleton(
      operands: operands,
      operators: operators,
      answer: answer,
      unitHint: '支',
      difficulty: 2,
    ),
    relation,
    scene,
    version: version,
  );
}

WordProblemPlan promotionPlan({
  int totalCost = 24,
  int unitPrice = 3,
  int buyCount = 3,
  int giftCount = 1,
}) {
  final terms = WordProblemPromotionTerms(
    totalCost: totalCost,
    unitPrice: unitPrice,
    buyCount: buyCount,
    giftCount: giftCount,
  );
  return WordProblemPlan(
    skeleton: ProblemSkeleton(
      operands: [terms.purchasedCount, terms.giftQuantity],
      operators: const [Operator.add],
      answer: terms.totalQuantity,
      unitHint: '个',
      difficulty: 2,
    ),
    relation: WordProblemRelation.buyNGetM,
    sceneId: 'breadPrice',
    promotionTerms: terms,
    version: 4,
  );
}

void main() {
  test('逆向数量关系题面、所求及实际求解算式一致', () {
    final cases = [
      (
        WordProblemRelation.restoreInitial,
        [17, 18],
        Operator.add,
        '文具室用去18支铅笔后，还剩17支铅笔，原来有多少支铅笔？',
        35,
      ),
      (
        WordProblemRelation.findAdded,
        [35, 17],
        Operator.subtract,
        '文具室原有17支铅笔，又添了一些后有35支铅笔，添了多少支铅笔？',
        18,
      ),
      (
        WordProblemRelation.inverseMore,
        [35, 18],
        Operator.subtract,
        '小红有35支铅笔，比小明多18支，小明有多少支铅笔？',
        17,
      ),
      (
        WordProblemRelation.inverseLess,
        [17, 18],
        Operator.add,
        '小红有17支铅笔，比小明少18支，小明有多少支铅笔？',
        35,
      ),
    ];
    for (final c in cases) {
      final p = plan(c.$2, [c.$3], c.$1);
      final rendered = WordProblemRenderer.render(p);
      expect(rendered.text, c.$4);
      expect(p.skeleton.answer, c.$5);
      expect(
        rendered.explanation,
        contains('${c.$2[0]} ${c.$3.symbol} ${c.$2[1]} = ${c.$5}'),
      );
      final metadata = WordProblemMetadata(
        plan: p,
        source: WordProblemSource.localTemplate,
      );
      expect(metadata.toJson()['planVersion'], 2);
      expect(
        WordProblemMetadata.decode(metadata.encode())!.encode(),
        metadata.encode(),
      );
    }
  });

  test('固定历史v1快照的字段、题面与解释保持兼容', () {
    const raw =
        r'''{"schemaVersion":1,"planVersion":1,"templateVersion":1,"templateId":"equalShare:standard","relation":"equalShare","sceneId":"water","variantId":"standard","source":"localTemplate","operands":[36,4],"operators":["÷"],"answer":9,"unit":"瓶","difficulty":2,"targetQuantityId":"target","quantities":[{"id":"q0","role":"total","entity":"water","unit":"瓶","perUnit":null,"value":36,"known":true},{"id":"q1","role":"groupCount","entity":"groups","unit":"组","perUnit":null,"value":4,"known":true},{"id":"target","role":"target","entity":"water","unit":"瓶","perUnit":"组","value":9,"known":false}],"steps":[{"inputs":["q0","q1"],"output":"target","operator":"÷","value":9}]}''';
    final metadata = WordProblemMetadata.decode(raw)!;
    expect(metadata.toJson(), jsonDecode(raw));
    final rendered = WordProblemRenderer.render(metadata.plan);
    expect(rendered.text, '一共有36瓶水，平均分给4个小组，每组分到多少瓶水？');
    expect(rendered.explanation, '求每组数量，用总量除以组数。36 ÷ 4 = 9。\n答：9瓶。');
    final future = metadata.toJson()..['planVersion'] = 5;
    expect(WordProblemMetadata.decode(jsonEncode(future)), isNull);
  });

  test('显式 1、2、3 步覆盖所有可用知识点并保存新版本三步关系', () {
    for (final config in GradePresets.all) {
      final topics = WordProblemSkeletonGenerator.availableTopics(
        grade: config.grade,
        semester: config.semester,
        difficulty: DifficultyLevel.hard,
      );
      for (final topic in topics) {
        final counts = topic == WordProblemTopic.mixed ? [2, 3] : [1, 2, 3];
        for (final operationCount in counts) {
          final generated = WordProblemPlanGenerator.generate(
            grade: config.grade,
            semester: config.semester,
            topic: topic.name,
            count: 1,
            difficulty: DifficultyLevel.hard,
            random: Random(config.grade * 100 + operationCount),
            operationCounts: OperationCounts([operationCount]),
          ).single;
          expect(
            generated.skeleton.operators,
            hasLength(operationCount),
            reason: '${config.label}/${topic.name}/$operationCount',
          );
          final operators = generated.skeleton.operators;
          if (topic == WordProblemTopic.mixed) {
            expect(
              operators.any(
                (operator) =>
                    operator == Operator.add || operator == Operator.subtract,
              ),
              isTrue,
            );
            expect(
              operators.any(
                (operator) =>
                    operator == Operator.multiply ||
                    operator == Operator.divide,
              ),
              isTrue,
            );
          } else {
            final target = switch (topic) {
              WordProblemTopic.addition => Operator.add,
              WordProblemTopic.subtraction => Operator.subtract,
              WordProblemTopic.multiplication => Operator.multiply,
              WordProblemTopic.division => Operator.divide,
              WordProblemTopic.mixed => throw StateError('unreachable'),
            };
            expect(operators, contains(target));
          }
          expect(
            WordProblemPlanRules.validateContext(
              generated,
              grade: config.grade,
              semester: config.semester,
              topic: topic.name,
            ).canSave,
            isTrue,
            reason: '${config.label}/${topic.name}/$operationCount',
          );
          final rendered = WordProblemRenderer.render(generated);
          final dependencies = WordProblemPlanRules.steps(generated);
          expect(dependencies, hasLength(operationCount));
          final quantities = {
            for (final quantity in WordProblemPlanRules.quantities(generated))
              if (quantity.known) quantity.id: quantity.value,
          };
          for (final step in dependencies) {
            final left = quantities[step.inputs[0]]!;
            final right = quantities[step.inputs[1]]!;
            if (step.operator == Operator.divide) {
              expect(right, greaterThan(0));
              expect(left % right, 0);
            }
            final computed = switch (step.operator) {
              Operator.add => left + right,
              Operator.subtract => left - right,
              Operator.multiply => left * right,
              Operator.divide => left ~/ right,
            };
            expect(computed, step.value);
            expect(computed, greaterThanOrEqualTo(0));
            quantities[step.output] = computed;
          }
          expect(
            quantities[generated.targetQuantityId],
            generated.skeleton.answer,
          );
          expect(rendered.text.length, lessThanOrEqualTo(120));
          expect(rendered.explanation.length, lessThanOrEqualTo(300));
          if (operationCount == 3) {
            final metadata = WordProblemMetadata(
              plan: generated,
              source: WordProblemSource.localTemplate,
            );
            expect(metadata.toJson()['planVersion'], 3);
            expect(metadata.toJson()['templateVersion'], 2);
            expect(WordProblemMetadata.decode(metadata.encode()), isNotNull);
          }
        }
      }
    }
  });

  test('三步分配变化题面与解题步骤共用各自的运算方向', () {
    final cases = [
      (
        [Operator.add, Operator.divide, Operator.add],
        [44, 12, 2, 43],
        '送给甲组一份',
        '甲组又添了43千克大米',
        '50 + 43 = 93',
        '93',
      ),
      (
        [Operator.add, Operator.divide, Operator.subtract],
        [44, 12, 2, 43],
        '送给甲组一份',
        '甲组又取出43千克大米',
        '50 - 43 = 7',
        '7',
      ),
      (
        [Operator.subtract, Operator.divide, Operator.add],
        [100, 12, 2, 43],
        '甲组取出与乙组一份同样多的大米',
        '甲组又添了43千克大米',
        '94 + 43 = 137',
        '137',
      ),
      (
        [Operator.subtract, Operator.divide, Operator.subtract],
        [100, 12, 2, 43],
        '甲组取出与乙组一份同样多的大米',
        '甲组又取出43千克大米',
        '94 - 43 = 51',
        '51',
      ),
    ];

    for (final c in cases) {
      final generated = plan(
        c.$2,
        c.$1,
        WordProblemRelation.sharedChangeThree,
        scene: 'rice',
      );
      expect(WordProblemPlanRules.validate(generated).canSave, isTrue);
      final rendered = WordProblemRenderer.render(generated);
      expect(rendered.text, contains(c.$3));
      expect(rendered.text, contains(c.$4));
      expect(rendered.explanation, contains(c.$5));
      expect(rendered.explanation, endsWith('答：${c.$6}千克。'));

      final metadata = WordProblemMetadata(
        plan: generated,
        source: WordProblemSource.localTemplate,
      );
      expect(WordProblemMetadata.decode(metadata.encode()), isNotNull);
    }

    var skeletonCalls = 0;
    final generated = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'mixed',
      count: 1,
      difficulty: DifficultyLevel.hard,
      random: Random(1),
      operationCounts: OperationCounts([3]),
      skeletonFactory:
          ({
            required grade,
            required semester,
            required topic,
            required count,
            DifficultyLevel difficulty = DifficultyLevel.medium,
            int? operationCount,
            Operator? requiredMixedOperator,
          }) {
            skeletonCalls++;
            return [
              const ProblemSkeleton(
                operands: [44, 12, 2, 43],
                operators: [Operator.add, Operator.divide, Operator.subtract],
                answer: 7,
                unitHint: '千克',
                difficulty: 3,
              ),
            ];
          },
    ).single;
    expect(skeletonCalls, 1);
    expect(generated.skeleton.answer, 7);
    final renderedGenerated = WordProblemRenderer.render(generated);
    expect(renderedGenerated.text, contains('甲组又取出43'));
    expect(renderedGenerated.explanation, contains('50 - 43 = 7'));
  });

  test('二年级上困难混合应用题不得生成千位或超出100的中间值', () {
    const maxValue = 100;
    for (final operationCount in [2, 3]) {
      for (var seed = 0; seed < 100; seed++) {
        final generated = WordProblemPlanGenerator.generate(
          grade: 2,
          semester: '上',
          topic: 'mixed',
          count: 1,
          difficulty: DifficultyLevel.hard,
          random: Random(seed),
          operationCounts: OperationCounts([operationCount]),
        ).single;
        expect(
          generated.skeleton.operands,
          everyElement(lessThanOrEqualTo(maxValue)),
          reason: '二上/$operationCount步/seed=$seed 的操作数超出100',
        );
        expect(
          generated.skeleton.answer,
          lessThanOrEqualTo(maxValue),
          reason: '二上/$operationCount步/seed=$seed 的答案超出100',
        );
        final trace = ExpressionEvaluator.evaluateWithSteps(
          generated.skeleton.operands.map(NumberValue.fromInt).toList(),
          generated.skeleton.operators,
        );
        expect(trace, isNotNull);
        expect(
          trace!.steps.map((step) => step.value.asInteger),
          everyElement(inInclusiveRange(0, maxValue)),
          reason: '二上/$operationCount步/seed=$seed 的中间值超出范围',
        );
        expect(
          WordProblemPlanRules.validateContext(
            generated,
            grade: 2,
            semester: '上',
            topic: 'mixed',
          ).canSave,
          isTrue,
          reason: '二上/$operationCount步/seed=$seed 应通过课程校验',
        );
      }
    }
  });

  test('步数批次均匀分配，混合题剔除一步并拒绝仅一步配置', () {
    final addition = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'addition',
      count: 5,
      operationCounts: OperationCounts([1, 2, 3]),
      random: Random(14),
    );
    expect(addition.map((plan) => plan.skeleton.operators.length), [
      1,
      2,
      3,
      1,
      2,
    ]);

    final mixed = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'mixed',
      count: 5,
      operationCounts: OperationCounts([1, 2]),
      random: Random(15),
    );
    expect(
      mixed.map((plan) => plan.skeleton.operators.length),
      everyElement(2),
    );
    expect(
      () => WordProblemPlanGenerator.generate(
        grade: 3,
        semester: '上',
        topic: 'mixed',
        count: 1,
        operationCounts: OperationCounts([1]),
      ),
      throwsArgumentError,
    );
  });

  test('未配置步数时普通题自动生成1至3步，混合题生成2至4步', () {
    final addition = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'addition',
      count: 20,
      random: Random(20),
    );
    final additionCounts = <int, int>{};
    for (final plan in addition) {
      additionCounts.update(
        plan.skeleton.operators.length,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    expect(additionCounts.keys, {1, 2, 3});
    expect(additionCounts.values, [7, 7, 6]);

    final mixed = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'mixed',
      count: 20,
      random: Random(21),
    );
    final mixedCounts = mixed.map((plan) => plan.operationCount).toList();
    expect(mixedCounts.where((count) => count == 2), hasLength(7));
    expect(mixedCounts.where((count) => count == 3), hasLength(7));
    expect(mixedCounts.where((count) => count == 4), hasLength(6));
    expect(mixedCounts.toSet(), {2, 3, 4});
  });

  test('困难档自动提升步数并在支持的学期生成买赠题', () {
    final regular = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'addition',
      count: 10,
      difficulty: DifficultyLevel.hard,
      random: Random(31),
    );
    expect(regular.map((plan) => plan.operationCount).toSet(), {2, 3});
    expect(regular.any((plan) => plan.operationCount == 1), isFalse);

    final mixed = WordProblemPlanGenerator.generate(
      grade: 3,
      semester: '上',
      topic: 'mixed',
      count: 10,
      difficulty: DifficultyLevel.hard,
      random: Random(32),
    );
    expect(mixed.map((plan) => plan.operationCount).toSet(), {3, 4});
    expect(
      mixed.where((plan) => plan.relation == WordProblemRelation.buyNGetM),
      hasLength(5),
    );

    final gradeTwoUpper = WordProblemPlanGenerator.generate(
      grade: 2,
      semester: '上',
      topic: 'mixed',
      count: 5,
      difficulty: DifficultyLevel.hard,
      random: Random(33),
    );
    expect(gradeTwoUpper.map((plan) => plan.operationCount), everyElement(3));
    expect(
      gradeTwoUpper.any(
        (plan) => plan.relation == WordProblemRelation.buyNGetM,
      ),
      isFalse,
    );
  });

  test('买3赠1示例按实购、余数组数、赠品和总数逐步计算', () {
    final p = promotionPlan();
    expect(p.operationCount, 4);
    expect(WordProblemPlanRules.validate(p).canSave, isTrue);
    expect(
      WordProblemPlanRules.validateContext(
        p,
        grade: 2,
        semester: '下',
        topic: 'mixed',
      ).canSave,
      isTrue,
    );

    final dependencies = WordProblemPlanRules.steps(p);
    expect(dependencies, hasLength(4));
    expect(dependencies.map((step) => step.value), [8, 2, 2, 10]);
    expect(dependencies[1].remainder, 2);
    final rendered = WordProblemRenderer.render(p);
    expect(rendered.text, '面包店里每个面包3元，妈妈花了24元。店内活动，每买3个面包赠1个面包，妈妈最终一共有多少个面包？');
    expect(rendered.explanation, contains('24 ÷ 3 = 8'));
    expect(rendered.explanation, contains('8 ÷ 3 = 2（余2）'));
    expect(rendered.explanation, contains('2 × 1 = 2'));
    expect(rendered.explanation, contains('8 + 2 = 10'));
    expect(rendered.explanation, endsWith('答：10个。'));

    final metadata = WordProblemMetadata(
      plan: p,
      source: WordProblemSource.localTemplate,
    );
    expect(metadata.toJson()['planVersion'], 4);
    expect(metadata.toJson()['templateVersion'], 3);
    expect(
      (metadata.toJson()['steps']! as List<Object?>)[1],
      containsPair('remainder', 2),
    );
    expect(
      WordProblemMetadata.decode(metadata.encode())!.encode(),
      metadata.encode(),
    );
  });

  test('买赠计划支持整除与零个完整促销组边界', () {
    final exactGroups = promotionPlan(totalCost: 27);
    final exactSecondStep = WordProblemPlanRules.steps(exactGroups)[1];
    expect(exactSecondStep.value, 3);
    expect(exactSecondStep.remainder, 0);
    expect(WordProblemPlanRules.validate(exactGroups).canSave, isTrue);

    final noFullGroup = promotionPlan(totalCost: 6);
    final noFullGroupSteps = WordProblemPlanRules.steps(noFullGroup);
    expect(noFullGroupSteps.map((step) => step.value), [2, 0, 0, 2]);
    expect(noFullGroupSteps[1].remainder, 2);
    expect(WordProblemPlanRules.validate(noFullGroup).canSave, isTrue);
    expect(
      WordProblemPlanRules.validateContext(
        noFullGroup,
        grade: 2,
        semester: '下',
        topic: 'mixed',
      ).canSave,
      isTrue,
    );
  });

  test('买赠计划仅在已学余数除法的混合运算范围开放', () {
    final p = promotionPlan();
    for (final context in [
      (grade: 2, semester: '上', topic: 'mixed'),
      (grade: 4, semester: '下', topic: 'mixed'),
      (grade: 3, semester: '上', topic: 'addition'),
    ]) {
      expect(
        WordProblemPlanRules.validateContext(
          p,
          grade: context.grade,
          semester: context.semester,
          topic: context.topic,
        ).canSave,
        isFalse,
        reason: '${context.grade}${context.semester}/${context.topic}',
      );
    }

    for (final context in [
      (grade: 2, semester: '下'),
      (grade: 3, semester: '上'),
    ]) {
      final generated = WordProblemPlanGenerator.generate(
        grade: context.grade,
        semester: context.semester,
        topic: 'mixed',
        count: 1,
        difficulty: DifficultyLevel.hard,
        random: Random(context.grade),
        operationCounts: OperationCounts([4]),
      ).single;
      expect(generated.operationCount, 4);
      expect(generated.relation, WordProblemRelation.buyNGetM);
      expect(
        WordProblemPlanRules.validateContext(
          generated,
          grade: context.grade,
          semester: context.semester,
          topic: 'mixed',
        ).canSave,
        isTrue,
      );
    }
    expect(
      () => WordProblemPlanGenerator.generate(
        grade: 2,
        semester: '上',
        topic: 'mixed',
        count: 1,
        difficulty: DifficultyLevel.hard,
        operationCounts: OperationCounts([4]),
      ),
      throwsArgumentError,
    );
    expect(
      () => WordProblemPlanGenerator.generate(
        grade: 3,
        semester: '上',
        topic: 'addition',
        count: 1,
        operationCounts: OperationCounts([4]),
      ),
      throwsArgumentError,
    );
  });

  test('买赠条件、算式或余数快照被改写时拒绝保存', () {
    final p = promotionPlan();
    final wrongCondition = WordProblemPlan(
      skeleton: p.skeleton,
      relation: p.relation,
      sceneId: p.sceneId,
      promotionTerms: const WordProblemPromotionTerms(
        totalCost: 24,
        unitPrice: 3,
        buyCount: 4,
        giftCount: 2,
      ),
      version: 4,
    );
    expect(WordProblemPlanRules.validate(wrongCondition).canSave, isFalse);

    final metadata = WordProblemMetadata(
      plan: p,
      source: WordProblemSource.localTemplate,
    );
    final changedTerms = metadata.toJson();
    (changedTerms['promotion']! as Map<String, Object?>)['giftCount'] = 2;
    expect(
      () => WordProblemMetadata.decode(jsonEncode(changedTerms)),
      throwsFormatException,
    );
    final changedRemainder = metadata.toJson();
    final steps = changedRemainder['steps']! as List<Object?>;
    (steps[1]! as Map<String, Object?>)['remainder'] = 1;
    expect(
      () => WordProblemMetadata.decode(jsonEncode(changedRemainder)),
      throwsFormatException,
    );
  });

  test('全部学期三档均能生成，困难加减使用逆向关系，二年级困难开放两步', () {
    for (final config in GradePresets.all) {
      for (final level in DifficultyLevel.values) {
        for (final topic in WordProblemSkeletonGenerator.availableTopics(
          grade: config.grade,
          semester: config.semester,
          difficulty: level,
        )) {
          final plans = WordProblemPlanGenerator.generate(
            grade: config.grade,
            semester: config.semester,
            difficulty: level,
            topic: topic.name,
            count: 5,
            random: Random(42),
            operationCounts:
                topic == WordProblemTopic.addition ||
                    topic == WordProblemTopic.subtraction
                ? OperationCounts([1])
                : null,
          );
          expect(plans, hasLength(5));
          if (topic == WordProblemTopic.addition ||
              topic == WordProblemTopic.subtraction) {
            expect(
              plans
                  .where((p) => WordProblemPlanRules.isInverse(p.relation))
                  .length,
              level == DifficultyLevel.hard
                  ? 5
                  : level == DifficultyLevel.easy
                  ? 0
                  : 2,
            );
          }
          for (final p in plans) {
            final adjusted = WordProblemSkeletonGenerator.configuration(
              grade: config.grade,
              semester: config.semester,
              difficulty: level,
            );
            if (topic == WordProblemTopic.multiplication) {
              for (
                var index = 0;
                index < p.skeleton.operators.length;
                index++
              ) {
                if (p.skeleton.operators[index] != Operator.multiply) continue;
                expect(
                  p.skeleton.operands[index],
                  lessThanOrEqualTo(adjusted.maxMultiplier),
                );
                expect(
                  p.skeleton.operands[index + 1],
                  lessThanOrEqualTo(adjusted.maxMultiplier),
                );
              }
            }
            if (topic == WordProblemTopic.division) {
              for (
                var index = 0;
                index < p.skeleton.operators.length;
                index++
              ) {
                if (p.skeleton.operators[index] != Operator.divide) continue;
                final dividend = p.skeleton.operands[index];
                final divisor = p.skeleton.operands[index + 1];
                expect(dividend, lessThanOrEqualTo(adjusted.maxDividend));
                expect(divisor, greaterThan(1));
                expect(dividend ~/ divisor, greaterThan(1));
              }
            }

            expect(
              WordProblemPlanRules.validateContext(
                p,
                grade: config.grade,
                semester: config.semester,
                topic: topic.name,
              ).canSave,
              isTrue,
            );
            expect(
              WordProblemMetadata.decode(
                WordProblemMetadata(
                  plan: p,
                  source: WordProblemSource.localTemplate,
                ).encode(),
              ),
              isNotNull,
            );
          }
        }
      }
    }
    for (final semester in ['上', '下']) {
      expect(
        WordProblemSkeletonGenerator.availableTopics(
          grade: 2,
          semester: semester,
          difficulty: DifficultyLevel.hard,
        ),
        contains(WordProblemTopic.mixed),
      );
    }
    final valid = plan(
      [50, 7, 4],
      [Operator.subtract, Operator.multiply],
      WordProblemRelation.groupedChange,
      version: 2,
    );
    expect(valid.skeleton.answer, 22);
    expect(
      WordProblemPlanRules.validateContext(
        valid,
        grade: 2,
        semester: '上',
        topic: 'mixed',
      ).canSave,
      isTrue,
    );
    for (final invalid in [
      plan(
        [100, 10, 5],
        [Operator.subtract, Operator.multiply],
        WordProblemRelation.groupedChange,
        version: 2,
      ),
      plan(
        [60, 99, 9],
        [Operator.subtract, Operator.divide],
        WordProblemRelation.sharedChange,
        version: 2,
      ),
      plan(
        [9900, 200, 200],
        [Operator.add, Operator.subtract],
        WordProblemRelation.sequential,
        version: 2,
      ),
    ]) {
      expect(
        WordProblemPlanRules.validateContext(
          invalid,
          grade: 2,
          semester: '下',
          topic: 'mixed',
        ).canSave,
        isFalse,
      );
    }
  });

  test('二年级困难混合题经过计划去重后仍同时覆盖乘法和除法', () {
    for (final semester in ['上', '下']) {
      for (var seed = 0; seed < 12; seed++) {
        for (final count in [1, 2, 5, 10, 20]) {
          final plans = WordProblemPlanGenerator.generate(
            grade: 2,
            semester: semester,
            topic: 'mixed',
            count: count,
            difficulty: DifficultyLevel.hard,
            random: Random(seed),
            operationCounts: OperationCounts([2]),
          );
          expect(plans, hasLength(count));
          expect(
            plans.where((p) => p.relation == WordProblemRelation.groupedChange),
            hasLength(inInclusiveRange(count ~/ 2, (count + 1) ~/ 2)),
          );
          for (final p in plans) {
            expect(
              p.relation,
              anyOf(
                WordProblemRelation.groupedChange,
                WordProblemRelation.sharedChange,
              ),
            );
            expect(p.version, 2);
            expect(
              WordProblemPlanRules.validateContext(
                p,
                grade: 2,
                semester: semester,
                topic: 'mixed',
              ).canSave,
              isTrue,
            );
            final rendered = WordProblemRenderer.render(p);
            expect(
              rendered.explanation,
              contains(p.skeleton.operators.last.symbol),
            );
            final metadata = WordProblemMetadata(
              plan: p,
              source: WordProblemSource.localTemplate,
            );
            expect(
              WordProblemMetadata.decode(metadata.encode())!.encode(),
              metadata.encode(),
            );
          }
        }
      }
    }
  });

  test('混合题去重重选不会把乘法替换成除法而破坏配比', () {
    const multiplication = ProblemSkeleton(
      operands: [20, 4, 5],
      operators: [Operator.add, Operator.multiply],
      answer: 40,
      unitHint: '支',
      difficulty: 3,
    );
    const division = ProblemSkeleton(
      operands: [20, 36, 4],
      operators: [Operator.add, Operator.divide],
      answer: 29,
      unitHint: '支',
      difficulty: 3,
    );
    const replacements = [
      ProblemSkeleton(
        operands: [30, 42, 6],
        operators: [Operator.add, Operator.divide],
        answer: 37,
        unitHint: '支',
        difficulty: 3,
      ),
      ProblemSkeleton(
        operands: [30, 7, 4],
        operators: [Operator.add, Operator.multiply],
        answer: 58,
        unitHint: '支',
        difficulty: 3,
      ),
    ];
    var calls = 0;
    final plans = WordProblemPlanGenerator.generate(
      grade: 2,
      semester: '上',
      topic: 'mixed',
      count: 3,
      difficulty: DifficultyLevel.hard,
      random: Random(42),
      skeletonFactory:
          ({
            required grade,
            required semester,
            required topic,
            required count,
            DifficultyLevel difficulty = DifficultyLevel.medium,
            int? operationCount,
            Operator? requiredMixedOperator,
          }) {
            calls++;
            return calls == 1
                ? [multiplication, division, multiplication]
                : [replacements[calls - 2]];
          },
      operationCounts: OperationCounts([2]),
    );
    expect(calls, 3);
    expect(plans.map((p) => p.skeleton.operators.last), [
      Operator.multiply,
      Operator.divide,
      Operator.multiply,
    ]);
    expect(plans.last.skeleton.operands, [30, 7, 4]);
  });

  test('历史二年级纯加减两步混合题仍可读取和保存', () {
    final old = plan(
      [20, 5, 3],
      [Operator.add, Operator.subtract],
      WordProblemRelation.sequential,
      version: 2,
    );
    final metadata = WordProblemMetadata(
      plan: old,
      source: WordProblemSource.localTemplate,
    );
    expect(
      WordProblemMetadata.decode(metadata.encode())!.encode(),
      metadata.encode(),
    );
    expect(
      metadata.matchesContext(grade: 2, semester: '上', topic: 'mixed'),
      isTrue,
    );
    expect(old.skeleton.answer, 22);
    expect(
      WordProblemRenderer.render(old).text,
      '文具室原有20支铅笔，添了5支铅笔，又用去3支铅笔，最后有多少支铅笔？',
    );
  });

  test('课程上下文拒绝知识点错配、未学运算、超范围和未学进位', () {
    final division = plan(
      [36, 4],
      [Operator.divide],
      WordProblemRelation.equalShare,
    );
    expect(
      WordProblemPlanRules.validateContext(
        division,
        grade: 3,
        semester: '上',
        topic: 'division',
      ).canSave,
      isTrue,
    );
    expect(
      WordProblemPlanRules.validateContext(
        division,
        grade: 3,
        semester: '上',
        topic: 'addition',
      ).canSave,
      isFalse,
    );
    expect(
      WordProblemPlanRules.validateContext(
        division,
        grade: 1,
        semester: '上',
        topic: 'division',
      ).canSave,
      isFalse,
    );
    final carry = plan([8, 5], [Operator.add], WordProblemRelation.increase);
    expect(
      WordProblemPlanRules.validateContext(
        carry,
        grade: 1,
        semester: '上',
        topic: 'addition',
      ).canSave,
      isFalse,
    );
    final oversized = plan(
      [1000, 2],
      [Operator.multiply],
      WordProblemRelation.equalGroups,
    );
    expect(
      WordProblemPlanRules.validateContext(
        oversized,
        grade: 2,
        semester: '下',
        topic: 'multiplication',
      ).canSave,
      isFalse,
    );
  });

  test('平均分明确每组目标，已知一共不被错误拒绝', () {
    final p = plan(
      [36, 4],
      [Operator.divide],
      WordProblemRelation.equalShare,
      scene: 'water',
    );
    final rendered = WordProblemRenderer.render(p);
    expect(rendered.text, '一共有36瓶水，平均分给4个小组，每组分到多少瓶水？');
    expect(p.skeleton.answer, 9);
    expect(p.skeleton.unitHint, '瓶');
    final quantities = WordProblemPlanRules.quantities(p);
    expect(quantities.map((q) => q.role), ['total', 'groupCount', 'target']);
    expect(quantities.last.perUnit, '组');
    expect(rendered.explanation, contains('36 ÷ 4 = 9'));
  });

  test('购物乘法总金额、花瓣总片数、求份数各自绑定所求单位', () {
    final price = plan(
      [6, 7],
      [Operator.multiply],
      WordProblemRelation.equalGroups,
      scene: 'bookPrice',
    );
    expect(WordProblemRenderer.render(price).text, '每本图书6元，买7本图书，一共花了多少元？');
    expect(price.skeleton.unitHint, '元');
    final petals = plan(
      [6, 7],
      [Operator.multiply],
      WordProblemRelation.equalGroups,
      scene: 'petals',
    );
    expect(petals.skeleton.unitHint, '片');
    expect(
      WordProblemRenderer.render(petals).text,
      '每朵纸花有6片花瓣，7朵这样的纸花共有多少片花瓣？',
    );
    final groups = plan(
      [36, 4],
      [Operator.divide],
      WordProblemRelation.groupCount,
      scene: 'water',
    );
    expect(groups.skeleton.unitHint, '盒');
    expect(groups.skeleton.answer, 9);
    expect(WordProblemRenderer.render(groups).text, contains('能装多少盒'));
  });

  test('加減事件每步可执行，拒绝负库存和不对应的关系', () {
    final good = plan(
      [12, 4, 5],
      [Operator.add, Operator.subtract],
      WordProblemRelation.sequential,
    );
    expect(WordProblemRenderer.render(good).text, contains('添了4支铅笔，又用去5支铅笔'));
    expect(WordProblemPlanRules.steps(good).map((s) => s.value), [16, 11]);
    final bad = plan(
      [5, 6, 8],
      [Operator.subtract, Operator.add],
      WordProblemRelation.sequential,
    );
    expect(WordProblemPlanRules.validate(bad).canSave, isFalse);
    final wrong = plan([12, 4], [Operator.add], WordProblemRelation.decrease);
    expect(
      WordProblemPlanRules.validate(wrong).issues.map((i) => i.code),
      contains('relation'),
    );
  });

  test('混合题乘除优先和讲解完整计算正确', () {
    final p = plan(
      [12, 4, 5],
      [Operator.add, Operator.multiply],
      WordProblemRelation.groupedChange,
    );
    expect(p.skeleton.answer, 32);
    expect(WordProblemPlanRules.steps(p).map((s) => s.value), [20, 32]);
    expect(WordProblemRenderer.render(p).explanation, contains('12 + 20 = 32'));
    final bad = plan(
      [55, 15, 4],
      [Operator.subtract, Operator.multiply],
      WordProblemRelation.groupedChange,
    );
    expect(WordProblemPlanRules.validate(bad).canSave, isFalse);
    final shared = plan(
      [12, 36, 4],
      [Operator.add, Operator.divide],
      WordProblemRelation.sharedChange,
    );
    expect(WordProblemPlanRules.steps(shared).map((s) => s.value), [9, 21]);
    final quantities = WordProblemPlanRules.quantities(shared);
    expect(quantities[2].unit, '份');
    expect(quantities[3].perUnit, '份');
  });

  test('相同值不混淆量角色，答案0和1能生成', () {
    final zero = plan(
      [5, 5],
      [Operator.subtract],
      WordProblemRelation.decrease,
    );
    expect(WordProblemPlanRules.quantities(zero).map((q) => q.id), [
      'q0',
      'q1',
      'target',
    ]);
    expect(WordProblemPlanRules.validate(zero).canSave, isTrue);
    expect(WordProblemRenderer.render(zero).explanation, contains('答：0支'));
    final one = plan([9, 8], [Operator.subtract], WordProblemRelation.decrease);
    expect(WordProblemPlanRules.validate(one).canSave, isTrue);
  });

  test('快照重建并核对角色与步骤，拒绝篡改并保留未来版本', () {
    final p = plan([12, 4], [Operator.add], WordProblemRelation.increase);
    final metadata = WordProblemMetadata(
      plan: p,
      source: WordProblemSource.aiScene,
    );
    expect(
      WordProblemMetadata.decode(metadata.encode())!.encode(),
      metadata.encode(),
    );
    final tampered = metadata.toJson();
    (tampered['quantities'] as List).last['unit'] = '朵';
    expect(
      () => WordProblemMetadata.decode(jsonEncode(tampered)),
      throwsFormatException,
    );
    final future = metadata.toJson()..['schemaVersion'] = 2;
    expect(WordProblemMetadata.decode(jsonEncode(future)), isNull);
  });

  test('每个现有可用年级学期知识点有结构化模板覆盖', () {
    for (final config in GradePresets.all) {
      for (final topic in WordProblemSkeletonGenerator.availableTopics(
        grade: config.grade,
        semester: config.semester,
      )) {
        for (var seed = 0; seed < 100; seed++) {
          final p = WordProblemPlanGenerator.generate(
            grade: config.grade,
            semester: config.semester,
            topic: topic.name,
            count: 1,
            random: Random(seed),
          ).single;
          expect(
            WordProblemPlanRules.validate(p).canSave,
            isTrue,
            reason: '${config.label}/${topic.name}/$seed',
          );
          expect(
            WordProblemPlanRules.validateContext(
              p,
              grade: config.grade,
              semester: config.semester,
              topic: topic.name,
            ).canSave,
            isTrue,
          );
          final quantities = WordProblemPlanRules.quantities(p);
          final known = {
            for (final q in quantities.where((q) => q.known)) q.id: q.value,
          };
          for (final step in WordProblemPlanRules.steps(p)) {
            final left = known[step.inputs[0]]!;
            final right = known[step.inputs[1]]!;
            if (step.operator == Operator.divide) {
              expect(right, greaterThan(0));
              expect(left % right, step.remainder ?? 0);
            }
            final computed = switch (step.operator) {
              Operator.add => left + right,
              Operator.subtract => left - right,
              Operator.multiply => left * right,
              Operator.divide => left ~/ right,
            };
            expect(computed, step.value);
            expect(computed, greaterThanOrEqualTo(0));
            known[step.output] = computed;
          }
          expect(known[p.targetQuantityId], p.skeleton.answer);
          expect(
            quantities.where((q) => q.role == 'target').single.known,
            isFalse,
          );
          final rendered = WordProblemRenderer.render(p);
          expect(rendered.text.length, lessThanOrEqualTo(120));
          expect(rendered.explanation.length, lessThanOrEqualTo(300));
          expect(rendered.text.endsWith('？'), isTrue);
        }
      }
    }
  });

  test('不支持混合形状有界重选，不学习的知识点仍拒绝', () {
    var calls = 0;
    expect(
      () => WordProblemPlanGenerator.generate(
        grade: 3,
        semester: '上',
        topic: 'mixed',
        count: 1,
        operationCounts: OperationCounts([3]),
        skeletonFactory:
            ({
              required grade,
              required semester,
              required topic,
              required count,
              DifficultyLevel difficulty = DifficultyLevel.medium,
              int? operationCount,
              Operator? requiredMixedOperator,
            }) {
              calls++;
              return [
                const ProblemSkeleton(
                  operands: [1, 2, 3, 4],
                  operators: [Operator.add, Operator.add, Operator.add],
                  answer: 10,
                  unitHint: '个',
                  difficulty: 2,
                ),
              ];
            },
      ),
      throwsStateError,
    );
    expect(calls, WordProblemPlanGenerator.maxSkeletonCallsPerProblem);
    expect(
      () => WordProblemPlanGenerator.generate(
        grade: 1,
        semester: '上',
        topic: 'division',
        count: 1,
      ),
      throwsArgumentError,
    );
  });
}
