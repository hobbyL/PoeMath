import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:poemath/core/widgets/ocr_markdown_content.dart';
import 'package:poemath/core/theme/design_tokens.dart';

void main() {
  testWidgets('识别结果中的块级和行内公式按 LaTeX 渲染', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: OcrMarkdownContent(
            r'$$\frac{1}{2}$$'
            '\n'
            r'计算：$3\times9$。',
          ),
        ),
      ),
    );

    expect(find.byType(GptMarkdown), findsOneWidget);
    expect(find.byType(Math), findsNWidgets(2));
    for (final formula in tester.widgetList<Math>(find.byType(Math))) {
      expect(formula.parseError, isNull);
    }
    final formulaRect = tester.getRect(find.byType(Math).first);
    final contentRect = tester.getRect(find.byType(OcrMarkdownContent));
    expect(
      formulaRect.left,
      lessThanOrEqualTo(contentRect.left + SpacingTokens.xs),
    );
    expect(find.textContaining(r'\frac', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('公式分隔符附近的空格和 Markdown 转义不会暴露公式源码', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: OcrMarkdownContent(
            r'普通：$ (72-40)\div8=2 $'
            '\n'
            r'转义：\$ (72-40)\div8=2 \$'
            '\n'
            r'PaddleOCR：$7\times9\bigcirc40\div5$'
            '\n'
            r'PaddleOCR 转义：\$7\times9\bigcirc40\div5\$'
            '\n'
            r'只转义左边：\$7\times9\bigcirc40\div5$'
            '\n'
            r'只转义右边：$7\times9\bigcirc40\div5\$',
          ),
        ),
      ),
    );

    final formulas = tester.widgetList<Math>(find.byType(Math)).toList();
    expect(formulas, hasLength(6));
    for (final formula in formulas) {
      expect(formula.parseError, isNull);
    }
    expect(find.textContaining(r'\div', findRichText: true), findsNothing);
    expect(find.textContaining(r'$ (72-40)', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('识别结果中的远程图片地址不会加载', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: OcrMarkdownContent(r'![题图](https://example.invalid/photo.png)'),
        ),
      ),
    );

    expect(
      find.descendant(
        of: find.byType(GptMarkdown),
        matching: find.byType(Image),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });
}
