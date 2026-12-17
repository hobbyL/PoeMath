import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/providers/daily_practice_providers.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/features/poem/poem_recite_mode_page.dart';

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  testWidgets('替换新诗词前确认，取消不进入，确认后进入新练习', (tester) async {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      for (final (id, title) in [('poem-a', 'A诗词'), ('poem-b', 'B诗词')]) {
        await HiveBoxes.poems.put(
          id,
          Poem(
            id: id,
            title: title,
            author: '作者',
            dynasty: '朝代',
            content: '诗句',
            pinyin: '',
            layer: 'core',
            grade: 1,
            semester: '上',
            isRequired: true,
          ),
        );
      }
    });

    final router = GoRouter(
      initialLocation: AppRoutes.poemReciteModeOf('poem-b'),
      routes: [
        GoRoute(
          path: AppRoutes.poemReciteMode,
          builder: (_, state) =>
              PoemReciteModePage(poemId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: AppRoutes.poemRecite,
          builder: (_, _) => const Scaffold(body: Text('背诵练习')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staticDayKeyOverride(),
          activePoemDailyProgressProvider.overrideWithValue(
            PoemDailyModeProgress(
              poemId: 'poem-a',
              progressiveRecitationComplete: true,
              choiceQuizComplete: false,
              fullDictationComplete: false,
              readAlongComplete: false,
              countedToday: false,
              lastActivityAt: DateTime(2026, 10, 5, 12),
            ),
          ),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pump();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PoemReciteModePage)),
      listen: false,
    );

    await tester.tap(find.text('渐进背诵'));
    await tester.pumpAndSettle();
    expect(find.text('已有诗词练习进度'), findsOneWidget);
    expect(find.textContaining('《A诗词》已有练习进度'), findsOneWidget);
    expect(find.textContaining('《B诗词》'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('选择练习模式'), findsOneWidget);
    expect(container.read(activePoemPracticeIdProvider), isNull);

    await tester.tap(find.text('渐进背诵'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('替换'));
    await tester.pumpAndSettle();
    expect(find.text('背诵练习'), findsOneWidget);
    expect(container.read(activePoemPracticeIdProvider), 'poem-b');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });
}
