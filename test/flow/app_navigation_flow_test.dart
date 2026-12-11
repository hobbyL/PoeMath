// test/flow/app_navigation_flow_test.dart
//
// 流程测试：App 启动 → Tab 导航 → 首页内容验证。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:poemath/app.dart';
import 'package:poemath/features/chinese/chinese_tab_page.dart';
import 'package:poemath/features/english/english_tab_page.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/math/math_tab_page.dart';
import 'package:poemath/features/profile/profile_page.dart';
import 'package:poemath/features/shell/main_shell.dart';

import '../helpers/hive_test_helper.dart';

Finder _bottomBarItem(String label) {
  return find.descendant(
    of: find.byType(NavigationBar),
    matching: find.text(label),
  );
}

/// 当前高亮的 tab 下标。
///
/// 这是「路由真的跳了」的可观测证据：`MainShell` 的 `selectedIndex` 由
/// `_indexFromRoute(context)` 从真实 GoRouter 路径推导，而非自己存 state。
/// 所以断言它 == 预期值，等价于断言 `context.go(...)` 生效。
int _selectedTab(WidgetTester tester) {
  return tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;
}

void main() {
  setUp(() async {
    await setUpHiveForTesting();
  });

  tearDown(() async {
    await tearDownHiveForWidgetTesting();
  });

  testWidgets('App 启动后 5 个 Tab 均可切换', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(const ProviderScope(child: App()));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    // 消耗 MainShell IndexedStack 中所有 tab 的 flutter_animate 入场动画
    await tester.pump(const Duration(seconds: 3));

    expect(find.byType(MainShell), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);

    // 伪测试回归：本用例原先只在循环后断言 `takeException(), isNull`，
    // 把 `MainShell._switch` 改成空函数（彻底不跳转）照样全绿 ——
    // 标题承诺的「均可切换」完全没被验证。现在逐个断言高亮下标。
    expect(_selectedTab(tester), 0, reason: '启动应停在首页 tab');

    const expectedIndex = <String, int>{
      '语文': 1,
      '数学': 2,
      '英语': 3,
      '我的': 4,
      '首页': 0,
    };
    const pages = [
      HomePage,
      ChineseTabPage,
      MathTabPage,
      EnglishTabPage,
      ProfilePage,
    ];
    for (final entry in expectedIndex.entries) {
      if (entry.key == '语文') {
        Focus.of(tester.element(_bottomBarItem(entry.key))).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      } else {
        await tester.tap(_bottomBarItem(entry.key));
      }
      await tester.pump();
      await tester.pump();
      final pageContext = tester.element(find.byType(pages[entry.value]));
      expect(
        ModalRoute.of(pageContext)!.animation!.value,
        1,
        reason: '切换底部栏目后应立即可见，不等待整页淡入转场',
      );
      // 首页待打卡区持续流动，不以全局动画静止作为导航完成条件。
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(pages[entry.value]), findsOneWidget);
      expect(
        _selectedTab(tester),
        entry.value,
        reason: '点击「${entry.key}」后应切到下标 ${entry.value}',
      );
      for (final label in ['首页', '语文', '数学', '英语', '我的']) {
        final labelContext = tester.element(_bottomBarItem(label));
        final style = DefaultTextStyle.of(labelContext).style
            .merge(tester.widget<Text>(_bottomBarItem(label)).style);
        final selected = label == entry.key;
        final colors = Theme.of(labelContext).colorScheme;
        expect(
          style.color,
          selected ? colors.primary : colors.onSurfaceVariant,
        );
        expect(style.fontWeight, selected ? FontWeight.w700 : FontWeight.w400);
        expect(
          style.fontSize,
          Theme.of(labelContext).textTheme.labelMedium!.fontSize,
        );
        final tab = find.byKey(ValueKey('navigation-tab-$label'));
        final buttonFinder = find.descendant(
          of: tab,
          matching: find.byType(TextButton),
        );
        final button = tester.widget<TextButton>(buttonFinder);
        expect(button.style!.backgroundColor!.resolve({}), Colors.transparent);
        final bounds = tester.getRect(buttonFinder);
        final labelBounds = tester.getRect(_bottomBarItem(label));
        final icon = find.descendant(of: tab, matching: find.byType(Icon));
        final iconBounds = tester.getRect(icon);
        if (iconBounds.bottom <= labelBounds.top) {
          expect(iconBounds.center.dx, closeTo(labelBounds.center.dx, 0.1));
        } else {
          expect(iconBounds.center.dy, closeTo(labelBounds.center.dy, 0.1));
          expect(iconBounds.right, lessThan(labelBounds.left));
        }
        expect(bounds.height, greaterThanOrEqualTo(44));
        expect(bounds.contains(iconBounds.topLeft), isTrue);
        expect(bounds.contains(labelBounds.bottomRight), isTrue);
      }
    }

    expect(tester.takeException(), isNull);
    // 消耗剩余 flutter_animate 计时器
    await tester.pump(const Duration(seconds: 2));

    // 排空 Hive 写链，否则 tearDown 的 Hive.close() 在 fake 时钟下永不返回。
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('首页显示目标入口，滚动后显示快捷入口', (tester) async {
    try {
      await tester.pumpWidget(const ProviderScope(child: App()));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      // 消耗 MainShell IndexedStack 中所有 tab 的 flutter_animate 入场动画
      await tester.pump(const Duration(seconds: 3));

      expect(find.text('今日学习目标 · 完成后可打卡'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '去学诗词 0/4'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('背诗词'),
        250,
        scrollable: find.descendant(
          of: find.byType(HomePage),
          matching: find.byType(Scrollable),
        ),
      );
      // 快捷入口保留在今日行动之后。
      expect(find.text('背诗词'), findsOneWidget);
      expect(find.text('做口算'), findsOneWidget);
      expect(find.text('查公式'), findsOneWidget);
      expect(find.text('错题本'), findsOneWidget);
    } finally {
      // 即使上方断言失败，也要结束异步 Hive 写入，避免 teardown 超时遮住根因。
      try {
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        await drainHiveWritesForTesting(tester);
      }
    }
  });
}
