import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/features/home/check_in_calendar_grid.dart';

String _dateKey(int day) => '2026-12-${day.toString().padLeft(2, '0')}';

void main() {
  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject $brightness 连续已打卡日期底色分开且保留点击区域', (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final today = DateTime(2026, 12, 8);
        final days = [
          for (var day = 7; day <= 9; day++)
            CheckInCalendarDay(
              date: DateTime(2026, 12, day),
              today: today,
              checkedIn: true,
              goals: const [],
            ),
        ];
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.resolve(subject: subject, brightness: brightness),
            home: Scaffold(
              body: CheckInCalendarGrid(
                days: days,
                selected: today,
                onSelected: (_) {},
              ),
            ),
          ),
        );

        final backgrounds = [
          for (var day = 7; day <= 9; day++)
            tester.getRect(
              find.byKey(ValueKey('check-in-day-background-${_dateKey(day)}')),
            ),
        ];
        expect(backgrounds[0].right, lessThan(backgrounds[1].left));
        expect(
          backgrounds[1].left - backgrounds[0].right,
          closeTo(SpacingTokens.xs, 0.01),
        );
        expect(backgrounds[1].right, lessThan(backgrounds[2].left));

        final selectedCell = find.byKey(
          ValueKey('check-in-day-${_dateKey(8)}'),
        );
        final selectedButton = find.descendant(
          of: selectedCell,
          matching: find.byType(TextButton),
        );
        expect(
          tester.getSize(selectedButton).width,
          greaterThanOrEqualTo(SpacingTokens.minTapTarget),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
