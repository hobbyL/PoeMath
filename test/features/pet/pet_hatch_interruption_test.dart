import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/features/pet/pet_overlay_host.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_providers.dart';

import '../../helpers/pet_asset_fixture.dart';

final xp = StateProvider((ref) => 0);
void main() {
  for (final interruption in ['旋转屏幕', '暂停动作', '回收内存']) {
    testWidgets('孵化期间$interruption后显示已解锁的幼年形态', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late Directory directory;
      late InstalledPetPack egg, juvenile;
      await tester.runAsync(() async {
        directory = await Directory.systemTemp.createTemp('pet-review-hatch-');
        final fixture = PetAssetFixture();
        for (final chunk in fixture.pack.chunks) {
          final file = File('${directory.path}/${chunk.path}');
          await file.parent.create(recursive: true);
          await File('assets/pets/previews/tiger-juvenile-adventure.webp')
              .copy(file.path);
        }
        juvenile = InstalledPetPack(directory.path, fixture.pack);
        final data = jsonDecode(
          jsonEncode(fixture.metadata)
              .replaceAll(PetAssetFixture.identity, 'tiger/egg/base')
              .replaceAll(PetAssetFixture.id, 'tiger/base'),
        ) as Map<String, dynamic>;
        final binding = data['identities']['tiger/egg/base']['bindings'] as Map;
        binding['hatch'] = {'idle': 'tiger/egg/base/move/idle'};
        binding['eggWiggle'] = {'idle': 'tiger/egg/base/move/idle'};
        final plan = data['plans']['tiger/egg/base/move/idle'];
        plan['endState'] = 'hatched';
        for (final section in ['enter', 'cycle', 'exit']) {
          for (final pose in plan[section] as List) {
            pose['ms'] = 500;
          }
        }
        egg = InstalledPetPack(
          directory.path,
          PetAnimationPack.decode(
            jsonEncode(data),
            id: 'tiger/base',
            version: fixture.version,
          ),
        );
      });
      addTearDown(() => directory.delete(recursive: true));
      final container = ProviderContainer(
        overrides: [
          petCollectionProvider.overrideWith(
            (ref) => PetCollectionState.empty().copyWith(
              activePetId: 'tiger',
              companions: {
                'tiger': PetCompanionState(
                  speciesId: 'tiger',
                  experience: ref.watch(xp),
                ),
              },
            ),
          ),
          petPreferencesProvider.overrideWithValue(
            const PetPreferences(motion: PetMotionMode.saving),
          ),
          installedPetPackProvider.overrideWith(
            (ref, id) => id.endsWith('/base') ? egg : juvenile,
          ),
          petAssetServiceProvider.overrideWith(
            (ref) => Completer<PetAssetService>().future,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: PetOverlayHost(child: Scaffold())),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
      }
      final controller = tester
          .widget<PetCharacter>(find.byType(PetCharacter))
          .controller!;
      expect(controller.image, isNotNull);
      container.read(xp.notifier).state = 10;
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 10));
      }
      expect(controller.activeAction, 'hatch');
      switch (interruption) {
        case '旋转屏幕':
          tester.view.physicalSize = const Size(844, 390);
        case '暂停动作':
          controller.pause();
        case '回收内存':
          controller.releaseMemory();
      }
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(seconds: 1));
      }
      expect(controller.isAnimating, false);
      expect(container.read(xp), 10);
      expect(
        tester.widget<PetCharacter>(find.byType(PetCharacter)).identity.stage,
        PetStage.juvenile,
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
