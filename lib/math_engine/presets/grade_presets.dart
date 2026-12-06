// lib/math_engine/presets/grade_presets.dart
//
// 1-6 年级 12 学期出题预设（以人教版为基础，兼顾实际学习进度）。

import '../models/grade_config.dart';
import '../models/math_problem.dart';

/// 年级预设配置表。
class GradePresets {
  const GradePresets._();

  static const _basicModes = {ProblemMode.findResult, ProblemMode.findMissing};
  static const _extendedModes = {
    ProblemMode.findResult,
    ProblemMode.findMissing,
    ProblemMode.compare,
    ProblemMode.vertical,
  };
  static const _fullModes = {
    ProblemMode.findResult,
    ProblemMode.findMissing,
    ProblemMode.compare,
    ProblemMode.vertical,
    ProblemMode.chain,
  };

  // 定向口算仅在已开放四则运算的册次启用；简单难度仍沿用仅求值。
  static const _oralModes = {
    ProblemMode.mixedArithmetic,
    ProblemMode.bracketArithmetic,
    ProblemMode.tableFill,
    ProblemMode.tableCompare,
    ProblemMode.maxMissing,
    ProblemMode.minMissing,
  };

  /// 一年级上：10 以内加减法，无进退位。
  static const grade1a = GradeConfig(
    grade: 1,
    semester: '上',
    label: '一年级上',
    allowedOperators: {Operator.add, Operator.subtract},
    allowedModes: _basicModes,
    minOperand: 0,
    maxOperand: 10,
    maxResult: 10,
    allowCarry: false,
    allowBorrow: false,
  );

  /// 一年级下：20 以内加减法，可进退位。
  static const grade1b = GradeConfig(
    grade: 1,
    semester: '下',
    label: '一年级下',
    allowedOperators: {Operator.add, Operator.subtract},
    allowedModes: _basicModes,
    minOperand: 0,
    maxOperand: 20,
    maxResult: 20,
    allowCarry: true,
    allowBorrow: true,
  );

  /// 二年级上：100 以内加减法、乘法口诀（1-9 × 1-9）、表内除法。
  static const grade2a = GradeConfig(
    grade: 2,
    semester: '上',
    label: '二年级上',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    allowedModes: {..._extendedModes, ..._oralModes},
    minOperand: 0,
    maxOperand: 100,
    maxResult: 100,
    allowCarry: true,
    allowBorrow: true,
    maxMultiplier: 9,
    maxDividend: 81,
  );

  /// 二年级下：万以内加减、表内除法、有余数除法。
  static const grade2b = GradeConfig(
    grade: 2,
    semester: '下',
    label: '二年级下',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    allowedModes: {..._extendedModes, ..._oralModes},
    minOperand: 0,
    maxOperand: 10000,
    maxResult: 10000,
    allowCarry: true,
    allowBorrow: true,
    allowRemainder: true,
    maxMultiplier: 9,
    maxDividend: 81,
  );

  /// 三年级上：多位数乘一位数、万以内加减。
  static const grade3a = GradeConfig(
    grade: 3,
    semester: '上',
    label: '三年级上',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    allowedModes: {..._fullModes, ..._oralModes},
    minOperand: 0,
    maxOperand: 10000,
    maxResult: 10000,
    allowCarry: true,
    allowBorrow: true,
    maxOperands: 2,
    maxMultiplier: 999,
    maxDividend: 999,
  );

  /// 三年级下：两位数乘两位数、三步混合运算。
  static const grade3b = GradeConfig(
    grade: 3,
    semester: '下',
    label: '三年级下',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    allowedModes: {..._fullModes, ProblemMode.withBrackets, ..._oralModes},
    minOperand: 0,
    maxOperand: 10000,
    maxResult: 100000,
    allowCarry: true,
    allowBorrow: true,
    allowBrackets: true,
    maxOperands: 3,
    maxMultiplier: 99,
    maxDividend: 9999,
  );

  /// 四年级上：大数运算、三步混合运算、运算律。
  static const grade4a = GradeConfig(
    grade: 4,
    semester: '上',
    label: '四年级上',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    allowedModes: {..._fullModes, ProblemMode.withBrackets, ..._oralModes},
    minOperand: 0,
    maxOperand: 1000000,
    maxResult: 1000000,
    allowCarry: true,
    allowBorrow: true,
    allowBrackets: true,
    maxOperands: 3,
    maxMultiplier: 999,
    maxDividend: 99999,
  );

  /// 四年级下：小数加减法。
  static const grade4b = GradeConfig(
    grade: 4,
    semester: '下',
    label: '四年级下',
    allowedOperators: {Operator.add, Operator.subtract},
    allowedModes: _extendedModes,
    minOperand: 0,
    maxOperand: 1000,
    maxResult: 1000,
    allowCarry: true,
    allowBorrow: true,
    allowDecimal: true,
    maxDecimalPlaces: 2,
  );

  /// 五年级上：小数乘除法。
  static const grade5a = GradeConfig(
    grade: 5,
    semester: '上',
    label: '五年级上',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    // Mixed 生成器在本学期注册（grade >= 3 且 operators >= 3），
    // chain 模式必须列入白名单，否则生成的 chain 题会被校验拒绝。
    allowedModes: {..._extendedModes, ProblemMode.chain, ..._oralModes},
    minOperand: 0,
    maxOperand: 1000,
    maxResult: 100000,
    allowCarry: true,
    allowBorrow: true,
    allowDecimal: true,
    maxDecimalPlaces: 3,
    maxMultiplier: 100,
    maxDividend: 10000,
  );

  /// 五年级下：分数加减法。
  static const grade5b = GradeConfig(
    grade: 5,
    semester: '下',
    label: '五年级下',
    allowedOperators: {Operator.add, Operator.subtract},
    allowedModes: _basicModes,
    minOperand: 0,
    maxOperand: 100,
    maxResult: 100,
    allowCarry: true,
    allowBorrow: true,
    allowFraction: true,
    maxDenominator: 12,
  );

  /// 六年级上：分数乘除法、百分数。
  static const grade6a = GradeConfig(
    grade: 6,
    semester: '上',
    label: '六年级上',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    // chain 补充原因见 grade5a；maxMultiplier/maxDividend 缺省时默认 9/81，
    // 会导致多位数乘法恒为 10 × n、除法大量退化为 x ÷ x = 1。
    allowedModes: {..._extendedModes, ProblemMode.chain, ..._oralModes},
    minOperand: 0,
    maxOperand: 100,
    maxResult: 10000,
    allowCarry: true,
    allowBorrow: true,
    allowFraction: true,
    maxDenominator: 20,
    allowDecimal: true,
    maxDecimalPlaces: 2,
    maxMultiplier: 99,
    maxDividend: 999,
  );

  /// 六年级下：比例、正负数。
  static const grade6b = GradeConfig(
    grade: 6,
    semester: '下',
    label: '六年级下',
    allowedOperators: {
      Operator.add,
      Operator.subtract,
      Operator.multiply,
      Operator.divide,
    },
    allowedModes: {..._extendedModes, ProblemMode.chain, ..._oralModes},
    minOperand: -100,
    maxOperand: 100,
    maxResult: 10000,
    allowCarry: true,
    allowBorrow: true,
    allowNegative: true,
    allowFraction: true,
    maxDenominator: 20,
    allowDecimal: true,
    maxDecimalPlaces: 2,
    maxMultiplier: 99,
    maxDividend: 9999,
  );

  /// 所有 12 学期预设（有序列表）。
  static const List<GradeConfig> all = [
    grade1a,
    grade1b,
    grade2a,
    grade2b,
    grade3a,
    grade3b,
    grade4a,
    grade4b,
    grade5a,
    grade5b,
    grade6a,
    grade6b,
  ];

  /// 按年级和学期查找配置。
  static GradeConfig get(int grade, String semester) {
    return all.firstWhere((c) => c.grade == grade && c.semester == semester);
  }
}
