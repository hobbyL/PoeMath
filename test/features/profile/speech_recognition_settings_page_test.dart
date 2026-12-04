import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/tencent_asr_client.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/profile/speech_recognition_settings_page.dart';

import '../../helpers/streaming_speech_fake.dart';

final class _FakeSettingsRepository extends SettingsRepository {
  @override
  bool hasSpeechRecognitionConsent(SpeechRecognitionMode mode) => true;

  TencentAsrCredentials? _credentials;
  bool _verified = false;
  bool _preferRealtime = false;
  SpeechRecognitionMode _mode = SpeechRecognitionMode.tencent;
  DateTime? _verifiedAt;
  int verifyCalls = 0;
  int invalidateCalls = 0;
  Completer<void>? loadGate;
  Object? loadError;
  int snapshotLoadCalls = 0;
  int modeSaveCalls = 0;
  Object? preferenceSaveError;

  @override
  DateTime? get tencentAsrVerifiedAt => _verifiedAt;

  @override
  SpeechRecognitionMode get speechRecognitionMode => _mode;

  @override
  Future<void> setSpeechRecognitionMode(SpeechRecognitionMode mode) async {
    modeSaveCalls++;
    _mode = mode;
  }

  @override
  Future<void> saveTencentAsrCredentials({
    required String secretId,
    required String secretKey,
  }) async {
    final changed =
        _credentials?.secretId != secretId ||
        _credentials?.secretKey != secretKey;
    _credentials = TencentAsrCredentials(
      secretId: secretId,
      secretKey: secretKey,
      appId: changed ? '' : _credentials?.appId ?? '',
    );
    if (changed) {
      _preferRealtime = false;
      await invalidateTencentAsrVerification();
    }
  }

  @override
  Future<void> saveTencentAsrAppId(String appId) async {
    final current = _credentials!;
    _credentials = TencentAsrCredentials(
      secretId: current.secretId,
      secretKey: current.secretKey,
      appId: appId.trim(),
    );
    if (appId.trim().isEmpty) _preferRealtime = false;
    if (current.appId != appId.trim()) await invalidateTencentAsrVerification();
  }

  @override
  Future<void> setTencentAsrPreferRealtime(bool value) async {
    final error = preferenceSaveError;
    if (error != null) throw error;
    _preferRealtime = value && _credentials?.hasRealtimeCredentials == true;
  }

  @override
  Future<TencentAsrCredentials?> readTencentAsrCredentials() async {
    return _credentials;
  }

  @override
  Future<SpeechRecognitionSettingsState> loadSpeechRecognitionSettings() async {
    return _currentSettings;
  }

  @override
  Future<SpeechRecognitionSettingsSnapshot>
  loadSpeechRecognitionSettingsSnapshot() async {
    snapshotLoadCalls++;
    await loadGate?.future;
    final error = loadError;
    if (error != null) throw error;
    return SpeechRecognitionSettingsSnapshot(
      credentials: _credentials,
      settings: _currentSettings,
    );
  }

  SpeechRecognitionSettingsState get _currentSettings {
    return SpeechRecognitionSettingsState(
      hasCredentials: _credentials != null,
      isVerified: _verified,
      verifiedAt: _verifiedAt,
      preferRealtime: _preferRealtime,
      mode: _mode,
    );
  }

  @override
  Future<void> markTencentAsrCredentialsVerified({
    required TencentAsrCredentials testedCredentials,
    DateTime? verifiedAt,
  }) async {
    verifyCalls++;
    if (_credentials?.secretId != testedCredentials.secretId ||
        _credentials?.secretKey != testedCredentials.secretKey) {
      throw StateError('credentials changed');
    }
    _verified = true;
    // 固定时间戳：真实 `DateTime.now()` 会让「验证时间」文案随执行时刻
    // 变化（跨零点/跨时区运行），断言无法稳定。调用方显式传入时以传入
    // 值为准，未传入则用本固定值。
    _verifiedAt = verifiedAt ?? DateTime(2026, 10, 13, 9, 30);
  }

  @override
  Future<void> invalidateTencentAsrVerification() async {
    invalidateCalls++;
    _verified = false;
    _verifiedAt = null;
  }

  @override
  Future<void> deleteTencentAsrCredentials() async {
    _credentials = null;
    _preferRealtime = false;
    await invalidateTencentAsrVerification();
  }
}

final class _FakeOfflineModelManager implements OfflineAsrModelManager {
  final StreamController<OfflineAsrModelState> _states =
      StreamController.broadcast();
  OfflineAsrModelState _state = const OfflineAsrModelState(
    phase: OfflineAsrModelPhase.ready,
  );
  bool ready = true;
  int installCalls = 0;
  int deleteCalls = 0;
  int cancelCalls = 0;

  void emitState(OfflineAsrModelState state) {
    _state = state;
    _states.add(state);
  }

  @override
  OfflineAsrModelState get state => _state;

  @override
  Stream<OfflineAsrModelState> get stateChanges => _states.stream;

  @override
  Future<String> get modelDirectoryPath async => '/test/model';

  @override
  Future<bool> isReady() async => ready;

  @override
  Future<void> downloadAndInstall() async {
    installCalls++;
    ready = true;
    _state = const OfflineAsrModelState(phase: OfflineAsrModelPhase.ready);
    _states.add(_state);
  }

  @override
  Future<void> deleteModel() async {
    deleteCalls++;
    ready = false;
    _state = const OfflineAsrModelState(phase: OfflineAsrModelPhase.missing);
    _states.add(_state);
  }

  @override
  Future<void> cancelDownload() async {
    cancelCalls++;
  }

  @override
  Future<void> dispose() => _states.close();
}

final class _FakeSpeechRecognitionService implements SpeechRecognitionService {
  _FakeSpeechRecognitionService({this.failCloud = false, this.startGate});

  final bool failCloud;
  final Completer<void>? startGate;
  bool _recording = false;
  int initializeCalls = 0;
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  @override
  bool get isRecording => _recording;

  @override
  Future<void> initialize() async {
    initializeCalls++;
  }

  @override
  Future<void> start() async {
    startCalls++;
    await startGate?.future;
    _recording = true;
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    stopCalls++;
    _recording = false;
    if (failCloud) {
      throw const TencentAsrException(
        '腾讯云密钥无效或没有识别权限',
        kind: TencentAsrErrorKind.authentication,
      );
    }
    return const SpeechRecognitionResult(text: '床前明月光');
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
    _recording = false;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  late _FakeSettingsRepository settings;
  late _FakeOfflineModelManager offlineModelManager;

  setUp(() {
    settings = _FakeSettingsRepository();
    offlineModelManager = _FakeOfflineModelManager();
  });

  tearDown(() async {
    await offlineModelManager.dispose();
  });

  Future<void> pumpPage(
    WidgetTester tester,
    SpeechRecognitionService service, {
    ThemeData? theme,
    double textScale = 1,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          settingsRepositoryProvider.overrideWithValue(settings),
          offlineAsrModelManagerProvider.overrideWithValue(offlineModelManager),
          speechRecognitionServiceFactoryProvider.overrideWithValue(
            () => service,
          ),
        ],
        child: MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const SpeechRecognitionSettingsPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  Finder mainListScrollable() => find
      .descendant(
        of: find.byType(ListView).first,
        matching: find.byType(Scrollable),
      )
      .first;

  Future<void> enterCredentialsAndStart(WidgetTester tester) async {
    await tester.enterText(
      find.widgetWithText(TextField, 'SecretId (AK)'),
      'AKID-test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'SecretKey (SK)'),
      'SK-test',
    );
    tester.testTextInput.hide();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    final startButton = find.text('开始测试');
    await tester.scrollUntilVisible(
      startButton,
      250,
      scrollable: mainListScrollable(),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final buttonFinder = find.widgetWithText(FilledButton, '开始测试');
    expect(tester.widget<FilledButton>(buttonFinder).onPressed, isNotNull);
    expect(buttonFinder.hitTestable(), findsOneWidget);
    await tester.tap(buttonFinder.hitTestable());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> tapVisible(WidgetTester tester, Finder target) async {
    tester.testTextInput.hide();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    if (target.evaluate().isEmpty) {
      final scrollable = mainListScrollable();
      tester.state<ScrollableState>(scrollable).position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(target, 250, scrollable: scrollable);
    }
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target.hitTestable());
    await tester.pumpAndSettle();
  }

  Future<void> configureRealtime() async {
    await settings.saveTencentAsrCredentials(
      secretId: 'AKID-test',
      secretKey: 'SK-test',
    );
    await settings.saveTencentAsrAppId('1250000000');
    await settings.setTencentAsrPreferRealtime(true);
  }

  testWidgets('未配置 APPID 时开关关闭且不可点击，填写后可开启并保存', (tester) async {
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);

    await tester.enterText(
      find.widgetWithText(TextField, 'SecretId (AK)'),
      'AKID-test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'SecretKey (SK)'),
      'SK-test',
    );
    await tapVisible(tester, find.text('高级设置：手动填写 APPID'));
    await tester.enterText(
      find.widgetWithText(TextField, 'APPID'),
      '1250000000',
    );
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNotNull);
    await tapVisible(tester, find.byType(Switch));
    await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
    expect(
      (await settings.loadSpeechRecognitionSettings()).preferRealtime,
      isTrue,
    );
    expect((await settings.readTencentAsrCredentials())?.appId, '1250000000');
    expect(service.startCalls, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpPage(tester, service);
    await tester.scrollUntilVisible(
      find.byType(Switch),
      250,
      scrollable: mainListScrollable(),
    );
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tapVisible(tester, find.byType(Switch));
    await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
    expect(
      (await settings.loadSpeechRecognitionSettings()).preferRealtime,
      isFalse,
    );
    expect((await settings.readTencentAsrCredentials())?.appId, '1250000000');
  });

  testWidgets('清空 APPID 立即关闭开关，保存并重进后保持关闭', (tester) async {
    await configureRealtime();
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);
    await tester.scrollUntilVisible(
      find.byType(Switch),
      250,
      scrollable: mainListScrollable(),
    );
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.enterText(find.widgetWithText(TextField, 'APPID'), '   ');
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
    expect((await settings.readTencentAsrCredentials())?.appId, '');
    expect(
      (await settings.loadSpeechRecognitionSettings()).preferRealtime,
      isFalse,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpPage(tester, service);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    await tapVisible(tester, find.text('高级设置：手动填写 APPID'));
    await tester.enterText(
      find.widgetWithText(TextField, 'APPID'),
      '1250000000',
    );
    await tester.pump();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
  });

  testWidgets('清空 APPID 后直接录音测试也会保存关闭状态', (tester) async {
    await configureRealtime();
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);
    await tester.enterText(find.widgetWithText(TextField, 'APPID'), '');
    await tapVisible(tester, find.widgetWithText(FilledButton, '开始测试'));
    expect(service.startCalls, 1);
    expect((await settings.readTencentAsrCredentials())?.appId, '');
    expect(
      (await settings.loadSpeechRecognitionSettings()).preferRealtime,
      isFalse,
    );
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    await tapVisible(tester, find.text('结束并验证'));
    expect(service.stopCalls, 1);
    expect((await settings.loadSpeechRecognitionSettings()).isVerified, isTrue);
    expect(find.text('实时识别额度已用完，本次使用一句话识别。'), findsNothing);
  });

  testWidgets('删除全部密钥也清空 APPID 并关闭开关', (tester) async {
    await configureRealtime();
    await pumpPage(tester, _FakeSpeechRecognitionService());
    await tapVisible(tester, find.byTooltip('删除腾讯云密钥'));
    expect(await settings.readTencentAsrCredentials(), isNull);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
  });

  testWidgets('开关保存失败提示错误并允许重试', (tester) async {
    await configureRealtime();
    await pumpPage(tester, _FakeSpeechRecognitionService());
    await tapVisible(tester, find.byType(Switch));
    settings.preferenceSaveError = StateError('write failed');
    await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
    expect(find.text('密钥保存失败，请稍后重试'), findsOneWidget);
    expect(
      (await settings.loadSpeechRecognitionSettings()).preferRealtime,
      isTrue,
    );
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNotNull);
    settings.preferenceSaveError = null;
    await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
    expect(
      (await settings.loadSpeechRecognitionSettings()).preferRealtime,
      isFalse,
    );
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('实时开关适配 $subject $brightness 窄屏大字和横屏', (tester) async {
        tester.view.physicalSize = const Size(320, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await configureRealtime();
        await pumpPage(
          tester,
          _FakeSpeechRecognitionService(),
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          textScale: 2,
        );
        await tapVisible(tester, find.byType(Switch));
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
        await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
        expect(
          (await settings.loadSpeechRecognitionSettings()).preferRealtime,
          isFalse,
        );
        expect(tester.takeException(), isNull);

        tester.view.physicalSize = const Size(900, 400);
        await tester.pumpAndSettle();
        await tapVisible(tester, find.byType(Switch));
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
        await tapVisible(tester, find.widgetWithText(FilledButton, '保存设置'));
        expect(
          (await settings.loadSpeechRecognitionSettings()).preferRealtime,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('首帧显示完整页面且安全设置只加载一次', (tester) async {
    final gate = Completer<void>();
    settings.loadGate = gate;
    final service = _FakeSpeechRecognitionService();

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          settingsRepositoryProvider.overrideWithValue(settings),
          speechRecognitionServiceFactoryProvider.overrideWithValue(
            () => service,
          ),
        ],
        child: const MaterialApp(home: SpeechRecognitionSettingsPage()),
      ),
    );
    await tester.pump();

    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(settings.snapshotLoadCalls, 1);
    expect(service.initializeCalls, 0);
    await tester.scrollUntilVisible(
      find.text('未配置 · 跟读功能需先填写密钥并通过测试'),
      250,
      scrollable: mainListScrollable(),
    );
    expect(find.text('未配置 · 跟读功能需先填写密钥并通过测试'), findsOneWidget);

    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(settings.snapshotLoadCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('模式选项在宽屏双列显示，选择后只切换单选图标', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 800);
    await pumpPage(tester, _FakeSpeechRecognitionService());

    expect(find.text('识别模式'), findsNothing);
    expect(find.text('真实录音测试'), findsNothing);

    Finder modeTile(String title) => find
        .ancestor(of: find.text(title).first, matching: find.byType(AppTile))
        .first;

    final tencent = modeTile('腾讯云模式');
    final doubao = modeTile('豆包输入法');
    final wetype = modeTile('微信输入法');
    final offline = modeTile('独立离线模式');
    for (final tile in [tencent, doubao, wetype, offline]) {
      expect(tester.widget<AppTile>(tile).selected, isFalse);
    }
    expect(
      tester.getTopLeft(find.text('腾讯云模式').first).dy,
      closeTo(tester.getTopLeft(find.text('豆包输入法').first).dy, 1),
    );
    expect(
      tester.getTopLeft(find.text('微信输入法').first).dy,
      greaterThan(tester.getTopLeft(find.text('腾讯云模式').first).dy),
    );
    expect(
      find.descendant(
        of: tencent,
        matching: find.byIcon(Icons.radio_button_checked),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('豆包输入法').first);
    await tester.pumpAndSettle();
    expect(tester.widget<AppTile>(doubao).selected, isFalse);
    expect(
      find.descendant(
        of: doubao,
        matching: find.byIcon(Icons.radio_button_checked),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: tencent,
        matching: find.byIcon(Icons.radio_button_unchecked),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('测试提示与开始测试按钮同行，窄屏大字下按钮文案不换行', (tester) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 850);
    await pumpPage(tester, _FakeSpeechRecognitionService());

    final startButton = find.widgetWithText(FilledButton, '开始测试');
    await tester.scrollUntilVisible(
      startButton,
      250,
      scrollable: mainListScrollable(),
    );
    await tester.ensureVisible(startButton);
    await tester.pumpAndSettle();
    final phrase = find.text('床前明月光').first;
    expect(
      tester.getCenter(startButton).dy,
      closeTo(tester.getCenter(phrase).dy, 1),
    );
    expect(
      tester.getTopLeft(startButton).dx,
      greaterThan(tester.getTopLeft(phrase).dx),
    );
    expect(tester.widget<Text>(find.text('开始测试')).maxLines, 1);
    expect(tester.widget<Text>(find.text('开始测试')).softWrap, isFalse);
    expect(tester.takeException(), isNull);

    await pumpPage(tester, _FakeSpeechRecognitionService(), textScale: 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换识别模式时只显示当前模式的专属设置', (tester) async {
    await pumpPage(tester, _FakeSpeechRecognitionService());

    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsOneWidget);
    expect(find.text('实时识别优先，可在额度耗尽时使用一句话识别'), findsOneWidget);
    expect(find.textContaining('默认模式'), findsNothing);
    expect(find.widgetWithText(TextField, 'SecretId (AK)'), findsOneWidget);
    expect(find.text('离线模型'), findsNothing);
    expect(find.byTooltip('删除腾讯云密钥'), findsOneWidget);

    await tapVisible(tester, find.text('独立离线模式'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('离线模型'), findsOneWidget);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('高级设置：手动填写 APPID'), findsNothing);
    expect(find.text('优先使用实时识别'), findsNothing);
    expect(find.widgetWithText(FilledButton, '保存设置'), findsNothing);
    expect(find.byTooltip('删除腾讯云密钥'), findsNothing);
    expect(find.text('开始测试'), findsOneWidget);

    await tapVisible(tester, find.text('腾讯云模式'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('离线模型'), findsNothing);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'SecretId (AK)'), findsOneWidget);
    expect(find.byTooltip('删除腾讯云密钥'), findsOneWidget);
  });

  testWidgets('默认选中豆包，切换微信后自动保存并在重进时保持', (tester) async {
    settings._mode = SpeechRecognitionMode.doubao;
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);

    Finder selectedMode(String title) => find.descendant(
      of: find
          .ancestor(of: find.text(title).first, matching: find.byType(AppTile))
          .first,
      matching: find.byIcon(Icons.radio_button_checked),
    );

    expect(selectedMode('豆包输入法'), findsOneWidget);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);

    await tapVisible(tester, find.text('微信输入法'));
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.wetype);
    expect(settings.modeSaveCalls, 1);
    expect(selectedMode('微信输入法'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await pumpPage(tester, service);
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.wetype);
    expect(selectedMode('微信输入法'), findsOneWidget);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);
  });

  testWidgets('豆包和微信输入法设置隐藏腾讯密钥与离线模型', (tester) async {
    await pumpPage(tester, _FakeSpeechRecognitionService());

    await tapVisible(tester, find.text('豆包输入法'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.doubao);
    expect(find.text('豆包输入法在线识别'), findsNothing);
    expect(find.textContaining('移植自 VoiceKey'), findsNothing);
    expect(find.textContaining('向字节跳动服务发送录音和协议所需设备/会话信息'), findsOneWidget);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);
    expect(find.text('离线模型'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('删除腾讯云密钥'), findsNothing);

    await tapVisible(tester, find.text('微信输入法'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.wetype);
    expect(find.text('微信输入法在线识别'), findsNothing);
    expect(find.text('豆包输入法在线识别'), findsNothing);
    expect(find.textContaining('移植自 VoiceKey'), findsNothing);
    expect(find.textContaining('向腾讯服务发送录音和协议会话信息'), findsOneWidget);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);
    expect(find.text('离线模型'), findsNothing);
  });

  testWidgets('离线模型就绪后可确认删除并显示重新下载入口', (tester) async {
    await pumpPage(tester, _FakeSpeechRecognitionService());

    await tapVisible(tester, find.text('独立离线模式'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('删除离线模型'), findsOneWidget);

    await tapVisible(tester, find.text('删除离线模型'));
    await tester.pumpAndSettle();
    expect(find.text('删除离线模型？'), findsOneWidget);
    expect(find.textContaining('当前识别模式不会自动切换'), findsOneWidget);

    await tester.tap(find.text('保留模型'));
    await tester.pumpAndSettle();
    expect(offlineModelManager.deleteCalls, 0);
    expect(find.text('删除离线模型'), findsOneWidget);

    await tapVisible(tester, find.text('删除离线模型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除模型'));
    await tester.pumpAndSettle();

    expect(offlineModelManager.deleteCalls, 1);
    expect(await offlineModelManager.isReady(), isFalse);
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.offline);
    expect(find.text('离线模式尚未就绪 · 请先安装模型'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '下载并安装离线模型'), findsOneWidget);
    expect(find.text('删除离线模型'), findsNothing);
  });

  testWidgets('已安装模型隐藏状态行并将重新安装与删除放在同一行', (tester) async {
    await pumpPage(tester, _FakeSpeechRecognitionService());
    await tapVisible(tester, find.text('独立离线模式'));

    expect(find.text('模型已安装，可断网识别'), findsNothing);
    final reinstall = tester.getRect(find.text('重新安装离线模型'));
    final delete = tester.getRect(find.text('删除离线模型'));
    expect((reinstall.center.dy - delete.center.dy).abs(), lessThan(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('未安装模型提示使用模式副标题的小字号和灰色', (tester) async {
    offlineModelManager.ready = false;
    offlineModelManager.emitState(
      const OfflineAsrModelState(phase: OfflineAsrModelPhase.missing),
    );
    await pumpPage(tester, _FakeSpeechRecognitionService());
    await tapVisible(tester, find.text('独立离线模式'));

    const hintText = '首次安装需要联网下载约 103 MB 模型，来源为腾讯 CDN。';
    const modeSubtitleText = '实时识别优先，可在额度耗尽时使用一句话识别';
    final hint = tester.widget<Text>(find.text(hintText));
    final modeSubtitle = tester.widget<Text>(find.text(modeSubtitleText));
    expect(hint.style, modeSubtitle.style);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载进度右侧显示取消下载按钮', (tester) async {
    await pumpPage(tester, _FakeSpeechRecognitionService());
    await tapVisible(tester, find.text('独立离线模式'));
    offlineModelManager.emitState(
      const OfflineAsrModelState(
        phase: OfflineAsrModelPhase.downloading,
        receivedBytes: 40,
        totalBytes: 100,
      ),
    );
    await tester.pumpAndSettle();

    expect(offlineModelManager.state.phase, OfflineAsrModelPhase.downloading);
    expect(find.text('正在下载模型：40%'), findsOneWidget);
    final progress = tester.getRect(find.byType(LinearProgressIndicator));
    final cancel = tester.getRect(find.text('取消下载'));
    expect(cancel.left, greaterThanOrEqualTo(progress.right));
    expect((cancel.center.dy - progress.center.dy).abs(), lessThan(2));
    expect(find.text('下载并安装离线模型'), findsNothing);
    expect(tester.takeException(), isNull);

    await tapVisible(tester, find.text('取消下载'));
    expect(offlineModelManager.cancelCalls, 1);
  });

  testWidgets('页面首帧按已保存模式隐藏另一模式的设置', (tester) async {
    await settings.setSpeechRecognitionMode(SpeechRecognitionMode.offline);
    settings.loadGate = Completer<void>();

    await pumpPage(tester, _FakeSpeechRecognitionService());

    expect(find.text('离线模型'), findsOneWidget);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('高级设置：手动填写 APPID'), findsNothing);
    expect(find.widgetWithText(FilledButton, '保存设置'), findsNothing);
    expect(find.byTooltip('删除腾讯云密钥'), findsNothing);

    settings.loadGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('安全存储读取失败时回退为可编辑离线状态', (tester) async {
    settings.loadError = StateError('secure storage unavailable');
    await pumpPage(tester, _FakeSpeechRecognitionService());

    expect(find.byType(CircularProgressIndicator), findsNothing);
    final secretIdField = tester.widget<TextField>(
      find.widgetWithText(TextField, 'SecretId (AK)'),
    );
    expect(secretIdField.enabled, isTrue);
    await tester.scrollUntilVisible(
      find.text('读取本地密钥失败，请重新输入'),
      250,
      scrollable: mainListScrollable(),
    );
    expect(find.text('读取本地密钥失败，请重新输入'), findsOneWidget);
  });

  testWidgets('保存密钥显示认字可用，不自动开始录音或伪造验证', (tester) async {
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);
    await tester.enterText(
      find.widgetWithText(TextField, 'SecretId (AK)'),
      'AKID-test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'SecretKey (SK)'),
      'SK-test',
    );
    tester.testTextInput.hide();
    FocusManager.instance.primaryFocus?.unfocus();
    final saveButton = find.widgetWithText(FilledButton, '保存设置');
    await tester.scrollUntilVisible(
      saveButton,
      250,
      scrollable: mainListScrollable(),
    );
    await tester.ensureVisible(saveButton);
    await tester.pumpAndSettle();
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    final state = await settings.loadSpeechRecognitionSettings();
    expect(state.hasCredentials, isTrue);
    expect(state.isVerified, isFalse);
    expect(find.text('密钥已保存 · 认字可用，跟读需完成录音测试'), findsOneWidget);
    expect(find.text('密钥已保存，认字已可用；跟读需完成录音测试'), findsOneWidget);
    expect(service.initializeCalls, 0);
    expect(service.startCalls, 0);
    expect(service.stopCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('真实录音测试通过后即标记已配置', (tester) async {
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);
    await enterCredentialsAndStart(tester);

    expect(find.text('请填写 SecretId 和 SecretKey'), findsNothing);
    expect(find.text('无法开始录音，请检查麦克风权限'), findsNothing);
    expect(service.initializeCalls, 1);
    expect(service.startCalls, 1);
    expect(service.isRecording, isTrue);
    expect(find.text('结束并验证'), findsOneWidget);

    final endButton = find.widgetWithText(FilledButton, '结束并验证');
    await tester.ensureVisible(endButton);
    await tester.pump(const Duration(milliseconds: 500));
    expect(endButton.hitTestable(), findsOneWidget);
    await tester.tap(endButton.hitTestable());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(seconds: 2));

    expect(service.stopCalls, 1);
    expect(settings.tencentAsrVerifiedAt, isNotNull);
    final state = await settings.loadSpeechRecognitionSettings();
    expect(state.isVerified, isTrue);
    expect(find.text('已配置 · 跟读评分可用'), findsOneWidget);
    expect(find.text('腾讯云测试成功，跟读评分已可用'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('设置测试显示实时修订，最终成功才验证密钥，取消重录不残留文字', (tester) async {
    final service = StreamingSpeechFake()..startText = '床前';
    await pumpPage(tester, service);
    await enterCredentialsAndStart(tester);
    final live = find.byKey(const ValueKey('speech-test-live-transcript'));
    expect(tester.widget<Text>(live).data, '床前');
    expect(
      (await settings.loadSpeechRecognitionSettings()).isVerified,
      isFalse,
    );
    expect(service.stops, 0);
    service.transcripts.add('床前明月');
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Text>(live).data, '床前明月');

    await tester.ensureVisible(find.text('取消测试'));
    await tester.tap(find.text('取消测试'));
    await tester.pumpAndSettle();
    expect(service.transcripts.hasListener, isFalse);
    service.transcripts.add('取消后的文字');
    await tester.pump();
    await tester.pump();
    expect(live, findsNothing);
    expect(
      (await settings.loadSpeechRecognitionSettings()).isVerified,
      isFalse,
    );

    service.startText = null;
    await tester.ensureVisible(find.text('开始测试'));
    await tester.tap(find.text('开始测试'));
    await tester.pumpAndSettle();
    expect(live, findsNothing);
    service.transcripts.add('床前明月关');
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Text>(live).data, '床前明月关');
    await tester.ensureVisible(find.text('结束并验证'));
    await tester.tap(find.text('结束并验证'));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(live).data, '床前明月光');
    expect((await settings.loadSpeechRecognitionSettings()).isVerified, isTrue);
    expect(service.transcripts.hasListener, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(service.disposals, 1);
  });

  testWidgets('设置页仅在服务实际回退时说明一句话识别', (tester) async {
    final service = StreamingSpeechFake()..usedFallback = true;
    await pumpPage(tester, service);
    await enterCredentialsAndStart(tester);
    expect(find.text('实时识别额度已用完，将在录音结束后识别。'), findsOneWidget);
    await tester.ensureVisible(find.text('结束并验证'));
    await tester.tap(find.text('结束并验证'));
    await tester.pumpAndSettle();
    expect(find.text('实时识别额度已用完，本次使用一句话识别。'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('有实时中间文字但最终结果为空时不验证密钥并清空预览', (tester) async {
    final service = StreamingSpeechFake()
      ..startText = '床前'
      ..finalText = '';
    await pumpPage(tester, service);
    await enterCredentialsAndStart(tester);
    final live = find.byKey(const ValueKey('speech-test-live-transcript'));
    expect(tester.widget<Text>(live).data, '床前');
    await tester.ensureVisible(find.text('结束并验证'));
    await tester.tap(find.text('结束并验证'));
    await tester.pumpAndSettle();
    expect(find.text('测试未返回文字，请重新朗读'), findsOneWidget);
    expect(
      (await settings.loadSpeechRecognitionSettings()).isVerified,
      isFalse,
    );
    expect(live, findsNothing);
    expect(service.transcripts.hasListener, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('腾讯测试失败时撤销验证并提示密钥状态', (tester) async {
    await pumpPage(tester, _FakeSpeechRecognitionService(failCloud: true));
    await enterCredentialsAndStart(tester);

    final endButton = find.widgetWithText(FilledButton, '结束并验证');
    await tester.ensureVisible(endButton);
    await tester.pump(const Duration(milliseconds: 500));
    expect(endButton.hitTestable(), findsOneWidget);
    await tester.tap(endButton.hitTestable());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(seconds: 2));

    final state = await settings.loadSpeechRecognitionSettings();
    expect(state.isVerified, isFalse);
    expect(state.hasCredentials, isTrue);
    expect(find.text('腾讯云密钥无效或没有识别权限'), findsOneWidget);
    expect(find.text('密钥已保存 · 认字可用，跟读需完成录音测试'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 16));
  });

  testWidgets('离线模式的录音测试不保存密钥也不验证或撤销腾讯云状态', (tester) async {
    final service = _FakeSpeechRecognitionService();
    await pumpPage(tester, service);

    await tapVisible(tester, find.text('独立离线模式'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(settings.speechRecognitionMode, SpeechRecognitionMode.offline);
    expect(offlineModelManager.installCalls, 0);
    expect(find.text('腾讯云密钥（仅腾讯云模式使用）'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    await tapVisible(tester, find.text('开始测试'));
    expect(service.startCalls, 1);
    expect(await settings.readTencentAsrCredentials(), isNull);
    expect(settings.verifyCalls, 0);
    expect(settings.invalidateCalls, 0);

    await tapVisible(tester, find.text('结束测试'));
    expect(service.stopCalls, 1);
    expect(settings.verifyCalls, 0);
    expect(settings.invalidateCalls, 0);
    expect(await settings.readTencentAsrCredentials(), isNull);
    expect(find.text('离线测试成功，语音只在本机识别'), findsOneWidget);
  });

  testWidgets('录音启动期间退出页面会在启动完成后取消录音', (tester) async {
    final startGate = Completer<void>();
    final service = _FakeSpeechRecognitionService(startGate: startGate);
    await pumpPage(tester, service);

    await tester.enterText(
      find.widgetWithText(TextField, 'SecretId (AK)'),
      'AKID-test',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'SecretKey (SK)'),
      'SK-test',
    );
    final startButton = find.widgetWithText(FilledButton, '开始测试');
    await tapVisible(tester, startButton);
    expect(service.startCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    startGate.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(service.cancelCalls, 1);
    expect(service.isRecording, isFalse);
  });
}
