import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_router.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/app_selection_sheet.dart';
import 'package:poemath/core/widgets/colored_card.dart';
import 'package:poemath/core/widgets/floating_companion_scope.dart';
import 'package:poemath/core/widgets/responsive_card_grid.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_overlay_host.dart';
import 'package:poemath/features/pet/pet_pages.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/app_feedback_test_host.dart';

class _Pets extends Notifier<PetCollectionState> {
  @override
  PetCollectionState build() => PetCollectionState.empty();
  void select(String id, {int experience = 20, String skin = 'adventure'}) =>
      state = state.copyWith(
        activePetId: id,
        companions: {
          id: PetCompanionState(
            speciesId: id,
            experience: experience,
            equippedSkinId: skin,
          ),
        },
      );
}

final _pets = NotifierProvider<_Pets, PetCollectionState>(_Pets.new);

void main() {
  final bootstrapCatalog = PetCatalogSnapshot.bootstrap(
    PetAssetManifest.decode(
      File('assets/pets/manifest.json').readAsStringSync(),
    ),
  );
  final selectionState = PetCollectionState.empty().copyWith(
    activePetId: 'tiger',
    companions: {
      'mouse': const PetCompanionState(speciesId: 'mouse', experience: 4),
      'rabbit': const PetCompanionState(
        speciesId: 'rabbit',
        experience: 700,
        equippedSkinId: 'mythic',
      ),
      'tiger': const PetCompanionState(speciesId: 'tiger', experience: 20),
    },
  );

  Future<void> page(
    WidgetTester tester,
    Widget child, {
    AppSubject subject = AppSubject.poem,
    Brightness brightness = Brightness.light,
    Size size = const Size(390, 844),
    double textScale = 1,
    bool active = true,
    PetCollectionState? collection,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final state =
        collection ??
        PetCollectionState.empty().copyWith(
          activePetId: active ? 'tiger' : null,
          companions: active
              ? {
                  'tiger': const PetCompanionState(
                    speciesId: 'tiger',
                    experience: 20,
                  ),
                }
              : {},
        );
    final router = GoRouter(
      routes: [GoRoute(path: '/', builder: (_, _) => child)],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appRouterProvider.overrideWithValue(router),
          petCollectionProvider.overrideWithValue(state),
          petAvailableStarsProvider.overrideWithValue(50),
          petCatalogProvider.overrideWith((ref) async => bootstrapCatalog),
          petPreviewFileProvider.overrideWith((ref, identity) async => null),
          installedPetPackProvider.overrideWith((ref, id) async => null),
          petAssetServiceProvider.overrideWith(
            (ref) => Completer<PetAssetService>().future,
          ),
        ],
        child: MaterialApp.router(
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          builder: (context, child) => appFeedbackTestHost(
            MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
          ),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> checkActionMenu(
    WidgetTester tester, {
    required bool multipleColumns,
  }) async {
    await tester.longPress(
      find.byKey(const ValueKey('floating-tiger/juvenile/adventure')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AppSelectionSheet), findsOneWidget);
    final cards = find.descendant(
      of: find.byType(ResponsiveCardGrid),
      matching: find.byType(ColoredCard),
    );
    expect(cards, findsNWidgets(8));
    final first = tester.getRect(cards.at(0));
    final second = tester.getRect(cards.at(1));
    if (multipleColumns) {
      expect(first.top, second.top);
      expect(first.right, lessThan(second.left));
    } else {
      expect(first.left, second.left);
      expect(first.bottom, lessThan(second.top));
    }
    expect(first.width, greaterThanOrEqualTo(44));
    expect(first.height, greaterThanOrEqualTo(44));
    expect(find.text('我的伙伴'), findsNothing);
    expect(find.text('暂时收起'), findsNothing);
    await tester.ensureVisible(find.text('看看表情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('看看表情'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AppSelectionSheet), findsNothing);
    expect(tester.takeException(), isNull);
  }

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('$subject $brightness 选择/详情/衣橱及动作卡片继承主题、操作可达', (
        tester,
      ) async {
        for (final screen in [
          const PetSelectionPage(),
          const PetHomePage(),
          const PetWardrobePage(),
          const PetOverlayHost(child: Scaffold(body: SizedBox.expand())),
        ]) {
          await page(
            tester,
            screen,
            subject: subject,
            brightness: brightness,
            collection: screen is PetSelectionPage ? selectionState : null,
          );
          expect(tester.takeException(), isNull);
          if (screen is! PetOverlayHost) {
            expect(
              tester.widget<AppBar>(find.byType(AppBar)).centerTitle,
              true,
            );
          }
          if (screen is PetOverlayHost) {
            await checkActionMenu(tester, multipleColumns: true);
          } else if (screen is PetSelectionPage) {
            expect(find.byType(PetPreview), findsNWidgets(16));
            expect(
              tester
                  .widgetList<PetPreview>(find.byType(PetPreview))
                  .any((preview) => preview.identity.stage == PetStage.egg),
              false,
            );
            expect(find.text('孵化中 · 4/10 经验'), findsOneWidget);
            expect(find.text('可免费领取 · 永久保留'), findsNWidgets(13));
            expect(find.text('成年期 · Lv.6'), findsOneWidget);
            expect(
              find.byKey(const ValueKey('rabbit/adult/mythic')),
              findsOneWidget,
            );
            final mouse = tester.getRect(
              find.byKey(const ValueKey('mouse/juvenile/adventure')),
            );
            final ox = tester.getRect(
              find.byKey(const ValueKey('ox/juvenile/adventure')),
            );
            expect(mouse.top, ox.top);
            expect(ox.left, greaterThan(mouse.right));
            await tester.tap(find.text('小鼠'));
            await tester.pumpAndSettle();
            expect(find.text('切换到这只伙伴'), findsOneWidget);
            expect(find.text('孵化后模样'), findsOneWidget);
            expect(find.text('再获得 6 经验就能孵化，已有成长会保留。'), findsOneWidget);
            expect(find.byType(PetCharacter), findsNothing);
            final sheet = find.byType(AppSelectionSheet);
            expect(
              tester
                  .widget<PetPreview>(
                    find.descendant(
                      of: sheet,
                      matching: find.byType(PetPreview),
                    ),
                  )
                  .identity
                  .key,
              'mouse/juvenile/adventure',
            );
            expect(tester.takeException(), isNull);
            await tester.tapAt(const Offset(10, 20));
            await tester.pumpAndSettle();
            await tester.tap(find.text('小牛'));
            await tester.pumpAndSettle();
            expect(find.text('孵化后模样'), findsOneWidget);
            expect(find.text('可任选一只伙伴免费领取，领取后永久保留。'), findsOneWidget);
            expect(find.byType(PetCharacter), findsNothing);
            await tester.tapAt(const Offset(10, 20));
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.text('小兔'));
            await tester.tap(find.text('小兔'));
            await tester.pumpAndSettle();
            expect(find.text('孵化后模样'), findsNothing);
            expect(
              tester
                  .widget<PetCharacter>(find.byType(PetCharacter))
                  .identity
                  .key,
              'rabbit/adult/mythic',
            );
            expect(find.text('成长与换装会继续保留'), findsOneWidget);
            await tester.tapAt(const Offset(10, 20));
            await tester.pumpAndSettle();
          } else if (screen is PetHomePage) {
            expect(find.text('幼年期 · Lv.1'), findsOneWidget);
            await tester.scrollUntilVisible(find.text('全局陪伴'), 180);
            expect(find.widgetWithText(AppTile, '更换伙伴'), findsOneWidget);
          } else {
            expect(find.text('100 颗星星'), findsNWidgets(2));
            await tester.tap(find.text(PetSkin.playful.displayName));
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, '还需 50 颗星星'),
                  )
                  .onPressed,
              isNull,
            );
            expect(find.text('100 颗星星 · 当前可用 50'), findsOneWidget);
            await tester.tapAt(const Offset(10, 20));
            await tester.pumpAndSettle();
          }
          await tester.pumpWidget(const SizedBox());
          await tester.pump();
        }
      });
    }
  }

  for (final viewport in [
    (const Size(320, 640), 2.0),
    (const Size(844, 390), 2.0),
  ]) {
    testWidgets('${viewport.$1} 字号 ${viewport.$2}，三页及衣橱/动作弹层不溢出', (
      tester,
    ) async {
      for (final screen in [
        const PetSelectionPage(),
        const PetHomePage(),
        const PetWardrobePage(),
        const PetOverlayHost(child: Scaffold(body: SizedBox.expand())),
      ]) {
        await page(
          tester,
          screen,
          size: viewport.$1,
          textScale: viewport.$2,
          collection: screen is PetSelectionPage ? selectionState : null,
        );
        expect(tester.takeException(), isNull);
        if (screen is PetOverlayHost) {
          await checkActionMenu(
            tester,
            multipleColumns: viewport.$1.width > viewport.$1.height,
          );
        } else if (screen is PetSelectionPage) {
          for (final name in ['小鼠', '小牛']) {
            await tester.ensureVisible(find.text(name));
            await tester.pumpAndSettle();
            await tester.tap(find.text(name));
            await tester.pumpAndSettle();
            expect(find.text('孵化后模样'), findsOneWidget);
            final action = name == '小鼠' ? '切换到这只伙伴' : '免费领取并开始培养';
            await tester.scrollUntilVisible(
              find.text(action),
              100,
              scrollable: find.byType(Scrollable).last,
            );
            expect(
              tester.getRect(find.text(action)).bottom,
              lessThan(viewport.$1.height),
            );
            expect(tester.takeException(), isNull);
            await tester.tapAt(const Offset(10, 20));
            await tester.pumpAndSettle();
          }
        } else if (screen is PetWardrobePage) {
          await tester.scrollUntilVisible(
            find.text(PetSkin.playful.displayName),
            180,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(PetSkin.playful.displayName));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          await tester.scrollUntilVisible(
            find.text('还需 50 颗星星'),
            100,
            scrollable: find.byType(Scrollable).last,
          );
          expect(
            tester.getRect(find.text('还需 50 颗星星')).bottom,
            lessThan(viewport.$1.height),
          );
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }
    });
  }

  testWidgets('浮层显示/隐藏、弹窗后底层页面不重建丢失输入，空白点击可穿透', (tester) async {
    var mounts = 0, taps = 0;
    final coordinator = FloatingCompanionCoordinator();
    final container = ProviderContainer(
      overrides: [
        petCollectionProvider.overrideWith((ref) => ref.watch(_pets)),
        installedPetPackProvider.overrideWith((ref, id) async => null),
        petAssetServiceProvider.overrideWith(
          (ref) => Completer<PetAssetService>().future,
        ),
        floatingCompanionCoordinatorProvider.overrideWithValue(coordinator),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(coordinator.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: const SizedBox(),
          builder: (_, _) => PetOverlayHost(
            child: _Counter(onMount: () => mounts++, onTap: () => taps++),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    container.read(_pets.notifier).select('tiger');
    await tester.pumpAndSettle();
    expect(mounts, 1);
    await tester.tap(find.text('学习按钮'));
    expect(taps, 1);
    final popup = Object();
    coordinator.setHidden(popup, true);
    await tester.pumpAndSettle();
    expect(find.byType(PetCharacter), findsNothing);
    coordinator.setHidden(popup, false);
    await tester.pumpAndSettle();
    expect(find.byType(PetCharacter), findsOneWidget);
    expect(mounts, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('详情中同只伙伴成长换肤和横屏不会重置睡眠状态', (tester) async {
    final container = ProviderContainer(
      overrides: [
        petCollectionProvider.overrideWith((ref) => ref.watch(_pets)),
        petAvailableStarsProvider.overrideWithValue(0),
        installedPetPackProvider.overrideWith((ref, id) => null),
        petAssetServiceProvider.overrideWith(
          (ref) => Completer<PetAssetService>().future,
        ),
      ],
    );
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    container.read(_pets.notifier).select('tiger');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          builder: appFeedbackTestBuilder,
          home: PetHomePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final controller = tester
        .widget<PetCharacter>(find.byType(PetCharacter))
        .controller!;
    controller.state = 'sleeping';
    container
        .read(_pets.notifier)
        .select('tiger', experience: 700, skin: 'mythic');
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(
      identical(
        tester.widget<PetCharacter>(find.byType(PetCharacter)).controller,
        controller,
      ),
      true,
    );
    expect(controller.state, 'sleeping');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump();
  });

  test('浮层避让助手/固定按钮，空间不足时隐藏', () {
    const bounds = Rect.fromLTWH(8, 64, 304, 520);
    const assistant = Rect.fromLTWH(8, 480, 56, 56);
    const toolbar = Rect.fromLTWH(0, 540, 320, 100);
    final position = resolveCompanionPosition(
      preferred: const Offset(8, 480),
      bounds: bounds,
      extent: 80,
      obstacles: [assistant, toolbar],
    );
    expect(position, const Offset(72, 452));
    expect((position! & const Size.square(80)).overlaps(assistant), false);
    expect(
      resolveCompanionPosition(
        preferred: Offset.zero,
        bounds: const Rect.fromLTWH(0, 0, 70, 100),
        extent: 80,
        obstacles: [],
      ),
      isNull,
    );
  });
}

class _Counter extends StatefulWidget {
  const _Counter({required this.onMount, required this.onTap});
  final VoidCallback onMount, onTap;
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: TextButton(onPressed: widget.onTap, child: const Text('学习按钮')),
    ),
  );
}
