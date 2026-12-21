import 'models/calculation_work.dart';
import 'models/math_problem.dart';
import 'models/number_value.dart';

/// 将一次已经求值的运算整理成面向学生的列式过程。
///
/// 结果由调用方提供，通常来自 [ExpressionEvaluator] 或可信题意计划。
/// 本构造器不会参与判分或改变运算顺序。
class CalculationWorkBuilder {
  const CalculationWorkBuilder._();

  static CalculationWork build({
    required NumberValue left,
    required Operator operator,
    required NumberValue right,
    required Fraction result,
    ResultForm? resultForm,
    int? remainder,
    bool includePlaceSteps = true,
  }) {
    if (operator == Operator.divide && right.asFraction.numerator == 0) {
      return CalculationWork(
        explanation: '除数不能为0，这道题无法进行除法计算。',
        lines: ['${left.asFraction} ÷ 0 无法计算'],
      );
    }

    final fractionMode = _isFractionWork(left, right, resultForm);
    if (fractionMode) {
      return _buildFraction(left, operator, right, result);
    }

    if (operator == Operator.divide &&
        left.isInteger &&
        right.isInteger &&
        (result.isInteger || remainder != null)) {
      return _buildIntegerDivision(
        left.asInteger,
        right.asInteger,
        result,
        remainder: remainder,
      );
    }

    final decimalPlaces =
        _decimalPlaces(left.asFraction) != null &&
            _decimalPlaces(right.asFraction) != null &&
            (resultForm == ResultForm.decimal ||
                _hasDecimalSurface(left) ||
                _hasDecimalSurface(right))
        ? _max(
            _decimalPlaces(left.asFraction)!,
            _decimalPlaces(right.asFraction)!,
          )
        : 0;

    return switch (operator) {
      Operator.add || Operator.subtract => _buildColumnAddSubtract(
        left.asFraction,
        operator,
        right.asFraction,
        result,
        decimalPlaces: decimalPlaces,
        includePlaceSteps: includePlaceSteps,
      ),
      Operator.multiply => _buildMultiplication(
        left.asFraction,
        right.asFraction,
        result,
      ),
      Operator.divide => _buildDecimalDivision(
        left.asFraction,
        right.asFraction,
        result,
        decimalPlaces: decimalPlaces,
      ),
    };
  }

  static bool _isFractionWork(
    NumberValue left,
    NumberValue right,
    ResultForm? resultForm,
  ) {
    if (resultForm == ResultForm.fraction) return true;
    if (resultForm == ResultForm.decimal) return false;
    if (left.isInteger && right.isInteger) return false;
    return left.toString().contains('/') || right.toString().contains('/');
  }

  static CalculationWork _buildFraction(
    NumberValue left,
    Operator operator,
    NumberValue right,
    Fraction result,
  ) {
    final a = left.asFraction.simplified;
    final b = right.asFraction.simplified;
    final lines = <String>[];
    late String explanation;
    if (operator == Operator.add || operator == Operator.subtract) {
      final denominator = Fraction.lcm(a.denominator, b.denominator);
      final aScale = denominator ~/ a.denominator;
      final bScale = denominator ~/ b.denominator;
      final aNumerator = a.numerator * aScale;
      final bNumerator = b.numerator * bScale;
      final rawNumerator = operator == Operator.add
          ? aNumerator + bNumerator
          : aNumerator - bNumerator;
      lines.add('${a.toImproperString()} = $aNumerator/$denominator');
      lines.add('${b.toImproperString()} = $bNumerator/$denominator');
      lines.add(
        '$aNumerator/$denominator ${operator.symbol} '
        '$bNumerator/$denominator = $rawNumerator/$denominator',
      );
      final simplified = Fraction(rawNumerator, denominator).simplified;
      if (simplified.numerator != rawNumerator ||
          simplified.denominator != denominator) {
        lines.add(
          '约分：${_rawFraction(rawNumerator, denominator)} = ${_format(result)}',
        );
      }
      explanation = '先通分，再计算分子；最后把结果约成最简分数。';
    } else if (operator == Operator.multiply) {
      final raw = Fraction(
        a.numerator * b.numerator,
        a.denominator * b.denominator,
      );
      lines.add('分子：${a.numerator} × ${b.numerator} = ${raw.numerator}');
      lines.add('分母：${a.denominator} × ${b.denominator} = ${raw.denominator}');
      lines.add(
        '${a.toImproperString()} × ${b.toImproperString()} = '
        '${_rawFraction(raw.numerator, raw.denominator)}',
      );
      if (raw.simplified.numerator != raw.numerator ||
          raw.simplified.denominator != raw.denominator) {
        lines.add(
          '约分：${_rawFraction(raw.numerator, raw.denominator)} = ${_format(result)}',
        );
      }
      explanation = '分数乘法，分子乘分子、分母乘分母，再约分。';
    } else {
      final reciprocal = Fraction(b.denominator, b.numerator).simplified;
      final rawNumerator = a.numerator * reciprocal.numerator;
      final rawDenominator = a.denominator * reciprocal.denominator;
      final raw = Fraction(rawNumerator, rawDenominator);
      lines.add(
        '${a.toImproperString()} ÷ ${b.toImproperString()} = '
        '${a.toImproperString()} × ${reciprocal.toImproperString()}',
      );
      lines.add('分子：${a.numerator} × ${reciprocal.numerator} = $rawNumerator');
      lines.add(
        '分母：${a.denominator} × ${reciprocal.denominator} = $rawDenominator',
      );
      if (raw.simplified.numerator != rawNumerator ||
          raw.simplified.denominator != rawDenominator) {
        lines.add(
          '约分：${_rawFraction(rawNumerator, rawDenominator)} = ${_format(result)}',
        );
      } else {
        lines.add('结果：${_format(result)}');
      }
      explanation = '除以一个分数，等于乘这个分数的倒数。';
    }
    return CalculationWork(explanation: explanation, lines: lines);
  }

  static CalculationWork _buildColumnAddSubtract(
    Fraction left,
    Operator operator,
    Fraction right,
    Fraction result, {
    required int decimalPlaces,
    required bool includePlaceSteps,
  }) {
    final a = _scaleToInteger(left, decimalPlaces);
    final b = _scaleToInteger(right, decimalPlaces);
    if (a == null ||
        b == null ||
        a < 0 ||
        b < 0 ||
        operator == Operator.subtract && a < b) {
      return CalculationWork(
        explanation: '按运算符计算，并核对精确结果。',
        lines: [
          '${_format(left)} ${operator.symbol} ${_format(right)} = ${_format(result)}',
        ],
      );
    }

    final aDigits = _digits(a);
    final bDigits = _digits(b);
    final digitCount = _max(aDigits.length, bDigits.length);
    while (aDigits.length < digitCount) {
      aDigits.insert(0, 0);
    }
    while (bDigits.length < digitCount) {
      bDigits.insert(0, 0);
    }
    final placeSteps = <String>[];

    if (operator == Operator.add) {
      var carry = 0;
      for (var i = aDigits.length - 1; i >= 0; i--) {
        final sum = aDigits[i] + bDigits[i] + carry;
        final place = _placeName(aDigits.length - 1 - i, decimalPlaces);
        placeSteps.add(
          '$place：${aDigits[i]} + ${bDigits[i]}'
          '${carry == 0 ? '' : ' + 进位$carry'} = $sum，写${sum % 10}'
          '${sum >= 10 ? '，向前一位进1' : ''}',
        );
        carry = sum ~/ 10;
      }
    } else {
      final workingA = List<int>.of(aDigits);
      for (var i = workingA.length - 1; i >= 0; i--) {
        if (workingA[i] < bDigits[i]) {
          var donor = i - 1;
          while (donor >= 0 && workingA[donor] == 0) {
            donor--;
          }
          if (donor < 0) break;
          workingA[donor]--;
          for (var passed = donor + 1; passed < i; passed++) {
            workingA[passed] = 9;
          }
          workingA[i] += 10;
          final passedZeroes = i - donor - 1;
          placeSteps.add(
            '${_placeName(aDigits.length - 1 - i, decimalPlaces)}不够减，'
            '向前一位借1${passedZeroes > 0 ? '，经过$passedZeroes个0' : ''}；'
            '${workingA[i]} - ${bDigits[i]} = ${workingA[i] - bDigits[i]}。',
          );
        } else {
          placeSteps.add(
            '${_placeName(aDigits.length - 1 - i, decimalPlaces)}：'
            '${workingA[i]} - ${bDigits[i]} = ${workingA[i] - bDigits[i]}。',
          );
        }
      }
    }

    final width = _max(
      _fixedScale(a, decimalPlaces).length,
      _max(
        _fixedScale(b, decimalPlaces).length,
        _fixedScale(
          operator == Operator.add ? a + b : a - b,
          decimalPlaces,
        ).length,
      ),
    );
    final leftText = _fixedScale(a, decimalPlaces).padLeft(width);
    final rightText = _fixedScale(b, decimalPlaces).padLeft(width);
    final rawResult = operator == Operator.add ? a + b : a - b;
    final resultText = _fixedScale(rawResult, decimalPlaces).padLeft(width);
    final lines = <String>[
      leftText.padLeft(width + 1),
      '${operator.symbol}$rightText',
      '-' * (width + 1),
      resultText.padLeft(width + 1),
      if (includePlaceSteps) ...placeSteps,
    ];
    final explanation = decimalPlaces > 0
        ? '小数点上下对齐，从最右边一位开始计算；满十进一，不够减时向前一位借1。'
        : '从个位开始按数位计算；满十进一，不够减时向前一位借1。';
    return CalculationWork(explanation: explanation, lines: lines);
  }

  static CalculationWork _buildMultiplication(
    Fraction left,
    Fraction right,
    Fraction result,
  ) {
    final leftScale = _decimalPlaces(left) ?? 0;
    final rightScale = _decimalPlaces(right) ?? 0;
    final leftInteger = _scaleToInteger(left, leftScale);
    final rightInteger = _scaleToInteger(right, rightScale);
    if (leftInteger == null ||
        rightInteger == null ||
        leftInteger < 0 ||
        rightInteger < 0) {
      return CalculationWork(
        explanation: '按位计算乘法，再核对精确结果。',
        lines: ['${_format(left)} × ${_format(right)} = ${_format(result)}'],
      );
    }
    final multiplierDigits = _digits(rightInteger.abs());
    final partials = <int>[];
    for (var i = 0; i < multiplierDigits.length; i++) {
      final digit = multiplierDigits[multiplierDigits.length - 1 - i];
      final partial = leftInteger * digit * _pow10(i);
      if (digit != 0 || partials.isEmpty) partials.add(partial);
    }
    final integerProduct = leftInteger * rightInteger;
    final partialWidth = _max(
      _digits(integerProduct.abs()).length,
      _max(
        leftInteger.abs().toString().length,
        rightInteger.abs().toString().length,
      ),
    );
    final columnWidth = partialWidth + 1;
    final lines = <String>[
      leftInteger.abs().toString().padLeft(columnWidth),
      '×${rightInteger.abs().toString().padLeft(partialWidth)}',
      '-' * columnWidth,
      for (var i = 0; i < partials.length; i++)
        partials[i].abs().toString().padLeft(columnWidth),
      if (partials.length > 1) ...[
        '-' * columnWidth,
        integerProduct.abs().toString().padLeft(columnWidth),
      ],
    ];
    if (leftScale + rightScale > 0) {
      lines.add(
        '两个因数一共有${leftScale + rightScale}位小数，'
        '积从右边起点出小数点：'
        '${_format(result, decimalPlaces: leftScale + rightScale)}。',
      );
    } else {
      lines.add('各位部分积相加，得到 ${_format(result)}。');
    }
    return CalculationWork(
      explanation: leftScale + rightScale > 0
          ? '先按整数列乘法，最后按两个因数的小数位数确定积的小数点。'
          : '用乘数的每一位分别乘被乘数，错开位数后相加。',
      lines: lines,
    );
  }

  static CalculationWork _buildIntegerDivision(
    int dividend,
    int divisor,
    Fraction quotientValue, {
    int? remainder,
  }) {
    if (divisor == 0 || dividend < 0 || divisor < 0) {
      return CalculationWork(
        explanation: '用除法关系验算结果。',
        lines: ['$dividend ÷ $divisor = ${_format(quotientValue)}'],
      );
    }
    final quotient = quotientValue.asInteger;
    final actualRemainder = remainder ?? dividend - divisor * quotient;
    final digits = dividend.toString();
    final divisorText = divisor.toString();
    final prefix = divisorText.length + 1;
    final quotientIndent = _max(
      0,
      prefix + digits.length - quotient.toString().length,
    );
    final lines = <String>[
      ' ' * quotientIndent + quotient.toString(),
      '$divisorText⟌$digits',
    ];
    var currentRemainder = 0;
    for (var i = 0; i < digits.length; i++) {
      final partial = currentRemainder * 10 + int.parse(digits[i]);
      if (partial < divisor && i < digits.length - 1) {
        currentRemainder = partial;
        continue;
      }
      final quotientDigit = partial ~/ divisor;
      final product = quotientDigit * divisor;
      final productText = product.toString();
      final partialIndent = prefix + i + 1 - partial.toString().length;
      final productIndent = partialIndent - 1;
      lines.add('${' ' * productIndent}-$productText');
      lines.add('${' ' * partialIndent}${'─' * productText.length}');
      currentRemainder = partial - product;
      if (i < digits.length - 1) {
        final nextPartial = '$currentRemainder${digits[i + 1]}';
        final partialIndent = prefix + i + 1 - nextPartial.length;
        lines.add('${' ' * partialIndent}$nextPartial');
      }
    }
    final finalIndent =
        prefix + digits.length - currentRemainder.toString().length;
    lines.add('${' ' * finalIndent}$currentRemainder');
    lines.add('商 $quotient，余 $actualRemainder。');
    return CalculationWork(
      explanation: '从被除数的高位开始试商，每次用商乘除数，再相减并落下下一位。',
      lines: lines,
    );
  }

  static CalculationWork _buildDecimalDivision(
    Fraction left,
    Fraction right,
    Fraction result, {
    required int decimalPlaces,
  }) {
    final scale = _pow10(decimalPlaces);
    final leftText = _format(left, decimalPlaces: _decimalPlaces(left) ?? 0);
    final rightText = _format(right, decimalPlaces: _decimalPlaces(right) ?? 0);
    final dividend = _scaleToInteger(left, decimalPlaces);
    final divisor = _scaleToInteger(right, decimalPlaces);
    if (dividend == null || divisor == null || divisor == 0) {
      return CalculationWork(
        explanation: '按除法关系计算，结果保持精确。',
        lines: ['$leftText ÷ $rightText = ${_format(result)}'],
      );
    }
    if (dividend % divisor == 0) {
      final division = _buildIntegerDivision(
        dividend,
        divisor,
        Fraction(dividend ~/ divisor),
      );
      return CalculationWork(
        explanation: scale > 1
            ? '把除数和被除数同时扩大$scale倍，化成整数除法再逐位计算。'
            : '从高位试商，依次乘回并相减，得到整数商。',
        lines: [
          if (scale > 1) ...['$leftText ÷ $rightText', '$dividend ÷ $divisor'],
          ...division.lines,
          '所以结果是 ${_format(result)}。',
        ],
      );
    }
    final resultScale = _decimalPlaces(result);
    if (resultScale == null) {
      final integerPart = dividend ~/ divisor;
      final remainder = dividend % divisor;
      final lines = <String>[
        if (scale > 1) ...['$leftText ÷ $rightText', '$dividend ÷ $divisor'],
        if (scale == 1) '$dividend ÷ $divisor',
        '整数部分：$dividend ÷ $divisor = $integerPart，余 $remainder。',
      ];
      if (remainder != 0) {
        final partial = remainder * 10;
        final nextDigit = partial ~/ divisor;
        final nextRemainder = partial - nextDigit * divisor;
        lines.add(
          '余数$remainder添0得$partial：$divisor × $nextDigit = '
          '${divisor * nextDigit}，$partial - ${divisor * nextDigit} = '
          '$nextRemainder。',
        );
        lines.add('后续小数位循环，保留精确结果 ${_format(result)}。');
      }
      return CalculationWork(
        explanation: scale > 1
            ? '先把小数除法化成整数除法，再按余数继续求商。'
            : '先求整数商，再从余数添0继续求小数位；循环小数保留精确分数。',
        lines: lines,
      );
    }
    final scaledResult = _scaleToInteger(result, resultScale);
    if (scaledResult == null || scaledResult < 0) {
      return CalculationWork(
        explanation: '按除法关系计算，结果保持精确。',
        lines: ['$leftText ÷ $rightText = ${_format(result)}'],
      );
    }
    final resultText = _format(result, decimalPlaces: resultScale);
    final quotientDigits = resultText.split('.').first;
    final inputDigits = dividend.toString();
    final dividendColumn = resultScale == 0
        ? inputDigits
        : '$inputDigits.${'0' * resultScale}';
    final prefix = divisor.toString().length + 1;
    final quotientIndent = _max(
      0,
      prefix + inputDigits.length - quotientDigits.length,
    );
    final lines = <String>[
      if (scale > 1) ...['$leftText ÷ $rightText', '$dividend ÷ $divisor'],
      ' ' * quotientIndent + resultText,
      '$divisor⟌$dividendColumn',
    ];
    var currentRemainder = 0;
    for (var i = 0; i < inputDigits.length; i++) {
      final partial = currentRemainder * 10 + int.parse(inputDigits[i]);
      if (partial < divisor) {
        currentRemainder = partial;
        continue;
      }
      final product = (partial ~/ divisor) * divisor;
      final partialIndent = prefix + i + 1 - partial.toString().length;
      lines.add('${' ' * (partialIndent - 1)}-$product');
      lines.add('${' ' * partialIndent}${'─' * product.toString().length}');
      currentRemainder = partial - product;
      if (i < inputDigits.length - 1) {
        final nextPartial = '$currentRemainder${inputDigits[i + 1]}';
        final nextIndent = prefix + i + 2 - nextPartial.length;
        lines.add('${' ' * nextIndent}$nextPartial');
      }
    }
    for (var i = 0; i < resultScale; i++) {
      final partial = currentRemainder * 10;
      final product = (partial ~/ divisor) * divisor;
      final partialIndent =
          prefix + inputDigits.length + 2 + i - partial.toString().length;
      lines.add('${' ' * partialIndent}$partial');
      lines.add('${' ' * (partialIndent - 1)}-$product');
      lines.add('${' ' * partialIndent}${'─' * product.toString().length}');
      currentRemainder = partial - product;
    }
    final finalIndent =
        prefix +
        inputDigits.length +
        resultScale +
        1 -
        currentRemainder.toString().length;
    lines.add('${' ' * finalIndent}$currentRemainder');
    return CalculationWork(
      explanation: scale > 1
          ? '把除数和被除数同时扩大$scale倍，再从高位试商；余数添0后继续求小数位。'
          : '从高位试商，逐次乘回并相减；余数添0后继续求小数位。',
      lines: lines,
    );
  }

  static int? _decimalPlaces(Fraction value) {
    var denominator = value.simplified.denominator.abs();
    var twos = 0;
    var fives = 0;
    while (denominator % 2 == 0) {
      denominator ~/= 2;
      twos++;
    }
    while (denominator % 5 == 0) {
      denominator ~/= 5;
      fives++;
    }
    if (denominator != 1) return null;
    return _max(twos, fives);
  }

  static int? _scaleToInteger(Fraction value, int scale) {
    final denominator = value.simplified.denominator;
    final multiplier = _pow10(scale);
    if (multiplier % denominator != 0) return null;
    return value.simplified.numerator * (multiplier ~/ denominator);
  }

  static String _fixedScale(int value, int decimalPlaces) {
    if (decimalPlaces == 0) return value.toString();
    final sign = value < 0 ? '-' : '';
    final digits = value.abs().toString().padLeft(decimalPlaces + 1, '0');
    final split = digits.length - decimalPlaces;
    return '$sign${digits.substring(0, split)}.${digits.substring(split)}';
  }

  static List<int> _digits(int value) =>
      value.toString().split('').map(int.parse).toList(growable: true);

  static String _placeName(int position, int decimalPlaces) {
    if (position < decimalPlaces) {
      final decimalPlace = decimalPlaces - position;
      return switch (decimalPlace) {
        1 => '十分位',
        2 => '百分位',
        3 => '千分位',
        4 => '万分位',
        _ => '小数点后第$decimalPlace位',
      };
    }
    return switch (position - decimalPlaces) {
      0 => '个位',
      1 => '十位',
      2 => '百位',
      3 => '千位',
      final other => '高位${other + 1}',
    };
  }

  static bool _hasDecimalSurface(NumberValue value) =>
      value.toString().contains('.');

  static String _format(Fraction value, {int decimalPlaces = 0}) {
    if (decimalPlaces > 0 && _decimalPlaces(value) != null) {
      final scaled = _scaleToInteger(value, decimalPlaces);
      if (scaled != null) {
        return _trimDecimal(_fixedScale(scaled, decimalPlaces));
      }
    }
    return value.isInteger ? '${value.asInteger}' : value.toImproperString();
  }

  static String _rawFraction(int numerator, int denominator) =>
      denominator == 1 ? '$numerator' : '$numerator/$denominator';

  static String _trimDecimal(String value) {
    if (!value.contains('.')) return value;
    var result = value;
    while (result.endsWith('0')) {
      result = result.substring(0, result.length - 1);
    }
    if (result.endsWith('.')) result = result.substring(0, result.length - 1);
    return result;
  }

  static int _pow10(int power) {
    var value = 1;
    for (var i = 0; i < power; i++) {
      value *= 10;
    }
    return value;
  }

  static int _max(int a, int b) => a > b ? a : b;
}
