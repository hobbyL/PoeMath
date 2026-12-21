// test/features/math/math_tab_page_test.dart
//
// 口算页入口重构后的行为测试：
// - 册次只读展示、不再就地选择（年级网格与学期按钮已移除）
// - 四类练习卡片按学习背景的开关显隐
// - 竖式在引擎不支持的册次/难度下明确提示且不跳转
//
// 取材说明：口算页含有限入场动画（卡片与统计），一律用显式 `pump`
// 推进而非 `pumpAndSettle`（见 spec 的「Widget Tests with Focus and
// Animations」）。

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/stat_overview_card.dart';
import 'package:poemath/core/widgets/theme_page_panel.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/math_entry_kind.dart';
import 'package:poemath/features/math/math_home_page.dart';
import 'package:poemath/features/math/math_tab_page.dart';
import 'package:poemath/features/math/adventure/math_adventure_page.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/math/widgets/practice_entry_card.dart';
import 'package:poemath/features/textbook/providers/textbook_learning_providers.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/hive_test_helper.dart';

/// 记录被跳转的路由，用于断言"是否发生了导航"。
class _RouteProbe {
  final List<String> pushed = [];
}

const _toolRoutes = [
  (route: AppRoutes.mathMistake, tooltip: '错题 3', screen: '错题页面'),
  (route: AppRoutes.studyHub, tooltip: '公式知识库', screen: '公式知识库页面'),
  (route: AppRoutes.mathHistory, tooltip: '练习记录', screen: '练习记录页面'),
];

Future<_RouteProbe> _pumpTab(
  WidgetTester tester, {
  required ProviderContainer container,
  Size size = const Size(800, 1600),
  double textScale = 1,
  bool home = false,
  ThemeData? theme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final probe = _RouteProbe();
  final router = GoRouter(
    initialLocation: home
        ? AppRoutes.mathSectionOf(MathSection.practice.name)
        : '/',
    routes: [
      GoRoute(path: '/', builder: (_, __) => const MathTabPage()),
      GoRoute(
        path: AppRoutes.mathTab,
        builder: (_, state) => MathHomePage(
          section: MathSection.fromId(state.uri.queryParameters['section']),
        ),
      ),
      for (final tool in _toolRoutes)
        GoRoute(
          path: tool.route,
          builder: (_, __) {
            probe.pushed.add(tool.route);
            return Scaffold(appBar: AppBar(title: Text(tool.screen)));
          },
        ),
      GoRoute(
        path: AppRoutes.wordProblemLibrary,
        builder: (_, __) {
          probe.pushed.add(AppRoutes.wordProblemLibrary);
          return const Scaffold(body: Text('应用题题库占位'));
        },
      ),
      GoRoute(
        path: AppRoutes.mathChallenge,
        builder: (_, __) {
          probe.pushed.add(AppRoutes.mathChallenge);
          return const Scaffold(body: Text('挑战占位'));
        },
      ),
      GoRoute(
        path: AppRoutes.mathPractice,
        builder: (_, __) {
          probe.pushed.add(AppRoutes.mathPractice);
          return const Scaffold(body: Text('练习占位'));
        },
      ),
    ],
  );
  addTearDown(router.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: theme,
        routerConfig: router,
        builder: (context, child) => appFeedbackTestHost(
          MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
  return probe;
}

void main() {
  setUp(setUpHiveForTesting);
  tearDown(tearDownHiveForTesting);

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('数学统计卡完整位于滚动区域内：$subject/$brightness', (tester) async {
        final container = ProviderContainer(
          overrides: [
            totalProblemsCountProvider.overrideWith((ref) => 21),
            overallAccuracyProvider.overrideWith((ref) => .48),
            mistakeCountProvider.overrideWith((ref) => 11),
            subjectTextbooksProvider(TextbookSubject.math)
                .overrideWith((ref) => const []),
          ],
        );
        addTearDown(container.dispose);
        await _pumpTab(
          tester,
          container: container,
          home: true,
          size: const Size(411, 914),
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
        );
        final stats = find.byType(StatOverviewCard);
        final viewport = find.ancestor(
          of: stats,
          matching: find.byType(Viewport),
        );
        final statsBounds = tester.getRect(stats);
        final viewportBounds = tester.getRect(viewport);
        // 手账的统计无独立边框；其余主题的外侧描边需要完整绘制空间。
        expect(
          statsBounds.top - viewportBounds.top,
          subject == AppSubject.candy
              ? greaterThanOrEqualTo(0)
              : greaterThanOrEqualTo(4),
        );
        for (final label in ['21', '48%', '11', '已做题', '正确率', '错题']) {
          final text = find.descendant(of: stats, matching: find.text(label));
          expect(text.hitTestable(), findsOneWidget);
          expect(tester.getRect(text).top, greaterThan(viewportBounds.top));
        }
        expect(statsBounds.bottom, lessThan(viewportBounds.bottom));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await drainHiveWritesForTesting(tester);
      });
    }
  }

  for (final (size, textScale) in [
    (const Size(360, 800), 1.0),
    (const Size(320, 820), 2.0),
    (const Size(640, 320), 2.0),
  ]) {
    testWidgets('数学导航按钮直接打开原工具，课本切换后恢复（$size/$textScale）', (tester) async {
      final container = ProviderContainer(
        overrides: [
          mistakeCountProvider.overrideWith((ref) => 3),
          subjectTextbooksProvider(TextbookSubject.math)
              .overrideWith((ref) => const []),
        ],
      );
      addTearDown(container.dispose);
      try {
        final probe = await _pumpTab(
          tester,
          container: container,
          home: true,
          size: size,
          textScale: textScale,
        );
        expect(find.byType(AppBar), findsOneWidget);
        final switcher = find.byType(SegmentedButton<MathSection>);
        for (final tool in _toolRoutes) {
          final button = find.byTooltip(tool.tooltip);
          expect(button.hitTestable(), findsOneWidget);
          expect(
            tester.getCenter(button).dx,
            tool.route == AppRoutes.mathHistory
                ? greaterThan(tester.getCenter(switcher).dx)
                : lessThan(tester.getCenter(switcher).dx),
          );
          await tester.tap(button);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
          expect(find.text(tool.screen), findsOneWidget);
          expect(probe.pushed.last, tool.route);
          await tester.pageBack();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 600));
        }

        await tester.tap(find.text('课本(0)'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(tester.widget<SegmentedButton<MathSection>>(switcher).selected, {
          MathSection.textbook,
        });
        expect(find.byType(AppBar), findsOneWidget);
        expect(find.byTooltip('公式知识库'), findsNothing);

        await tester.tap(find.text('练习'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        for (final tool in _toolRoutes) {
          expect(find.byTooltip(tool.tooltip).hitTestable(), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
        await drainHiveWritesForTesting(tester);
      }
    });
  }

  for (final mistakes in [0, 3]) {
    testWidgets('320dp 两倍字号完整显示标题和四类入口，错题 $mistakes', (tester) async {
      final container = ProviderContainer(
        overrides: [mistakeCountProvider.overrideWith((ref) => mistakes)],
      );
      addTearDown(container.dispose);
      await _pumpTab(
        tester,
        container: container,
        size: const Size(320, 640),
        textScale: 2,
      );
      for (final label in ['数学练习\n一上', '口算练习', '竖式计算', '应用题', '挑战模式']) {
        final text = find.text(label);
        expect(text, findsOneWidget);
        if (label != '数学练习\n一上') await tester.ensureVisible(text);
        await tester.pump();
        final paragraph = tester.renderObject<RenderParagraph>(text);
        expect(paragraph.didExceedMaxLines, isFalse, reason: label);
        expect(text.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
    });
  }

  testWidgets('册次只读展示：不再有年级网格与学期选择', (tester) async {
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setBackground(4, '下');
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await _pumpTab(tester, container: container);

    // 册次并入 AppBar 标题（中文数字简写），页内不再有册次卡片。
    expect(find.text('数学练习 · 四下'), findsOneWidget);
    // 页内已无学习背景入口与「选择练习」小标题：册次只在标题里告知，
    // 入口统一收在设置页（避免同一功能在页内另开一条路径）。
    expect(find.text('学习背景'), findsNothing);
    expect(find.text('选择练习'), findsNothing);
    // 旧的年级选择网格（6 张可选卡片）与学期按钮不复存在。
    expect(find.text('1 年级'), findsNothing);
    expect(find.text('6 年级'), findsNothing);
    expect(find.text('上学期'), findsNothing);
    expect(find.text('下学期'), findsNothing);
  });

  testWidgets('四类开关全开时显示四张卡片，顺序固定', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await _pumpTab(tester, container: container);

    for (final title in ['口算练习', '竖式计算', '应用题', '挑战模式']) {
      expect(find.text(title), findsOneWidget, reason: '缺少 $title 卡片');
    }
    // 默认纸面使用两列目录行，按行优先排列。
    final positions = [
      '口算练习',
      '竖式计算',
      '应用题',
      '挑战模式',
    ].map((t) => tester.getTopLeft(find.text(t))).toList();
    expect(positions.take(2).map((o) => o.dy).toSet(), hasLength(1));
    expect(positions.skip(2).map((o) => o.dy).toSet(), hasLength(1));
    expect(positions.first.dy, lessThan(positions.last.dy));
    expect(positions[0].dx, lessThan(positions[1].dx));
    expect(positions[2].dx, positions[0].dx);
    expect(positions[3].dx, positions[1].dx);
  });

  testWidgets('四套主题的数学入口保留各自列数与页面材质', (tester) async {
    final cases = [
      (subject: AppSubject.poem, rows: 1),
      (subject: AppSubject.math, rows: 2),
      (subject: AppSubject.candy, rows: 2),
      (subject: AppSubject.space, rows: 2),
    ];
    for (final testCase in cases) {
      final container = ProviderContainer();
      await _pumpTab(
        tester,
        container: container,
        size: const Size(914, 1200),
        theme: AppTheme.resolve(
          subject: testCase.subject,
          brightness: Brightness.light,
        ),
      );
      final positions = [
        '口算练习',
        '竖式计算',
        '应用题',
        '挑战模式',
      ].map((title) => tester.getTopLeft(find.text(title)).dy).toSet();
      expect(
        positions,
        hasLength(testCase.rows),
        reason: '${testCase.subject} 的入口列数',
      );
      expect(
        find.byType(AppTile),
        (testCase.subject == AppSubject.space ||
                testCase.subject == AppSubject.math)
            ? findsNWidgets(5)
            : findsNothing,
      );
      expect(find.text('练习卷识别'), findsOneWidget);
      final adventureRect = tester.getRect(find.byType(MathAdventureEntry));
      final worksheetRect = tester.getRect(
        find.ancestor(
          of: find.text('练习卷识别'),
          matching: find.byType(PracticeEntryCard),
        ),
      );
      expect(adventureRect.top, worksheetRect.top);
      expect(adventureRect.right, lessThanOrEqualTo(worksheetRect.left));
      expect(
        find.byType(ThemePagePanel),
        testCase.subject == AppSubject.candy ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      await drainHiveWritesForTesting(tester);
      container.dispose();
    }
  });

  testWidgets('按学习背景开关隐藏卡片', (tester) async {
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setKinds({
        MathEntryKind.arithmetic,
        MathEntryKind.challenge,
      });
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await _pumpTab(tester, container: container);

    expect(find.text('口算练习'), findsOneWidget);
    expect(find.text('挑战模式'), findsOneWidget);
    expect(find.text('竖式计算'), findsNothing);
    expect(find.text('应用题'), findsNothing);
  });

  testWidgets('改学习背景后口算页立即反映新册次（无需重启）', (tester) async {
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setBackground(1, '上');
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await _pumpTab(tester, container: container);
    expect(find.text('数学练习 · 一上'), findsOneWidget);

    // 经学习背景写入 —— 这是唯一的册次写入口。
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setBackground(3, '下');
    });
    container.invalidate(settingsRepositoryProvider);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.text('数学练习 · 三下'), findsOneWidget);
    expect(find.text('数学练习 · 一上'), findsNothing);
  });

  testWidgets('应用题与挑战卡片跳转到对应页面', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final probe = await _pumpTab(tester, container: container);

    await tester.tap(find.text('应用题'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(probe.pushed, contains(AppRoutes.wordProblemLibrary));
  });

  testWidgets('竖式在支持的册次与难度下进入练习', (tester) async {
    // 二年级上 + 中等难度：引擎支持竖式。
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setBackground(2, '上');
      await HiveBoxes.settings.put('math_difficulty', 'medium');
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final probe = await _pumpTab(tester, container: container);

    await tester.tap(find.text('竖式计算'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(probe.pushed, contains(AppRoutes.mathPractice));
    // 竖式经一次性请求传递，**不改常用偏好**（`mathPracticeModeProvider`
    // 反映的是设置在 Hive 里的偏好，本次点击不应写它）。
    final request = container.read(nextMathPracticeRequestProvider);
    expect(request, isNotNull);
    expect(request!.mode, ProblemMode.vertical);
    expect(request.grade, 2);
    expect(request.semester, '上');
  });

  testWidgets('竖式在不支持的册次下提示原因且不跳转', (tester) async {
    // 一年级上：引擎未开放竖式。
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setBackground(1, '上');
      await HiveBoxes.settings.put('math_difficulty', 'medium');
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final probe = await _pumpTab(tester, container: container);

    await tester.tap(find.text('竖式计算'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(probe.pushed, isEmpty, reason: '不可用时不应跳转');
    expect(find.textContaining('暂未开放竖式'), findsOneWidget);
  });

  testWidgets('竖式在简单难度下提示与难度相关的原因', (tester) async {
    // 二年级上本支持竖式，但简单难度把 modes 收窄为 findResult。
    await tester.runAsync(() async {
      await SettingsRepositorySeed.setBackground(2, '上');
      await HiveBoxes.settings.put('math_difficulty', 'easy');
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final probe = await _pumpTab(tester, container: container);

    await tester.tap(find.text('竖式计算'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(probe.pushed, isEmpty);
    expect(find.textContaining('难度不包含竖式'), findsOneWidget);
  });
}

/// 直接落 Hive 的种子写入（避免经 UI，测试关注的是读取侧行为）。
class SettingsRepositorySeed {
  const SettingsRepositorySeed._();

  static Future<void> setBackground(int grade, String semester) async {
    await HiveBoxes.settings.put('selected_grade', grade);
    await HiveBoxes.settings.put('selected_semester', semester);
  }

  static Future<void> setKinds(Set<MathEntryKind> kinds) async {
    await HiveBoxes.settings.put(
      'math_entry_kinds',
      encodeMathEntryKinds(kinds),
    );
  }
}
