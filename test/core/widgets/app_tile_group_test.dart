import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/app_tile_group.dart';
import 'package:poemath/core/widgets/colored_card.dart';

import '../../helpers/theme_contrast.dart';

Future<({int width, int height, ByteData pixels})> _snapshotChoices(
  WidgetTester tester,
) async {
  return (await tester.runAsync(() async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('choice-surface')),
    );
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      return (
        width: image.width,
        height: image.height,
        pixels: (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!,
      );
    } finally {
      image.dispose();
    }
  }))!;
}

void _expectOnlyIndicatorsChanged(
  ({int width, int height, ByteData pixels}) before,
  ({int width, int height, ByteData pixels}) after,
  List<Rect> indicatorRects,
) {
  expect((after.width, after.height), (before.width, before.height));
  var changedInside = 0;
  var changedOutside = 0;
  for (var y = 0; y < before.height; y++) {
    for (var x = 0; x < before.width; x++) {
      final offset = (y * before.width + x) * 4;
      if (before.pixels.getUint32(offset) == after.pixels.getUint32(offset)) {
        continue;
      }
      if (indicatorRects.any((rect) => rect.contains(Offset(x + .5, y + .5)))) {
        changedInside++;
      } else {
        changedOutside++;
      }
    }
  }
  expect(changedInside, greaterThan(0));
  expect(changedOutside, 0, reason: '切换选择只能改变左侧图标的像素');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets('four themes share a single divided paper for navigation rows', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    var taps = 0;
    for (final subject in AppSubject.values) {
      for (final size in [const Size(320, 640), const Size(914, 411)]) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.resolve(
              subject: subject,
              brightness: Brightness.light,
            ),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: AppTileGroup(
                  children: [
                    AppTile(
                      icon: Icons.palette_outlined,
                      iconColor: AppTheme.resolve(
                        subject: subject,
                        brightness: Brightness.light,
                      ).colorScheme.primary,
                      title: '外观与反馈',
                      subtitle: '主题、明暗模式、音效与触觉',
                      onTap: () => taps++,
                    ),
                    AppTile(
                      icon: Icons.menu_book_outlined,
                      iconColor: AppTheme.resolve(
                        subject: subject,
                        brightness: Brightness.light,
                      ).colorScheme.primary,
                      title: '学习与内容',
                      subtitle: '学习背景、练习参数、书籍与题库',
                      onTap: () => taps++,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ColoredCard), findsOneWidget);
        expect(find.byType(AppTile), findsNWidgets(2));
        expect(find.byType(Divider), findsOneWidget);
        expect(
          tester
              .widgetList<AppTile>(find.byType(AppTile))
              .every((tile) => tile.flat),
          isTrue,
        );
        await tester.tap(find.text('外观与反馈'));
        expect(taps, greaterThan(0));
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('choice rows share the paper and update in every theme', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        for (final size in [const Size(320, 640), const Size(914, 411)]) {
          for (final textScale in [1.0, 2.0]) {
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = size;
            var selected = 'first';
            await tester.pumpWidget(
              MaterialApp(
                theme: AppTheme.resolve(
                  subject: subject,
                  brightness: brightness,
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    textScaler: TextScaler.linear(textScale),
                  ),
                  child: Scaffold(
                    body: StatefulBuilder(
                      builder: (context, setState) => RepaintBoundary(
                        key: const ValueKey('choice-surface'),
                        child: AppTileChoiceGroup<String>(
                          choices: const [
                            AppTileChoice(
                              value: 'first',
                              title: '第一个选项',
                              subtitle: '主题选择说明',
                              icon: Icons.palette_outlined,
                            ),
                            AppTileChoice(
                              value: 'second',
                              title: '第二个选项',
                              subtitle: '较长的说明在窄屏和大字号下也应自然换行',
                              icon: Icons.dark_mode_outlined,
                            ),
                          ],
                          selectedValue: selected,
                          onChanged: (value) =>
                              setState(() => selected = value),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(ColoredCard), findsOneWidget);
            expect(find.byType(Divider), findsOneWidget);
            final first = find.widgetWithText(AppTile, '第一个选项');
            final second = find.widgetWithText(AppTile, '第二个选项');
            final origin = tester.getTopLeft(
              find.byKey(const ValueKey('choice-surface')),
            );
            final indicatorRects = [
              tester
                  .getRect(find.byIcon(Icons.radio_button_checked))
                  .shift(-origin),
              tester
                  .getRect(find.byIcon(Icons.radio_button_unchecked))
                  .shift(-origin),
            ];
            for (final tile in [first, second]) {
              final indicator = find.descendant(
                of: tile,
                matching: find.byWidgetPredicate(
                  (widget) =>
                      widget is Icon &&
                      (widget.icon == Icons.radio_button_checked ||
                          widget.icon == Icons.radio_button_unchecked),
                ),
              );
              expect(
                tester.getRect(indicator).right,
                lessThan(
                  tester
                      .getRect(
                        find
                            .descendant(of: tile, matching: find.byType(Text))
                            .first,
                      )
                      .left,
                ),
              );
              expectReadableText(
                tester,
                find.descendant(of: tile, matching: find.byType(Text)),
              );
              expectReadableIcon(tester, indicator);
            }
            expect(
              tester.getSemantics(first).flagsCollection.isSelected,
              ui.Tristate.isTrue,
            );
            final before = await _snapshotChoices(tester);
            expect(
              tester
                  .widgetList<AppTile>(find.byType(AppTile))
                  .every((tile) => tile.flat),
              isTrue,
            );
            expect(
              tester
                  .widgetList<AppTile>(find.byType(AppTile))
                  .where((tile) => tile.selected)
                  .single
                  .title,
              '第一个选项',
            );
            await tester.tap(find.text('第二个选项').first);
            await tester.pumpAndSettle();
            expect(selected, 'second');
            expect(
              tester.getSemantics(second).flagsCollection.isSelected,
              ui.Tristate.isTrue,
            );
            _expectOnlyIndicatorsChanged(
              before,
              await _snapshotChoices(tester),
              indicatorRects,
            );
            expect(
              tester
                  .widgetList<AppTile>(find.byType(AppTile))
                  .where((tile) => tile.selected)
                  .single
                  .title,
              '第二个选项',
            );
            expect(tester.takeException(), isNull);
          }
        }
      }
    }
    semantics.dispose();
  });

  testWidgets(
    'responsive choice cards adapt to viewport and preserve selection',
    (tester) async {
      addTearDown(tester.view.reset);
      for (final subject in AppSubject.values) {
        for (final brightness in Brightness.values) {
          for (final size in [const Size(320, 640), const Size(900, 411)]) {
            for (final textScale in [1.0, 2.0]) {
              tester.view.devicePixelRatio = 1;
              tester.view.physicalSize = size;
              var selected = 'first';
              await tester.pumpWidget(
                MaterialApp(
                  theme: AppTheme.resolve(
                    subject: subject,
                    brightness: brightness,
                  ),
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: size,
                      textScaler: TextScaler.linear(textScale),
                    ),
                    child: Scaffold(
                      body: StatefulBuilder(
                        builder: (context, setState) => RepaintBoundary(
                          key: const ValueKey('choice-surface'),
                          child: AppTileChoiceGroup<String>(
                            maxColumns: 2,
                            choices: const [
                              AppTileChoice(
                                value: 'first',
                                title: '第一个选项',
                                subtitle: '第一项的辅助说明文字',
                                icon: Icons.graphic_eq_outlined,
                              ),
                              AppTileChoice(
                                value: 'second',
                                title: '第二个选项',
                                subtitle: '第二项的辅助说明文字',
                                icon: Icons.cloud_outlined,
                              ),
                            ],
                            selectedValue: selected,
                            onChanged: (value) =>
                                setState(() => selected = value),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();

              final first = find.text('第一个选项').first;
              final second = find.text('第二个选项').first;
              final firstTile = find
                  .ancestor(of: first, matching: find.byType(AppTile))
                  .first;
              final secondTile = find
                  .ancestor(of: second, matching: find.byType(AppTile))
                  .first;
              final origin = tester.getTopLeft(
                find.byKey(const ValueKey('choice-surface')),
              );
              final indicatorRects = [
                tester
                    .getRect(find.byIcon(Icons.radio_button_checked))
                    .shift(-origin),
                tester
                    .getRect(find.byIcon(Icons.radio_button_unchecked))
                    .shift(-origin),
              ];
              expect(
                tester.getRect(find.byIcon(Icons.radio_button_checked)).right,
                lessThan(tester.getRect(first).left),
              );
              expect(
                tester.getRect(find.byIcon(Icons.radio_button_unchecked)).right,
                lessThan(tester.getRect(second).left),
              );
              final before = await _snapshotChoices(tester);
              expect(
                tester
                    .widgetList<AppTile>(find.byType(AppTile))
                    .every((tile) => !tile.selected),
                isTrue,
              );
              expect(
                find.descendant(
                  of: firstTile,
                  matching: find.byIcon(Icons.radio_button_checked),
                ),
                findsOneWidget,
              );

              if (size.width >= 700) {
                expect(
                  tester.getTopLeft(first).dy,
                  closeTo(tester.getTopLeft(second).dy, 1),
                );
              } else {
                expect(
                  tester.getTopLeft(second).dy,
                  greaterThan(tester.getTopLeft(first).dy),
                );
              }

              await tester.tap(second);
              await tester.pumpAndSettle();
              _expectOnlyIndicatorsChanged(
                before,
                await _snapshotChoices(tester),
                indicatorRects,
              );
              expect(
                find.descendant(
                  of: secondTile,
                  matching: find.byIcon(Icons.radio_button_checked),
                ),
                findsOneWidget,
              );
              expect(tester.takeException(), isNull);
            }
          }
        }
      }
    },
  );
}
