import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/pet_asset_fixture.dart';

void main() {
  late Directory directory;
  late InstalledPetPack installed;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pet-player-test-');
    final fixture = PetAssetFixture();
    for (final chunk in fixture.pack.chunks) {
      final file = File('${directory.path}/${chunk.path}');
      await file.parent.create(recursive: true);
      await File('assets/pets/previews/tiger-juvenile-adventure.webp')
          .copy(file.path);
    }
    installed = InstalledPetPack(directory.path, fixture.pack);
  });
  tearDown(() => directory.delete(recursive: true));

  testWidgets('原生 WebP 分块播放有限循环，收尾停表并释放图片', (tester) async {
    final controller = PetAnimationController(
      vsync: tester,
      frameSize: 160,
      memoryBudget: 512 * 1024,
    );
    expect(
      await tester.runAsync(() async {
        controller.attach(installed, PetAssetFixture.identity);
        return controller.play('move');
      }),
      true,
    );
    expect(controller.image!.width, 160);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    expect(controller.isAnimating, true);
    expect(controller.cacheBytes, 2 * 160 * 160 * 4);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    expect(controller.isAnimating, false);
    expect(controller.state, 'idle');
    expect(controller.progress, 1);
    final endpoint = controller.image;
    await tester.pump(const Duration(seconds: 5));
    expect(identical(controller.image, endpoint), true);
    controller.releaseMemory();
    expect(controller.image, isNull);
    expect(controller.cacheBytes, 0);
    controller.dispose();
  });

  testWidgets('切换身份时，旧的在途解码不会混入新皮肤', (tester) async {
    final controller = PetAnimationController(vsync: tester);
    controller.attach(installed, PetAssetFixture.identity);
    controller.attach(null, 'tiger/juvenile/mythic');
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(controller.image, isNull);
    expect(controller.cacheBytes, 0);
    expect(await controller.play('move'), false);
    controller.dispose();
  });

  testWidgets('静态预览退场后，原生动画的整个图片区域仍可轻点互动', (tester) async {
    var taps = 0;
    final controller = PetAnimationController(vsync: tester);
    await tester.runAsync(() async {
      controller.attach(installed, PetAssetFixture.identity);
      await controller.play('move');
    });
    controller.cancel();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          installedPetPackProvider.overrideWith((ref, id) => installed),
        ],
        child: MaterialApp(
          home: Center(
            child: PetCharacter(
              identity: const PetAssetIdentity(
                'tiger',
                PetStage.juvenile,
                'adventure',
              ),
              controller: controller,
              onTap: () => taps++,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(controller.image, isNotNull);
    expect(tester.widget<Visibility>(find.byType(Visibility)).visible, false);
    final bounds = tester.getRect(find.byType(PetCharacter));
    await tester.tapAt(bounds.center);
    await tester.tapAt(bounds.topLeft + const Offset(4, 4));
    expect(taps, 2);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('暂停丢弃排队动作；减少动画禁止新播放且不改变数据', (tester) async {
    final controller = PetAnimationController(vsync: tester);
    expect(
      await tester.runAsync(() async {
        controller.attach(installed, PetAssetFixture.identity);
        return controller.play('move');
      }),
      true,
    );
    await controller.play('move');
    controller.enabled = false;
    controller.pause();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump(const Duration(seconds: 1));
    expect(controller.isAnimating, false);
    expect(controller.activeAction, isNull);
    expect(await controller.play('move'), false);
    controller.dispose();
  });
}
