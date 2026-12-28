import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/features/home/home_daily_goal_group.dart';

void main() {
  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject/$brightness 目标按宽度和字号切换且整行等高', (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final theme = AppTheme.resolve(
          subject: subject,
          brightness: brightness,
        );
        var taps = 0;

        Future<void> pumpGoals(double width, double scale) async {
          tester.view.physicalSize = Size(width, 1200);
          AppTile tile(int index) => AppTile(
            key: ValueKey('goal-$index'),
            flat: theme.appearance.ink || theme.appearance.storybook,
            icon: Icons.check_circle_outline,
            iconColor: theme.colorScheme.primary,
            title: ['诗词', '口算 1/1 组', '应用题 5/5 次', '看图表达 1/1 次'][index],
            titleMaxLines: 1,
            subtitle: index == 0 ? '四项已完成，已计入今日诗词目标' : '目标已完成',
            subtitleContent: index == 0
                ? const SizedBox(height: SpacingTokens.xxl)
                : null,
            onTap: () => taps++,
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: HomeDailyGoalGroup(
                    poemGoal: tile(0),
                    otherGoals: [
                      for (var index = 1; index < 4; index++) tile(index),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        }

        for (final (width, scale, arrangement) in [
          (1280.0, 1.0, 'wide'),
          (1088.0, 1.0, 'wide'),
          (1087.0, 1.0, 'medium'),
          (900.0, 1.0, 'medium'),
          (672.0, 1.0, 'medium'),
          (671.0, 1.0, 'narrow'),
          (320.0, 1.0, 'narrow'),
          (320.0, 2.0, 'narrow'),
          (1280.0, 2.0, 'narrow'),
          (1400.0, 2.0, 'medium'),
          (2176.0, 2.0, 'wide'),
        ]) {
          await pumpGoals(width, scale);
          final cards = [
            for (var index = 0; index < 4; index++)
              tester.getRect(find.byKey(ValueKey('goal-$index'))),
          ];
          final gap = theme.appearance.ink ? 0.0 : SpacingTokens.sm;
          if (arrangement == 'wide') {
            final unitWidth = (width - gap * 3) / 5;
            expect(cards.first.width, closeTo(unitWidth * 2, .01));
            for (final card in cards.skip(1)) {
              expect(card.width, closeTo(unitWidth, .01));
              expect(card.top, closeTo(cards.first.top, .01));
              expect(card.bottom, closeTo(cards.first.bottom, .01));
            }
          } else if (arrangement == 'medium') {
            expect(cards.first.width, closeTo(width, .01));
            expect(cards[1].top, closeTo(cards.first.bottom + gap, .01));
            for (final card in cards.skip(1)) {
              expect(card.width, closeTo((width - gap * 2) / 3, .01));
              expect(card.top, closeTo(cards[1].top, .01));
              expect(card.bottom, closeTo(cards[1].bottom, .01));
            }
          } else {
            for (var index = 0; index < cards.length; index++) {
              expect(cards[index].width, closeTo(width, .01));
              if (index > 0) {
                expect(
                  cards[index].top,
                  closeTo(cards[index - 1].bottom + gap, .01),
                );
              }
            }
          }
          for (var index = 0; index < cards.length; index++) {
            final tile = find.byKey(ValueKey('goal-$index'));
            final arrow = find.descendant(
              of: tile,
              matching: find.byIcon(Icons.chevron_right),
            );
            expect(
              cards[index].right - tester.getRect(arrow).right,
              closeTo(SpacingTokens.navigationArrowInset, .01),
            );
            expect(
              tester.getCenter(arrow).dy,
              closeTo(cards[index].center.dy, .01),
            );
          }
          expect(tester.takeException(), isNull);
        }
        await pumpGoals(1280, 1);
        for (var index = 0; index < 4; index++) {
          await tester.tap(find.byKey(ValueKey('goal-$index')));
        }
        expect(taps, 4);
      });
    }
  }

  testWidgets('启用一至四项目标时铺满可用空间，未启用诗词时不留占位', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final theme = AppTheme.resolve(
      subject: AppSubject.poem,
      brightness: Brightness.light,
    );
    Widget tile(int index) => SizedBox(
      key: ValueKey('goal-$index'),
      height: 80,
      child: Text('目标 $index'),
    );
    for (final poemEnabled in [true, false]) {
      for (var count = 0; count <= 3; count++) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: HomeDailyGoalGroup(
                poemGoal: poemEnabled ? tile(0) : null,
                otherGoals: [
                  for (var index = 1; index <= count; index++) tile(index),
                ],
              ),
            ),
          ),
        );
        final cards = [
          if (poemEnabled) tester.getRect(find.byKey(const ValueKey('goal-0'))),
          for (var index = 1; index <= count; index++)
            tester.getRect(find.byKey(ValueKey('goal-$index'))),
        ];
        if (cards.isEmpty) {
          expect(find.byType(ColoredCard), findsNothing);
        } else {
          expect(cards.first.left, 0);
          expect(cards.last.right, 1280);
          if (poemEnabled && count > 0) {
            expect(cards.first.width, closeTo(1280 * 2 / (count + 2), .01));
          } else {
            for (final card in cards) {
              expect(card.width, closeTo(1280 / cards.length, .01));
            }
          }
        }
        expect(tester.takeException(), isNull);
      }
    }
  });
}
