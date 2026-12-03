import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

enum PetMovementStyle { ground, flight, shortFlight, slither }

enum PetActionId {
  greet,
  affection,
  move,
  sit,
  lieDown,
  yawn,
  sleep,
  expression,
  jump,
  roll,
  turn,
  celebrate,
}

enum PetMood { normal, sleeping, sad }

enum PetTapResponse { eggWiggle, wake, soothe, greet }

class PetActionDefinition {
  const PetActionDefinition({
    required this.id,
    required this.label,
    required this.minimumLevel,
  });

  final PetActionId id;
  final String label;
  final int minimumLevel;
}

/// Species-aware interaction semantics shared by the future overlay and pet
/// detail page. This describes available actions; it never reuses an animal's
/// visible animation sequence for another species.
class PetActionCatalog {
  const PetActionCatalog._();

  static PetMovementStyle movementStyle(
    String speciesId, {
    PetSpeciesProduct? product,
  }) {
    if (product != null) {
      return PetMovementStyle.values.firstWhere(
        (style) => style.name == product.movementStyle,
      );
    }
    final species = PetCatalog.findSpecies(speciesId);
    if (species == null) {
      throw ArgumentError.value(speciesId, 'speciesId', '未知物种');
    }
    return switch (species) {
      PetSpecies.dragon || PetSpecies.phoenix => PetMovementStyle.flight,
      PetSpecies.rooster => PetMovementStyle.shortFlight,
      PetSpecies.snake => PetMovementStyle.slither,
      _ => PetMovementStyle.ground,
    };
  }

  static List<PetActionDefinition> availableActions({
    required String speciesId,
    required int experience,
    PetSpeciesProduct? product,
  }) {
    final species = PetCatalog.findSpecies(speciesId);
    if (species == null && product == null) {
      throw ArgumentError.value(speciesId, 'speciesId', '未知物种');
    }
    final stage = PetProgress.stageForExperience(experience);
    if (stage == PetStage.egg) return const [];

    final level = PetProgress.levelForExperience(experience);
    if (product != null && product.actionLabels.isNotEmpty) {
      bool enabled(PetActionId id, int minimumLevel) =>
          product.actionLabels.containsKey(id.name) && level >= minimumLevel;
      return [
        for (final id in PetActionId.values)
          if (enabled(id, switch (id) {
            PetActionId.jump || PetActionId.roll => 3,
            PetActionId.turn => 5,
            PetActionId.celebrate => 8,
            _ => 1,
          }))
            PetActionDefinition(
              id: id,
              label: product.actionLabels[id.name]!,
              minimumLevel: switch (id) {
                PetActionId.jump || PetActionId.roll => 3,
                PetActionId.turn => 5,
                PetActionId.celebrate => 8,
                _ => 1,
              },
            ),
      ];
    }
    if (species == null) return const [];
    final legacySpecies = species;
    return [
      PetActionDefinition(
        id: PetActionId.greet,
        label: _greeting(legacySpecies),
        minimumLevel: 1,
      ),
      const PetActionDefinition(
        id: PetActionId.affection,
        label: '摸摸它',
        minimumLevel: 1,
      ),
      PetActionDefinition(
        id: PetActionId.move,
        label: _movementLabel(legacySpecies),
        minimumLevel: 1,
      ),
      if (!_sittingPostureUnavailable(legacySpecies))
        PetActionDefinition(
          id: PetActionId.sit,
          label: _sitLabel(legacySpecies),
          minimumLevel: 1,
        ),
      PetActionDefinition(
        id: PetActionId.lieDown,
        label: _restLabel(legacySpecies),
        minimumLevel: 1,
      ),
      PetActionDefinition(
        id: PetActionId.yawn,
        label: _yawnLabel(legacySpecies),
        minimumLevel: 1,
      ),
      const PetActionDefinition(
        id: PetActionId.sleep,
        label: '睡一会儿',
        minimumLevel: 1,
      ),
      const PetActionDefinition(
        id: PetActionId.expression,
        label: '看看表情',
        minimumLevel: 1,
      ),
      if (level >= 3) ...[
        if (legacySpecies != PetSpecies.snake)
          PetActionDefinition(
            id: PetActionId.jump,
            label: _jumpLabel(legacySpecies),
            minimumLevel: 3,
          ),
        PetActionDefinition(
          id: PetActionId.roll,
          label: _rollLabel(legacySpecies),
          minimumLevel: 3,
        ),
      ],
      if (level >= 5)
        PetActionDefinition(
          id: PetActionId.turn,
          label: _turnLabel(legacySpecies),
          minimumLevel: 5,
        ),
      if (level >= 8)
        PetActionDefinition(
          id: PetActionId.celebrate,
          label: _celebrationLabel(legacySpecies),
          minimumLevel: 8,
        ),
    ];
  }

  static PetTapResponse responseToTap({
    required int experience,
    required PetMood mood,
  }) {
    if (PetProgress.stageForExperience(experience) == PetStage.egg) {
      return PetTapResponse.eggWiggle;
    }
    return switch (mood) {
      PetMood.sleeping => PetTapResponse.wake,
      PetMood.sad => PetTapResponse.soothe,
      PetMood.normal => PetTapResponse.greet,
    };
  }

  static String _greeting(PetSpecies species) => switch (species) {
    PetSpecies.snake => '抬头回应',
    PetSpecies.dragon => '点头招呼',
    PetSpecies.phoenix || PetSpecies.rooster => '挥翅招呼',
    _ => '打招呼',
  };

  static String _movementLabel(PetSpecies species) => switch (species) {
    PetSpecies.mouse => '轻快跑一跑',
    PetSpecies.ox || PetSpecies.sheep => '慢步走一走',
    PetSpecies.tiger => '走一走',
    PetSpecies.rabbit => '蹦跳一小段',
    PetSpecies.dragon => '腾云飞一圈',
    PetSpecies.snake => '游一游',
    PetSpecies.horse => '小跑一段',
    PetSpecies.monkey => '走近探一探',
    PetSpecies.rooster => '啄步再短飞',
    PetSpecies.dog => '欢快跑一跑',
    PetSpecies.pig => '嗅闻着走一走',
    PetSpecies.cat => '轻步走一走',
    PetSpecies.fox => '嗅探着跑一跑',
    PetSpecies.lion => '稳步巡行',
    PetSpecies.phoenix => '展翼飞一圈',
  };

  static String _sitLabel(PetSpecies species) => switch (species) {
    PetSpecies.mouse => '坐起来歇歇',
    PetSpecies.ox => '低头嚼一嚼',
    PetSpecies.tiger => '蹲伏歇歇',
    PetSpecies.rabbit => '坐着歇歇',
    PetSpecies.dragon => '收起四足歇歇',
    PetSpecies.snake => '盘成一圈',
    PetSpecies.horse => '松松后蹄',
    PetSpecies.sheep => '伏身歇歇',
    PetSpecies.monkey => '坐下看看手',
    PetSpecies.rooster => '单脚歇一歇',
    PetSpecies.dog => '伸个懒腰',
    PetSpecies.pig => '低头嗅一嗅',
    PetSpecies.cat => '坐下理理毛',
    PetSpecies.fox => '坐着梳梳毛',
    PetSpecies.lion => '坐下理理毛',
    PetSpecies.phoenix => '单脚收羽歇歇',
  };

  static bool _sittingPostureUnavailable(PetSpecies species) =>
      switch (species) {
        // These source designs do not contain a separate, species-appropriate
        // seated posture. Keep their action menu honest until that art exists.
        PetSpecies.ox || PetSpecies.sheep || PetSpecies.pig => true,
        _ => false,
      };

  static String _restLabel(PetSpecies species) => switch (species) {
    PetSpecies.snake => '盘卧休息',
    PetSpecies.rooster || PetSpecies.phoenix => '收翼伏卧',
    _ => '躺下来休息',
  };

  static String _yawnLabel(PetSpecies species) => switch (species) {
    // A snake's ordinary tongue-flick is an exploratory behavior; an open
    // mouth can instead indicate feeding, defense, or thermoregulation.
    PetSpecies.snake => '吐信探嗅',
    // Use the source atlas' actual species behavior instead of inventing a
    // chicken yawn from an unverified gape.
    PetSpecies.rooster => '梳理羽毛',
    PetSpecies.phoenix => '舒展翎羽',
    _ => '打个哈欠',
  };

  static String _jumpLabel(PetSpecies species) => switch (species) {
    PetSpecies.mouse => '短跃一下',
    PetSpecies.ox => '蹬蹄蹦一下',
    PetSpecies.dragon => '腾云跃起',
    PetSpecies.horse => '轻跃一步',
    PetSpecies.sheep => '蹦跳一步',
    PetSpecies.monkey => '纵身跃起',
    PetSpecies.rooster => '短跃展翼',
    PetSpecies.dog => '玩耍跃起',
    PetSpecies.pig => '小猪蹦一下',
    PetSpecies.cat => '轻轻扑跃',
    PetSpecies.fox => '轻巧跃起',
    PetSpecies.lion => '伏低扑跃',
    PetSpecies.phoenix => '跃起展翼',
    PetSpecies.rabbit => '蹬腿跃起',
    PetSpecies.tiger => '跃起扑玩',
    PetSpecies.snake => '弹起盘身',
  };

  static String _rollLabel(PetSpecies species) => switch (species) {
    PetSpecies.mouse || PetSpecies.rabbit || PetSpecies.pig => '侧躺放松',
    PetSpecies.ox || PetSpecies.horse || PetSpecies.sheep => '卧下放松',
    PetSpecies.tiger => '打个滚',
    PetSpecies.dragon => '盘身打滚',
    PetSpecies.snake => '绕个圈',
    PetSpecies.monkey => '蹲下伸展',
    PetSpecies.rooster => '伏地抖羽',
    PetSpecies.dog || PetSpecies.cat => '打个滚',
    PetSpecies.fox => '低头伸展',
    PetSpecies.lion => '翻身放松',
    PetSpecies.phoenix => '伏地理羽',
  };

  static String _turnLabel(PetSpecies species) => switch (species) {
    PetSpecies.snake => '探身回望',
    PetSpecies.dragon => '云中盘旋',
    PetSpecies.phoenix => '展翼转向',
    PetSpecies.horse => '转身甩甩鬃尾',
    _ => '转个身',
  };

  static String _celebrationLabel(PetSpecies species) => switch (species) {
    PetSpecies.mouse => '开心回应',
    PetSpecies.ox || PetSpecies.pig => '轻甩尾回应',
    PetSpecies.tiger => '开心庆祝',
    PetSpecies.rabbit || PetSpecies.fox => '竖耳回应',
    PetSpecies.dragon => '喜悦摆尾',
    PetSpecies.snake => '抬头回应',
    PetSpecies.horse => '扬头甩尾',
    PetSpecies.sheep => '抬头轻嚼',
    PetSpecies.monkey => '坐起回应',
    PetSpecies.rooster => '抬胸展尾',
    PetSpecies.dog => '摇尾回应',
    PetSpecies.cat => '慢眨眼回应',
    PetSpecies.lion => '扬头放松',
    PetSpecies.phoenix => '展尾开屏',
  };
}
