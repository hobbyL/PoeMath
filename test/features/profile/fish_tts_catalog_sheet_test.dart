import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/tts/fish_tts_catalog.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/profile/widgets/fish_tts_model_sheet.dart';
import 'package:poemath/features/profile/widgets/fish_tts_voice_sheet.dart';

import '../../helpers/fish_tts_catalog_fixtures.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _Tts extends Mock implements TtsService {}

class _Store extends SecureCredentialStore {
  @override
  Future<String?> readFishTtsApiKey() async => 'test-key';
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  late SettingsRepository settings;
  late _Tts tts;
  setUpAll(() {
    registerFallbackValue(TtsBackend.fish);
    registerFallbackValue(fishTtsVoice(''));
  });
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    settings = SettingsRepository(credentialStore: _Store());
    tts = _Tts();
    when(() => tts.currentSessionId).thenReturn(1);
    when(() => tts.stop()).thenAnswer((_) async {});
    when(
      () => tts.previewCloud(
        any(),
        voice: any(named: 'voice'),
        backend: any(named: 'backend'),
      ),
    ).thenAnswer((_) async {});
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<void> pump(
    WidgetTester tester,
    http.Client transport, {
    bool english = false,
    List<FishTtsModel>? choices,
    ThemeData? theme,
    double textScale = 1,
  }) async {
    final client = FishTtsClient(httpClient: transport);
    addTearDown(client.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(settings),
          ttsServiceProvider.overrideWithValue(tts),
          fishTtsClientProvider.overrideWithValue(client),
        ],
        child: MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () async {
                      final model = await showFishTtsModelSheet(
                        context,
                        base: Uri.parse(FishTtsClient.defaultBaseUrl),
                        selected: 's3-pro-free',
                      );
                      if (model != null) choices?.add(model);
                    },
                    child: const Text('打开模型'),
                  ),
                  TextButton(
                    onPressed: () =>
                        showFishTtsVoiceSheet(context, english: english),
                    child: const Text('打开音色'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('模型错误可重试，保留目录缺失的当前模型，选择付费模型不自动验证', (tester) async {
    var calls = 0;
    final choices = <FishTtsModel>[];
    await pump(
      tester,
      MockClient((request) async {
        expect(request.headers.containsKey('authorization'), isFalse);
        calls++;
        return calls == 1
            ? http.Response('server error', 503)
            : _json(fishModelsFixture());
      }),
      choices: choices,
    );
    await tap(tester, find.text('打开模型'));
    expect(find.text('模型暂时无法读取'), findsOneWidget);
    await tap(tester, find.text('重试'));
    expect(find.text('s3-pro-free'), findsOneWidget);
    expect(find.textContaining('官方目录暂未列出'), findsOneWidget);
    expect(choices, isEmpty);
    expect(find.text('s2.1-pro-free · 免费'), findsOneWidget);
    await tap(tester, find.text('s3-pro · 付费'));
    expect(choices.single.id, 's3-pro');
    expect(choices.single.pricing, FishTtsPricing.paid);
    expect(find.byType(AppSelectionSheet), findsNothing);
  });

  testWidgets('音色分页和试听沿用 MiMo 行为，保存名称，选中关闭并保留试听', (tester) async {
    final requests = <Uri>[];
    await pump(
      tester,
      MockClient((request) async {
        requests.add(request.url);
        final second = request.url.queryParameters['page_number'] == '2';
        return _json({
          'total': 21,
          'has_more': !second,
          'items': [
            fishVoiceEntry(
              second ? 'second' : 'first',
              second ? '第二个音色' : '第一个音色',
            ),
          ],
        });
      }),
    );
    await tap(tester, find.text('打开音色'));
    expect(find.text('使用音色 ID'), findsNothing);
    expect(find.text('保存并试听'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).decoration!.labelText,
      '搜索音色',
    );
    final firstRow = find.ancestor(
      of: find.text('第一个音色'),
      matching: find.byType(AppTile),
    );
    final preview = find.descendant(
      of: firstRow,
      matching: find.byTooltip('试听'),
    );
    await tester.runAsync(() => tester.tap(preview));
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(settings.fishTtsChineseVoice, 'first');
    expect(settings.fishTtsChineseVoiceName, '第一个音色');
    expect(find.byType(AppSelectionSheet), findsOneWidget);
    final selected = tester.widget<AppTile>(firstRow);
    expect(selected.selected, isTrue);
    await tap(tester, find.text('下一页'));
    expect(requests.last.queryParameters['page_number'], '2');
    expect(find.text('第二个音色'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.text('第二个音色')));
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(settings.fishTtsChineseVoice, 'second');
    expect(find.byType(AppSelectionSheet), findsNothing);
    final calls = verify(
      () => tts.previewCloud(
        any(),
        voice: captureAny(named: 'voice'),
        backend: TtsBackend.fish,
      ),
    ).captured.cast<WorkerTtsVoice>();
    expect(calls.map((v) => v.shortName).toList(), ['first', 'second']);
    verifyNever(() => tts.stop());
  });

  testWidgets('英文音色搜索丢弃迟到响应，个人音色携带筛选并支持错误重试', (tester) async {
    final oldResponse = Completer<http.Response>();
    final requests = <Uri>[];
    var ownedCalls = 0;
    await pump(
      tester,
      MockClient((request) async {
        requests.add(request.url);
        final query = request.url.queryParameters;
        if (query['title'] == 'old') return oldResponse.future;
        if (query['self'] == 'true' && ownedCalls++ == 0) {
          return http.Response('denied', 401);
        }
        return _json({
          'items': [
            fishVoiceEntry(
              'new',
              query['self'] == 'true' ? 'My Reader' : 'New Reader',
              language: 'en',
            ),
          ],
          'total': 1,
        });
      }),
      english: true,
    );
    await tap(tester, find.text('打开音色'));
    final search = find.byType(TextField);
    await tester.enterText(search, 'old');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(requests.last.queryParameters['title'], 'old');
    await tester.enterText(search, 'new');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    oldResponse.complete(
      _json({
        'items': [fishVoiceEntry('old', 'Old Reader')],
        'total': 1,
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('New Reader'), findsOneWidget);
    expect(find.text('Old Reader'), findsNothing);
    expect(requests.last.queryParameters['language'], 'en');
    await tap(tester, find.text('我的音色'));
    expect(find.text('音色暂时无法读取'), findsOneWidget);
    await tap(tester, find.text('重试'));
    expect(find.text('My Reader'), findsOneWidget);
    expect(requests.last.queryParameters['self'], 'true');
    await tester.runAsync(() => tester.tap(find.text('My Reader')));
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(settings.fishTtsEnglishVoice, 'new');
    expect(settings.fishTtsEnglishVoiceName, 'My Reader');
    expect(settings.fishTtsChineseVoice, '');
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('模型列表支持 $subject $brightness 窄屏和横屏大字号', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 900);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final choices = <FishTtsModel>[];
        await pump(
          tester,
          MockClient((_) async => _json(fishModelsFixture())),
          choices: choices,
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          textScale: 2,
        );
        await tap(tester, find.text('打开模型'));
        for (final size in [const Size(320, 900), const Size(1000, 500)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          final option = find.text('s3-pro · 付费');
          await Scrollable.ensureVisible(tester.element(option), alignment: .5);
          await tester.pumpAndSettle();
          expect(option.hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        await tap(tester, find.text('s3-pro · 付费'));
        expect(choices.single.id, 's3-pro');
      });
    }
  }
}
