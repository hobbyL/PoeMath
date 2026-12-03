import 'dart:convert';
import 'dart:io';

import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_json.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

/// Exports the actual app capabilities for the offline artwork build. A preview
/// page's shorter action list must never become the release completeness check.
void main(List<String> arguments) {
  if (arguments.length > 1) {
    throw ArgumentError('Expected an optional catalog.json path');
  }
  final products = arguments.isEmpty ? null : _products(File(arguments.single));
  final identities = <String, List<String>>{};
  final speciesProducts =
      products?.$1 ??
      [
        for (final species in PetCatalog.species)
          PetSpeciesProduct(
            id: species.id,
            displayName: species.displayName,
            priceInStars: 100,
            isListed: true,
            movementStyle: PetActionCatalog.movementStyle(species.id).name,
            actionLabels: {
              for (final action in PetActionCatalog.availableActions(
                speciesId: species.id,
                experience: PetProgress.maxExperience,
              ))
                action.id.name: action.label,
            },
          ),
      ];
  final skinProducts =
      products?.$2 ??
      [
        for (final skin in PetCatalog.skins)
          PetSkinProduct(
            id: skin.id,
            displayName: skin.displayName,
            priceInStars: skin.priceInStars,
            isListed: true,
          ),
      ];
  for (final species in speciesProducts.where((item) => item.isListed)) {
    identities['${species.id}/egg/base'] = ['idle', 'eggWiggle', 'hatch'];
    for (final stage in PetStage.values.where((s) => s != PetStage.egg)) {
      final actions = products == null
          ? _legacyActions(species.id, stage)
          : species.actionLabels.keys.toList();
      for (final skin in skinProducts.where((item) => item.isListed)) {
        identities['${species.id}/${stage.name}/${skin.id}'] = [
          'idle',
          ...actions,
          'wake',
          'stand',
          'soothe',
        ];
      }
    }
  }
  stdout.writeln(jsonEncode({'schemaVersion': 1, 'identities': identities}));
}

List<String> _legacyActions(String speciesId, PetStage stage) {
  var experience = 0;
  for (var xp = 0; xp <= PetProgress.maxExperience; xp++) {
    if (PetProgress.stageForExperience(xp) == stage) experience = xp;
  }
  return PetActionCatalog.availableActions(
    speciesId: speciesId,
    experience: experience,
  ).map((action) => action.id.name).toList();
}

(List<PetSpeciesProduct>, List<PetSkinProduct>) _products(File file) {
  final data = decodePetJson(file.readAsStringSync());
  if (data is! Map<String, dynamic> ||
      data['schemaVersion'] != PetCatalogSnapshot.schemaVersion ||
      data['species'] is! List ||
      data['skins'] is! List) {
    throw const FormatException('商品目录格式无效');
  }
  final species = (data['species'] as List)
      .map(PetSpeciesProduct.fromJson)
      .toList();
  final skins = (data['skins'] as List).map(PetSkinProduct.fromJson).toList();
  if (species.map((item) => item.id).toSet().length != species.length ||
      skins.map((item) => item.id).toSet().length != skins.length) {
    throw const FormatException('商品目录包含重复 ID');
  }
  return (species, skins);
}
