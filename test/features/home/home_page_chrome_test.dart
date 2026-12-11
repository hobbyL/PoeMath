import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/home_check_in_header.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart' as poem;

import '../../helpers/day_key_override.dart';
import '../../helpers/hive_test_helper.dart';

final _background = find.byKey(const ValueKey('home-check-in-background'));

Future<void> _pump(
  WidgetTester tester, {
  Size size = const Size(411, 914),
  double textScale = 1,
  EdgeInsets safeInsets = const EdgeInsets.only(top: 32),
  bool pageAnimations = false,
  bool reduceMotion = false,
  bool accessibleNavigation = false,
  bool checkedIn = false,
  int streak = 0,
  UserStats? stats,
  int learnedPoems = 0,
  int dueReviews = 0,
  ThemeData? theme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        staticDayKeyOverride(),
        streakProvider.overrideWithValue(streak),
        isCheckedInProvider.overrideWithValue(checkedIn),
        if (stats != null) userStatsProvider.overrideWithValue(stats),
        poem.learnedCountProvider.overrideWithValue(learnedPoems),
        poem.dueReviewCountProvider.overrideWithValue(dueReviews),
      ],
      child: MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: safeInsets,
            viewPadding: safeInsets,
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
            accessibleNavigation: accessibleNavigation,
          ),
          child: PageAnimationScope(enabled: pageAnimations, child: child!),
        ),
        home: const HomePage(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(seconds: 1));
  // 在断言之前排空初始化写链，失败时也不会使 Hive tearDown 挂起。
  await drainHiveWritesForTesting(tester);
  // 待打卡背景持续流动，固定帧推进只等待入场与异步数据完成。
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUp(() async {
    await setUpHiveForTesting();
  });

  tearDown(() async {
    await tearDownHiveForTesting();
  });

  for (final preset in AppSubject.values) {
    for (final (size, scale) in [
      (const Size(411, 914), 1.0),
      (const Size(320, 640), 1.0),
      (const Size(320, 640), 2.0),
      (const Size(914, 411), 1.0),
      (const Size(640, 320), 1.0),
      (const Size(914, 411), 2.0),
      (const Size(640, 320), 2.0),
    ]) {
      testWidgets('四主题共用宣纸页头排列且正文可见：$preset/$size/$scale', (tester) async {
        final landscape = size.width > size.height;
        await _pump(
          tester,
          size: size,
          textScale: scale,
          safeInsets: landscape
              ? const EdgeInsets.only(left: 32, right: 24)
              : const EdgeInsets.only(top: 32),
          streak: 3650,
          reduceMotion: true,
          theme: AppTheme.resolve(
            subject: preset,
            brightness: Brightness.light,
          ),
        );
        expect(tester.takeException(), isNull);
        final header = tester.getRect(_background);
        if (preset == AppSubject.candy || preset == AppSubject.space) {
          final art = find.byKey(const ValueKey('hero-theme-illustration'));
          expect(art, findsOneWidget);
          final artBounds = tester.getRect(art);
          expect(artBounds.height, greaterThan(0));
          expect(header.contains(artBounds.center), isTrue);
          expect(artBounds.height, lessThanOrEqualTo(header.height));
        }
        final content = tester.getRect(
          find.byKey(const ValueKey('home-check-in-content')),
        );
        final summary = tester.getRect(
          find.byKey(const ValueKey('home-check-in-summary')),
        );
        final actionGroup = tester.getRect(
          find.byKey(const ValueKey('home-check-in-actions')),
        );
        expect(
          header.height,
          lessThanOrEqualTo(landscape ? 200 : size.height / 2),
          reason:
              'header=$header, content=$content, summary=$summary, action=$actionGroup',
        );
        final calendar = find.byKey(const ValueKey('home-check-in-calendar'));
        final calendarRect = tester.getRect(calendar);
        final calendarGlyph = tester.getRect(
          find.descendant(
            of: calendar,
            matching: find.byIcon(Icons.calendar_month_outlined),
          ),
        );
        final streakValue = tester.getRect(
          find.byKey(const ValueKey('home-check-in-streak-value')),
        );
        expect(
          calendarRect.right,
          lessThanOrEqualTo(streakValue.left),
          reason:
              'calendar=$calendarRect, streak=$streakValue, content=$content, '
              'summary=$summary, action=$actionGroup',
        );
        expect(
          streakValue.left - calendarGlyph.right,
          closeTo(SpacingTokens.sm, 0.1),
        );
        expect(find.text('打卡日历'), findsNothing);
        expect(
          content.center.dx,
          closeTo(header.center.dx + (landscape ? 4 : 0), 1),
        );
        expect(summary.left, closeTo(content.left, 1));
        if (landscape || (size.width >= 360 && scale == 1)) {
          expect(actionGroup.left, greaterThan(summary.right));
          expect(actionGroup.right, closeTo(content.right, 1));
          expect(actionGroup.center.dy, closeTo(summary.center.dy, 1));
        } else {
          expect(actionGroup.top, greaterThan(summary.bottom));
          expect(actionGroup.center.dx, closeTo(content.center.dx, 1));
        }
        final goalTitle = tester.getRect(find.text('今日学习目标 · 完成后可打卡'));
        // 预留底部导航后仍能看见目标区域；大字号标题允许自然换行。
        expect(
          goalTitle.top + (scale > 1 ? 54 : goalTitle.height),
          lessThan(size.height - 80),
          reason:
              '页头 $header，目标 $goalTitle，打卡摘要 '
              '${tester.getRect(find.byKey(const ValueKey('home-check-in-summary')))}',
        );
        final button = find.byType(FilledButton);
        expect(button.hitTestable(), findsOneWidget);
        expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
        expect(find.text('3650'), findsOneWidget);
      });
    }
    for (final landscape in [false, true]) {
      for (final reduced in [false, true]) {
        testWidgets('四主题首页连续下拉回弹并可向上滚动：$preset/$landscape/$reduced', (
          tester,
        ) async {
          await _pump(
            tester,
            size: landscape ? const Size(914, 411) : const Size(411, 640),
            safeInsets: landscape
                ? EdgeInsets.zero
                : const EdgeInsets.only(top: 32),
            reduceMotion: reduced,
            theme: AppTheme.resolve(
              subject: preset,
              brightness: Brightness.light,
            ),
          );
          final before = tester.getRect(_background);
          final scroll = tester.state<ScrollableState>(
            find.byType(Scrollable).first,
          );
          final buttonSize = tester.getSize(find.byType(FilledButton));
          final gesture = await tester.startGesture(const Offset(100, 90));
          for (var step = 0; step < 4; step++) {
            await gesture.moveBy(const Offset(0, 40));
            await tester.pump(const Duration(milliseconds: 16));
          }
          if (reduced) {
            expect(scroll.position.pixels, 0);
            expect(tester.getRect(_background), before);
          } else {
            expect(scroll.position.pixels, lessThan(-30));
            expect(
              tester.getRect(_background).height,
              greaterThan(before.height + 30),
            );
            expect(tester.getRect(_background).top, closeTo(0, .01));
          }
          expect(tester.getSize(find.byType(FilledButton)), buttonSize);
          await gesture.up();
          await tester.pump();
          await tester.pump(const Duration(seconds: 2));
          await tester.pump();
          expect(scroll.position.pixels, closeTo(0, .01));
          expect(tester.getRect(_background), before);
          await tester.dragFrom(const Offset(100, 180), const Offset(0, -150));
          await tester.pump(const Duration(milliseconds: 16));
          expect(scroll.position.pixels, greaterThan(30));
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('首页状态栏透明衔接卡片，滚动后图标适配正文：$subject/$brightness', (tester) async {
        await _pump(
          tester,
          size: const Size(411, 400),
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
        );
        void expectStatusBar(Brightness icons) {
          final style = tester.binding.renderViews.first.debugLayer!
              .find<SystemUiOverlayStyle>(const Offset(205, 16));
          expect(style?.statusBarColor, Colors.transparent);
          expect(style?.systemStatusBarContrastEnforced, isFalse);
          expect(style?.statusBarIconBrightness, icons);
          expect(
            style?.statusBarBrightness,
            icons == Brightness.light ? Brightness.dark : Brightness.light,
          );
        }

        expect(tester.getTopLeft(_background), Offset.zero);
        final foreground = AnimatedHeroColors(
          AppTheme.resolve(subject: subject, brightness: brightness),
        ).foreground;
        final headerIcons = foreground.computeLuminance() > .5
            ? Brightness.light
            : Brightness.dark;
        expectStatusBar(headerIcons);
        final scroll = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scroll.position.jumpTo(tester.getSize(_background).height);
        await tester.pump();
        expectStatusBar(
          brightness == Brightness.dark ? Brightness.light : Brightness.dark,
        );
        scroll.position.jumpTo(0);
        await tester.pump();
        expectStatusBar(headerIcons);
      });
    }
  }

  testWidgets('复习卡片后滚动到视口底部，不留多余占位', (tester) async {
    await _pump(tester, dueReviews: 1);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    const review = ValueKey('home-review-reminder');
    expect(find.byKey(review), findsOneWidget);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    final viewport = tester.getRect(find.byType(SingleChildScrollView).first);
    final card = tester.getRect(find.byKey(review));
    expect(viewport.bottom - card.bottom, lessThanOrEqualTo(SpacingTokens.lg));
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶部背景贴边、前景避开状态栏，不重复应用名', (tester) async {
    await _pump(tester);

    expect(find.byType(AppBar), findsNothing);
    // 应用名只在 AppBar 里出现过，去掉后全树不应再有。
    expect(find.text('韵算'), findsNothing);
    final background = tester.getRect(_background);
    expect(background.topLeft, Offset.zero);
    expect(background.right, 411);
    expect(background.height, lessThanOrEqualTo(240));
    expect(tester.getTopLeft(find.text('今日待打卡')).dy, greaterThan(32));
    final card = tester.widget<ColoredCard>(
      find.descendant(of: _background, matching: find.byType(ColoredCard)),
    );
    expect(card.borderRadius, BorderRadius.zero);
    expect(card.boxShadow, isNull);
    expect(
      tester.getCenter(find.byKey(const ValueKey('home-check-in-actions'))).dy,
      closeTo(
        tester
            .getCenter(find.byKey(const ValueKey('home-check-in-summary')))
            .dy,
        .01,
      ),
    );
  });

  testWidgets('三项累计统计位于今日目标之后，独立于顶部打卡区', (tester) async {
    await _pump(
      tester,
      learnedPoems: 12,
      stats: UserStats(
        profileId: 'default',
        poemsLearned: 99,
        mathTotalProblems: 456,
        totalStars: 789,
      ),
    );
    for (final (label, value) in [
      ('已学诗词', '12'),
      ('数学做题', '456'),
      ('总星星', '789'),
    ]) {
      expect(find.text(label), findsOneWidget);
      expect(find.text(value), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(StatOverviewCard),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(HomeCheckInHeader),
        ),
        findsNothing,
      );
      expect(
        tester
            .getRect(_background)
            .contains(tester.getCenter(find.text(label))),
        isFalse,
      );
    }
  });

  testWidgets('等级徽章显示在打卡卡片内，与打卡状态同一行', (tester) async {
    await _pump(tester);

    // 默认等级名（未学习时 level == 0）。
    final defaultLevel = UserStats(profileId: 'default').levelName;
    expect(defaultLevel, UserStats.levelNames.first);
    expect(find.text(defaultLevel), findsOneWidget);

    // 徽章与「今日待打卡」在同一张卡片内 —— 断言两者的纵向中心接近，
    // 而不是只断言「都存在于树上」。
    final badge = tester.getCenter(find.text(defaultLevel));
    final status = tester.getCenter(find.text('今日待打卡'));
    expect((badge.dy - status.dy).abs(), lessThan(20));

    // 背景独立拉伸，徽章和状态在同一个前景区域。
    expect(
      find.ancestor(
        of: find.text(defaultLevel),
        matching: find.byType(HomeCheckInHeader),
      ),
      findsOneWidget,
    );
  });

  for (final pageAnimations in [true, false]) {
    testWidgets('下拉与回弹时信息和按钮随卡片高度保持居中：$pageAnimations', (tester) async {
      await _pump(tester, pageAnimations: pageAnimations);
      final before = tester.getRect(_background);
      final statusSize = tester.getSize(find.text('今日待打卡'));
      final button = find.byType(FilledButton);
      final buttonSize = tester.getSize(button);
      final summary = find.byKey(const ValueKey('home-check-in-summary'));
      final summaryRect = tester.getRect(summary);
      final content = find.byKey(const ValueKey('home-check-in-content'));
      final contentSize = tester.getSize(content);
      final safeTop = MediaQuery.paddingOf(
        tester.element(find.byType(HomePage)),
      ).top;
      void expectCentered() {
        final background = tester.getRect(_background);
        // 屏幕状态栏之外的可用背景区域，上下留白应相等。
        final contentCenter =
            (background.top + safeTop + background.bottom) / 2;
        expect(tester.getCenter(content).dy, closeTo(contentCenter, .01));
        expect(
          tester
              .getCenter(find.byKey(const ValueKey('home-check-in-actions')))
              .dy,
          closeTo(tester.getCenter(summary).dy, .01),
        );
        expect(tester.getSize(content), contentSize);
        expect(tester.getSize(summary), summaryRect.size);
        expect(tester.getSize(button), buttonSize);
      }

      expectCentered();
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      final gesture = await tester.startGesture(before.center);
      await gesture.moveBy(const Offset(0, 60));
      await tester.pump(const Duration(milliseconds: 16));
      expectCentered();
      await gesture.moveBy(const Offset(0, 140));
      await tester.pump(const Duration(milliseconds: 16));
      final pulled = tester.getRect(_background);
      expect(scroll.position.pixels, lessThan(-30));
      expect(pulled.top, closeTo(0, .01));
      expect(pulled.left, lessThanOrEqualTo(0));
      expect(pulled.right, greaterThanOrEqualTo(411));
      expect(pulled.height, greaterThan(before.height + 30));
      expect(tester.getSize(find.text('今日待打卡')), statusSize);
      expect(tester.getTopLeft(summary).dy, greaterThan(summaryRect.top));
      expectCentered();
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expectCentered();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      final restored = tester.getRect(_background);
      expect(restored.top, closeTo(before.top, .01));
      expect(restored.size, before.size);
      expect(scroll.position.pixels, closeTo(0, .01));
      expect(tester.getTopLeft(summary).dy, closeTo(summaryRect.top, .01));
      expectCentered();
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('上滑时下方内容覆盖慢速上移的背景，后续模块可达', (tester) async {
    await _pump(tester);
    SystemUiOverlayStyle? statusBarStyle() => tester
        .binding
        .renderViews
        .first
        .debugLayer!
        .find<SystemUiOverlayStyle>(const Offset(205, 16));
    expect(statusBarStyle()?.statusBarIconBrightness, Brightness.dark);
    final before = tester.getRect(_background);
    final summary = find.byKey(const ValueKey('home-check-in-summary'));
    final summaryBefore = tester.getTopLeft(summary);
    final goalBefore = tester.getTopLeft(find.text('今日学习目标 · 完成后可打卡'));
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    scroll.position.jumpTo(120);
    await tester.pump();
    final after = tester.getRect(_background);
    expect(before.top - after.top, greaterThan(0));
    expect(before.top - after.top, lessThan(120));
    expect(summaryBefore.dy - tester.getTopLeft(summary).dy, closeTo(120, .01));
    expect(
      goalBefore.dy - tester.getTopLeft(find.text('今日学习目标 · 完成后可打卡')).dy,
      closeTo(120, .01),
    );
    // 内容已抵达状态栏，视差背景仍在其后方：前方的浅底必须接管图标颜色。
    scroll.position.jumpTo(before.height);
    await tester.pump();
    expect(tester.getRect(_background).bottom, greaterThan(32));
    expect(statusBarStyle()?.statusBarIconBrightness, Brightness.dark);
    await tester.ensureVisible(find.text('快捷入口'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('快捷入口').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('无障碍导航下仅按减少动态效果偏好控制拉伸：$reduceMotion', (tester) async {
      await _pump(
        tester,
        reduceMotion: reduceMotion,
        accessibleNavigation: true,
      );
      final before = tester.getRect(_background);
      final gesture = await tester.startGesture(tester.getCenter(_background));
      await gesture.moveBy(const Offset(0, 180));
      await tester.pump();
      if (reduceMotion) {
        expect(tester.getRect(_background), before);
      } else {
        expect(tester.getRect(_background).height, greaterThan(before.height));
      }
      await gesture.up();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(tester.getRect(_background).height, closeTo(before.height, .01));
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      expect(scroll.position.pixels, closeTo(0, .01));
      scroll.position.jumpTo(100);
      await tester.pump();
      if (reduceMotion) {
        expect(tester.getTopLeft(_background).dy, -100);
      } else {
        expect(tester.getTopLeft(_background).dy, greaterThan(-100));
        expect(tester.binding.hasScheduledFrame, isTrue);
      }
    });
  }

  for (final size in [
    const Size(320, 640),
    const Size(411, 914),
    const Size(914, 411),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('窄屏/横屏与大字号保持安全区、内容完整和按钮可达：$size × $scale', (tester) async {
        final landscape = size.width > size.height;
        final safe = landscape
            ? const EdgeInsets.only(left: 32, right: 24)
            : const EdgeInsets.only(top: 32);
        await _pump(
          tester,
          size: size,
          textScale: scale,
          safeInsets: safe,
          streak: 3650,
          learnedPoems: 123,
          stats: UserStats(
            profileId: 'default',
            mathTotalProblems: 23456,
            totalStars: 7890,
          ),
        );
        expect(tester.takeException(), isNull, reason: '首页初始布局不应溢出');
        final status = tester.getRect(find.text('今日待打卡'));
        final streak = tester.getRect(find.text('3650'));
        final button = find.byType(FilledButton);
        final rect = tester.getRect(button);
        for (final area in [status, streak, rect]) {
          expect(area.left, greaterThanOrEqualTo(safe.left));
          expect(area.right, lessThanOrEqualTo(size.width - safe.right));
          expect(area.top, greaterThanOrEqualTo(safe.top));
        }
        expect(rect.width, greaterThanOrEqualTo(44));
        expect(rect.height, greaterThanOrEqualTo(44));
        expect(button.hitTestable(), findsOneWidget);
        if (landscape || (size.width >= 360 && scale == 1)) {
          expect(
            tester
                .getCenter(find.byKey(const ValueKey('home-check-in-actions')))
                .dy,
            closeTo(
              tester
                  .getCenter(
                    find.byKey(const ValueKey('home-check-in-summary')),
                  )
                  .dy,
              .01,
            ),
          );
        } else {
          expect(
            rect.top,
            greaterThanOrEqualTo(
              tester
                  .getRect(find.byKey(const ValueKey('home-check-in-summary')))
                  .bottom,
            ),
          );
        }
        expect(tester.getRect(_background).width, size.width);
        await tester.ensureVisible(find.text('快捷入口'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('快捷入口').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('已打卡状态在新背景中保留，等级和连续天数完整', (tester) async {
    await _pump(tester, checkedIn: true, streak: 12);
    expect(find.text('今日已打卡 ✓'), findsOneWidget);
    expect(find.text('12'), findsOneWidget);
    expect(find.text(UserStats.levelNames.first), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '打卡'), findsNothing);
    expect(find.byIcon(Icons.check_circle_rounded), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
