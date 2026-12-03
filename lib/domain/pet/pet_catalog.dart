/// Stable animal identifiers used by persisted pet state and asset manifests.
///
/// Keep [id] unchanged when display names or artwork change. New animals must
/// be appended so existing selection order remains stable.
enum PetSpecies {
  mouse('mouse', '小鼠'),
  ox('ox', '小牛'),
  tiger('tiger', '小虎'),
  rabbit('rabbit', '小兔'),
  dragon('dragon', '中国龙'),
  snake('snake', '小蛇'),
  horse('horse', '小马'),
  sheep('sheep', '小羊'),
  monkey('monkey', '小猴'),
  rooster('rooster', '小鸡'),
  dog('dog', '小狗'),
  pig('pig', '小猪'),
  cat('cat', '小猫'),
  fox('fox', '小狐狸'),
  lion('lion', '小狮子'),
  phoenix('phoenix', '凤凰');

  const PetSpecies(this.id, this.displayName);

  final String id;
  final String displayName;

  static PetSpecies? fromId(String id) {
    for (final species in values) {
      if (species.id == id) return species;
    }
    return null;
  }
}

/// A skin is an economy identifier, not a separate pet identity.
enum PetSkin {
  adventure('adventure', '冒险伙伴', 0),
  playful('playful', '活泼卡通', 100),
  mythic('mythic', '国风灵兽', 100);

  const PetSkin(this.id, this.displayName, this.priceInStars);

  final String id;
  final String displayName;
  final int priceInStars;

  static PetSkin? fromId(String id) {
    for (final skin in values) {
      if (skin.id == id) return skin;
    }
    return null;
  }
}

/// The bundled, ordered product catalog. Asset paths are deliberately kept
/// outside this domain catalog until the reviewed asset manifest is finalized.
class PetCatalog {
  const PetCatalog._();

  /// IDs are permanent data keys shared by catalogs, backups, and receipts.
  /// They must never contain path syntax or user-controlled separators.
  static final RegExp _safeProductId = RegExp(r'^[a-z][a-z0-9-]{0,47}$');

  static bool isSafeProductId(String value) => _safeProductId.hasMatch(value);

  static const List<PetSpecies> species = PetSpecies.values;
  static const List<PetSkin> skins = PetSkin.values;

  static PetSpecies? findSpecies(String id) => PetSpecies.fromId(id);

  static PetSkin? findSkin(String id) => PetSkin.fromId(id);
}
