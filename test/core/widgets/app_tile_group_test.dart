import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/app_tile_group.dart';
import 'package:poemath/core/widgets/colored_card.dart';

void main() {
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
                      builder: (context, setState) =>
                          AppTileChoiceGroup<String>(
                            choices: const [
                              AppTileChoice(
                                value: 'first',
                                title: '第一个选项',
                                subtitle: '主题选择说明',
                              ),
                              AppTileChoice(
                                value: 'second',
                                title: '第二个选项',
                                subtitle: '较长的说明在窄屏和大字号下也应自然换行',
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
            );
            await tester.pumpAndSettle();

            expect(find.byType(ColoredCard), findsOneWidget);
            expect(find.byType(Divider), findsOneWidget);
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
                        builder: (context, setState) =>
                            AppTileChoiceGroup<String>(
                              maxColumns: 2,
                              choices: const [
                                AppTileChoice(
                                  value: 'first',
                                  title: '第一个选项',
                                  subtitle: '第一项的辅助说明文字',
                                ),
                                AppTileChoice(
                                  value: 'second',
                                  title: '第二个选项',
                                  subtitle: '第二项的辅助说明文字',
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
