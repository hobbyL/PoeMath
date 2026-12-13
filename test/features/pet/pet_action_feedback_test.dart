import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_feedback_test_host.dart';

import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_action_feedback.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/pet_asset_fixture.dart';

class _Assets extends PetAssetService {
  _Assets({bool configured = true, this.current})
    : super(
        manifest: PetAssetFixture(version: 'test-v2').manifest,
        baseUrl: configured ? 'https://example.com/pets/' : '',
      );

  final InstalledPetPack? current;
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
    await finish.future;
    token.check();
    onProgress(100, 100);
  }
}

void main() {
  Future<void> show(
    WidgetTester tester,
    _Assets assets,
    PetPlaybackResult result,
  ) async {
    addTearDown(assets.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [petAssetServiceProvider.overrideWith((ref) => assets)],
        child: MaterialApp(
          builder: appFeedbackTestBuilder,
          home: Consumer(
            builder: (context, ref, _) {
              ref.watch(installedPetPackProvider(PetAssetFixture.id));
              return Scaffold(
                body: TextButton(
                  onPressed: () => showPetActionFeedback(
                    context,
                    ref,
                    PetAssetIdentity.parse(PetAssetFixture.identity),
                    result,
                  ),
                  child: const Text('互动'),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('互动'));
    await tester.pumpAndSettle();
  }

  for (final update in [false, true]) {
    testWidgets('${update ? '旧包缺少动作' : '未安装动画'}可从提示发起${update ? '更新' : '下载'}', (
      tester,
    ) async {
      final assets = _Assets(
        current: update
            ? InstalledPetPack('old', PetAssetFixture().pack)
            : null,
      );
      await show(
        tester,
        assets,
        update ? PetPlaybackResult.unavailable : PetPlaybackResult.missingPack,
      );
      expect(
        find.text(update ? '当前动画不支持这个动作，可更新后再试' : '下载动画后就能互动'),
        findsOneWidget,
      );
      await tester.tap(find.text(update ? '更新' : '下载'));
      await tester.pumpAndSettle();
      expect(assets.downloads, [PetAssetFixture.id]);
      assets.finish.complete();
      await tester.pumpAndSettle();
      expect(find.text('动画已准备好，请再试一次'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('无下载源时说明静态可用，不出现不可执行的下载按钮', (tester) async {
    final assets = _Assets(configured: false);
    await show(tester, assets, PetPlaybackResult.missingPack);
    expect(find.text('动画下载尚未开放，当前可使用静态形象'), findsOneWidget);
    expect(find.text('下载'), findsNothing);
    expect(assets.downloads, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('下载失败显示实际原因，不能报告已经准备好', (tester) async {
    final assets = _Assets();
    await show(tester, assets, PetPlaybackResult.missingPack);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    assets.finish.completeError(const PetAssetException('网络暂不可用'));
    await tester.pumpAndSettle();
    expect(find.text('网络暂不可用'), findsOneWidget);
    expect(find.text('动画已准备好，请再试一次'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('提示所属页面关闭后，下载完成不会再访问已销毁的 ref', (tester) async {
    final assets = _Assets();
    await show(tester, assets, PetPlaybackResult.missingPack);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    assets.finish.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('app-feedback-toast')), findsNothing);
  });

  testWidgets('解码失败提示重试，不误导为缺少资源', (tester) async {
    await show(tester, _Assets(), PetPlaybackResult.failed);
    expect(find.text('动画暂时无法播放，请重试'), findsOneWidget);
    expect(find.text('下载'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
