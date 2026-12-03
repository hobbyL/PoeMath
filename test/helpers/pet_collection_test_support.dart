import 'dart:io';

import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';

/// Keeps older repository tests focused on reward/backup behavior by seeding
/// additional pets as v1-migrated entitlements. The first pet uses the real
/// free-claim path; purchase behavior has dedicated tests.
Future<void> selectPetForTest(
  PetCollectionRepository repository,
  String id,
) async {
  final state = repository.getState();
  if (state.companions.containsKey(id)) {
    await repository.selectPet(id);
    return;
  }
  if (state.companions.isEmpty &&
      state.freeClaimedSpeciesId == null &&
      state.legacyOwnedSpeciesIds.isEmpty &&
      state.speciesPurchases.isEmpty) {
    final manifest = PetAssetManifest.decode(
      await File('assets/pets/manifest.json').readAsString(),
    );
    await repository.claimFreeSpecies(
      speciesId: id,
      catalog: PetCatalogSnapshot.bootstrap(manifest),
    );
    return;
  }

  final companions = Map<String, PetCompanionState>.of(state.companions)
    ..putIfAbsent(id, () => PetCompanionState(speciesId: id));
  final updated = state.copyWith(
    activePetId: id,
    companions: companions,
    legacyOwnedSpeciesIds: {...state.legacyOwnedSpeciesIds, id},
  );
  final key = ProfileScope.key('stats');
  final stats =
      HiveBoxes.userStats.get(key)?.copy() ??
      UserStats(profileId: ProfileScope.currentId);
  stats.petCollectionJson = updated.toJsonString();
  await HiveBoxes.userStats.put(key, stats);
}
