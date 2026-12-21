import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/math_engine/models/calculation_work.dart';

/// 共享的列式展示，窄屏可横向查看，保留等宽对齐。
class CalculationWorkView extends StatelessWidget {
  const CalculationWorkView({super.key, required this.work});

  final CalculationWork work;

  TextSpan _renderLines(TextStyle style, List<_LongDivisionBracket> brackets) {
    final spans = <InlineSpan>[];
    for (var lineIndex = 0; lineIndex < work.lines.length; lineIndex++) {
      if (lineIndex > 0) spans.add(const TextSpan(text: '\n'));
      final line = work.lines[lineIndex];
      final bracketIndex = line.indexOf('⟌');
      if (bracketIndex < 0) {
        spans.add(TextSpan(text: line));
      } else {
        final prefix = line.substring(0, bracketIndex);
        final dividend = line.substring(bracketIndex + 1);
        brackets.add(
          _LongDivisionBracket(
            lineIndex: lineIndex,
            prefix: prefix,
            dividend: dividend,
          ),
        );
        spans.addAll([
          TextSpan(text: prefix),
          const TextSpan(text: ' '),
          TextSpan(text: dividend),
        ]);
      }
    }
    return TextSpan(style: style, children: spans);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final workTextStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurface,
      fontFamily: 'monospace',
      height: 1.35,
    );
    final brackets = <_LongDivisionBracket>[];
    final workTextSpan = _renderLines(
      workTextStyle ?? const TextStyle(),
      brackets,
    );
    return Semantics(
      label: work.readableText,
      child: Padding(
        padding: const EdgeInsets.only(top: SpacingTokens.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              work.explanation,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (work.lines.isNotEmpty) ...[
              const SizedBox(height: SpacingTokens.xs),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    SelectableText.rich(workTextSpan, maxLines: null),
                    if (brackets.isNotEmpty)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            key: const ValueKey(
                              'calculation-work-division-bracket',
                            ),
                            painter: _LongDivisionBracketPainter(
                              brackets: brackets,
                              layoutSpan: workTextSpan,
                              style: workTextStyle ?? const TextStyle(),
                              color: theme.colorScheme.onSurface,
                              textDirection: Directionality.of(context),
                              textScaler: MediaQuery.textScalerOf(context),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LongDivisionBracket {
  const _LongDivisionBracket({
    required this.lineIndex,
    required this.prefix,
    required this.dividend,
  });

  final int lineIndex;
  final String prefix;
  final String dividend;
}

class _LongDivisionBracketPainter extends CustomPainter {
  const _LongDivisionBracketPainter({
    required this.brackets,
    required this.layoutSpan,
    required this.style,
    required this.color,
    required this.textDirection,
    required this.textScaler,
  });

  final List<_LongDivisionBracket> brackets;
  final TextSpan layoutSpan;
  final TextStyle style;
  final Color color;
  final TextDirection textDirection;
  final TextScaler textScaler;

  @override
  void paint(Canvas canvas, Size size) {
    final metricsPainter = TextPainter(
      text: TextSpan(text: '0', style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final cellWidth = metricsPainter.width;
    final fontSize = textScaler.scale(style.fontSize ?? 14);
    final strokeWidth = fontSize * 0.075;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final layoutPainter = TextPainter(
      text: layoutSpan,
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: null,
    )..layout();
    final lineMetrics = layoutPainter.computeLineMetrics();

    for (final bracket in brackets) {
      if (bracket.lineIndex >= lineMetrics.length) continue;
      final metrics = lineMetrics[bracket.lineIndex];
      final prefixPainter = TextPainter(
        text: TextSpan(text: bracket.prefix, style: style),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      final dividendPainter = TextPainter(
        text: TextSpan(text: bracket.dividend, style: style),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      final bracketStart = prefixPainter.width;
      final dividendEnd = math.min(
        size.width - strokeWidth / 2,
        bracketStart + cellWidth + dividendPainter.width,
      );
      final top = metrics.baseline - metrics.ascent + fontSize * 0.1;
      final bottom = metrics.baseline + metrics.descent * 0.55;
      final bracketControlX = bracketStart + cellWidth * 0.82;
      final path = Path()
        ..moveTo(bracketStart, top)
        ..lineTo(dividendEnd, top)
        ..moveTo(bracketStart, top)
        ..cubicTo(
          bracketControlX,
          top + (bottom - top) * 0.28,
          bracketControlX,
          bottom - (bottom - top) * 0.28,
          bracketStart,
          bottom,
        );
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_LongDivisionBracketPainter oldDelegate) =>
      oldDelegate.brackets != brackets ||
      oldDelegate.layoutSpan != layoutSpan ||
      oldDelegate.style != style ||
      oldDelegate.color != color ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.textScaler != textScaler;
}
