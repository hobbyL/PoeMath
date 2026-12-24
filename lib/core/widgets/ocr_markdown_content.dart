import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

String normalizeOcrMathDelimiters(String source) {
  final escapedBlock = RegExp(r'\\\$\\\$([\s\S]*?)\\\$\\\$');
  final plainBlock = RegExp(r'\$\$([\s\S]*?)\$\$');
  final inline = RegExp(r'(?<![\\$])\\?\$(?!\$)([^\n]*?)(?<![\\$])\\?\$(?!\$)');
  var result = source;

  String normalize(String match, String body, String delimiter) {
    final trimmed = body.trim();
    if (trimmed.isEmpty || !_looksLikeMath(trimmed)) return match;
    return '$delimiter$trimmed$delimiter';
  }

  result = result.replaceAllMapped(
    escapedBlock,
    (match) => normalize(match[0]!, match[1]!, r'$$'),
  );
  result = result.replaceAllMapped(
    plainBlock,
    (match) => normalize(match[0]!, match[1]!, r'$$'),
  );
  result = result.replaceAllMapped(
    inline,
    (match) => normalize(match[0]!, match[1]!, r'$'),
  );
  return result;
}

String readableOcrMathText(String source) {
  var result = normalizeOcrMathDelimiters(source)
      .replaceAll(r'$$', '')
      .replaceAll(r'$', '')
      .replaceAllMapped(
        RegExp(r'\\frac\{([^{}]*)\}\{([^{}]*)\}'),
        (match) => '${match[1]}/${match[2]}',
      )
      .replaceAllMapped(
        RegExp(r'\\sqrt\{([^{}]*)\}'),
        (match) => '√(${match[1]})',
      );
  const replacements = <String, String>{
    r'\bigcirc': ' ○ ',
    r'\circ': ' ○ ',
    r'\times': ' × ',
    r'\div': ' ÷ ',
    r'\cdot': ' · ',
    r'\pm': ' ± ',
    r'\mp': ' ∓ ',
    r'\leq': ' ≤ ',
    r'\le': ' ≤ ',
    r'\geq': ' ≥ ',
    r'\ge': ' ≥ ',
    r'\neq': ' ≠ ',
    r'\ne': ' ≠ ',
    r'\approx': ' ≈ ',
    r'\equiv': ' ≡ ',
    r'\infty': '∞',
    r'\pi': 'π',
    r'\left': '',
    r'\right': '',
    r'\quad': ' ',
    r'\,': ' ',
    r'\;': ' ',
    r'\!': '',
  };
  for (final entry in replacements.entries) {
    result = result.replaceAll(entry.key, entry.value);
  }
  result = result
      .replaceAllMapped(RegExp(r'\\([a-zA-Z]+)'), (match) => match[1]!)
      .replaceAll(RegExp(r'[{}]'), '');
  return result.replaceAll(RegExp(r'\s+'), ' ').trim();
}

bool _looksLikeMath(String value) =>
    RegExp(r'\\[a-zA-Z]+').hasMatch(value) ||
    (RegExp(r'\d').hasMatch(value) &&
        RegExp(r'[+\-−×÷*/=<>≤≥≠±]').hasMatch(value));

/// OCR Markdown 与 LaTeX 展示，同时禁用结果中的远程图片。
class OcrMarkdownContent extends StatelessWidget {
  const OcrMarkdownContent(
    this.text, {
    super.key,
    this.style,
    this.selectable = false,
    this.allowHorizontalLatexScroll = true,
    this.textAlign = TextAlign.start,
    this.blockAlignment = AlignmentDirectional.centerStart,
  });

  /// OCR 返回的 Markdown 或纯文本。
  final String text;

  /// 正文样式。
  final TextStyle? style;

  /// 是否允许选择和复制识别结果。
  final bool selectable;

  /// 公式超出可用宽度时是否允许横向滚动。
  /// 关闭后可用于需要测量固有高度的紧凑列表行。
  final bool allowHorizontalLatexScroll;

  /// 普通文本的对齐方式。
  final TextAlign textAlign;

  /// 块公式的对齐方式。
  final AlignmentGeometry blockAlignment;

  @override
  Widget build(BuildContext context) {
    final textStyle = style ?? Theme.of(context).textTheme.bodyLarge;
    final normalizedText = normalizeOcrMathDelimiters(text);

    Widget formula(String tex, TextStyle formulaStyle) => Math.tex(
      tex,
      textStyle: formulaStyle,
      onErrorFallback: (_) =>
          Text(readableOcrMathText(tex), style: formulaStyle),
    );

    final markdown = GptMarkdown(
      normalizedText,
      isStreaming: false,
      style: textStyle,
      textAlign: textAlign,
      useDollarSignsForLatex: true,
      autolink: false,
      imageBuilder: (_, _, _, _) => const SizedBox.shrink(),
      styleSheet: GptMarkdownStyleSheet(
        latex: LatexStyle(scrollBlockHorizontally: allowHorizontalLatexScroll),
      ),
      inlineLatexBuilder: (data) => WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: MediaQuery.withNoTextScaling(
          child: allowHorizontalLatexScroll
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: formula(data.tex, data.style),
                )
              : formula(data.tex, data.style),
        ),
      ),
      blockLatexBuilder: (data) => Align(
        alignment: blockAlignment,
        child: formula(data.tex, data.style),
      ),
    );

    return selectable ? SelectionArea(child: markdown) : markdown;
  }
}
