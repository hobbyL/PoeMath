/// 展示实际运算过程所需的文字行。
///
/// [lines] 保留列式中的空格，适合用等宽字体呈现。数值计算仍由数学引擎
/// 负责，本类型只保存教学说明和展示内容。
class CalculationWork {
  CalculationWork({required this.explanation, required List<String> lines})
    : lines = List.unmodifiable(lines);

  final String explanation;
  final List<String> lines;

  String get readableText => [explanation, ...lines].join('\n');
}
