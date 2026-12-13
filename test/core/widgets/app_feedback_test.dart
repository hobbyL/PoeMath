import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/widgets/app_feedback.dart';

void main() {
  testWidgets('提示出现在状态栏安全区下方的顶部中间', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 800);
    await tester.pumpWidget(
      _app(
        child: _Trigger(
          onTap: (context) =>
              AppFeedback.show(context, '已保存', kind: AppFeedbackKind.success),
        ),
      ),
    );

    await tester.tap(find.text('Show feedback'));
    await tester.pump();

    final rect = tester.getRect(find.byKey(_toastKey));
    expect(rect.top, greaterThanOrEqualTo(SpacingTokens.sm + 24));
    expect(rect.center.dx, closeTo(160, 1));
    expect(find.text('已保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('新的提示替换旧提示并重新计时', (tester) async {
    var messageIndex = 0;
    await tester.pumpWidget(
      _app(
        child: _Trigger(
          onTap: (context) => AppFeedback.show(
            context,
            messageIndex++ == 0 ? '第一条提示' : '第二条提示',
            kind: AppFeedbackKind.info,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show feedback'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Show feedback'));
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 1500));
    expect(find.text('第一条提示'), findsNothing);
    expect(find.text('第二条提示'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.byKey(_toastKey), findsNothing);
  });

  testWidgets('没有动作的顶部提示不拦截下方点击', (tester) async {
    var backgroundTaps = 0;
    await tester.pumpWidget(
      _app(
        child: _Trigger(
          backgroundTap: () => backgroundTaps++,
          onTap: (context) =>
              AppFeedback.show(context, '操作已完成', kind: AppFeedbackKind.success),
        ),
      ),
    );

    await tester.tap(find.text('Show feedback'));
    await tester.pump();
    backgroundTaps = 0;
    await tester.tap(find.byKey(_toastKey), warnIfMissed: false);

    expect(backgroundTaps, 1);
    expect(find.byKey(_toastKey), findsOneWidget);
  });

  testWidgets('带动作的提示只执行一次并关闭', (tester) async {
    var actionCount = 0;
    await tester.pumpWidget(
      _app(
        child: _Trigger(
          onTap: (context) => AppFeedback.show(
            context,
            '草稿保存失败，当前笔迹仍保留',
            kind: AppFeedbackKind.error,
            action: AppFeedbackAction(
              label: '重试',
              onPressed: () => actionCount++,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show feedback'));
    await tester.pump();
    await tester.tap(find.byKey(_toastKey));
    await tester.pump();

    expect(actionCount, 1);
    expect(find.byKey(_toastKey), findsNothing);
  });

  testWidgets('四主题、明暗模式和双倍字号下窄屏文案均不溢出', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 800);

    for (final preset in AppSubject.values) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.resolve(subject: preset, brightness: brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: AppFeedbackHost(child: child!),
            ),
            home: _Trigger(
              onTap: (context) => AppFeedback.show(
                context,
                '同步失败：云端内容暂时无法读取，你的本地数据和编辑内容仍然保留，请检查网络后重试。',
                kind: AppFeedbackKind.error,
              ),
            ),
          ),
        );
        await tester.tap(find.text('Show feedback'));
        await tester.pump();

        final rect = tester.getRect(find.byKey(_toastKey));
        expect(
          rect.left,
          greaterThanOrEqualTo(0),
          reason: '$preset/$brightness',
        );
        expect(
          rect.right,
          lessThanOrEqualTo(320),
          reason: '$preset/$brightness',
        );
        expect(tester.takeException(), isNull, reason: '$preset/$brightness');
      }
    }
  });

  testWidgets('反馈文案使用动态 live region 语义', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      _app(
        child: _Trigger(
          onTap: (context) => AppFeedback.show(
            context,
            '连接失败，请重试',
            kind: AppFeedbackKind.error,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Show feedback'));
    await tester.pump();

    expect(
      tester.getSemantics(find.text('连接失败，请重试')).flagsCollection.isLiveRegion,
      isTrue,
    );
    semantics.dispose();
  });
}

const _toastKey = ValueKey<String>('app-feedback-toast');

Widget _app({required Widget child}) => MaterialApp(
  theme: AppTheme.resolve(
    subject: AppSubject.poem,
    brightness: Brightness.light,
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      padding: const EdgeInsets.only(top: 24),
      viewPadding: const EdgeInsets.only(top: 24),
    ),
    child: AppFeedbackHost(child: child!),
  ),
  home: child,
);

class _Trigger extends StatelessWidget {
  const _Trigger({required this.onTap, this.backgroundTap});

  final void Function(BuildContext context) onTap;
  final VoidCallback? backgroundTap;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: backgroundTap,
      child: Center(
        child: TextButton(
          onPressed: () => onTap(context),
          child: const Text('Show feedback'),
        ),
      ),
    ),
  );
}
