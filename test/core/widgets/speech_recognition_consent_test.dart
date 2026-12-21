import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/speech_recognition_consent.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _Settings extends SettingsRepository {
  SpeechRecognitionMode mode = SpeechRecognitionMode.doubao;
  final approved = <SpeechRecognitionMode>{};
  @override
  SpeechRecognitionMode get speechRecognitionMode => mode;
  @override
  bool hasSpeechRecognitionConsent(SpeechRecognitionMode mode) =>
      approved.contains(mode);
  @override
  Future<void> approveSpeechRecognition(SpeechRecognitionMode mode) async {
    ParentAccessService.instance.assertAllowed();
    approved.add(mode);
  }
}

void main() {
  late _Settings settings;
  late int starts;
  Object? error;
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    settings = _Settings();
    starts = 0;
    error = null;
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<void> pump(
    WidgetTester tester, {
    ThemeData? theme,
    double scale = 1,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              try {
                if (await ensureSpeechRecognitionConsent(context, settings)) {
                  starts++;
                }
              } on Object catch (failure) {
                error = failure;
              }
            },
            child: const Text('录音'),
          ),
        ),
      ),
    ),
  );

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject/$brightness 窄屏横屏大字号可阅读和拒绝确认', (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        for (final size in [const Size(320, 640), const Size(640, 320)]) {
          tester.view.physicalSize = size;
          await pump(
            tester,
            theme: AppTheme.resolve(subject: subject, brightness: brightness),
            scale: 2,
          );
          await tester.tap(find.text('录音'));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.byType(AlertDialog), findsOneWidget);
          final button = find.widgetWithText(TextButton, '暂不使用');
          expect(tester.getRect(button).bottom, lessThanOrEqualTo(size.height));
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(settings.approved, isEmpty);
          expect(starts, 0);
          expect(error, isNull);
          expect(tester.takeException(), isNull);
        }
      });
    }
  }

  testWidgets('首次显示目的地，拒绝不启动；同意后只复用同一服务的确认', (tester) async {
    await pump(tester);
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    expect(find.text('允许使用豆包输入法识别录音？'), findsOneWidget);
    expect(find.textContaining('字节跳动'), findsOneWidget);
    expect(find.textContaining('AI 助手语音输入'), findsOneWidget);
    expect(starts, 0);
    await tester.tap(find.text('暂不使用'));
    await tester.pumpAndSettle();
    expect(starts, 0);
    expect(settings.approved, isEmpty);
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(starts, 1);
    expect(settings.approved, {SpeechRecognitionMode.doubao});
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    expect(starts, 2);
    expect(find.byType(AlertDialog), findsNothing);
    settings.mode = SpeechRecognitionMode.wetype;
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    expect(find.text('允许使用微信输入法识别录音？'), findsOneWidget);
    expect(starts, 2);
    await tester.tap(find.text('暂不使用'));
    await tester.pumpAndSettle();
    expect(error, isNull);
  });

  testWidgets('弹窗期间切换模式，旧确认不保存也不启动新模式', (tester) async {
    await pump(tester);
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    settings.mode = SpeechRecognitionMode.wetype;
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(starts, 0);
    expect(settings.approved, isEmpty);
  });

  testWidgets('家长锁定使待确认失效，离线模式无需在线确认', (tester) async {
    await pump(tester);
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    lockParentForTesting();
    await tester.tap(find.text('同意并继续'));
    await tester.pumpAndSettle();
    expect(error, isA<ParentAccessDenied>());
    expect(settings.approved, isEmpty);
    expect(starts, 0);
    settings.mode = SpeechRecognitionMode.offline;
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    expect(starts, 1);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('未解锁的家长先验证 PIN，取消验证不能进入服务确认', (tester) async {
    lockParentForTesting();
    await pump(tester);
    await tester.tap(find.text('录音'));
    await tester.pumpAndSettle();
    expect(find.text('允许使用豆包输入法识别录音？'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(settings.approved, isEmpty);
    expect(starts, 0);
  });
}
