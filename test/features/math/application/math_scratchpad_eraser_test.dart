import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/application/math_scratchpad_eraser.dart';

void main() {
  var sequence = 0;
  MathScratchpadDocument erase(
    MathScratchpadDocument document,
    MathScratchpadPoint from, [
    MathScratchpadPoint? to,
  ]) => MathScratchpadEraser.erase(
    document: document,
    from: from,
    to: to ?? from,
    nextStrokeId: () => 'fragment-${sequence++}',
  );

  final line = MathScratchpadStroke(
    id: 'line',
    points: const [MathScratchpadPoint(0, 0), MathScratchpadPoint(200, 0)],
  );

  test('在稀疏线段中间局部擦除，保留两侧样式和未命中笔迹，保存后仍分离', () {
    final untouched = MathScratchpadStroke(
      id: 'untouched',
      width: 5,
      points: const [MathScratchpadPoint(0, 50), MathScratchpadPoint(200, 50)],
    );
    final document = MathScratchpadDocument(strokes: [line, untouched]);
    final result = erase(document, const MathScratchpadPoint(100, 0));

    expect(result.strokes, hasLength(3));
    expect(result.strokes.first.id, line.id);
    expect(result.strokes[1].id, isNot(line.id));
    expect(result.strokes.last, same(untouched));
    expect(result.strokes.first.points.first.x, 0);
    expect(result.strokes.first.points.last.x, closeTo(84.5, 0.001));
    expect(result.strokes[1].points.first.x, closeTo(115.5, 0.001));
    expect(result.strokes[1].points.last.x, 200);
    for (final fragment in result.strokes.take(2)) {
      expect(fragment.width, line.width);
      expect(fragment.color, line.color);
    }
    expect(document.strokes.first, same(line));
    final restored = MathScratchpadDocument.fromJson(result.toJson());
    expect(restored.toJson(), result.toJson());
    expect(restored.strokes, hasLength(3));
  });

  test('快速跨过笔画，即使两个触点都未命中也擦掉途经部分', () {
    final result = erase(
      MathScratchpadDocument(strokes: [line]),
      const MathScratchpadPoint(100, -100),
      const MathScratchpadPoint(100, 100),
    );
    expect(result.strokes, hasLength(2));
    expect(result.strokes.first.points.last.x, closeTo(84.5, 0.001));
    expect(result.strokes.last.points.first.x, closeTo(115.5, 0.001));
  });

  test('斜向扫过采用旋转后的连续范围，与移动方向无关', () {
    final document = MathScratchpadDocument(strokes: [line]);
    for (final (from, to) in [
      (const MathScratchpadPoint(50, -50), const MathScratchpadPoint(150, 50)),
      (const MathScratchpadPoint(150, 50), const MathScratchpadPoint(50, -50)),
    ]) {
      final result = erase(document, from, to);
      expect(result.strokes, hasLength(2));
      expect(
        result.strokes.first.points.last.x,
        closeTo(100 - 15.5 * math.sqrt(2), 0.001),
      );
      expect(
        result.strokes.last.points.first.x,
        closeTo(100 + 15.5 * math.sqrt(2), 0.001),
      );
    }
  });

  test('折线多次穿过擦除区后保留原顺序，不跨越缺口重连', () {
    final document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'zigzag',
          points: const [
            MathScratchpadPoint(0, 0),
            MathScratchpadPoint(200, 0),
            MathScratchpadPoint(200, 50),
            MathScratchpadPoint(0, 50),
          ],
        ),
      ],
    );
    final result = erase(
      document,
      const MathScratchpadPoint(100, -50),
      const MathScratchpadPoint(100, 100),
    );
    expect(result.strokes, hasLength(3));
    expect(result.strokes[1].points.map((point) => [point.x, point.y]), [
      [115.5, 0.0],
      [200.0, 0.0],
      [200.0, 50.0],
      [115.5, 50.0],
    ]);
    expect(result.strokes[2].points.first.x, closeTo(84.5, 0.001));
    expect(result.strokes[2].points.last.x, 0);
    expect(result.strokes.map((stroke) => stroke.id).toSet(), hasLength(3));
  });

  test('点状笔迹和重复采样也能完全擦除，未命中返回原文档', () {
    final document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'dot',
          points: const [MathScratchpadPoint(100, 0)],
        ),
        MathScratchpadStroke(
          id: 'duplicate',
          points: const [
            MathScratchpadPoint(100, 0),
            MathScratchpadPoint(100, 0),
          ],
        ),
      ],
    );
    expect(erase(document, const MathScratchpadPoint(0, 0)), same(document));
    expect(erase(document, const MathScratchpadPoint(100, 0)).isEmpty, isTrue);
  });

  test('放大后橡皮半径换算到世界坐标，沿途留下的笔帽不侵入擦除范围', () {
    for (final scale in [0.2, 1.0, 2.0, 8.0]) {
      final result = erase(
        MathScratchpadDocument(strokes: [line], scale: scale),
        const MathScratchpadPoint(100, 0),
      );
      final leftInkEnd = result.strokes.first.points.last.x + line.width / 2;
      final rightInkStart = result.strokes.last.points.first.x - line.width / 2;
      expect((100 - leftInkEnd) * scale, closeTo(14, 0.001));
      expect((rightInkStart - 100) * scale, closeTo(14, 0.001));
    }
  });
}
