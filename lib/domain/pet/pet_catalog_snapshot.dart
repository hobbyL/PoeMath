import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_json.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

/// A signed, immutable product catalog paired with its verified asset manifest.
/// Product IDs and client capabilities are intentionally bounded by the app.
class PetCatalogSnapshot {
  PetCatalogSnapshot._({
    required this.generation,
    required this.minimumClientCapability,
    required List<PetSpeciesProduct> species,
    required List<PetSkinProduct> skins,
    required this.assets,
  }) : species = List.unmodifiable(species),
       skins = List.unmodifiable(skins),
       speciesById = Map.unmodifiable({
         for (final item in species) item.id: item,
       }),
       skinsById = Map.unmodifiable({for (final item in skins) item.id: item});

  static const int schemaVersion = 1;
  static const int clientCapabilityVersion = 1;
  static const String freeBaseSkinId = 'adventure';
  static const int maxProductsPerType = 256;
  static const int maxPriceInStars = 1000000;

  final int generation;
  final int minimumClientCapability;
  final List<PetSpeciesProduct> species;
  final List<PetSkinProduct> skins;
  final Map<String, PetSpeciesProduct> speciesById;
  final Map<String, PetSkinProduct> skinsById;
  final PetAssetManifest assets;

  factory PetCatalogSnapshot.decode({
    required String catalogJson,
    required String assetManifestJson,
    required int expectedGeneration,
    int supportedCapabilityVersion = clientCapabilityVersion,
  }) {
    final data = _map(decodePetJson(catalogJson), 'catalog');
    _exactKeys(data, const {
      'schemaVersion',
      'generation',
      'minimumClientCapability',
      'species',
      'skins',
    }, 'catalog');
    if (data['schemaVersion'] != schemaVersion) {
      throw const FormatException('不支持的伙伴目录版本');
    }
    final generation = _boundedInt(
      data['generation'],
      0,
      1 << 62,
      'generation',
    );
    if (generation != expectedGeneration) {
      throw const FormatException('伙伴目录代次与签名指针不一致');
    }
    final minimumCapability = _boundedInt(
      data['minimumClientCapability'],
      1,
      1000,
      'minimumClientCapability',
    );
    if (minimumCapability > supportedCapabilityVersion) {
      throw const FormatException('伙伴目录要求更新版本的应用');
    }

    final rawSpecies = _list(data['species'], 'species');
    final rawSkins = _list(data['skins'], 'skins');
    if (rawSpecies.isEmpty ||
        rawSpecies.length > maxProductsPerType ||
        rawSkins.isEmpty ||
        rawSkins.length > maxProductsPerType) {
      throw const FormatException('伙伴或外观商品数量超出允许范围');
    }
    final species = rawSpecies.map(PetSpeciesProduct.fromJson).toList();
    final skins = rawSkins.map(PetSkinProduct.fromJson).toList();
    final speciesIds = species.map((item) => item.id).toSet();
    final skinIds = skins.map((item) => item.id).toSet();
    if (speciesIds.length != species.length || skinIds.length != skins.length) {
      throw const FormatException('伙伴目录包含重复商品 ID');
    }
    if (speciesIds.intersection(skinIds).isNotEmpty) {
      throw const FormatException('伙伴与外观不能复用商品 ID');
    }
    final baseSkin = skins.where((item) => item.id == freeBaseSkinId);
    if (baseSkin.length != 1 ||
        baseSkin.single.priceInStars != 0 ||
        !baseSkin.single.isListed) {
      throw const FormatException('必须保留免费基础外观 adventure');
    }

    final assets = PetAssetManifest.decode(assetManifestJson);
    _validateAssetReferences(species, skins, speciesIds, skinIds, assets);
    return PetCatalogSnapshot._(
      generation: generation,
      minimumClientCapability: minimumCapability,
      species: species,
      skins: skins,
      assets: assets,
    );
  }

  /// Local bootstrap remains usable before the first remote catalog is read.
  /// Existing identifiers are retained as bootstrap products. Every paid
  /// species and skin starts at the approved price of 100 stars.
  factory PetCatalogSnapshot.bootstrap(PetAssetManifest assets) {
    final species = [
      for (final item in PetSpecies.values)
        PetSpeciesProduct(
          id: item.id,
          displayName: item.displayName,
          priceInStars: 100,
          isListed: true,
          movementStyle: _bootstrapMovementStyle(item),
          actionLabels: const {},
        ),
    ];
    final skins = [
      for (final item in PetSkin.values)
        PetSkinProduct(
          id: item.id,
          displayName: item.displayName,
          priceInStars: item.priceInStars,
          isListed: true,
        ),
    ];
    return PetCatalogSnapshot._(
      generation: 0,
      minimumClientCapability: 1,
      species: species,
      skins: skins,
      assets: assets,
    );
  }

  static String _bootstrapMovementStyle(PetSpecies species) =>
      switch (species) {
        PetSpecies.dragon || PetSpecies.phoenix => 'flight',
        PetSpecies.rooster => 'shortFlight',
        PetSpecies.snake => 'slither',
        _ => 'ground',
      };

  static void _validateAssetReferences(
    List<PetSpeciesProduct> species,
    List<PetSkinProduct> skins,
    Set<String> speciesIds,
    Set<String> skinIds,
    PetAssetManifest assets,
  ) {
    for (final key in assets.previews.keys) {
      final identity = PetAssetIdentity.parse(key);
      if (!speciesIds.contains(identity.speciesId) ||
          identity.stage != PetStage.egg &&
              !skinIds.contains(identity.skinId)) {
        throw const FormatException('资源清单引用了目录之外的商品');
      }
    }
    final listedSkins = skins.where((item) => item.isListed);
    for (final item in species.where((product) => product.isListed)) {
      final speciesId = item.id;
      if (!assets.previews.containsKey('$speciesId/egg/base')) {
        throw FormatException('伙伴缺少孵化预览：$speciesId');
      }
      for (final stage in [
        PetStage.juvenile,
        PetStage.growing,
        PetStage.adult,
      ]) {
        for (final skin in listedSkins) {
          final skinId = skin.id;
          if (!assets.previews.containsKey(
            '$speciesId/${stage.name}/$skinId',
          )) {
            throw FormatException('伙伴外观预览不完整：$speciesId/${stage.name}/$skinId');
          }
        }
      }
    }
    for (final pack in assets.packs.values) {
      for (final key in pack.identities) {
        final identity = PetAssetIdentity.parse(key);
        if (!speciesIds.contains(identity.speciesId) ||
            identity.stage != PetStage.egg &&
                !skinIds.contains(identity.skinId)) {
          throw const FormatException('动画资源引用了目录之外的商品');
        }
      }
    }
  }
}

class PetSpeciesProduct {
  const PetSpeciesProduct({
    required this.id,
    required this.displayName,
    required this.priceInStars,
    required this.isListed,
    required this.movementStyle,
    required this.actionLabels,
  });

  final String id;
  final String displayName;
  final int priceInStars;
  final bool isListed;
  final String movementStyle;
  final Map<String, String> actionLabels;

  factory PetSpeciesProduct.fromJson(Object? json) {
    final data = _map(json, 'species item');
    _exactKeys(data, const {
      'id',
      'displayName',
      'priceInStars',
      'isListed',
      'movementStyle',
      'actionLabels',
    }, 'species item');
    final id = _productId(data['id'], 'species.id');
    final displayName = _displayName(
      data['displayName'],
      'species.displayName',
    );
    final price = _boundedInt(
      data['priceInStars'],
      1,
      PetCatalogSnapshot.maxPriceInStars,
      'species.priceInStars',
    );
    final listed = _boolean(data['isListed'], 'species.isListed');
    final movement = data['movementStyle'];
    if (!const {
      'ground',
      'flight',
      'shortFlight',
      'slither',
    }.contains(movement)) {
      throw const FormatException('伙伴移动方式不受支持');
    }
    final rawActions = _map(data['actionLabels'], 'species.actionLabels');
    const supportedActions = {
      'greet',
      'affection',
      'move',
      'sit',
      'lieDown',
      'yawn',
      'sleep',
      'expression',
      'jump',
      'roll',
      'turn',
      'celebrate',
    };
    final actions = <String, String>{};
    for (final entry in rawActions.entries) {
      if (!supportedActions.contains(entry.key)) {
        throw FormatException('伙伴动作不受支持：${entry.key}');
      }
      actions[entry.key] = _displayName(
        entry.value,
        'species.actionLabels.${entry.key}',
      );
    }
    if (actions.length != rawActions.length) {
      throw const FormatException('伙伴动作目录无效');
    }
    return PetSpeciesProduct(
      id: id,
      displayName: displayName,
      priceInStars: price,
      isListed: listed,
      movementStyle: movement as String,
      actionLabels: Map.unmodifiable(actions),
    );
  }
}

class PetSkinProduct {
  const PetSkinProduct({
    required this.id,
    required this.displayName,
    required this.priceInStars,
    required this.isListed,
  });

  final String id;
  final String displayName;
  final int priceInStars;
  final bool isListed;

  factory PetSkinProduct.fromJson(Object? json) {
    final data = _map(json, 'skin item');
    _exactKeys(data, const {
      'id',
      'displayName',
      'priceInStars',
      'isListed',
    }, 'skin item');
    final id = _productId(data['id'], 'skin.id');
    final isBase = id == PetCatalogSnapshot.freeBaseSkinId;
    final price = _boundedInt(
      data['priceInStars'],
      isBase ? 0 : 1,
      PetCatalogSnapshot.maxPriceInStars,
      'skin.priceInStars',
    );
    return PetSkinProduct(
      id: id,
      displayName: _displayName(data['displayName'], 'skin.displayName'),
      priceInStars: price,
      isListed: _boolean(data['isListed'], 'skin.isListed'),
    );
  }
}

Map<String, dynamic> _map(Object? value, String path) {
  if (value is! Map) throw FormatException('$path 必须是对象');
  final result = <String, dynamic>{};
  for (final entry in value.entries) {
    if (entry.key is! String) throw FormatException('$path 包含无效字段');
    result[entry.key as String] = entry.value;
  }
  return result;
}

List<Object?> _list(Object? value, String path) {
  if (value is! List) throw FormatException('$path 必须是数组');
  return value.cast<Object?>();
}

void _exactKeys(Map<String, dynamic> value, Set<String> keys, String path) {
  if (value.keys.toSet().difference(keys).isNotEmpty ||
      keys.difference(value.keys.toSet()).isNotEmpty) {
    throw FormatException('$path 字段不完整或包含未知字段');
  }
}

int _boundedInt(Object? value, int min, int max, String path) {
  if (value is! int || value < min || value > max) {
    throw FormatException('$path 超出允许范围');
  }
  return value;
}

bool _boolean(Object? value, String path) {
  if (value is! bool) throw FormatException('$path 必须是布尔值');
  return value;
}

String _productId(Object? value, String path) {
  if (value is! String || !PetCatalog.isSafeProductId(value)) {
    throw FormatException('$path 格式无效');
  }
  return value;
}

String _displayName(Object? value, String path) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.runes.length > 32 ||
      RegExp(r'[\u0000-\u001F\u007F]').hasMatch(value)) {
    throw FormatException('$path 格式无效');
  }
  return value.trim();
}
