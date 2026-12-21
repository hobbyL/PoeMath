import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/poem_daily_practice_progress.dart';
import 'package:poemath/features/home/practice_resume_section.dart';
import 'package:poemath/features/home/providers/home_providers.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  testWidgets('首页显示诗词续练并保留错句作用域参数', (tester) async {
    final drafts = PracticeDraftRepository();
    const scope = '["poem","1,3"]';
    drafts.claim('poemDictation', scope: scope);
    await tester.runAsync(
      () => drafts.save('poemDictation', {
        'sessionId': 'poem-session',
        'poemVersion': 1,
        'title': '静夜思',
        'label': '错句听写',
        'route': '/poem/dictation/poem?lines=1%2C3',
        'state': <String, dynamic>{},
      }, scope: scope),
    );
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: PracticeResumeSection()),
        ),
        GoRoute(
          path: AppRoutes.poemDictation,
          builder: (_, state) => Scaffold(
            body: Text('恢复错句：${state.uri.queryParameters['lines']}'),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [staticDayKeyOverride()],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('继续错句听写'), findsOneWidget);
    expect(find.text('静夜思'), findsOneWidget);
    await tester.tap(find.text('继续错句听写'));
    await tester.pumpAndSettle();
    expect(find.text('恢复错句：1,3'), findsOneWidget);
    expect(drafts.exists('poemDictation', scope: scope), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('首页隐藏已移除的填空测试草稿并保留其他诗词草稿', (tester) async {
    final drafts = PracticeDraftRepository();
    const fillScope = '["legacy-poem","fillBlank"]';
    const dictationScope = '["poem","1,3"]';
    await tester.runAsync(() async {
      drafts.claim('poemQuiz', scope: fillScope);
      await drafts.save('poemQuiz', {
        'sessionId': 'legacy-fill-session',
        'poemVersion': 1,
        'title': '梅花',
        'label': '填空测试',
        'route': '/poem/quiz/legacy-poem?type=fill',
        'state': <String, dynamic>{},
      }, scope: fillScope);
      drafts.claim('poemDictation', scope: dictationScope);
      await drafts.save('poemDictation', {
        'sessionId': 'dictation-session',
        'poemVersion': 1,
        'title': '静夜思',
        'label': '错句听写',
        'route': '/poem/dictation/poem?lines=1%2C3',
        'state': <String, dynamic>{},
      }, scope: dictationScope);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [staticDayKeyOverride()],
        child: const MaterialApp(home: Scaffold(body: PracticeResumeSection())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('继续填空测试'), findsNothing);
    expect(find.text('继续错句听写'), findsOneWidget);
    expect(drafts.exists('poemQuiz', scope: fillScope), isTrue);
    expect(drafts.get('poemQuiz', scope: fillScope)?['title'], '梅花');

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('被替换的部分诗词进度可从继续练习恢复', (tester) async {
    await tester.runAsync(() async {
      await _savePoem('poem-a', 'A诗词');
      await _savePoem('poem-b', 'B诗词');
      await HiveBoxes.settings.put(ProfileScope.key('active_poem_practice'), {
        'dayKey': '2026-10-05',
        'poemId': 'poem-b',
      });
    });
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: PracticeResumeSection()),
        ),
        GoRoute(
          path: AppRoutes.poemQuiz,
          builder: (_, state) =>
              Scaffold(body: Text('进入${state.pathParameters['id']}的选择题')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staticDayKeyOverride(),
          todayPoemModeProgressProvider.overrideWithValue([
            PoemDailyModeProgress(
              poemId: 'poem-b',
              progressiveRecitationComplete: true,
              choiceQuizComplete: false,
              fullDictationComplete: false,
              readAlongComplete: false,
              countedToday: false,
              lastActivityAt: DateTime(2026, 10, 5, 12, 5),
            ),
            PoemDailyModeProgress(
              poemId: 'poem-a',
              progressiveRecitationComplete: true,
              choiceQuizComplete: false,
              fullDictationComplete: false,
              readAlongComplete: false,
              countedToday: false,
              lastActivityAt: DateTime(2026, 10, 5, 12),
            ),
          ]),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: appFeedbackTestBuilder,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final poemCard = find.ancestor(
      of: find.text('继续《A诗词》'),
      matching: find.byType(AppTile),
    );
    expect(poemCard, findsOneWidget);
    expect(find.text('1/4 项已完成 · 点击继续选择题'), findsOneWidget);
    expect(find.text('继续《B诗词》'), findsNothing);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PracticeResumeSection)),
      listen: false,
    );
    await tester.ensureVisible(poemCard);
    await tester.tap(poemCard);
    await tester.pumpAndSettle();

    expect(container.read(activePoemPracticeIdProvider), 'poem-a');
    expect(find.text('进入poem-a的选择题'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('被替换的四项完成诗词可恢复为首页当前诗词', (tester) async {
    await tester.runAsync(() async {
      await _savePoem('poem-a', 'A诗词');
      await _savePoem('poem-b', 'B诗词');
      await HiveBoxes.settings.put(ProfileScope.key('active_poem_practice'), {
        'dayKey': '2026-10-05',
        'poemId': 'poem-b',
      });
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staticDayKeyOverride(),
          todayPoemModeProgressProvider.overrideWithValue([
            PoemDailyModeProgress(
              poemId: 'poem-b',
              progressiveRecitationComplete: true,
              choiceQuizComplete: false,
              fullDictationComplete: false,
              readAlongComplete: false,
              countedToday: false,
              lastActivityAt: DateTime(2026, 10, 5, 12, 5),
            ),
            PoemDailyModeProgress(
              poemId: 'poem-a',
              progressiveRecitationComplete: true,
              choiceQuizComplete: true,
              fullDictationComplete: true,
              readAlongComplete: true,
              countedToday: true,
              lastActivityAt: DateTime(2026, 10, 5, 12),
            ),
          ]),
        ],
        child: const MaterialApp(
          builder: appFeedbackTestBuilder,
          home: Scaffold(body: PracticeResumeSection()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final poemCard = find.ancestor(
      of: find.text('恢复《A诗词》今日进度'),
      matching: find.byType(AppTile),
    );
    expect(poemCard, findsOneWidget);
    expect(find.text('四项已完成 · 点击后首页会切回这首诗'), findsOneWidget);
    await tester.tap(poemCard);
    await tester.pump();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(PracticeResumeSection)),
      listen: false,
    );
    expect(container.read(activePoemPracticeIdProvider), 'poem-a');
    expect(find.text('已恢复《A诗词》的今日进度'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  for (final (width, scale, horizontal, subject) in [
    (599.0, 1.0, false, AppSubject.poem),
    (600.0, 1.0, true, AppSubject.poem),
    (900.0, 1.0, true, AppSubject.poem),
    (600.0, 1.7, true, AppSubject.poem),
    (599.0, 1.0, false, AppSubject.candy),
  ]) {
    testWidgets('续练卡片按区域宽度 $width 排列（字号 $scale，主题 $subject），剩一张铺满', (
      tester,
    ) async {
      final drafts = PracticeDraftRepository();
      await tester.runAsync(() async {
        for (final kind in PracticeDraftRepository.kinds) {
          await drafts.save(kind, {
            'sessionId': 'resume-$kind',
            'records': [<String, dynamic>{}],
            'problems': List.filled(10, <String, dynamic>{}),
          });
        }
      });
      final wordDraft = drafts.get('word');
      final theme = AppTheme.resolve(
        subject: subject,
        brightness: Brightness.light,
      );
      tester.view.physicalSize = const Size(1100, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [staticDayKeyOverride()],
          child: MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: width,
                    child: const PracticeResumeSection(),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final mathCard = find.ancestor(
        of: find.text('继续上次口算'),
        matching: find.byType(AppTile),
      );
      final wordCard = find.ancestor(
        of: find.text('继续上次应用题'),
        matching: find.byType(AppTile),
      );
      final mathRect = tester.getRect(mathCard);
      final wordRect = tester.getRect(wordCard);
      if (horizontal) {
        expect(wordRect.top, mathRect.top);
        expect(wordRect.left, mathRect.right);
        expect(wordRect.size, mathRect.size);
        expect(mathRect.width + wordRect.width, width);
      } else {
        expect(
          wordRect.top,
          mathRect.bottom + (theme.appearance.ink ? 0 : SpacingTokens.sm),
        );
        expect(mathRect.width, width);
        expect(wordRect.width, width);
      }
      for (final card in [mathCard, wordCard]) {
        final arrow = find.descendant(
          of: card,
          matching: find.byIcon(Icons.chevron_right),
        );
        final discard = find.descendant(
          of: card,
          matching: find.widgetWithText(TextButton, '放弃草稿'),
        );
        final discardLabel = find.descendant(
          of: card,
          matching: find.text('放弃草稿'),
        );
        final expectedGap = Theme.of(tester.element(card)).appearance.ink
            ? SpacingTokens.xs
            : SpacingTokens.xs / 2;
        expect(
          tester.getCenter(discard).dy,
          closeTo(tester.getCenter(arrow).dy, .01),
        );
        expect(
          tester.getTopRight(discardLabel).dx + expectedGap,
          closeTo(tester.getTopLeft(arrow).dx, .01),
          reason: '放弃草稿文字与箭头的距离缩短为原来的一半',
        );
        expect(
          tester.getRect(card).contains(tester.getBottomRight(discard)),
          isTrue,
        );
      }
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.descendant(
          of: mathCard,
          matching: find.widgetWithText(TextButton, '放弃草稿'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(FilledButton, '放弃草稿'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('继续上次口算'), findsNothing);
      expect(drafts.get('math'), isNull);
      expect(drafts.get('word'), wordDraft);
      expect(tester.getSize(wordCard).width, width);
      if (scale == 1) {
        expect(
          tester.getSize(wordCard).height,
          lessThanOrEqualTo(wordRect.height),
          reason: '铺满后文字可减少换行，卡片高度不应增加',
        );
      }
      expect(tester.takeException(), isNull);
      await drainHiveWritesForTesting(tester);
    });
  }

  for (final kind in PracticeDraftRepository.kinds) {
    for (final (width, scale) in [(400.0, 1.0), (320.0, 1.7)]) {
      testWidgets('$kind 续练图标居中、放弃操作在箭头左侧独立点击（字号 $scale）', (tester) async {
        final drafts = PracticeDraftRepository();
        await tester.runAsync(
          () => drafts.save(kind, {
            'sessionId': 'resume-$kind',
            'records': [<String, dynamic>{}],
            'problems': List.filled(10, <String, dynamic>{}),
          }),
        );
        final original = drafts.get(kind);
        var resumed = 0;
        final route = kind == 'math'
            ? AppRoutes.mathPractice
            : AppRoutes.wordProblemPractice;
        final title = kind == 'math' ? '继续上次口算' : '继续上次应用题';
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (context, _) => Scaffold(
                body: SingleChildScrollView(
                  child: Column(
                    children: [
                      const PracticeResumeSection(),
                      AppTile(
                        key: const ValueKey('baseline'),
                        flat: true,
                        icon: Icons.play_circle_outline,
                        iconColor: Theme.of(context).colorScheme.secondary,
                        title: title,
                        subtitle: '已答 1 / 10 题',
                      ),
                    ],
                  ),
                ),
              ),
            ),
            GoRoute(
              path: route,
              builder: (_, state) {
                resumed++;
                return Scaffold(
                  body: Text('恢复：${state.uri.queryParameters['resume']}'),
                );
              },
            ),
          ],
        );
        addTearDown(router.dispose);
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [staticDayKeyOverride()],
            child: MaterialApp.router(
              routerConfig: router,
              theme: AppTheme.resolve(
                subject: kind == 'math' ? AppSubject.math : AppSubject.poem,
                brightness: Brightness.light,
              ),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final resumeTitle = find.descendant(
          of: find.byType(PracticeResumeSection),
          matching: find.text(title),
        );
        final card = find.ancestor(
          of: resumeTitle,
          matching: find.byType(AppTile),
        );
        final arrow = find.descendant(
          of: card,
          matching: find.byIcon(Icons.chevron_right),
        );
        final discard = find.widgetWithText(TextButton, '放弃草稿');
        final icon = find.descendant(
          of: card,
          matching: find.byIcon(
            kind == 'math'
                ? Icons.calculate_outlined
                : Icons.auto_awesome_outlined,
          ),
        );
        final cardRect = tester.getRect(card);
        final arrowRect = tester.getRect(arrow);
        final discardRect = tester.getRect(discard);
        expect(arrowRect.left, greaterThan(cardRect.center.dx));
        expect(tester.getCenter(icon).dy, closeTo(cardRect.center.dy, .01));
        expect(arrowRect.center.dy, closeTo(cardRect.center.dy, .01));
        expect(discardRect.center.dy, closeTo(arrowRect.center.dy, .01));
        expect(
          discardRect.right + SpacingTokens.xs,
          closeTo(arrowRect.left, .01),
        );
        expect(discardRect.center.dx, greaterThan(cardRect.center.dx));
        expect(discardRect.width, greaterThanOrEqualTo(44));
        expect(discardRect.height, greaterThanOrEqualTo(44));
        expect(cardRect.contains(discardRect.topLeft), isTrue);
        expect(cardRect.contains(discardRect.bottomRight), isTrue);
        if (scale == 1) {
          expect(
            cardRect.height,
            greaterThanOrEqualTo(
              tester.getSize(find.byKey(const ValueKey('baseline'))).height,
            ),
            reason: '卡片可适当增高，为放弃操作保留完整触控区',
          );
        }
        expect(tester.takeException(), isNull);

        await tester.tap(arrow);
        await tester.pumpAndSettle();
        expect(find.text('恢复：1'), findsOneWidget);
        expect(resumed, 1);
        router.pop();
        await tester.pumpAndSettle();

        await tester.tap(resumeTitle);
        await tester.pumpAndSettle();
        expect(find.text('恢复：1'), findsOneWidget);
        expect(resumed, 2);
        router.pop();
        await tester.pumpAndSettle();

        await tester.tap(discard);
        await tester.pumpAndSettle();
        expect(find.text('放弃未完成的题组？'), findsOneWidget);
        expect(resumed, 2);
        await tester.tap(find.text('保留草稿'));
        await tester.pumpAndSettle();
        expect(drafts.get(kind), original);

        await tester.tap(discard);
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(find.widgetWithText(FilledButton, '放弃草稿'));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();
        expect(drafts.get(kind), isNull);
        expect(resumeTitle, findsNothing);
        expect(resumed, 2);
        expect(tester.takeException(), isNull);
        await drainHiveWritesForTesting(tester);
      });
    }
  }
}

Future<void> _savePoem(String id, String title) => HiveBoxes.poems.put(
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
