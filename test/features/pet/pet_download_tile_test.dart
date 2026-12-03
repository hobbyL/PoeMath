import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/features/pet/pet_pages.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/pet_asset_fixture.dart';

class _VersionedAssets extends PetAssetService {
  _VersionedAssets({
    required PetAssetFixture old,
    required this.latest,
    bool configured = true,
  }) : current = InstalledPetPack('old', old.pack),
       super(
         manifest: latest.manifest,
         baseUrl: configured ? 'https://example.com/pets/' : '',
       );

  final PetAssetFixture latest;
  InstalledPetPack current;
  final finish = Completer<void>();
  final downloads = <String>[];

  @override
  Future<InstalledPetPack?> installed(String id) async => current;

  @override
  Future<void> download(
    String id, {
    required PetDownloadToken token,
    required void Function(int, int) onProgress,
  }) async {
    downloads.add(id);
    onProgress(50, 100);
    await finish.future;
    token.check();
    current = InstalledPetPack('new', latest.pack);
    revision.value++;
    onProgress(100, 100);
  }
}

void main() {
  Future<void> show(
    WidgetTester tester,
    _VersionedAssets service, {
    AppSubject subject = AppSubject.poem,
    Brightness brightness = Brightness.light,
    double width = 390,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(service.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [petAssetServiceProvider.overrideWith((ref) => service)],
        child: MaterialApp(
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: PetDownloadTile(packId: PetAssetFixture.id),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject $brightness 已下载旧动画可直接更新，大字号保留清理入口', (tester) async {
        final service = _VersionedAssets(
          old: PetAssetFixture(),
          latest: PetAssetFixture(version: 'test-v2'),
        );
        await show(
          tester,
          service,
          subject: subject,
          brightness: brightness,
          width: 320,
          textScale: 2,
        );
        expect(find.text('动画可更新'), findsOneWidget);
        expect(find.byTooltip('清理动画'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('更新'));
        await tester.pumpAndSettle();
        expect(service.downloads, [PetAssetFixture.id]);
        expect(find.text('下载动画 50%'), findsOneWidget);
        expect(find.text('取消'), findsOneWidget);
        expect(service.current.pack.version, 'test-v1');
        service.finish.complete();
        await tester.pumpAndSettle();
        expect(find.text('动画已下载'), findsOneWidget);
        expect(find.text('更新'), findsNothing);
        expect(service.current.pack.version, 'test-v2');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('更新失败保留旧动画并可重新发起', (tester) async {
    final service = _VersionedAssets(
      old: PetAssetFixture(),
      latest: PetAssetFixture(version: 'test-v2'),
    );
    await show(tester, service);
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    service.finish.completeError(const PetAssetException('网络暂不可用'));
    await tester.pumpAndSettle();
    expect(find.text('网络暂不可用'), findsOneWidget);
    expect(service.current.pack.version, 'test-v1');
    final retry = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '更新'),
    );
    expect(retry.onPressed, isNotNull);
    await tester.tap(find.text('更新'));
    await tester.pumpAndSettle();
    expect(service.downloads, [PetAssetFixture.id, PetAssetFixture.id]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('未配置下载源时保留旧动画且禁用更新', (tester) async {
    final service = _VersionedAssets(
      old: PetAssetFixture(),
      latest: PetAssetFixture(version: 'test-v2'),
      configured: false,
    );
    await show(tester, service);
    expect(find.text('离线可用'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '更新'))
          .onPressed,
      isNull,
    );
    expect(service.downloads, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
