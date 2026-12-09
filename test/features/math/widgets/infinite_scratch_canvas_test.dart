import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';

Future<int> renderedAlphaAt(WidgetTester tester, int x, int y) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.descendant(
      of: find.byType(InfiniteScratchCanvas),
      matching: find.byType(RepaintBoundary),
    ),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return pixels!.getUint8((y * image.width + x) * 4 + 3);
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  testWidgets('抬笔前逐帧显示笔迹，抬笔保存，撤销与重做恢复完整笔画', (tester) async {
    var document = const MathScratchpadDocument.empty();
    final key = GlobalKey<InfiniteScratchCanvasState>();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 220,
          child: InfiniteScratchCanvas(
            key: key,
            document: document,
            onChanged: (value) => document = value,
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(30, 40));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 80, 90), 0);
    await gesture.moveTo(const Offset(100, 110));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 80, 90), greaterThan(200));
    expect(await renderedAlphaAt(tester, 130, 140), 0);
    await gesture.moveTo(const Offset(160, 170));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 130, 140), greaterThan(200));
    expect(document.strokes, isEmpty);
    await gesture.up();
    await tester.pump();
    expect(document.strokes, hasLength(1));
    expect(document.strokes.single.points.first.x, closeTo(30, 0.1));
    expect(document.strokes.single.points.last.y, closeTo(170, 0.1));

    key.currentState!.undo();
    expect(document.strokes, isEmpty);
    key.currentState!.redo();
    expect(document.strokes, hasLength(1));
  });

  testWidgets('双指平移缩放后书写仍转换到画布世界坐标', (tester) async {
    var document = const MathScratchpadDocument.empty();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 220,
          child: InfiniteScratchCanvas(
            document: document,
            onChanged: (value) => document = value,
          ),
        ),
      ),
    );

    final first = await tester.startGesture(const Offset(80, 100), pointer: 1);
    await first.moveTo(const Offset(90, 100));
    final second = await tester.startGesture(
      const Offset(190, 100),
      pointer: 2,
    );
    await first.moveTo(const Offset(70, 110));
    await second.moveTo(const Offset(230, 110));
    await first.up();
    await second.up();
    await tester.pump();
    expect(document.strokes, isEmpty, reason: '双指接管前的单指移动不能误留笔迹');
    expect(document.scale, closeTo(1.6, 0.001));
    expect(document.translateX, closeTo(-74, 0.001));
    expect(document.translateY, closeTo(-50, 0.001));

    final pinchFirst = await tester.startGesture(const Offset(70, 110));
    final pinchSecond = await tester.startGesture(const Offset(230, 110));
    await pinchFirst.moveTo(const Offset(110, 110));
    await pinchSecond.moveTo(const Offset(190, 110));
    await pinchFirst.up();
    await pinchSecond.up();
    await tester.pump();
    expect(document.scale, closeTo(0.8, 0.001));
    expect(document.translateX, closeTo(38, 0.001));
    expect(document.translateY, closeTo(30, 0.001));

    final draw = await tester.startGesture(const Offset(160, 120));
    await draw.moveTo(const Offset(180, 140));
    await draw.up();
    await tester.pump();
    expect(document.strokes, hasLength(1));
    expect(
      document.strokes.single.points.first.x,
      closeTo((160 - document.translateX) / document.scale, 0.01),
    );
  });

  testWidgets('移动工具单指平移只改变视口，切回画笔使用新世界坐标', (tester) async {
    var document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'saved',
          points: const [MathScratchpadPoint(10, 20)],
        ),
      ],
    );
    var tool = ScratchTool.pan;
    late StateSetter changeTool;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            changeTool = setState;
            return InfiniteScratchCanvas(
              document: document,
              tool: tool,
              onChanged: (value) => setState(() => document = value),
            );
          },
        ),
      ),
    );
    final drag = await tester.startGesture(const Offset(100, 100));
    await drag.moveTo(const Offset(160, 130));
    await drag.up();
    await tester.pump();
    expect(document.translateX, 60);
    expect(document.translateY, 30);
    expect(document.scale, 1);
    expect(document.strokes.single.points.single.x, 10);
    expect(document.strokes.single.points.single.y, 20);

    changeTool(() => tool = ScratchTool.pen);
    await tester.pump();
    await tester.tapAt(const Offset(200, 180));
    await tester.pump();
    expect(document.strokes, hasLength(2));
    expect(document.strokes.last.points.single.x, 140);
    expect(document.strokes.last.points.single.y, 150);
  });

  testWidgets('鼠标滚轮围绕光标缩放，触控板平移缩放不生成笔迹', (tester) async {
    var document = const MathScratchpadDocument.empty();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 300,
            height: 220,
            child: InfiniteScratchCanvas(
              document: document,
              onChanged: (value) => document = value,
            ),
          ),
        ),
      ),
    );
    final origin = tester.getTopLeft(find.byType(InfiniteScratchCanvas));
    final focal = origin + const Offset(150, 100);
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: focal,
        kind: PointerDeviceKind.mouse,
        scrollDelta: Offset(0, -200 * math.log(2)),
      ),
    );
    await tester.pump();
    expect(document.scale, closeTo(2, 0.001));
    expect(document.translateX, closeTo(-150, 0.001));
    expect(document.translateY, closeTo(-100, 0.001));

    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await trackpad.panZoomStart(focal);
    await trackpad.panZoomUpdate(focal, scale: 0.5, pan: const Offset(30, 20));
    await trackpad.panZoomEnd();
    await tester.pump();
    expect(document.scale, closeTo(1, 0.001));
    expect(document.translateX, closeTo(30, 0.001));
    expect(document.translateY, closeTo(20, 0.001));
    expect(document.strokes, isEmpty);
  });

  testWidgets('只读历史单指平移实际笔迹，不修改历史文档', (tester) async {
    var document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'saved',
          points: const [MathScratchpadPoint(10, 10)],
        ),
      ],
    );
    final original = document;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 220,
          child: InfiniteScratchCanvas(
            document: document,
            onChanged: (value) => document = value,
            readOnly: true,
          ),
        ),
      ),
    );
    expect(await renderedAlphaAt(tester, 10, 10), greaterThan(200));
    expect(await renderedAlphaAt(tester, 110, 110), 0);
    final gesture = await tester.startGesture(const Offset(20, 20));
    await gesture.moveTo(const Offset(120, 120));
    await gesture.up();
    await tester.pump();
    expect(identical(document, original), isTrue);
    expect(await renderedAlphaAt(tester, 10, 10), 0);
    expect(await renderedAlphaAt(tester, 110, 110), greaterThan(200));
  });

  testWidgets('局部擦除实时显示缺口和圆形范围，一次连续擦除一次撤销', (tester) async {
    var document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'line',
          points: const [
            MathScratchpadPoint(20, 100),
            MathScratchpadPoint(260, 100),
          ],
        ),
        MathScratchpadStroke(
          id: 'untouched',
          points: const [
            MathScratchpadPoint(20, 160),
            MathScratchpadPoint(260, 160),
          ],
        ),
      ],
    );
    final original = document;
    var saves = 0;
    final key = GlobalKey<InfiniteScratchCanvasState>();
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 300,
          height: 220,
          child: InfiniteScratchCanvas(
            key: key,
            document: document,
            onChanged: (value) {
              saves++;
              document = value;
            },
            tool: ScratchTool.eraser,
          ),
        ),
      ),
    );
    final eraser = await tester.startGesture(const Offset(100, 70));
    await eraser.moveTo(const Offset(100, 120));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 100, 100), 0, reason: '松手前就应消失');
    expect(await renderedAlphaAt(tester, 40, 100), greaterThan(200));
    expect(await renderedAlphaAt(tester, 220, 100), greaterThan(200));
    expect(
      await renderedAlphaAt(tester, 114, 120),
      greaterThan(100),
      reason: '显示范围',
    );
    expect(await renderedAlphaAt(tester, 100, 90), 0, reason: '橡皮不能画出黑色轨迹');
    expect(document, same(original));
    expect(saves, 0, reason: '移动过程中只更新画布，不反复保存');

    await eraser.moveTo(const Offset(180, 120));
    await eraser.moveTo(const Offset(180, 70));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 180, 100), 0);
    expect(await renderedAlphaAt(tester, 140, 100), greaterThan(200));
    await eraser.up();
    await tester.pump();
    expect(document.strokes, hasLength(4));
    expect(document.strokes.last, same(original.strokes.last));
    expect(saves, 1);
    final erased = document.toJson();
    key.currentState!.undo();
    expect(document.toJson(), original.toJson());
    key.currentState!.redo();
    expect(document.toJson(), erased);
    key.currentState!.clear();
    expect(document.strokes, isEmpty);
    key.currentState!.undo();
    expect(document.toJson(), erased);
  });

  testWidgets('取消擦除或转为双指操作时恢复笔迹，不留下擦除记录', (tester) async {
    final original = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'line',
          points: const [
            MathScratchpadPoint(20, 100),
            MathScratchpadPoint(260, 100),
          ],
        ),
      ],
    );
    var document = original;
    final key = GlobalKey<InfiniteScratchCanvasState>();
    await tester.pumpWidget(
      MaterialApp(
        home: InfiniteScratchCanvas(
          key: key,
          document: document,
          tool: ScratchTool.eraser,
          onChanged: (value) => document = value,
        ),
      ),
    );
    final cancelled = await tester.startGesture(const Offset(100, 100));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 100, 100), 0);
    await cancelled.cancel();
    await tester.pump();
    expect(await renderedAlphaAt(tester, 100, 100), greaterThan(200));
    expect(document, same(original));
    expect(key.currentState!.canUndo, isFalse);

    final first = await tester.startGesture(const Offset(100, 100));
    final second = await tester.startGesture(const Offset(200, 100));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 100, 100), greaterThan(200));
    await first.moveTo(const Offset(80, 100));
    await first.up();
    await second.up();
    await tester.pump();
    expect(document.strokes.single.toJson(), original.strokes.single.toJson());
    expect(document.scale, closeTo(1.2, 0.001));
    expect(key.currentState!.canUndo, isFalse);
  });

  testWidgets('平移缩放后擦除位置与范围准确，重载后缺口不重连', (tester) async {
    var document = MathScratchpadDocument(
      scale: 2,
      translateX: 20,
      translateY: 10,
      strokes: [
        MathScratchpadStroke(
          id: 'line',
          points: const [
            MathScratchpadPoint(20, 40),
            MathScratchpadPoint(180, 40),
          ],
        ),
      ],
    );
    Widget canvas(Key key) => MaterialApp(
      home: InfiniteScratchCanvas(
        key: key,
        document: document,
        tool: ScratchTool.eraser,
        onChanged: (value) => document = value,
      ),
    );
    await tester.pumpWidget(canvas(const ValueKey('original')));
    final eraser = await tester.startGesture(const Offset(200, 90));
    await tester.pump();
    expect(await renderedAlphaAt(tester, 200, 90), 0);
    expect(await renderedAlphaAt(tester, 213, 90), greaterThan(100));
    expect(await renderedAlphaAt(tester, 200, 118), 0, reason: '圆形范围不随画布放大');
    await eraser.up();
    await tester.pump();
    expect(document.strokes, hasLength(2));
    expect(document.strokes.first.points.last.x, closeTo(81.5, 0.001));
    expect(document.strokes.last.points.first.x, closeTo(98.5, 0.001));
    document = MathScratchpadDocument.fromJson(document.toJson());
    await tester.pumpWidget(canvas(const ValueKey('restored')));
    expect(await renderedAlphaAt(tester, 200, 90), 0);
    expect(await renderedAlphaAt(tester, 186, 90), 0);
    expect(await renderedAlphaAt(tester, 180, 90), greaterThan(200));
    expect(await renderedAlphaAt(tester, 220, 90), greaterThan(200));
  });

  for (final limit in ['笔画', '采样点']) {
    testWidgets('局部擦除达到$limit上限时保留原稿，仍可擦掉笔迹释放容量', (tester) async {
      var document = MathScratchpadDocument(
        strokes: [
          MathScratchpadStroke(
            id: 'line',
            points: const [
              MathScratchpadPoint(20, 100),
              MathScratchpadPoint(260, 100),
            ],
          ),
          if (limit == '笔画')
            ...List.generate(
              MathScratchpadDocument.maxStrokes - 1,
              (i) => MathScratchpadStroke(
                id: 'dot-$i',
                points: const [MathScratchpadPoint(400, 200)],
              ),
            )
          else
            MathScratchpadStroke(
              id: 'dense',
              points: List.filled(
                MathScratchpadDocument.maxPoints - 2,
                const MathScratchpadPoint(400, 200),
              ),
            ),
        ],
      );
      final original = document;
      final key = GlobalKey<InfiniteScratchCanvasState>();
      await tester.pumpWidget(
        MaterialApp(
          home: InfiniteScratchCanvas(
            key: key,
            document: document,
            tool: ScratchTool.eraser,
            onChanged: (value) => document = value,
          ),
        ),
      );
      await tester.tapAt(const Offset(100, 100));
      await tester.pump();
      expect(document, same(original));
      expect(key.currentState!.canUndo, isFalse);
      expect(find.text('草稿容量已达上限，请清理后继续书写。'), findsOneWidget);

      await tester.tapAt(const Offset(400, 200));
      await tester.pump();
      expect(document.strokes, hasLength(1));
      expect(find.text('草稿容量已达上限，请清理后继续书写。'), findsNothing);
      await tester.tapAt(const Offset(100, 100));
      await tester.pump();
      expect(document.strokes, hasLength(2));
      expect(
        MathScratchpadDocument.fromJson(document.toJson()).strokes,
        hasLength(2),
      );
    });
  }
}
