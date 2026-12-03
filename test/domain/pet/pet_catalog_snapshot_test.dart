import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_json.dart';

void main() {
  late Map<String, dynamic> manifest;
  late Map<String, dynamic> catalog;

  setUp(() {
    manifest = jsonDecode(
      File('assets/pets/manifest.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final previews = manifest['previews'] as Map<String, dynamic>;
    for (final entry in previews.entries.toList()) {
      if (entry.key.startsWith('tiger/')) {
        previews['new-otter/${entry.key.substring('tiger/'.length)}'] =
            Map<String, dynamic>.from(
              jsonDecode(jsonEncode(entry.value)) as Map,
            );
      }
    }
    catalog = {
      'schemaVersion': 1,
      'generation': 1,
      'minimumClientCapability': 1,
      'species': [
        {
          'id': 'new-otter',
          'displayName': '小水獭',
          'priceInStars': 100,
          'isListed': true,
          'movementStyle': 'ground',
          'actionLabels': {'greet': '挥爪打招呼', 'move': '划水散步'},
        },
        for (final species in PetSpecies.values)
          {
            'id': species.id,
            'displayName': species.displayName,
            'priceInStars': 100,
            'isListed': true,
            'movementStyle': switch (species) {
              PetSpecies.dragon || PetSpecies.phoenix => 'flight',
              PetSpecies.rooster => 'shortFlight',
              PetSpecies.snake => 'slither',
              _ => 'ground',
            },
            'actionLabels': {'greet': '打招呼'},
          },
      ],
      'skins': [
        for (final skin in PetSkin.values)
          {
            'id': skin.id,
            'displayName': skin.displayName,
            'priceInStars': skin.priceInStars,
            'isListed': true,
          },
        {
          'id': 'aurora',
          'displayName': '极光漫游',
          'priceInStars': 80,
          'isListed': false,
        },
      ],
    };
  });

  String encodeCatalog() => jsonEncode(catalog);

  test('bootstrap目录中的付费伙伴与皮肤初始统一为100星', () {
    final bootstrap = PetCatalogSnapshot.bootstrap(
      PetAssetManifest.decode(jsonEncode(manifest)),
    );

    expect(
      bootstrap.species.every((product) => product.priceInStars == 100),
      isTrue,
    );
    expect(
      bootstrap.skins.map((product) => (product.id, product.priceInStars)),
      [('adventure', 0), ('playful', 100), ('mythic', 100)],
    );

    final publisherBootstrap = jsonDecode(
      File('tools/pet_catalog/bootstrap.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(
      (publisherBootstrap['species'] as List).every(
        (product) => (product as Map)['priceInStars'] == 100,
      ),
      isTrue,
    );
    expect(
      (publisherBootstrap['skins'] as List)
          .map((product) => ((product as Map)['id'], product['priceInStars']))
          .toList(),
      [('adventure', 0), ('playful', 100), ('mythic', 100)],
    );
  });

  test('接受带有安全动态 ID、软下架和目录动作标签的完整快照', () {
    final snapshot = PetCatalogSnapshot.decode(
      catalogJson: encodeCatalog(),
      assetManifestJson: jsonEncode(manifest),
      expectedGeneration: 1,
    );

    expect(snapshot.speciesById['new-otter']!.priceInStars, 100);
    expect(snapshot.speciesById['new-otter']!.actionLabels['greet'], '挥爪打招呼');
    expect(snapshot.skinsById['aurora']!.isListed, isFalse);
    expect(snapshot.assets.previews.length, 170);
  });

  test('免费基础外观、客户端能力和代次必须匹配', () {
    catalog['skins'][0]['priceInStars'] = 1;
    expect(
      () => PetCatalogSnapshot.decode(
        catalogJson: encodeCatalog(),
        assetManifestJson: jsonEncode(manifest),
        expectedGeneration: 1,
      ),
      throwsFormatException,
    );
    catalog['skins'][0]['priceInStars'] = 0;
    catalog['minimumClientCapability'] = 2;
    expect(
      () => PetCatalogSnapshot.decode(
        catalogJson: encodeCatalog(),
        assetManifestJson: jsonEncode(manifest),
        expectedGeneration: 1,
      ),
      throwsFormatException,
    );
    catalog['minimumClientCapability'] = 1;
    expect(
      () => PetCatalogSnapshot.decode(
        catalogJson: encodeCatalog(),
        assetManifestJson: jsonEncode(manifest),
        expectedGeneration: 2,
      ),
      throwsFormatException,
    );
  });

  test('拒绝不安全 ID、未支持动作、超价与重复 JSON 字段', () {
    catalog['species'][0]['id'] = '../escape';
    expect(
      () => PetCatalogSnapshot.decode(
        catalogJson: encodeCatalog(),
        assetManifestJson: jsonEncode(manifest),
        expectedGeneration: 1,
      ),
      throwsFormatException,
    );
    catalog['species'][0]['id'] = 'new-otter';
    catalog['species'][0]['actionLabels']['teleport'] = '瞬移';
    expect(
      () => PetCatalogSnapshot.decode(
        catalogJson: encodeCatalog(),
        assetManifestJson: jsonEncode(manifest),
        expectedGeneration: 1,
      ),
      throwsFormatException,
    );
    catalog['species'][0]['actionLabels'].remove('teleport');
    catalog['species'][0]['priceInStars'] = 1000001;
    expect(
      () => PetCatalogSnapshot.decode(
        catalogJson: encodeCatalog(),
        assetManifestJson: jsonEncode(manifest),
        expectedGeneration: 1,
      ),
      throwsFormatException,
    );
    expect(
      () => decodePetJson('{"generation":1,"generation":2}'),
      throwsFormatException,
    );
  });
}
