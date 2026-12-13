import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_feedback_test_host.dart';

import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_router.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/widgets/floating_companion_scope.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_overlay_host.dart';
import 'package:poemath/features/pet/pet_performance.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/pet_asset_fixture.dart';

final _preferences = StateProvider(
  (ref) => const PetPreferences(widthFraction: .55, heightFraction: .35),
);
final _reduceMotion = StateProvider((ref) => false);
final _tickerEnabled = StateProvider((ref) => true);
final _keyboard = StateProvider((ref) => false);
final _hasPack = StateProvider((ref) => true);

class _Choices implements Random {
  _Choices(this.choice);
  final int choice;
  var calls = 0;
  @override
  int nextInt(int max) => calls++ % 2 == 0 ? 0 : choice % max;
  @override
  bool nextBool() => false;
  @override
  double nextDouble() => 0;
}

class _Monitor extends PetPerformanceMonitor {
  void restore() {
    quality = PetRuntimeQuality.normal;
    notifyListeners();
  }
}

class _Settings extends PetSettingsRepository {
  _Settings(this.save);
  final void Function(double width, double height) save;
  var writes = 0;
  Completer<void>? saveGate;
  @override
  Future<void> setPosition({
    required double width,
    required double height,
  }) async {
    writes++;
    await saveGate?.future;
    save(width, height);
  }
}

class _Harness {
  _Harness(this.installed, {this.choice = 0, this.speciesId = 'tiger'});
  final InstalledPetPack installed;
  final int choice;
  final String speciesId;
  final coordinator = FloatingCompanionCoordinator();
  final monitor = _Monitor();
  late ProviderContainer container;
  late GoRouter router;
  late _Settings settings;
  late PetAnimationController controller;
  final started = <String>[];
  String? _previousAction;
  Finder get character => find.byType(PetCharacter);

  Future<void> mount(WidgetTester tester) async {
    router = GoRouter(
      observers: [FloatingCompanionObserver(coordinator)],
      routes: [GoRoute(path: '/', builder: (_, _) => const Scaffold())],
    );
    settings = _Settings((width, height) {
      container.read(_preferences.notifier).state = PetPreferences(
        widthFraction: width,
        heightFraction: height,
      );
    });
    container = ProviderContainer(
      overrides: [
        appRouterProvider.overrideWithValue(router),
        floatingCompanionCoordinatorProvider.overrideWithValue(coordinator),
        petPerformanceProvider.overrideWith((ref) => monitor),
        petCollectionProvider.overrideWithValue(
          PetCollectionState.empty().copyWith(
            activePetId: speciesId,
            companions: {
              speciesId: PetCompanionState(
                speciesId: speciesId,
                experience: 20,
              ),
            },
          ),
        ),
        petSettingsRepositoryProvider.overrideWithValue(settings),
        petPreferencesProvider.overrideWith((ref) => ref.watch(_preferences)),
        installedPetPackProvider.overrideWith(
          (ref, id) => ref.watch(_hasPack) ? installed : null,
        ),
        petAssetServiceProvider.overrideWith(
          (ref) => Completer<PetAssetService>().future,
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          builder: (context, child) => appFeedbackTestHost(
            Consumer(
              builder: (context, ref, _) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  disableAnimations: ref.watch(_reduceMotion),
                  viewInsets: ref.watch(_keyboard)
                      ? const EdgeInsets.only(bottom: 200)
                      : EdgeInsets.zero,
                ),
                child: TickerMode(
                  enabled: ref.watch(_tickerEnabled),
                  child: PetOverlayHost(
                    idleRandom: _Choices(choice),
                    child: child!,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    controller = tester.widget<PetCharacter>(character).controller!;
    controller.addListener(() {
      final action = controller.activeAction;
      if (action != null && action != _previousAction) started.add(action);
      _previousAction = action;
    });
    await waitFor(tester, () => controller.image != null);
  }

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() ready, {
    String? reason,
  }) async {
    for (var i = 0; i < 60 && !ready(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(ready(), isTrue, reason: reason ?? '等待真实图片解码/动作状态完成');
  }

  Future<void> finish(WidgetTester tester) async {
    await waitFor(tester, () => controller.isAnimating);
    await tester.pump(const Duration(milliseconds: 300));
    await waitFor(tester, () => controller.activeAction == null);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    router.dispose();
    container.dispose();
    coordinator.dispose();
  }
}

void main() {
  late Directory directory;
  late InstalledPetPack installed;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pet-idle-test-');
    final fixture = PetAssetFixture(
      directionalMovement: true,
      idleActions: true,
    );
    for (final chunk in fixture.pack.chunks) {
      final file = File('${directory.path}/${chunk.path}');
      await file.parent.create(recursive: true);
      await File('assets/pets/previews/tiger-juvenile-adventure.webp')
          .copy(file.path);
    }
    installed = InstalledPetPack(directory.path, fixture.pack);
  });
  tearDown(() => directory.delete(recursive: true));

  Future<void> chooseAction(
    WidgetTester tester,
    _Harness h,
    String label,
  ) async {
    await tester.longPress(h.character);
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  testWidgets('悬浮菜单明确提示静态模式，不提供无效下载操作', (tester) async {
    final h = _Harness(installed);
    await h.mount(tester);
    try {
      h.container.read(_preferences.notifier).state = const PetPreferences(
        motion: PetMotionMode.still,
      );
      await tester.pump();
      await chooseAction(tester, h, '走一走');
      expect(find.text('已使用静态展示，可在“我的伙伴”中开启动画'), findsOneWidget);
      expect(find.text('下载'), findsNothing);
      expect(h.controller.isBusy, isFalse);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('悬浮菜单提示资源准备中，缺少动作不会误导为需要下载', (tester) async {
    final h = _Harness(
      InstalledPetPack(directory.path, PetAssetFixture().pack),
    );
    await h.mount(tester);
    try {
      await chooseAction(tester, h, '打招呼');
      expect(find.text('当前伙伴暂不支持这个动作'), findsOneWidget);
      expect(find.text('下载'), findsNothing);
      await tester.pumpAndSettle();
      h.container.read(_hasPack.notifier).state = false;
      await tester.pump();
      await chooseAction(tester, h, '走一走');
      expect(find.text('动画正在准备中，请稍候再试'), findsOneWidget);
      expect(h.controller.isBusy, isFalse);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('选择动作后切到后台，旧菜单请求不播放也不显示失败提示', (tester) async {
    final h = _Harness(installed);
    await h.mount(tester);
    try {
      await tester.longPress(h.character);
      await tester.pumpAndSettle();
      await tester.tap(find.text('走一走'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('app-feedback-toast')), findsNothing);
      expect(h.controller.isBusy, isFalse);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await h.close(tester);
    }
  });

  for (final (species, label, flies) in [
    ('phoenix', '展翼飞一圈', true),
    ('dog', '欢快跑一跑', false),
    ('snake', '游一游', false),
  ]) {
    testWidgets('$label 完成后停在终点，只保存一次，后续动作继续使用新位置', (tester) async {
      final fixture = PetAssetFixture(idleActions: true);
      final pack = PetAnimationPack.decode(
        jsonEncode(fixture.metadata).replaceAll('tiger/', '$species/'),
        id: '$species/adventure',
        version: fixture.version,
      );
      final h = _Harness(
        InstalledPetPack(directory.path, pack),
        speciesId: species,
      );
      await h.mount(tester);
      final dock = tester.getCenter(h.character);
      final saveGate = Completer<void>();
      h.settings.saveGate = saveGate;
      try {
        await chooseAction(tester, h, label);
        await h.waitFor(tester, () => h.controller.isAnimating);
        await tester.pump(const Duration(seconds: 1));
        await h.waitFor(tester, () => h.controller.travelOffset.dx.abs() > 1);
        final movement = tester.getCenter(h.character) - dock;
        expect(movement.dx, greaterThan(1));
        expect(movement.dy.abs(), flies ? greaterThan(1) : 0);
        expect(h.settings.writes, 0);
        expect(
          await h.controller.playAction('greet'),
          PetPlaybackResult.queued,
        );
        await tester.pump(const Duration(seconds: 20));
        await h.waitFor(
          tester,
          () =>
              h.controller.activeAction == 'greet' && h.controller.isAnimating,
        );
        final destination = Offset(
          tester.view.physicalSize.width / tester.view.devicePixelRatio - 48,
          dock.dy,
        );
        expect(
          (tester.getCenter(h.character) - destination).distance,
          lessThan(.001),
        );
        await h.finish(tester);
        expect(
          (tester.getCenter(h.character) - destination).distance,
          lessThan(.001),
        );
        expect(h.controller.travelFlipX, isFalse);
        expect(h.settings.writes, 1);
        saveGate.complete();
        await tester.pump();
        expect(
          (tester.getCenter(h.character) - destination).distance,
          lessThan(.001),
          reason: '保存完成前后都应保持运动终点，不闪回出发位置',
        );
        final owner = Object();
        h.coordinator.setHidden(owner, true);
        await tester.pump();
        h.coordinator.setHidden(owner, false);
        await tester.pump();
        await h.waitFor(tester, () => h.controller.image != null);
        expect(
          (tester.getCenter(h.character) - destination).distance,
          lessThan(.001),
        );
        await chooseAction(tester, h, label);
        await h.waitFor(tester, () => h.controller.isAnimating);
        await tester.pump(const Duration(seconds: 1));
        await h.waitFor(tester, () => h.controller.travelOffset.dx < -1);
        expect(tester.getCenter(h.character).dx, lessThan(destination.dx));
        expect(tester.getCenter(h.character).dx, greaterThan(dock.dx));
        expect(h.settings.writes, 1);
      } finally {
        if (!saveGate.isCompleted) saveGate.complete();
        await h.close(tester);
      }
    });
  }

  testWidgets('运动中途被后台打断，不保存尚未到达的终点', (tester) async {
    final h = _Harness(installed);
    await h.mount(tester);
    final dock = tester.getCenter(h.character);
    try {
      await chooseAction(tester, h, '走一走');
      await h.waitFor(tester, () => h.controller.isAnimating);
      await tester.pump(const Duration(seconds: 1));
      await h.waitFor(tester, () => h.controller.travelOffset.distance > 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await h.waitFor(tester, () => h.controller.image != null);
      expect(tester.getCenter(h.character), dock);
      expect(h.settings.writes, 0);
      await tester.runAsync(() => h.controller.play('greet'));
      await tester.pump();
      await h.finish(tester);
      expect(tester.getCenter(h.character), dock);
      expect(h.settings.writes, 0);
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await h.close(tester);
    }
  });

  testWidgets('无需点击会睡觉再自动醒来，轻点立即接管自动睡眠', (tester) async {
    final h = _Harness(installed, choice: 9);
    await h.mount(tester);
    final dock = tester.getCenter(h.character);
    try {
      await tester.pump(const Duration(seconds: 5));
      expect(h.controller.activeAction, isNull);
      await tester.pump(const Duration(seconds: 1));
      await h.waitFor(tester, () => h.controller.isAnimating);
      expect(h.controller.activeAction, 'sleep');
      await h.finish(tester);
      expect(h.controller.state, 'sleeping');
      await tester.pump(const Duration(seconds: 19));
      expect(h.controller.activeAction, isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(h.controller.activeAction, 'wake');
      await h.finish(tester);
      expect(h.controller.state, 'idle');
      await tester.pump(const Duration(seconds: 6));
      await h.waitFor(tester, () => h.controller.isAnimating);
      expect(h.controller.activeAction, 'sleep');
      await tester.tap(h.character);
      await tester.pump();
      expect(h.controller.activeAction, 'wake');
      await h.finish(tester);
      expect(tester.getCenter(h.character), dock);
      expect(h.settings.writes, 0);
      expect(h.started, ['sleep', 'wake', 'sleep', 'wake']);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('模态、隐藏、键盘、省电、减少动态、停表和内存压力期间不自动动作，恢复重新等待', (tester) async {
    final h = _Harness(installed);
    await h.mount(tester);
    final owner = Object();
    try {
      final gates = <void Function(bool)>[
        (blocked) => h.coordinator.setHidden(owner, blocked),
        (blocked) => h.coordinator.setModal(owner, blocked),
        (blocked) => h.container.read(_keyboard.notifier).state = blocked,
        (blocked) => h.container.read(_reduceMotion.notifier).state = blocked,
        (blocked) => h.container.read(_tickerEnabled.notifier).state = !blocked,
        (blocked) => h.container.read(_hasPack.notifier).state = !blocked,
        (blocked) =>
            h.container.read(_preferences.notifier).state = PetPreferences(
              motion: blocked ? PetMotionMode.saving : PetMotionMode.automatic,
            ),
        (blocked) =>
            h.container.read(_preferences.notifier).state = PetPreferences(
              motion: blocked ? PetMotionMode.still : PetMotionMode.automatic,
            ),
        (blocked) =>
            blocked ? h.monitor.didHaveMemoryPressure() : h.monitor.restore(),
      ];
      for (final gate in gates) {
        await tester.pump(const Duration(seconds: 5));
        gate(true);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(minutes: 2));
        expect(h.controller.activeAction, isNull);
        expect(h.started, isEmpty);
        gate(false);
        await tester.pump();
        await tester.pump();
        await h.waitFor(
          tester,
          () => h.controller.image != null,
          reason: '恢复条件 ${gates.indexOf(gate)} 后应恢复图片',
        );
      }
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      await tester.pump(const Duration(minutes: 2));
      expect(h.started, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await h.waitFor(tester, () => h.controller.image != null);
      await tester.pump(const Duration(seconds: 5));
      expect(h.started, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      await h.waitFor(tester, () => h.started.isNotEmpty);
      expect(h.started, ['greet']);
    } finally {
      await h.close(tester);
    }
  });

  testWidgets('自动走动停在终点并保存位置，拖动可以接管，菜单打开时不抢播', (tester) async {
    final h = _Harness(installed, choice: 3);
    await h.mount(tester);
    final dock = tester.getCenter(h.character);
    try {
      await tester.pump(const Duration(seconds: 6));
      await h.waitFor(tester, () => h.controller.isAnimating);
      expect(h.controller.activeAction, 'move');
      await tester.pump(const Duration(seconds: 1));
      await h.waitFor(tester, () => h.controller.travelOffset.distance > 1);
      expect(tester.getCenter(h.character), isNot(dock));
      await tester.pump(const Duration(seconds: 20));
      await h.waitFor(tester, () => h.controller.activeAction == null);
      final destination = Offset(
        tester.view.physicalSize.width / tester.view.devicePixelRatio - 48,
        dock.dy - 112,
      );
      expect(
        (tester.getCenter(h.character) - destination).distance,
        lessThan(.001),
      );
      expect(h.settings.writes, 1);
      await tester.longPress(h.character);
      await tester.pumpAndSettle();
      final count = h.started.length;
      await tester.pump(const Duration(minutes: 2));
      expect(h.started.length, count);
      await tester.tap(find.text('走一走'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      await h.waitFor(tester, () => h.controller.isAnimating);
      await tester.pump(const Duration(seconds: 1));
      final position = tester.getCenter(h.character);
      final gesture = await tester.startGesture(position);
      await gesture.moveBy(const Offset(-30, 20));
      await tester.pump();
      expect(h.controller.activeAction, isNull);
      expect((tester.getCenter(h.character) - position).distance, lessThan(40));
      await gesture.moveBy(const Offset(-20, 10));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(h.settings.writes, 2);
    } finally {
      await h.close(tester);
    }
  });
}
