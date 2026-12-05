import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_router.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/widgets/floating_companion_scope.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_overlay_host.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/pet_asset_fixture.dart';

class _PositionSettings extends PetSettingsRepository {
  _PositionSettings({PetPreferences initial = const PetPreferences()})
    : preferences = ValueNotifier(initial);
  final ValueNotifier<PetPreferences> preferences;
  var writes = 0;
  @override
  PetPreferences get() => preferences.value;
  @override
  Future<void> setPosition({
    required double width,
    required double height,
  }) async {
    writes++;
    preferences.value = PetPreferences(
      widthFraction: width,
      heightFraction: height,
    );
  }
}

void main() {
  testWidgets('真实浮层使用正背面姿态沿Y轴移动，全程正立，竖直段拖动接管后复位', (tester) async {
    final settings = _PositionSettings(
      initial: const PetPreferences(widthFraction: .55, heightFraction: .35),
    );
    addTearDown(settings.preferences.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late Directory directory;
    late InstalledPetPack installed;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('pet-facing-test-');
      final fixture = PetAssetFixture(directionalMovement: true);
      final metadata =
          jsonDecode(jsonEncode(fixture.metadata)) as Map<String, dynamic>;
      final plan =
          metadata['plans']['${PetAssetFixture.identity}/move/idle']
              as Map<String, dynamic>;
      for (final section in ['enter', 'cycle', 'exit']) {
        for (final pose in plan[section] as List) {
          (pose as Map<String, dynamic>)['ms'] = 100;
        }
      }
      plan['cycles'] = 12;
      for (final chunk in fixture.pack.chunks) {
        final file = File('${directory.path}/${chunk.path}');
        await file.parent.create(recursive: true);
        await File('assets/pets/previews/tiger-juvenile-adventure.webp')
            .copy(file.path);
      }
      installed = InstalledPetPack(
        directory.path,
        PetAnimationPack.decode(
          jsonEncode(metadata),
          id: PetAssetFixture.id,
          version: fixture.version,
        ),
      );
    });
    addTearDown(() => directory.delete(recursive: true));
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => const Scaffold())],
    );
    addTearDown(router.dispose);
    final app = ProviderScope(
      overrides: [
        appRouterProvider.overrideWithValue(router),
        petCollectionProvider.overrideWithValue(
          PetCollectionState.empty().copyWith(
            activePetId: 'tiger',
            companions: {
              'tiger': const PetCompanionState(
                speciesId: 'tiger',
                experience: 20,
              ),
            },
          ),
        ),
        petSettingsRepositoryProvider.overrideWithValue(settings),
        petPreferencesProvider.overrideWith((ref) {
          void changed() => ref.invalidateSelf();
          settings.preferences.addListener(changed);
          ref.onDispose(() => settings.preferences.removeListener(changed));
          return settings.get();
        }),
        installedPetPackProvider.overrideWith((ref, id) => installed),
        petAssetServiceProvider.overrideWith(
          (ref) => Completer<PetAssetService>().future,
        ),
      ],
      child: MaterialApp.router(
        routerConfig: router,
        builder: (_, child) => PetOverlayHost(child: child!),
      ),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    final character = find.byType(PetCharacter);
    var controller = tester.widget<PetCharacter>(character).controller!;
    final dock = tester.getCenter(character);
    Offset paintedAxis(Offset localPoint) {
      final box = tester.renderObject<RenderBox>(character);
      final axis =
          box.localToGlobal(localPoint) -
          box.localToGlobal(const Offset(40, 40));
      return axis / axis.distance;
    }

    Future<void> tick() async {
      await tester.pump(const Duration(milliseconds: 80));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    Future<void> startMove() async {
      await tester.longPress(character);
      await tester.pumpAndSettle();
      await tester.tap(find.text('走一走'));
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 20 && !controller.isAnimating; i++) {
        await tick();
      }
      expect(controller.activeAction, 'move');
      expect(controller.isAnimating, isTrue);
    }

    await startMove();
    var previous = tester.getCenter(character);
    final headings = <Offset>{};
    for (var i = 0; i < 200; i++) {
      await tick();
      final center = tester.getCenter(character);
      final delta = center - previous;
      previous = center;
      if (!controller.isAnimating) break;
      expect(
        (paintedAxis(const Offset(40, 80)) - const Offset(0, 1)).distance,
        lessThan(.001),
        reason: '所有方向脚都在身体下方，不能把侧视图旋转成侧躺',
      );
      if (delta.distance < .001 ||
          controller.travelOffset == Offset.zero ||
          delta.dx.abs() > .001 && delta.dy.abs() > .001) {
        continue;
      }
      final direction = delta / delta.distance;
      final sheet = direction.dy < -.01
          ? 'moveBack'
          : direction.dy > .01
          ? 'moveFront'
          : 'move';
      expect(
        controller.displayedPose!.sheet,
        '${PetAssetFixture.identity}/$sheet',
      );
      if (sheet == 'move') {
        expect(
          (paintedAxis(const Offset(80, 40)) - direction).distance,
          lessThan(.001),
          reason:
              'progress=${controller.progress} offset=${controller.travelOffset} '
              'delta=$delta pose=${controller.displayedPose!.frame} flip=${controller.travelFlipX}',
        );
      }
      headings.add(
        Offset(direction.dx.roundToDouble(), direction.dy.roundToDouble()),
      );
      if (direction.dx < 0) {
        expect(
          (paintedAxis(const Offset(40, 80)) - const Offset(0, 1)).distance,
          lessThan(.001),
          reason: '向左移动使用镜像，不能倒立',
        );
      }
    }
    expect(headings, {const Offset(1, 0), const Offset(0, -1)});
    expect(controller.isAnimating, isFalse);
    for (var i = 0; i < 20 && controller.isBusy; i++) {
      await tick();
    }
    final destination = Offset(342, dock.dy - 112);
    expect(
      (tester.getCenter(character) - destination).distance,
      lessThan(.001),
    );
    expect(paintedAxis(const Offset(80, 40)), const Offset(1, 0));
    expect(settings.writes, 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    controller = tester.widget<PetCharacter>(character).controller!;
    expect(
      (tester.getCenter(character) - destination).distance,
      lessThan(.001),
    );
    expect(settings.writes, 1, reason: '重新创建浮层只读取已保存的运动终点');

    await startMove();
    for (var i = 0; i < 100; i++) {
      await tick();
      if (controller.travelOffset.dy.abs() > 1) break;
    }
    expect(controller.travelOffset.dy.abs(), greaterThan(1));
    expect(paintedAxis(const Offset(40, 80)), const Offset(0, 1));
    final movingCenter = tester.getCenter(character);
    final gesture = await tester.startGesture(movingCenter);
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    final grabbed = tester.getCenter(character);
    expect(
      (grabbed - movingCenter).distance,
      lessThanOrEqualTo(30),
      reason: '开始拖动不能先跳回原停靠点',
    );
    await gesture.moveBy(const Offset(-40, 30));
    await tester.pump();
    expect(
      (tester.getCenter(character) - grabbed - const Offset(-40, 30)).distance,
      lessThan(.001),
      reason: '转向后的拖动仍使用屏幕坐标',
    );
    expect(paintedAxis(const Offset(80, 40)), const Offset(1, 0));
    expect(controller.isAnimating, isFalse);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(settings.writes, 2);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('拖到屏幕中部松手保持原位，重新打开和横竖屏保持横纵比例', (tester) async {
    final settings = _PositionSettings();
    addTearDown(settings.preferences.dispose);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget app() => ProviderScope(
      overrides: [
        petCollectionProvider.overrideWithValue(
          PetCollectionState.empty().copyWith(
            activePetId: 'tiger',
            companions: {'tiger': const PetCompanionState(speciesId: 'tiger')},
          ),
        ),
        petSettingsRepositoryProvider.overrideWithValue(settings),
        petPreferencesProvider.overrideWith((ref) {
          void changed() => ref.invalidateSelf();
          settings.preferences.addListener(changed);
          ref.onDispose(() => settings.preferences.removeListener(changed));
          return settings.get();
        }),
        installedPetPackProvider.overrideWith((ref, id) => null),
        petAssetServiceProvider.overrideWith(
          (ref) => Completer<PetAssetService>().future,
        ),
      ],
      child: MaterialApp(
        home: const Scaffold(),
        builder: (_, child) => PetOverlayHost(child: child!),
      ),
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final character = find.byType(PetCharacter);
    final gesture = await tester.startGesture(tester.getCenter(character));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(100, -180));
    await tester.pump();
    final dropped = tester.getTopLeft(character);
    expect(dropped.dx, inExclusiveRange(100, 220));
    expect(settings.writes, 0, reason: '拖动逐帧不写存储');
    await gesture.up();
    await tester.pumpAndSettle();
    expect((tester.getTopLeft(character) - dropped).distance, lessThan(.001));
    expect(settings.writes, 1);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect((tester.getTopLeft(character) - dropped).distance, lessThan(.001));

    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    final rotated = tester.getTopLeft(character);
    expect(
      rotated.dx,
      moreOrLessEquals(8 + (844 - 16 - 80) * settings.get().widthFraction),
    );
    expect(
      rotated.dy,
      moreOrLessEquals((390 - 8 - 80) * settings.get().heightFraction),
    );
    expect(settings.writes, 1, reason: '旋转不覆盖用户保存的位置');
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect((tester.getTopLeft(character) - dropped).distance, lessThan(.001));
    for (final y in [0.0, 756.0]) {
      final edge = Offset(155, y);
      final gesture = await tester.startGesture(tester.getCenter(character));
      await gesture.moveBy(const Offset(24, 0));
      await tester.pump();
      await gesture.moveBy(edge - tester.getTopLeft(character));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(character), edge);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(character), edge, reason: '顶部/底部停靠重新打开后保留');
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  test('无障碍的任意横向位置不吸边；超出屏幕时仅约束边界', () {
    const bounds = Rect.fromLTWH(8, 64, 304, 520);
    for (final x in [42.0, 120.0, 190.0]) {
      expect(
        resolveCompanionPosition(
          preferred: Offset(x, 200),
          bounds: bounds,
          extent: 80,
          obstacles: [],
        ),
        Offset(x, 200),
      );
    }
    expect(
      resolveCompanionPosition(
        preferred: const Offset(400, -10),
        bounds: bounds,
        extent: 80,
        obstacles: [],
      ),
      const Offset(232, 64),
    );
  });

  test('挡住助手时只移到最近空位，空间被完全占用时隐藏', () {
    const bounds = Rect.fromLTWH(8, 64, 304, 520);
    const assistant = Rect.fromLTWH(132, 200, 56, 56);
    expect(
      resolveCompanionPosition(
        preferred: const Offset(140, 210),
        bounds: bounds,
        extent: 80,
        obstacles: [assistant],
      ),
      const Offset(140, 264),
    );
    expect(
      resolveCompanionPosition(
        preferred: const Offset(140, 210),
        bounds: bounds,
        extent: 80,
        obstacles: [bounds],
      ),
      isNull,
    );
  });
}
