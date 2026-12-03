import 'dart:convert';
import 'dart:io';

import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

/// Writes the initial editable product directory without changing the app.
/// Usage: fvm dart run tools/export_pet_catalog_bootstrap.dart [output.json]
void main(List<String> arguments) {
  if (arguments.length > 1) {
    throw ArgumentError('Expected at most one output path');
  }
  final species = [
    for (final item in PetCatalog.species)
      {
        'id': item.id,
        'displayName': item.displayName,
        'priceInStars': 100,
        'isListed': true,
        'movementStyle': PetActionCatalog.movementStyle(item.id).name,
        'actionLabels': {
          for (final action in PetActionCatalog.availableActions(
            speciesId: item.id,
            experience: PetProgress.maxExperience,
          ))
            action.id.name: action.label,
        },
      },
  ];
  final skins = [
    for (final item in PetCatalog.skins)
      {
        'id': item.id,
        'displayName': item.displayName,
        'priceInStars': item.priceInStars,
        'isListed': true,
      },
  ];
  final output = jsonEncode({
    'schemaVersion': PetCatalogSnapshot.schemaVersion,
    'generation': 0,
    'minimumClientCapability': PetCatalogSnapshot.clientCapabilityVersion,
    'species': species,
    'skins': skins,
  });
  if (arguments.isEmpty) {
    stdout.writeln(output);
  } else {
    File(arguments.single).writeAsStringSync('$output\n');
  }
}
