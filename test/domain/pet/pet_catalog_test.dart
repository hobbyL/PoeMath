import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';

void main() {
  group('PetCatalog', () {
    test('保留16个固定物种ID和选择顺序', () {
      expect(PetCatalog.species.map((species) => species.id).toList(), [
        'mouse',
        'ox',
        'tiger',
        'rabbit',
        'dragon',
        'snake',
        'horse',
        'sheep',
        'monkey',
        'rooster',
        'dog',
        'pig',
        'cat',
        'fox',
        'lion',
        'phoenix',
      ]);
      expect(
        PetCatalog.species.map((species) => species.id).toSet().length,
        16,
      );
    });

    test('稳定ID可以查找但展示名称可独立变化', () {
      expect(PetSpecies.fromId('tiger'), PetSpecies.tiger);
      expect(PetCatalog.findSpecies('tiger')?.displayName, '小虎');
      expect(PetSpecies.fromId('unknown'), isNull);
    });

    test('付费皮肤初始统一100星，基础外观免费', () {
      expect(
        PetCatalog.skins.map((skin) => (skin.id, skin.priceInStars)).toList(),
        [('adventure', 0), ('playful', 100), ('mythic', 100)],
      );
      expect(PetSkin.fromId('mythic'), PetSkin.mythic);
      expect(PetSkin.fromId('unknown'), isNull);
    });
  });
}
