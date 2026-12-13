import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/fish_tts_catalog_fixtures.dart';
import '../../helpers/mimo_tts_catalog_fixtures.dart';

import 'package:flutter/material.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/english_fixture.dart';
import '../../helpers/parent_access_test_helper.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/profile/tts_settings_page.dart';

class _MockTtsService extends Mock implements TtsService {}

class _MockSettingsRepository extends Mock implements SettingsRepository {}

const _testVoices = <WorkerTtsVoice>[
  WorkerTtsVoice(
    shortName: 'zh-CN-YunxiNeural',
    localName: '云希',
    gender: 'Male',
    styleList: ['narration-relaxed', 'chat'],
  ),
  WorkerTtsVoice(
    shortName: 'zh-CN-XiaoxiaoNeural',
    localName: '晓晓',
    gender: 'Female',
    styleList: ['poetry-reading', 'chat'],
  ),
  WorkerTtsVoice(
    shortName: 'zh-CN-XiaoxiaoDragonHDNeural',
    localName: '晓晓高清',
    gender: 'Female',
    styleList: [],
  ),
];

const _englishHdVoice = WorkerTtsVoice(
  shortName: 'en-US-Ava:DragonHDLatestNeural',
  localName: 'Ava HD',
  locale: 'en-US',
  gender: 'Female',
  styleList: [],
);

void _stubBaseSettings(
  _MockSettingsRepository settings, {
  bool verified = false,
  bool cloudEnabled = false,
}) {
  when(() => settings.ttsVoice).thenReturn(null);
  when(() => settings.ttsSpeed).thenReturn(0.5);
  when(() => settings.ttsCloudEnabled).thenReturn(cloudEnabled);
  when(() => settings.ttsCloudVoice).thenReturn(kDefaultWorkerVoice);
  when(() => settings.ttsCloudStyle).thenReturn('poetry-reading');
  when(() => settings.ttsCloudBaseUrl).thenReturn(kDefaultWorkerBaseUrl);
  when(() => settings.ttsBackend).thenReturn(TtsBackend.worker);
  when(() => settings.mimoTtsBaseUrl)
      .thenReturn('https://api.xiaomimimo.com/v1');
  when(() => settings.mimoTtsChineseVoice).thenReturn('冰糖');
  when(() => settings.mimoTtsEnglishVoice).thenReturn('Mia');
  when(() => settings.isWorkerTtsVerified()).thenAnswer((_) async => verified);
  when(() => settings.readWorkerTtsConfig()).thenAnswer((_) async => null);
  when(() => settings.isMimoTtsVerified()).thenAnswer((_) async => false);
  when(() => settings.readMimoTtsConfig()).thenAnswer((_) async => null);
  when(() => settings.readFishTtsConfig()).thenAnswer((_) async => null);
  when(() => settings.isFishTtsVerified()).thenAnswer((_) async => false);
  when(() => settings.fishTtsBaseUrl).thenReturn(FishTtsClient.defaultBaseUrl);
  when(() => settings.fishTtsChineseVoice).thenReturn('');
  when(() => settings.fishTtsEnglishVoice).thenReturn('');
}

void _stubTtsIdle(_MockTtsService tts, {List<WorkerTtsVoice>? cloudVoices}) {
  when(() => tts.stop()).thenAnswer((_) async {});
  when(() => tts.currentSessionId).thenReturn(1);
  when(
    () => tts.previewCloud(
      any(),
      voice: any(named: 'voice'),
      backend: any(named: 'backend'),
    ),
  ).thenAnswer((_) async {});
  when(() => tts.getChineseVoices())
      .thenAnswer((_) async => const <Map<String, String>>[]);
  when(() => tts.listCloudVoices(backend: TtsBackend.worker))
      .thenAnswer((_) async => cloudVoices ?? _testVoices);
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required _MockTtsService tts,
  required _MockSettingsRepository settings,
  List<WorkerTtsVoice> englishVoices = const [],
  ThemeData? theme,
  double textScale = 1,
  http.Client? mimoTransport,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        ttsServiceProvider.overrideWithValue(tts),
        mimoTtsClientProvider.overrideWith((ref) {
          final client = MimoTtsClient(
            httpClient:
                mimoTransport ??
                MockClient(
                  (_) async =>
                      http.Response(jsonEncode(mimoModelsFixture()), 200),
                ),
          );
          ref.onDispose(client.close);
          return client;
        }),
        fishTtsClientProvider.overrideWith((ref) {
          final client = FishTtsClient(
            httpClient: MockClient(
              (request) async => http.Response(
                jsonEncode(
                  request.url.path.endsWith('/models')
                      ? fishModelsFixture()
                      : fishVoicesFixture(
                          english:
                              request.url.queryParameters['language'] == 'en',
                        ),
                ),
                200,
                headers: {'content-type': 'application/json'},
              ),
            ),
          );
          ref.onDispose(client.close);
          return client;
        }),
        englishVoiceCatalogProvider(TtsBackend.worker)
            .overrideWith((ref) async => englishVoices),
      ],
      child: MaterialApp(
        theme: theme,
        builder: (context, child) => appFeedbackTestHost(
          MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
        home: const TtsSettingsPage(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 2));
}

Finder _serviceCard(TtsBackend backend) => find.ancestor(
  of: find.text(switch (backend) {
    TtsBackend.fish => 'Fish Audio',
    TtsBackend.mimo => 'MiMo TTS',
    _ => '自建 Worker TTS',
  }),
  matching: find.byType(ColoredCard),
);

Finder _serviceAction(TtsBackend backend, String key) => find.descendant(
  of: _serviceCard(backend),
  matching: find.byKey(ValueKey(key)),
);

Future<void> _openVoiceSheet(
  WidgetTester tester,
  String title, {
  TtsBackend backend = TtsBackend.worker,
}) async {
  final entry = _serviceAction(
    backend,
    title == '中文音色' ? 'tts-chinese-voice-action' : 'tts-english-voice-action',
  );
  if (entry.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      entry,
      220,
      scrollable: find.byType(Scrollable).first,
    );
  }
  await Scrollable.ensureVisible(tester.element(entry), alignment: .5);
  await tester.pumpAndSettle();
  final serviceCard = find.ancestor(
    of: entry,
    matching: find.byType(ColoredCard),
  );
  expect(serviceCard, findsOneWidget);
  final actionRow = find.descendant(
    of: serviceCard,
    matching: find.byKey(const ValueKey('tts-service-action-row')),
  );
  expect(actionRow, findsOneWidget);
  expect(
    find.descendant(
      of: actionRow,
      matching: find.byKey(const ValueKey('tts-chinese-voice-action')),
    ),
    findsOneWidget,
  );
  expect(
    find.descendant(
      of: actionRow,
      matching: find.byKey(const ValueKey('tts-english-voice-action')),
    ),
    findsOneWidget,
  );
  expect(
    find.descendant(of: serviceCard, matching: find.byType(Divider)),
    findsOneWidget,
  );
  await tester.tap(entry);
  await tester.pumpAndSettle();
}

/// 点击指定音色 tile 的试听按钮。
Finder _sheetText(String text) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

Future<void> _tapVoicePlay(WidgetTester tester, String voiceName) async {
  if (find.byType(BottomSheet).evaluate().isEmpty) {
    await _openVoiceSheet(tester, '中文音色');
  }
  final playButton = find.descendant(
    of: find.ancestor(
      of: _sheetText(voiceName),
      matching: find.byType(AppTile),
    ),
    matching: find.byIcon(Icons.play_circle_outline),
  );
  await Scrollable.ensureVisible(tester.element(playButton), alignment: .5);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(playButton);
  await tester.pump();
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });
  setUpAll(() {
    registerFallbackValue(TtsBackend.none);
    registerFallbackValue(
      FishTtsConfig(base: Uri.parse('https://example.test/v1'), apiKey: ''),
    );
    registerFallbackValue(englishTestVoice);
    registerFallbackValue(
      MimoTtsConfig(base: Uri.parse('https://fallback.example/v1'), apiKey: ''),
    );
    registerFallbackValue(
      WorkerTtsConfig(base: Uri.parse('https://fallback.example'), apiKey: ''),
    );
  });

  testWidgets('中英文共用服务并分别打开 Sheet，英文选择独立保存且收起列表', (tester) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    const britishVoice = WorkerTtsVoice(
      shortName: 'en-GB-SoniaNeural',
      localName: 'Sonia',
      locale: 'en-GB',
      gender: 'Female',
      styleList: [],
    );
    _stubBaseSettings(settings);
    _stubTtsIdle(tts);
    await _pumpPage(
      tester,
      tts: tts,
      settings: settings,
      englishVoices: [englishTestVoice, britishVoice],
    );
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('Sonia'), findsNothing);
    expect(find.text('系统默认'), findsNothing);
    await _openVoiceSheet(tester, '中文音色');
    expect(
      find.descendant(of: find.byType(BottomSheet), matching: find.text('云希')),
      findsOneWidget,
    );
    expect(find.text('Sonia'), findsNothing);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    await _openVoiceSheet(tester, '英文音色');
    expect(find.text('系统默认'), findsNothing);
    final voice = find.widgetWithText(AppTile, 'Sonia');
    await tester.runAsync(() => tester.tap(voice));
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(HiveBoxes.settings.get(englishVoiceSettingKey), 'en-GB-SoniaNeural');
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('英 Sonia'), findsOneWidget);
    expect(find.byTooltip('英文音色：Sonia · en-GB'), findsOneWidget);
    verify(
      () => tts.previewCloud(
        'Hello! Let us learn English together.',
        voice: britishVoice,
        backend: TtsBackend.worker,
      ),
    ).called(1);
    verifyNever(() => settings.setTtsVoice(any()));
    verifyNever(() => settings.setTtsCloudVoice(any()));
    verifyNever(() => tts.getVoices(language: 'en'));
    verifyNever(() => tts.getChineseVoices());
    await _openVoiceSheet(tester, '英文音色');
    final rows = tester.widgetList<AppTile>(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(AppTile),
      ),
    );
    expect(rows.where((row) => row.selected).single.title, 'Sonia');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('英文按标准和高清分组，试听会选择音色并保留 Sheet，失败后可重试', (tester) async {
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(
      () => tts.previewCloud(
        any(),
        voice: _englishHdVoice,
        backend: TtsBackend.worker,
      ),
    ).thenThrow(
      const WorkerTtsException(
        '网络不可用，请检查网络后重试',
        kind: WorkerTtsErrorKind.network,
      ),
    );
    await _pumpPage(
      tester,
      tts: tts,
      settings: settings,
      englishVoices: [_englishHdVoice, englishTestVoice],
    );
    await _openVoiceSheet(tester, '英文音色');
    expect(_sheetText('标准音色（Neural）'), findsOneWidget);
    expect(_sheetText('高清音色（DragonHD）'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNothing);
    final play = find.descendant(
      of: find.widgetWithText(AppTile, 'Ava HD'),
      matching: find.byTooltip('试听'),
    );
    await Scrollable.ensureVisible(tester.element(play), alignment: .5);
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(play));
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(
      HiveBoxes.settings.get(englishVoiceSettingKey),
      _englishHdVoice.shortName,
    );
    expect(_sheetText('网络不可用，请检查网络后重试'), findsOneWidget);
    expect(
      tester.widget<AppTile>(find.widgetWithText(AppTile, 'Ava HD')).selected,
      isTrue,
    );
    verifyNever(() => settings.setTtsCloudVoice(any()));
    verifyNever(() => settings.setTtsCloudStyle(any()));
    when(
      () => tts.previewCloud(
        any(),
        voice: _englishHdVoice,
        backend: TtsBackend.worker,
      ),
    ).thenAnswer((_) async {});
    await tester.runAsync(() => tester.tap(play));
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    verify(
      () => tts.previewCloud(
        any(),
        voice: _englishHdVoice,
        backend: TtsBackend.worker,
      ),
    ).called(2);
    expect(_sheetText('网络不可用，请检查网络后重试'), findsNothing);
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('英文试听等待时禁止重复点击，关闭 Sheet 停止试听', (tester) async {
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    final preview = Completer<void>();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(
      () => tts.previewCloud(
        any(),
        voice: englishTestVoice,
        backend: TtsBackend.worker,
      ),
    ).thenAnswer((_) => preview.future);
    await _pumpPage(
      tester,
      tts: tts,
      settings: settings,
      englishVoices: [englishTestVoice],
    );
    await _openVoiceSheet(tester, '英文音色');
    await tester.runAsync(() => tester.tap(find.byTooltip('试听')));
    await drainHiveWritesForTesting(tester);
    await tester.pump();
    expect(
      tester.widget<AppTile>(find.widgetWithText(AppTile, 'Jenny')).onTap,
      isNull,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    verify(() => tts.stop()).called(1);
    preview.complete();
    await tester.pumpAndSettle();
    verify(
      () => tts.previewCloud(
        any(),
        voice: englishTestVoice,
        backend: TtsBackend.worker,
      ),
    ).called(1);
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('英文点行选择后收起 Sheet 并继续试听，退出音频设置停止试听', (tester) async {
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    final preview = Completer<void>();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(
      () => tts.previewCloud(
        any(),
        voice: englishTestVoice,
        backend: TtsBackend.worker,
      ),
    ).thenAnswer((_) => preview.future);
    await _pumpPage(
      tester,
      tts: tts,
      settings: settings,
      englishVoices: [englishTestVoice],
    );
    await _openVoiceSheet(tester, '英文音色');
    await tester.runAsync(
      () => tester.tap(find.widgetWithText(AppTile, 'Jenny')),
    );
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    verify(
      () => tts.previewCloud(
        any(),
        voice: englishTestVoice,
        backend: TtsBackend.worker,
      ),
    ).called(1);
    verifyNever(() => tts.stop());
    await tester.pumpWidget(const SizedBox.shrink());
    verify(() => tts.stop()).called(1);
    preview.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('音色 Sheet ${subject.name} ${brightness.name} 窄屏大字和横屏可选择', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final tts = _MockTtsService(), settings = _MockSettingsRepository();
        _stubBaseSettings(settings, verified: true, cloudEnabled: true);
        _stubTtsIdle(tts);
        for (final size in [const Size(320, 740), const Size(844, 390)]) {
          tester.view.physicalSize = size;
          await _pumpPage(
            tester,
            tts: tts,
            settings: settings,
            englishVoices: [englishTestVoice],
            textScale: 2,
            theme: AppTheme.resolve(subject: subject, brightness: brightness),
          );
          for (final title in ['中文音色', '英文音色']) {
            await _openVoiceSheet(tester, title);
            final sheet = find.byType(BottomSheet);
            expect(sheet, findsOneWidget);
            expect(find.byType(AppSelectionSheet), findsOneWidget);
            expect(tester.widget<BottomSheet>(sheet).showDragHandle, isFalse);
            expect(find.byTooltip('关闭'), findsNothing);
            expect(tester.getRect(sheet).width, closeTo(size.width, .1));
            expect(
              tester.getRect(sheet).height,
              lessThanOrEqualTo(size.height * .7),
            );
            final heading = _sheetText(title);
            final headingRect = tester.getRect(heading);
            expect(headingRect.center.dx, closeTo(size.width / 2, .1));
            expect(
              headingRect.top - tester.getRect(sheet).top,
              closeTo(SpacingTokens.md, .1),
            );
            expect(
              tester.widget<Text>(heading).style?.fontWeight,
              FontWeight.w600,
            );
            final group = find
                .descendant(of: sheet, matching: find.byType(AppTileGroup))
                .first;
            expect(tester.getRect(group).left, tester.getRect(sheet).left);
            expect(tester.getRect(group).width, tester.getRect(sheet).width);
            final selectedRows = tester
                .widgetList<AppTile>(
                  find.descendant(of: sheet, matching: find.byType(AppTile)),
                )
                .where((row) => row.selected);
            expect(selectedRows.single.title, title == '中文音色' ? '晓晓' : 'Jenny');
            final target = find.descendant(
              of: sheet,
              matching: find.text(title == '中文音色' ? '晓晓' : 'Jenny'),
            );
            await Scrollable.ensureVisible(
              tester.element(target),
              alignment: .5,
            );
            await tester.pumpAndSettle();
            expect(target.hitTestable(), findsOneWidget);
            expect(tester.takeException(), isNull);
            await tester.tapAt(const Offset(8, 8));
            await tester.pumpAndSettle();
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 5));
        }
      });
    }
  }

  testWidgets('Fish 官方模型按免费付费展示，先验证再保存且不自动启用', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    _stubBaseSettings(settings);
    _stubTtsIdle(tts);
    final steps = <String>[];
    when(() => tts.verifyFish(any())).thenAnswer((_) async {
      steps.add('verify');
    });
    when(
      () => settings.saveFishTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
        model: any(named: 'model'),
      ),
    ).thenAnswer((_) async {
      steps.add('save');
    });
    when(
      () => settings.markFishTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    ).thenAnswer((_) async {
      steps.add('mark');
    });
    when(() => settings.setTtsBackend(any())).thenAnswer((_) async {});
    when(() => settings.setTtsCloudEnabled(any())).thenAnswer((_) async {});
    await _pumpPage(tester, tts: tts, settings: settings);
    final card = _serviceCard(TtsBackend.fish);
    final toggle = find.descendant(of: card, matching: find.byType(Switch));
    expect(tester.widget<Switch>(toggle).onChanged, isNull);
    final selector = find.descendant(
      of: card,
      matching: find.byKey(const ValueKey('fish-model-selector')),
    );
    await Scrollable.ensureVisible(tester.element(selector));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: card, matching: find.text('输入模型 ID 或从列表选择')),
      findsOneWidget,
    );
    await tester.tap(selector);
    await tester.pumpAndSettle();
    expect(find.text('s2.1-pro-free · 免费'), findsOneWidget);
    expect(find.text('s3-pro · 付费'), findsOneWidget);
    expect(find.text('future-tts · 价格未提供'), findsOneWidget);
    await tester.tap(find.text('s3-pro · 付费'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('fish-model-input')))
          .controller!
          .text,
      's3-pro',
    );
    final keyField = find
        .descendant(of: card, matching: find.byType(TextField))
        .at(1);
    await tester.enterText(keyField, 'fish-widget-key');
    expect(tester.widget<TextField>(keyField).obscureText, isTrue);
    final save = find.descendant(of: card, matching: find.text('保存并验证'));
    await Scrollable.ensureVisible(tester.element(save));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(steps, ['verify', 'save', 'mark']);
    final config =
        verify(() => tts.verifyFish(captureAny())).captured.single
            as FishTtsConfig;
    expect(config.model, 's3-pro');
    expect(config.apiKey, 'fish-widget-key');
    expect(tester.widget<Switch>(toggle).value, isFalse);
    verifyNever(() => settings.setTtsBackend(any()));
    await Scrollable.ensureVisible(tester.element(toggle));
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    verify(() => settings.setTtsBackend(TtsBackend.fish)).called(1);
    expect(tester.widget<Switch>(toggle).value, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Fish 可输入目录外模型，修改可取消，删除需确认', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    _stubBaseSettings(settings);
    _stubTtsIdle(tts);
    FishTtsConfig? saved;
    when(() => settings.readFishTtsConfig()).thenAnswer((_) async => saved);
    when(() => settings.isFishTtsVerified())
        .thenAnswer((_) async => saved != null);
    when(() => tts.verifyFish(any())).thenAnswer((_) async {});
    when(
      () => settings.saveFishTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
        model: any(named: 'model'),
      ),
    ).thenAnswer((invocation) async {
      saved = FishTtsConfig(
        base: Uri.parse(invocation.namedArguments[#baseUrl] as String),
        apiKey: invocation.namedArguments[#apiKey] as String,
        model: invocation.namedArguments[#model] as String,
      );
    });
    when(
      () => settings.markFishTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    ).thenAnswer((_) async {});
    when(() => settings.deleteFishTtsConfig()).thenAnswer((_) async {
      saved = null;
    });
    await _pumpPage(tester, tts: tts, settings: settings);
    final card = _serviceCard(TtsBackend.fish);
    final input = find.byKey(const ValueKey('fish-model-input'));
    final save = find.descendant(of: card, matching: find.byType(FilledButton));
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(
      find.descendant(of: card, matching: find.byType(TextField)).at(1),
      'manual-model-key',
    );
    await tester.enterText(input, '   ');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    await tester.enterText(input, ' s3-pro-free ');
    await Scrollable.ensureVisible(tester.element(save));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    final config =
        verify(() => tts.verifyFish(captureAny())).captured.single
            as FishTtsConfig;
    expect(config.model, 's3-pro-free');
    expect(saved!.model, 's3-pro-free');
    verifyNever(() => settings.setTtsBackend(any()));

    final edit = _serviceAction(TtsBackend.fish, 'tts-edit-action');
    await Scrollable.ensureVisible(tester.element(edit));
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input).controller!.text, 's3-pro-free');
    await tester.enterText(input, 's2.1-pro-free');
    final cancel = find.descendant(of: card, matching: find.text('取消'));
    await Scrollable.ensureVisible(tester.element(cancel));
    await tester.pumpAndSettle();
    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(saved!.model, 's3-pro-free');
    expect(
      find.descendant(of: card, matching: find.text('s3-pro-free')),
      findsOneWidget,
    );

    final remove = _serviceAction(TtsBackend.fish, 'tts-delete-action');
    await Scrollable.ensureVisible(tester.element(remove));
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    verifyNever(() => settings.deleteFishTtsConfig());
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('删除')),
    );
    await tester.pumpAndSettle();
    verify(() => settings.deleteFishTtsConfig()).called(1);
    expect(saved, isNull);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Fish 验证失败不保存，显示可重试原因', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    _stubBaseSettings(settings);
    _stubTtsIdle(tts);
    when(() => tts.verifyFish(any())).thenThrow(
      const FishTtsException(
        'Fish Audio API Key 无效',
        kind: FishTtsErrorKind.authentication,
      ),
    );
    await _pumpPage(tester, tts: tts, settings: settings);
    final card = _serviceCard(TtsBackend.fish);
    final fields = find.descendant(of: card, matching: find.byType(TextField));
    await tester.enterText(fields.at(1), 'wrong-key');
    final model = find.byKey(const ValueKey('fish-model-selector'));
    await Scrollable.ensureVisible(tester.element(model));
    await tester.pumpAndSettle();
    await tester.tap(model);
    await tester.pumpAndSettle();
    await tester.tap(find.text('s2.1-pro-free · 免费'));
    await tester.pumpAndSettle();
    final save = find.descendant(of: card, matching: find.text('保存并验证'));
    await Scrollable.ensureVisible(tester.element(save));
    await tester.pumpAndSettle();
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('Fish Audio API Key 无效'), findsOneWidget);
    verifyNever(
      () => settings.saveFishTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
        model: any(named: 'model'),
      ),
    );
    expect(
      tester
          .widget<FilledButton>(
            find.ancestor(of: save, matching: find.byType(FilledButton)),
          )
          .onPressed,
      isNotNull,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('Fish 音色编辑与试听：$subject / $brightness / 窄屏与横屏大字号', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 900);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final tts = _MockTtsService(), settings = _MockSettingsRepository();
        _stubBaseSettings(settings, verified: true);
        _stubTtsIdle(tts);
        when(() => settings.isFishTtsVerified()).thenAnswer((_) async => true);
        when(() => settings.readFishTtsConfig()).thenAnswer(
          (_) async => FishTtsConfig(
            base: Uri.parse(FishTtsClient.defaultBaseUrl),
            apiKey: 'widget-key',
          ),
        );
        when(
          () => settings.setFishTtsVoice(
            any(),
            english: any(named: 'english'),
            name: any(named: 'name'),
          ),
        ).thenAnswer((_) async {});
        await _pumpPage(
          tester,
          tts: tts,
          settings: settings,
          textScale: 2,
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
        );
        for (final english in [false, true]) {
          await _openVoiceSheet(
            tester,
            english ? '英文音色' : '中文音色',
            backend: TtsBackend.fish,
          );
          expect(_sheetText('使用音色 ID'), findsNothing);
          final voiceName = english ? 'English Reader' : '中文朗读';
          final voiceTile = find.ancestor(
            of: _sheetText(voiceName),
            matching: find.byType(AppTile),
          );
          final play = find.descendant(
            of: voiceTile,
            matching: find.byTooltip('试听'),
          );
          await Scrollable.ensureVisible(tester.element(play));
          await tester.pumpAndSettle();
          await tester.tap(play);
          await tester.pumpAndSettle();
          verify(
            () => settings.setFishTtsVoice(
              english ? 'en-reference' : 'zh-reference',
              english: english,
              name: voiceName,
            ),
          ).called(1);
          final calls = verify(
            () => tts.previewCloud(
              any(),
              voice: captureAny(named: 'voice'),
              backend: TtsBackend.fish,
            ),
          ).captured;
          expect(
            (calls.single as WorkerTtsVoice).shortName,
            english ? 'en-reference' : 'zh-reference',
          );
          expect(tester.takeException(), isNull);
          Navigator.of(tester.element(voiceTile)).pop();
          await tester.pumpAndSettle();
          tester.view.physicalSize = const Size(1000, 500);
          await tester.pumpAndSettle();
        }
        final edit = find.descendant(
          of: _serviceCard(TtsBackend.fish),
          matching: find.text('修改'),
        );
        await Scrollable.ensureVisible(tester.element(edit));
        await tester.pumpAndSettle();
        await tester.tap(edit);
        await tester.pumpAndSettle();
        final model = find.descendant(
          of: _serviceCard(TtsBackend.fish),
          matching: find.byKey(const ValueKey('fish-model-selector')),
        );
        await Scrollable.ensureVisible(tester.element(model));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        tester.view.physicalSize = const Size(320, 900);
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(tester.element(model));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final mimoCard = _serviceCard(TtsBackend.mimo);
        final mimoKey = find.descendant(
          of: mimoCard,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is TextField &&
                widget.decoration?.labelText == 'MiMo API Key',
          ),
        );
        await tester.enterText(mimoKey, 'theme-key');
        final mimoSelector = find.byKey(const ValueKey('mimo-model-selector'));
        await Scrollable.ensureVisible(tester.element(mimoSelector));
        await tester.pumpAndSettle();
        await tester.tap(mimoSelector);
        await tester.pumpAndSettle();
        await tester.tap(_sheetText('mimo-future-tts'));
        await tester.pumpAndSettle();
        final mimoInput = find.byKey(const ValueKey('mimo-model-input'));
        expect(
          tester.widget<TextField>(mimoInput).controller!.text,
          'mimo-future-tts',
        );
        await tester.enterText(mimoInput, 'proxy/custom-speech');
        tester.view.physicalSize = const Size(1000, 500);
        await tester.pumpAndSettle();
        await Scrollable.ensureVisible(tester.element(mimoInput));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('AC1 未配置服务时开关禁用并展示配置表单', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: false);
    _stubTtsIdle(tts);

    await _pumpPage(tester, tts: tts, settings: settings);

    expect(find.text('自建 Worker TTS'), findsOneWidget);
    for (final label in ['服务地址', 'API Key', '保存并验证']) {
      expect(
        find.descendant(
          of: _serviceCard(TtsBackend.worker),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('已验证 · tts.cloudm.cc'), findsNothing);
    final cloudSwitch = tester.widget<Switch>(find.byType(Switch).first);
    expect(cloudSwitch.onChanged, isNull);
    // 未开启时不加载音色目录。
    verifyNever(() => tts.listCloudVoices(backend: TtsBackend.worker));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('MiMo 模型支持接口选择与输入，目录可重试，修改模型先验证再保存', (tester) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService(), settings = _MockSettingsRepository();
    _stubBaseSettings(settings);
    _stubTtsIdle(tts);
    MimoTtsConfig? saved;
    final steps = <String>[];
    when(() => settings.readMimoTtsConfig()).thenAnswer((_) async => saved);
    when(() => settings.isMimoTtsVerified())
        .thenAnswer((_) async => saved != null);
    when(() => tts.verifyMimo(any())).thenAnswer((invocation) async {
      final config = invocation.positionalArguments.single as MimoTtsConfig;
      steps.add('verify:${config.model}');
    });
    when(
      () => settings.saveMimoTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
        model: any(named: 'model'),
      ),
    ).thenAnswer((invocation) async {
      saved = MimoTtsConfig(
        base: Uri.parse(invocation.namedArguments[#baseUrl] as String),
        apiKey: invocation.namedArguments[#apiKey] as String,
        model: invocation.namedArguments[#model] as String,
      );
      steps.add('save:${saved!.model}');
    });
    when(
      () => settings.markMimoTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    ).thenAnswer((invocation) async {
      final expected =
          invocation.namedArguments[#expectedConfig] as MimoTtsConfig;
      expect(expected.model, saved!.model);
      steps.add('mark:${expected.model}');
    });
    final requests = <http.Request>[];
    await _pumpPage(
      tester,
      tts: tts,
      settings: settings,
      mimoTransport: MockClient((request) async {
        requests.add(request);
        return requests.length == 1
            ? http.Response('private-key', 401)
            : http.Response(jsonEncode(mimoModelsFixture()), 200);
      }),
    );
    Future<void> tap(Finder target) async {
      await Scrollable.ensureVisible(tester.element(target));
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    final card = _serviceCard(TtsBackend.mimo);
    final fields = find.descendant(of: card, matching: find.byType(TextField));
    await tester.enterText(fields.at(0), 'https://proxy.example/mimo/v1');
    await tester.enterText(fields.at(1), 'private-key');
    await tap(find.byKey(const ValueKey('mimo-model-selector')));
    expect(_sheetText('模型暂时无法读取'), findsOneWidget);
    await tap(_sheetText('重试'));
    expect(requests, hasLength(2));
    expect(
      requests.last.url.toString(),
      'https://proxy.example/mimo/v1/models',
    );
    expect(requests.last.headers['api-key'], 'private-key');
    expect(_sheetText('mimo-future-asr'), findsNothing);
    final clone = tester.widget<AppTile>(
      find.ancestor(
        of: _sheetText('mimo-v2.5-tts-voiceclone'),
        matching: find.byType(AppTile),
      ),
    );
    expect(clone.onTap, isNull);
    expect(clone.subtitle, contains('参考音频'));
    await tap(_sheetText('mimo-future-tts'));
    final input = find.byKey(const ValueKey('mimo-model-input'));
    expect(tester.widget<TextField>(input).controller!.text, 'mimo-future-tts');
    expect(steps, isEmpty);
    for (final model in ['mimo-future-tts', 'proxy/custom-speech']) {
      if (saved != null) {
        await tap(_serviceAction(TtsBackend.mimo, 'tts-edit-action'));
        await tester.enterText(input, ' $model ');
      }
      await tap(find.descendant(of: card, matching: find.text('保存并验证 MiMo')));
      expect(saved!.model, model);
      expect(steps.sublist(steps.length - 3), [
        'verify:$model',
        'save:$model',
        'mark:$model',
      ]);
      verifyNever(() => settings.setTtsBackend(any()));
    }
    await tap(_serviceAction(TtsBackend.mimo, 'tts-edit-action'));
    await tester.enterText(input, 'mimo-unsaved-tts');
    await tap(find.descendant(of: card, matching: find.text('取消')));
    await tap(_serviceAction(TtsBackend.mimo, 'tts-edit-action'));
    expect(
      tester.widget<TextField>(input).controller!.text,
      'proxy/custom-speech',
    );
    when(() => tts.verifyMimo(any())).thenThrow(
      const MimoTtsException('该模型不可用', kind: MimoTtsErrorKind.request),
    );
    await tester.enterText(input, 'mimo-invalid-tts');
    await tap(find.descendant(of: card, matching: find.text('保存并验证 MiMo')));
    expect(find.text('该模型不可用'), findsOneWidget);
    expect(saved!.model, 'proxy/custom-speech');
    expect(steps, hasLength(6));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('MiMo 配置需验证后才能开启，修改时密钥默认遮罩且可查看', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: false);
    _stubTtsIdle(tts);
    when(() => tts.verifyMimo(any())).thenAnswer((_) async {});
    when(
      () => settings.saveMimoTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
        model: any(named: 'model'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => settings.markMimoTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    ).thenAnswer((_) async {});
    when(() => settings.setTtsBackend(any())).thenAnswer((_) async {});
    when(() => settings.setTtsCloudEnabled(any())).thenAnswer((_) async {});
    when(() => settings.readMimoTtsConfig()).thenAnswer(
      (_) async => MimoTtsConfig(
        base: Uri.parse('https://api.xiaomimimo.com/v1'),
        apiKey: 'mimo-widget-private-key',
      ),
    );

    await _pumpPage(tester, tts: tts, settings: settings);
    expect(find.text('MiMo TTS'), findsOneWidget);
    expect(find.text('保存并验证 MiMo'), findsOneWidget);

    final keyField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.labelText == 'MiMo API Key',
    );
    await tester.enterText(keyField, 'mimo-widget-private-key');
    final saveButton = find.text('保存并验证 MiMo');
    await tester.tap(saveButton);
    await tester.pumpAndSettle();
    verify(() => tts.verifyMimo(any())).called(1);
    verify(
      () => settings.saveMimoTtsConfig(
        baseUrl: 'https://api.xiaomimimo.com/v1',
        apiKey: 'mimo-widget-private-key',
        model: 'mimo-v2.5-tts',
      ),
    ).called(1);

    final mimoCard = find.ancestor(
      of: find.text('MiMo TTS'),
      matching: find.byType(ColoredCard),
    );
    final mimoSwitch = find.descendant(
      of: mimoCard,
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(mimoSwitch).value, isFalse);

    await tester.tap(find.descendant(of: mimoCard, matching: find.text('修改')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(keyField).controller?.text,
      'mimo-widget-private-key',
    );
    expect(tester.widget<TextField>(keyField).obscureText, isTrue);
    await tester.tap(
      find.descendant(of: mimoCard, matching: find.byTooltip('显示密钥')),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(keyField).obscureText, isFalse);
    await tester.tap(find.descendant(of: mimoCard, matching: find.text('取消')));
    await tester.pumpAndSettle();

    await tester.tap(mimoSwitch);
    await tester.pumpAndSettle();
    verify(() => settings.setTtsBackend(TtsBackend.mimo)).called(1);
    verify(() => settings.setTtsCloudEnabled(true)).called(1);
    expect(find.textContaining('已验证 · api.xiaomimimo.com'), findsOneWidget);
    await tester.tap(mimoSwitch);
    await tester.pumpAndSettle();
    verify(() => settings.setTtsBackend(TtsBackend.none)).called(1);
    verify(() => settings.setTtsCloudEnabled(false)).called(1);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('宽屏音频设置将 Worker 与 MiMo 服务卡片并列显示', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true);
    _stubTtsIdle(tts);
    when(() => settings.isMimoTtsVerified()).thenAnswer((_) async => true);
    when(() => settings.readMimoTtsConfig()).thenAnswer(
      (_) async => MimoTtsConfig(
        base: Uri.parse('https://api.xiaomimimo.com/v1'),
        apiKey: 'mimo-widget-private-key',
      ),
    );

    await _pumpPage(tester, tts: tts, settings: settings);

    final workerCard = find.ancestor(
      of: find.text('自建 Worker TTS'),
      matching: find.byType(ColoredCard),
    );
    final mimoCard = find.ancestor(
      of: find.text('MiMo TTS'),
      matching: find.byType(ColoredCard),
    );
    expect(workerCard, findsOneWidget);
    expect(mimoCard, findsOneWidget);
    final workerRect = tester.getRect(workerCard);
    final mimoRect = tester.getRect(mimoCard);
    expect(mimoRect.top, closeTo(workerRect.top, 1));
    expect(workerRect.left, lessThan(mimoRect.left));
    expect(find.text('已验证 · api.xiaomimimo.com'), findsOneWidget);
    expect(
      find.descendant(of: workerCard, matching: find.textContaining('模型')),
      findsNothing,
    );
    expect(find.textContaining('开启右上角开关'), findsNothing);
    expect(
      find.descendant(
        of: workerCard,
        matching: find.byType(DropdownButton<String>),
      ),
      findsNothing,
    );
    final actionRow = find.descendant(
      of: workerCard,
      matching: find.byKey(const ValueKey('tts-service-action-row')),
    );
    expect(
      tester
          .widgetList<TextButton>(
            find.descendant(of: actionRow, matching: find.byType(TextButton)),
          )
          .map((button) => button.key),
      [
        const ValueKey('tts-chinese-voice-action'),
        const ValueKey('tts-english-voice-action'),
        const ValueKey('tts-edit-action'),
        const ValueKey('tts-delete-action'),
      ],
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('服务验证状态读取完成前不闪出未验证表单', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    final workerVerified = Completer<bool>();
    final mimoVerified = Completer<bool>();
    final fishVerified = Completer<bool>();
    _stubBaseSettings(settings);
    _stubTtsIdle(tts);
    when(() => settings.isWorkerTtsVerified())
        .thenAnswer((_) => workerVerified.future);
    when(() => settings.isMimoTtsVerified())
        .thenAnswer((_) => mimoVerified.future);
    when(() => settings.isFishTtsVerified())
        .thenAnswer((_) => fishVerified.future);

    await _pumpPage(tester, tts: tts, settings: settings);

    expect(find.text('正在读取服务配置…'), findsNWidgets(3));
    expect(find.byType(TextField), findsNothing);
    for (final backend in [
      TtsBackend.worker,
      TtsBackend.mimo,
      TtsBackend.fish,
    ]) {
      final card = _serviceCard(backend);
      expect(
        tester
            .widget<Switch>(
              find.descendant(of: card, matching: find.byType(Switch)),
            )
            .onChanged,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
              _serviceAction(backend, 'tts-chinese-voice-action'),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
              _serviceAction(backend, 'tts-english-voice-action'),
            )
            .onPressed,
        isNull,
      );
    }

    workerVerified.complete(true);
    mimoVerified.complete(true);
    fishVerified.complete(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(find.text('正在读取服务配置…'), findsNothing);
    expect(find.text('已验证 · tts.cloudm.cc'), findsOneWidget);
    expect(find.text('已验证 · api.xiaomimimo.com'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('窄屏服务卡片将音色和管理操作保持在同一行', (tester) async {
    tester.view.physicalSize = const Size(360, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.isMimoTtsVerified()).thenAnswer((_) async => true);
    when(() => settings.isFishTtsVerified()).thenAnswer((_) async => true);
    when(() => settings.ttsBackend).thenReturn(TtsBackend.none);
    when(() => settings.ttsCloudEnabled).thenReturn(false);

    await _pumpPage(tester, tts: tts, settings: settings);
    for (final backend in [
      TtsBackend.worker,
      TtsBackend.mimo,
      TtsBackend.fish,
    ]) {
      final chineseVoice = _serviceAction(backend, 'tts-chinese-voice-action');
      await Scrollable.ensureVisible(
        tester.element(chineseVoice),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      final actionRow = _serviceAction(backend, 'tts-service-action-row');
      final controls = tester.widgetList<TextButton>(
        find.descendant(of: actionRow, matching: find.byType(TextButton)),
      );
      expect(controls.map((button) => button.key), [
        const ValueKey('tts-chinese-voice-action'),
        const ValueKey('tts-english-voice-action'),
        const ValueKey('tts-edit-action'),
        const ValueKey('tts-delete-action'),
      ]);
      final positions = controls
          .map((button) => tester.getRect(find.byWidget(button)))
          .toList();
      for (var i = 0; i < positions.length - 1; i++) {
        expect(positions[i].right, lessThanOrEqualTo(positions[i + 1].left));
        expect(positions[i].center.dy, closeTo(positions[i + 1].center.dy, 1));
      }
      for (final label in tester.widgetList<Text>(
        find.descendant(of: actionRow, matching: find.byType(Text)),
      )) {
        expect(label.maxLines, 1);
        expect(label.softWrap, isFalse);
        expect(label.overflow, TextOverflow.ellipsis);
      }
    }
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  for (final inactive in [TtsBackend.worker, TtsBackend.mimo]) {
    testWidgets('未启用的 ${inactive.name} 卡片独立显示和保存中英文音色', (tester) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final tts = _MockTtsService();
      final settings = _MockSettingsRepository();
      _stubBaseSettings(settings, verified: true, cloudEnabled: true);
      _stubTtsIdle(tts);
      final active = inactive == TtsBackend.worker
          ? TtsBackend.mimo
          : TtsBackend.worker;
      when(() => settings.ttsBackend).thenReturn(active);
      when(() => settings.isMimoTtsVerified()).thenAnswer((_) async => true);
      var workerChinese = kDefaultWorkerVoice;
      var mimoChinese = '冰糖';
      var mimoEnglish = 'Mia';
      when(() => settings.ttsCloudVoice).thenAnswer((_) => workerChinese);
      when(() => settings.mimoTtsChineseVoice).thenAnswer((_) => mimoChinese);
      when(() => settings.mimoTtsEnglishVoice).thenAnswer((_) => mimoEnglish);
      when(() => settings.setTtsCloudVoice(any()))
          .thenAnswer((invocation) async {
            workerChinese = invocation.positionalArguments.single as String;
          });
      when(() => settings.setTtsCloudStyle(any())).thenAnswer((_) async {});
      when(() => settings.setMimoTtsChineseVoice(any()))
          .thenAnswer((invocation) async {
            mimoChinese = invocation.positionalArguments.single as String;
          });
      when(() => settings.setMimoTtsEnglishVoice(any()))
          .thenAnswer((invocation) async {
            mimoEnglish = invocation.positionalArguments.single as String;
          });
      // Hive 写入需要真实 async zone，避免卡在 testWidgets 的 fake zone。
      await tester.runAsync(
        () => HiveBoxes.settings.put(
          englishVoiceSettingKey,
          englishTestVoice.shortName,
        ),
      );
      await _pumpPage(
        tester,
        tts: tts,
        settings: settings,
        englishVoices: [englishTestVoice, _englishHdVoice],
      );

      expect(find.text('中 晓晓'), findsOneWidget);
      expect(find.text('英 Jenny'), findsOneWidget);
      expect(find.text('中 冰糖'), findsOneWidget);
      expect(find.text('英 Mia'), findsOneWidget);

      final chineseName = inactive == TtsBackend.mimo ? '茉莉' : '云希';
      await _openVoiceSheet(tester, '中文音色', backend: inactive);
      await tester.tap(_sheetText(chineseName));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: _serviceCard(inactive),
          matching: find.text('中 $chineseName'),
        ),
        findsOneWidget,
      );
      verify(() => tts.previewCloud(any(), backend: inactive)).called(1);

      final englishVoice = inactive == TtsBackend.mimo
          ? kMimoEnglishVoices[1]
          : _englishHdVoice;
      await _openVoiceSheet(tester, '英文音色', backend: inactive);
      await tester.runAsync(
        () => tester.tap(_sheetText(englishVoice.localName)),
      );
      await drainHiveWritesForTesting(tester);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: _serviceCard(inactive),
          matching: find.text('英 ${englishVoice.localName}'),
        ),
        findsOneWidget,
      );
      verify(
        () => tts.previewCloud(any(), voice: englishVoice, backend: inactive),
      ).called(1);
      expect(
        workerChinese,
        inactive == TtsBackend.worker
            ? 'zh-CN-YunxiNeural'
            : kDefaultWorkerVoice,
      );
      expect(mimoChinese, inactive == TtsBackend.mimo ? '茉莉' : '冰糖');
      expect(mimoEnglish, inactive == TtsBackend.mimo ? 'Chloe' : 'Mia');
      expect(
        HiveBoxes.settings.get(englishVoiceSettingKey),
        inactive == TtsBackend.worker
            ? _englishHdVoice.shortName
            : englishTestVoice.shortName,
      );
      for (final backend in [TtsBackend.worker, TtsBackend.mimo]) {
        final toggle = tester.widget<Switch>(
          find.descendant(
            of: _serviceCard(backend),
            matching: find.byType(Switch),
          ),
        );
        expect(toggle.value, backend == active);
      }
      verifyNever(() => settings.setTtsBackend(any()));
      verifyNever(() => settings.setTtsCloudEnabled(any()));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  }

  testWidgets('AC2+AC3 填入地址与 Key 验证成功后开关可用且不产生合成', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: false);
    _stubTtsIdle(tts);
    when(() => tts.verifyCloud(any())).thenAnswer((_) async {});
    when(
      () => settings.saveWorkerTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => settings.markWorkerTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    ).thenAnswer((_) async {});

    await _pumpPage(tester, tts: tts, settings: settings);

    await tester.enterText(
      find.byType(TextField).at(0),
      'https://tts.cloudm.cc',
    );
    await tester.enterText(find.byType(TextField).at(1), 'test-key');

    final saveButton = find.descendant(
      of: _serviceCard(TtsBackend.worker),
      matching: find.text('保存并验证'),
    );
    await Scrollable.ensureVisible(tester.element(saveButton), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    // 验证通过：展示已连接 + 开关可用。
    expect(find.text('已验证 · tts.cloudm.cc'), findsOneWidget);
    final cloudSwitch = tester.widget<Switch>(find.byType(Switch).first);
    expect(cloudSwitch.onChanged, isNotNull);

    // 验证走零成本探测：携带 Key 的 config、无真实合成请求。
    final captured = verify(() => tts.verifyCloud(captureAny())).captured
        .cast<WorkerTtsConfig>();
    expect(captured, hasLength(1));
    expect(captured.single.base, Uri.parse('https://tts.cloudm.cc'));
    expect(captured.single.apiKey, 'test-key');
    verifyNever(() => tts.previewCloud(any(), backend: TtsBackend.worker));

    // 通过后才持久化并标记已验证。
    verify(
      () => settings.saveWorkerTtsConfig(
        baseUrl: 'https://tts.cloudm.cc',
        apiKey: 'test-key',
      ),
    ).called(1);
    verify(
      () => settings.markWorkerTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    ).called(1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('AC2 填错 Key 时提示具体原因且不落盘、开关保持禁用', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: false);
    _stubTtsIdle(tts);
    when(() => tts.verifyCloud(any())).thenThrow(
      const WorkerTtsException(
        'API Key 无效或未授权，请检查后重试',
        kind: WorkerTtsErrorKind.authentication,
      ),
    );

    await _pumpPage(tester, tts: tts, settings: settings);

    await tester.enterText(
      find.byType(TextField).at(0),
      'https://tts.cloudm.cc',
    );
    await tester.enterText(find.byType(TextField).at(1), 'wrong-key');

    final saveButton = find.descendant(
      of: _serviceCard(TtsBackend.worker),
      matching: find.text('保存并验证'),
    );
    await Scrollable.ensureVisible(tester.element(saveButton), alignment: 0.5);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(saveButton);
    await tester.pumpAndSettle();

    expect(find.text('API Key 无效或未授权，请检查后重试'), findsOneWidget);
    expect(find.text('已验证 · tts.cloudm.cc'), findsNothing);
    final cloudSwitch = tester.widget<Switch>(find.byType(Switch).first);
    expect(cloudSwitch.onChanged, isNull);
    // 验证失败不持久化。
    verifyNever(
      () => settings.saveWorkerTtsConfig(
        baseUrl: any(named: 'baseUrl'),
        apiKey: any(named: 'apiKey'),
      ),
    );
    verifyNever(
      () => settings.markWorkerTtsVerified(
        expectedConfig: any(named: 'expectedConfig'),
      ),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('AC9 已验证开启后按标准/DragonHD 分组展示动态音色', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.setTtsCloudVoice(any())).thenAnswer((_) async {});
    when(() => settings.setTtsCloudStyle(any())).thenAnswer((_) async {});
    when(() => tts.previewCloud(any(), backend: TtsBackend.worker))
        .thenAnswer((_) async {});

    await _pumpPage(tester, tts: tts, settings: settings);

    expect(find.text('已验证 · tts.cloudm.cc'), findsOneWidget);
    await _openVoiceSheet(tester, '中文音色');
    expect(find.text('标准音色（Neural）', skipOffstage: false), findsOneWidget);
    expect(find.text('高清音色（DragonHD）', skipOffstage: false), findsOneWidget);
    expect(_sheetText('晓晓'), findsOneWidget);
    expect(find.text('云希', skipOffstage: false), findsOneWidget);
    expect(find.text('晓晓高清', skipOffstage: false), findsOneWidget);
    expect(find.text('在线音色获取失败，已展示内置精选'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('AC9 拉取失败回退内置精选且可试听', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts, cloudVoices: kWorkerFallbackVoices);
    when(() => tts.listCloudVoices(backend: TtsBackend.worker)).thenThrow(
      const WorkerTtsException(
        '网络不可用，请检查网络后重试',
        kind: WorkerTtsErrorKind.network,
      ),
    );
    when(() => settings.setTtsCloudVoice(any())).thenAnswer((_) async {});
    when(() => settings.setTtsCloudStyle(any())).thenAnswer((_) async {});
    when(() => tts.previewCloud(any(), backend: TtsBackend.worker))
        .thenAnswer((_) async {});

    await _pumpPage(tester, tts: tts, settings: settings);

    await _openVoiceSheet(tester, '中文音色');
    expect(find.text('在线音色获取失败，已展示内置精选'), findsOneWidget);
    expect(_sheetText('晓晓'), findsOneWidget);
    expect(find.text('云希', skipOffstage: false), findsOneWidget);
    // 兜底目录全部为标准 Neural 音色，无 DragonHD 分组。
    expect(find.text('高清音色（DragonHD）', skipOffstage: false), findsNothing);

    // 兜底目录仍可选择并试听。
    await _tapVoicePlay(tester, '晓晓');
    verify(() => settings.setTtsCloudVoice('zh-CN-XiaoxiaoNeural')).called(1);
    verify(() => settings.setTtsCloudStyle('poetry-reading')).called(1);
    verify(() => tts.previewCloud(any(), backend: TtsBackend.worker)).called(1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('AC10 选晓晓持久化诗词范读，无匹配风格回落通用', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.setTtsCloudVoice(any())).thenAnswer((_) async {});
    when(() => settings.setTtsCloudStyle(any())).thenAnswer((_) async {});
    when(() => tts.previewCloud(any(), backend: TtsBackend.worker))
        .thenAnswer((_) async {});

    await _pumpPage(tester, tts: tts, settings: settings);

    // 晓晓支持 poetry-reading → 风格随音色持久化为诗词范读。
    await _tapVoicePlay(tester, '晓晓');
    verify(() => settings.setTtsCloudStyle('poetry-reading')).called(1);

    // 晓晓高清 styleList 为空 → bestStyle 回落 general。
    await _tapVoicePlay(tester, '晓晓高清');
    verify(() => settings.setTtsCloudVoice('zh-CN-XiaoxiaoDragonHDNeural'))
        .called(1);
    verify(() => settings.setTtsCloudStyle('general')).called(1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('云端试听失败时显示具体原因', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.setTtsCloudVoice(any())).thenAnswer((_) async {});
    when(() => settings.setTtsCloudStyle(any())).thenAnswer((_) async {});
    when(() => tts.previewCloud(any(), backend: TtsBackend.worker)).thenThrow(
      const WorkerTtsException(
        '语音服务未返回有效音频',
        kind: WorkerTtsErrorKind.response,
      ),
    );

    await _pumpPage(tester, tts: tts, settings: settings);

    await _tapVoicePlay(tester, '晓晓');

    expect(find.text('语音服务未返回有效音频'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('语速拖动期间不落盘，松手才写一次 —— 防抖生效', (tester) async {
    // 回归锁定：原实现 `onChanged` 直接 await setTtsSpeed，
    // Slider 拖动期间逐帧回调 → 一次拖动上百次 Hive 写入。
    //
    // 注意断言范围：`tester.drag` 会自行触发 `onChangeEnd`（松手），所以这里
    // **不**用 drag 验「拖动中」，而是按帧直接回调 `onChanged` —— 这正是拖动
    // 期间真实发生的调用序列。`onChangeEnd` 不参与本用例。
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.setTtsSpeed(any())).thenAnswer((_) async {});

    await _pumpPage(tester, tts: tts, settings: settings);

    final slider = tester.widget<Slider>(find.byType(Slider));

    // 连续 5 帧拖动，每帧间隔 50ms —— 远小于 400ms 防抖窗口。
    for (final value in [0.2, 0.3, 0.4, 0.6, 0.8]) {
      slider.onChanged!(value);
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 拖动全程零落盘。
    verifyNever(() => settings.setTtsSpeed(any()));

    // 停手满一个防抖窗口：只有**最后一次**取值落盘，中途值全部丢弃。
    await tester.pump(TtsSettingsPage.speedPersistDebounce);
    await tester.pump();

    verify(() => settings.setTtsSpeed(0.8)).called(1);
    verifyNever(() => settings.setTtsSpeed(0.2));
    verifyNever(() => settings.setTtsSpeed(0.4));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('语速松手立即落盘，不等防抖窗口', (tester) async {
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.setTtsSpeed(any())).thenAnswer((_) async {});

    await _pumpPage(tester, tts: tts, settings: settings);

    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChanged!(0.3);
    await tester.pump(const Duration(milliseconds: 50));
    verifyNever(() => settings.setTtsSpeed(any()));

    // 松手：不推进防抖窗口也要落盘。
    slider.onChangeEnd!(0.3);
    await tester.pump();

    verify(() => settings.setTtsSpeed(0.3)).called(1);

    // 防抖计时器已被取消 —— 窗口走完不会产生第二次写入。
    // 用 `verifyNever` 而非再次 `verify(...).called(1)`：mocktail 会消费掉
    // 已匹配的调用记录，重复 verify 同一调用只会得到「No matching calls」。
    await tester.pump(TtsSettingsPage.speedPersistDebounce);
    await tester.pump();
    verifyNever(() => settings.setTtsSpeed(any()));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('语速写入失败不抛出、不阻断页面', (tester) async {
    // setTtsSpeed 直接 Hive.put，磁盘满/Box 损坏会抛。计时器回调里未捕获的
    // 异常会成为 unhandled error 并让测试失败 —— 这里锁定它被吞下并记日志。
    final tts = _MockTtsService();
    final settings = _MockSettingsRepository();
    _stubBaseSettings(settings, verified: true, cloudEnabled: true);
    _stubTtsIdle(tts);
    when(() => settings.setTtsSpeed(any())).thenThrow(StateError('磁盘写入失败'));

    await _pumpPage(tester, tts: tts, settings: settings);

    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChangeEnd!(0.9);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 页面仍在，滑块仍可交互；异常未冒泡（否则本用例会以 unhandled 失败）。
    expect(find.byType(Slider), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });
}
