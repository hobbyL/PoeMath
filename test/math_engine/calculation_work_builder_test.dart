import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/math_engine/calculation_work_builder.dart';
import 'package:poemath/math_engine/models/math_problem.dart';
import 'package:poemath/math_engine/models/number_value.dart';

void main() {
  NumberValue integer(int value) => NumberValue.fromInt(value);
  NumberValue fraction(int numerator, int denominator) =>
      NumberValue.fromFraction(numerator, denominator);

  group('CalculationWorkBuilder', () {
    test('18 ÷ 3 显示试商、乘回和相减的竖式', () {
      final work = CalculationWorkBuilder.build(
        left: integer(18),
        operator: Operator.divide,
        right: integer(3),
        result: const Fraction(6),
      );

      expect(work.lines.take(2).join('\n'), '   6\n3⟌18');
      expect(work.lines, contains('3⟌18'));
      expect(work.lines.any((line) => line.trim() == '-18'), isTrue);
      expect(work.lines.any((line) => line.trim() == '0'), isTrue);
      expect(work.lines.last, contains('商 6，余 0'));
    });

    test('84 ÷ 4 按位列出商21及每次相减', () {
      final work = CalculationWorkBuilder.build(
        left: integer(84),
        operator: Operator.divide,
        right: integer(4),
        result: const Fraction(21),
      );

      expect(work.lines.first.trim(), '21');
      expect(work.lines, contains('4⟌84'));
      expect(work.lines.any((line) => line.trim() == '-8'), isTrue);
      expect(work.lines.any((line) => line.trim() == '04'), isTrue);
      expect(work.lines.any((line) => line.trim() == '-4'), isTrue);
    });

    test('商中间有0时保留正确商位与后续试商', () {
      final work = CalculationWorkBuilder.build(
        left: integer(1005),
        operator: Operator.divide,
        right: integer(5),
        result: const Fraction(201),
      );

      expect(work.lines.first.trim(), '201');
      expect(work.lines, contains('5⟌1005'));
      expect(work.lines.any((line) => line.trim() == '-10'), isTrue);
      expect(work.lines.any((line) => line.trim() == '-5'), isTrue);
    });

    test('带余数除法保留商、乘回和余数', () {
      final work = CalculationWorkBuilder.build(
        left: integer(17),
        operator: Operator.divide,
        right: integer(5),
        result: const Fraction(3),
        resultForm: ResultForm.withRemainder,
        remainder: 2,
      );

      expect(work.lines, contains('5⟌17'));
      expect(work.lines.any((line) => line.trim() == '-15'), isTrue);
      expect(work.lines.last, contains('商 3，余 2'));
    });

    test('加法展示数位计算与进位', () {
      final work = CalculationWorkBuilder.build(
        left: integer(568),
        operator: Operator.add,
        right: integer(347),
        result: const Fraction(915),
      );

      expect(work.lines.take(4).join('\n'), ' 568\n+347\n----\n 915');
      expect(work.lines.any((line) => line.contains('进1')), isTrue);
    });

    test('连续经过零借位时列出借位过程', () {
      final work = CalculationWorkBuilder.build(
        left: integer(1000),
        operator: Operator.subtract,
        right: integer(1),
        result: const Fraction(999),
      );

      expect(work.lines.take(4).join('\n'), ' 1000\n-   1\n-----\n  999');
      expect(work.lines.any((line) => line.contains('经过2个0')), isTrue);
    });

    test('减法横线宽度跟随减数与结果', () {
      final work = CalculationWorkBuilder.build(
        left: integer(99),
        operator: Operator.subtract,
        right: integer(98),
        result: const Fraction(1),
      );

      expect(work.lines.take(3).join('\n'), ' 99\n-98\n---');
    });

    test('两位减法按个位和十位对齐', () {
      final work = CalculationWorkBuilder.build(
        left: integer(72),
        operator: Operator.subtract,
        right: integer(40),
        result: const Fraction(32),
      );

      expect(work.lines.take(4).join('\n'), ' 72\n-40\n---\n 32');
    });

    test('多位乘法显示各位部分积', () {
      final work = CalculationWorkBuilder.build(
        left: integer(24),
        operator: Operator.multiply,
        right: integer(13),
        result: const Fraction(312),
      );

      expect(work.lines.any((line) => line.trim() == '72'), isTrue);
      expect(work.lines.any((line) => line.trim() == '240'), isTrue);
      expect(work.lines, contains('312'));
    });

    test('小数加法对齐小数位并保留实际进位计算', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(1245, 100),
        operator: Operator.add,
        right: fraction(38, 10),
        result: const Fraction(1625, 100),
        resultForm: ResultForm.decimal,
      );

      expect(work.explanation, contains('小数点上下对齐'));
      expect(work.lines.take(4).join('\n'), ' 12.45\n+ 3.80\n------\n 16.25');
      expect(work.lines.any((line) => line.contains('十分位')), isTrue);
    });

    test('小数乘法显示整数化后的部分积和小数点位置', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(24, 10),
        operator: Operator.multiply,
        right: fraction(13, 10),
        result: const Fraction(312, 100),
        resultForm: ResultForm.decimal,
      );

      expect(
        work.lines.take(6).map((line) => line.trim()).join('\n'),
        '24\n× 13\n---\n72\n240\n---',
      );
      expect(work.lines, contains('312'));
      expect(work.lines.last, contains('3.12'));
    });

    test('小数除法先把除数整数化再展示竖式', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(15, 10),
        operator: Operator.divide,
        right: fraction(5, 10),
        result: const Fraction(3),
        resultForm: ResultForm.decimal,
      );

      expect(work.explanation, contains('同时扩大10倍'));
      expect(work.lines, contains('15 ÷ 5'));
      expect(work.lines, contains('5⟌15'));
    });

    test('整数除法得到有限小数时补0继续列竖式', () {
      final work = CalculationWorkBuilder.build(
        left: integer(1),
        operator: Operator.divide,
        right: integer(2),
        result: const Fraction(1, 2),
        resultForm: ResultForm.decimal,
      );

      expect(work.lines, contains('2⟌1.0'));
      expect(work.lines.any((line) => line.trim() == '-10'), isTrue);
      expect(work.lines.last.trim(), '0');
      expect(work.lines.join('\n'), contains('0.5'));
    });

    test('非整除小数除法列出小数位相减并保留精确商', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(15, 10),
        operator: Operator.divide,
        right: fraction(4, 10),
        result: const Fraction(15, 4),
        resultForm: ResultForm.decimal,
      );

      expect(work.lines, contains('4⟌15.00'));
      expect(work.lines, isNot(contains('─────')));
      expect(work.lines.any((line) => line.trim() == '-12'), isTrue);
      expect(work.lines.any((line) => line.trim() == '-28'), isTrue);
      expect(work.lines.any((line) => line.trim() == '-20'), isTrue);
      expect(work.lines, contains('15 ÷ 4'));
      expect(work.lines.first, contains('1.5 ÷ 0.4'));
    });

    test('分数加法展示通分与约分', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(1, 3),
        operator: Operator.add,
        right: fraction(1, 6),
        result: const Fraction(1, 2),
        resultForm: ResultForm.fraction,
      );

      expect(work.explanation, contains('先通分'));
      expect(work.lines, contains('2/6 + 1/6 = 3/6'));
      expect(work.lines, contains('约分：3/6 = 1/2'));
    });

    test('分数乘法展示分子分母及约分', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(2, 3),
        operator: Operator.multiply,
        right: fraction(3, 4),
        result: const Fraction(1, 2),
        resultForm: ResultForm.fraction,
      );

      expect(work.lines, contains('2/3 × 3/4 = 6/12'));
      expect(work.lines, contains('约分：6/12 = 1/2'));
    });

    test('分数除法展示倒数相乘', () {
      final work = CalculationWorkBuilder.build(
        left: fraction(2, 3),
        operator: Operator.divide,
        right: fraction(4, 5),
        result: const Fraction(5, 6),
        resultForm: ResultForm.fraction,
      );

      expect(work.explanation, contains('倒数'));
      expect(work.lines.first, '2/3 ÷ 4/5 = 2/3 × 5/4');
      expect(work.lines, contains('约分：10/12 = 5/6'));
    });

    test('循环小数除法不以截断近似值代替精确分数', () {
      final work = CalculationWorkBuilder.build(
        left: integer(1),
        operator: Operator.divide,
        right: integer(3),
        result: const Fraction(1, 3),
        resultForm: ResultForm.decimal,
      );

      expect(work.lines.join('\n'), contains('精确结果 1/3'));
      expect(work.lines.join('\n'), isNot(contains('0.33')));
    });

    test('除数为0时明确提示无法计算', () {
      final work = CalculationWorkBuilder.build(
        left: integer(1),
        operator: Operator.divide,
        right: integer(0),
        result: const Fraction(0),
        resultForm: ResultForm.fraction,
      );

      expect(work.explanation, contains('除数不能为0'));
      expect(work.lines.single, contains('无法计算'));
    });
  });
}
