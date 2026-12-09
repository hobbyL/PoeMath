import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';
import 'package:poemath/features/math/widgets/math_scratchpad_floating_panel.dart';

import '../../../helpers/theme_contrast.dart';

void main() {
  testWidgets('已保存笔迹可立即清空并撤销，工具栏按钮保持单行主题对比', (tester) async {
    var document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'saved-stroke',
          points: const [
            MathScratchpadPoint(10, 10),
            MathScratchpadPoint(30, 30),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: StatefulBuilder(
            builder: (context, setState) => SizedBox(
              width: MathScratchpadFloatingPanel.preferredWidth,
              height: 190,
              child: MathScratchpadFloatingPanel(
                document: document,
                onChanged: (value) => setState(() => document = value),
                onClose: () {},
                onMove: (_) {},
                onResize: (_) {},
                expanded: false,
              ),
            ),
          ),
        ),
      ),
    );

    final toolbar = find.byKey(const ValueKey('math-scratchpad-toolbar'));
    final toolbarRect = tester.getRect(toolbar);
    expect(toolbarRect.height, lessThanOrEqualTo(44));
    for (final tooltip in ['画笔', '橡皮', '撤销', '重做', '清空', '展开草稿窗', '隐藏草稿窗']) {
      final tooltipFinder = find.descendant(
        of: toolbar,
        matching: find.byTooltip(tooltip),
      );
      expect(tooltipFinder, findsOneWidget);
      expect(
        tester.getRect(tooltipFinder).center.dy,
        closeTo(toolbarRect.center.dy, 1),
      );
      final iconButton = find.ancestor(
        of: tooltipFinder,
        matching: find.byType(IconButton),
      );
      expect(tester.getSize(iconButton).shortestSide, greaterThanOrEqualTo(44));
    }

    await tester.ensureVisible(find.byTooltip('清空'));
    await tester.tap(find.byTooltip('清空'));
    await tester.pump();
    expect(document.isEmpty, isTrue);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('撤销'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byTooltip('撤销'));
    await tester.pump();
    expect(document.strokes.single.id, 'saved-stroke');
  });

  testWidgets('单行工具可放大缩小和拖动画布，原始笔迹不变', (tester) async {
    var document = MathScratchpadDocument(
      strokes: [
        MathScratchpadStroke(
          id: 'saved',
          points: const [MathScratchpadPoint(20, 30)],
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 360,
            height: 250,
            child: StatefulBuilder(
              builder: (context, setState) => MathScratchpadFloatingPanel(
                document: document,
                onChanged: (value) => setState(() => document = value),
                onClose: () {},
                onMove: (_) {},
                onResize: (_) {},
                expanded: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.ensureVisible(find.byTooltip('放大画布'));
    await tester.tap(find.byTooltip('放大画布'));
    await tester.pump();
    expect(document.scale, 1.25);
    await tester.tap(find.byTooltip('缩小画布'));
    await tester.pump();
    expect(document.scale, 1);
    expect(document.translateX, closeTo(0, 0.001));
    expect(document.translateY, closeTo(0, 0.001));
    await tester.ensureVisible(find.byTooltip('移动画布'));
    await tester.tap(find.byTooltip('移动画布'));
    await tester.pump();
    await tester.drag(find.byType(InfiniteScratchCanvas), const Offset(50, 30));
    await tester.pump();
    expect(document.translateX, 50);
    expect(document.translateY, 30);
    expect(document.strokes.single.points.single.x, 20);
    expect(document.strokes.single.points.single.y, 30);
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject/$brightness 工具可读，窄窗双倍字号同排且清空可触达', (tester) async {
        var document = MathScratchpadDocument(
          strokes: [
            MathScratchpadStroke(
              id: 'saved',
              points: const [MathScratchpadPoint(10, 10)],
            ),
          ],
        );
        var moved = Offset.zero;
        var expanded = false;
        var hidden = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.resolve(subject: subject, brightness: brightness),
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: Center(
                child: SizedBox(
                  width: 288,
                  height: 250,
                  child: StatefulBuilder(
                    builder: (context, setState) => MathScratchpadFloatingPanel(
                      document: document,
                      onChanged: (value) => setState(() => document = value),
                      onMove: (delta) => moved += delta,
                      onResize: (value) => expanded = value,
                      onClose: () => hidden = true,
                      expanded: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        expectReadableText(tester, find.text('草稿'));
        final toolbar = find.byKey(const ValueKey('math-scratchpad-toolbar'));
        final centerY = tester.getCenter(find.text('草稿')).dy;
        for (final buttonElement
            in find
                .descendant(of: toolbar, matching: find.byType(IconButton))
                .evaluate()) {
          final button = buttonElement.widget as IconButton;
          final finder = find.byWidget(button);
          expect(tester.getSize(finder).shortestSide, greaterThanOrEqualTo(44));
          expect(tester.getCenter(finder).dy, closeTo(centerY, 1));
          if (button.onPressed != null) {
            final icon = tester.element(
              find.byWidget(
                button.isSelected == true
                    ? button.selectedIcon ?? button.icon
                    : button.icon,
              ),
            );
            expect(
              contrastRatio(IconTheme.of(icon).color!, solidBackgroundOf(icon)),
              greaterThanOrEqualTo(3),
              reason: button.tooltip,
            );
          }
        }
        for (final tooltip in ['橡皮', '移动画布', '画笔']) {
          await tester.ensureVisible(find.byTooltip(tooltip));
          await tester.tap(find.byTooltip(tooltip));
          await tester.pumpAndSettle();
          final selected = tester.widget<IconButton>(
            find.ancestor(
              of: find.byTooltip(tooltip),
              matching: find.byType(IconButton),
            ),
          );
          final icon = tester.element(
            find.byWidget(selected.selectedIcon ?? selected.icon),
          );
          final background = solidBackgroundOf(icon);
          expect(
            background,
            solidBackgroundOf(tester.element(find.text('草稿'))),
            reason: '选中工具保持工具栏原有纸面，不填充背景色',
          );
          expect(
            contrastRatio(IconTheme.of(icon).color!, background),
            greaterThanOrEqualTo(3),
            reason: '选中图标在原有纸面上仍清晰',
          );
          final marker = find.byKey(
            const ValueKey('math-scratchpad-selected-tool-marker'),
          );
          expect(marker, findsOneWidget);
          final buttonRect = tester.getRect(find.byWidget(selected));
          final markerRect = tester.getRect(marker);
          expect(markerRect.center.dx, closeTo(buttonRect.center.dx, 0.1));
          expect(markerRect.top, greaterThan(buttonRect.center.dy));
          expect(buttonRect.contains(markerRect.center), isTrue);
          expect(
            find
                .descendant(of: toolbar, matching: find.byType(IconButton))
                .evaluate()
                .where(
                  (element) =>
                      (element.widget as IconButton).isSelected == true,
                ),
            hasLength(1),
          );
        }
        expect(tester.takeException(), isNull);
        await tester.drag(find.text('草稿'), const Offset(20, 10));
        expect(moved.distance, greaterThan(0));
        await tester.tap(find.byTooltip('展开草稿窗'));
        await tester.tap(find.byTooltip('隐藏草稿窗'));
        expect(expanded, isTrue);
        expect(hidden, isTrue);

        final scroll = find.descendant(
          of: toolbar,
          matching: find.byType(SingleChildScrollView),
        );
        await tester.drag(scroll, const Offset(-440, 0));
        await tester.pumpAndSettle();
        expect(find.byTooltip('清空').hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip('清空'));
        await tester.pump();
        expect(document.isEmpty, isTrue);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
