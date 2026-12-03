import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

void main() {
  group('PetActionCatalog', () {
    test('蛋不展示肢体动作，轻点只微晃且不因心情提前孵化', () {
      expect(
        PetActionCatalog.availableActions(speciesId: 'tiger', experience: 9),
        isEmpty,
      );
      expect(
        PetActionCatalog.responseToTap(experience: 0, mood: PetMood.sleeping),
        PetTapResponse.eggWiggle,
      );
      expect(PetProgress.stageForExperience(0), PetStage.egg);
    });

    test('孵化后开放基础动作，三级开放跃起打滚，五级转向，八级庆祝', () {
      List<PetActionId> actionsAt(int experience) =>
          PetActionCatalog.availableActions(
            speciesId: 'tiger',
            experience: experience,
          ).map((action) => action.id).toList();

      expect(actionsAt(10), hasLength(8));
      expect(actionsAt(159), isNot(contains(PetActionId.jump)));
      expect(actionsAt(160), containsAll([PetActionId.jump, PetActionId.roll]));
      expect(actionsAt(479), isNot(contains(PetActionId.turn)));
      expect(actionsAt(480), contains(PetActionId.turn));
      expect(actionsAt(1259), isNot(contains(PetActionId.celebrate)));
      expect(actionsAt(1260), contains(PetActionId.celebrate));
    });

    test('内置静态商品沿用伙伴动作，未知商品没有未验证动作', () {
      const bootstrapTiger = PetSpeciesProduct(
        id: 'tiger',
        displayName: '小虎',
        priceInStars: 100,
        isListed: true,
        movementStyle: 'ground',
        actionLabels: {},
      );
      const dynamicOtter = PetSpeciesProduct(
        id: 'new-otter',
        displayName: '小水獭',
        priceInStars: 100,
        isListed: true,
        movementStyle: 'ground',
        actionLabels: {},
      );

      final tigerActions = PetActionCatalog.availableActions(
        speciesId: bootstrapTiger.id,
        experience: 10,
        product: bootstrapTiger,
      );
      expect(tigerActions, isNotEmpty);
      expect(
        tigerActions
            .firstWhere((action) => action.id == PetActionId.move)
            .label,
        '走一走',
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: dynamicOtter.id,
          experience: 10,
          product: dynamicOtter,
        ),
        isEmpty,
      );
    });

    test('十六种伙伴有稳定的移动类型，龙凤飞行、鸡短飞、蛇游动', () {
      for (final species in PetCatalog.species) {
        expect(PetActionCatalog.movementStyle(species.id), switch (species) {
          PetSpecies.dragon || PetSpecies.phoenix => PetMovementStyle.flight,
          PetSpecies.rooster => PetMovementStyle.shortFlight,
          PetSpecies.snake => PetMovementStyle.slither,
          _ => PetMovementStyle.ground,
        });
      }
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'tiger',
          experience: 10,
        ).firstWhere((action) => action.id == PetActionId.move).label,
        '走一走',
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'dragon',
          experience: 10,
        ).firstWhere((action) => action.id == PetActionId.move).label,
        '腾云飞一圈',
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'snake',
          experience: 160,
        ).firstWhere((action) => action.id == PetActionId.roll).label,
        '绕个圈',
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'fox',
          experience: 160,
        ).firstWhere((action) => action.id == PetActionId.roll).label,
        '低头伸展',
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'snake',
          experience: 160,
        ).any((action) => action.id == PetActionId.jump),
        isFalse,
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'lion',
          experience: 160,
        ).firstWhere((action) => action.id == PetActionId.jump).label,
        '伏低扑跃',
      );
      expect(
        PetActionCatalog.availableActions(
          speciesId: 'horse',
          experience: 160,
        ).firstWhere((action) => action.id == PetActionId.jump).label,
        '轻跃一步',
      );
      for (final speciesId in ['ox', 'sheep', 'pig']) {
        expect(
          PetActionCatalog.availableActions(
            speciesId: speciesId,
            experience: 10,
          ).any((action) => action.id == PetActionId.sit),
          isFalse,
        );
      }
    });

    test('轻点依当前状态决定招呼、唤醒或安抚', () {
      expect(
        PetActionCatalog.responseToTap(experience: 10, mood: PetMood.normal),
        PetTapResponse.greet,
      );
      expect(
        PetActionCatalog.responseToTap(experience: 10, mood: PetMood.sleeping),
        PetTapResponse.wake,
      );
      expect(
        PetActionCatalog.responseToTap(experience: 10, mood: PetMood.sad),
        PetTapResponse.soothe,
      );
    });

    test('哈欠动作按物种改用有图集和行为依据的名称', () {
      String yawnLabel(String speciesId) => PetActionCatalog.availableActions(
        speciesId: speciesId,
        experience: 10,
      ).firstWhere((action) => action.id == PetActionId.yawn).label;

      expect(yawnLabel('snake'), '吐信探嗅');
      expect(yawnLabel('rooster'), '梳理羽毛');
      expect(yawnLabel('phoenix'), '舒展翎羽');
      expect(yawnLabel('cat'), '打个哈欠');
    });

    test('成年庆祝动作使用各物种的正向回应名称', () {
      String celebrationLabel(String speciesId) =>
          PetActionCatalog.availableActions(
            speciesId: speciesId,
            experience: 1260,
          ).firstWhere((action) => action.id == PetActionId.celebrate).label;

      expect(celebrationLabel('dog'), '摇尾回应');
      expect(celebrationLabel('phoenix'), '展尾开屏');
      expect(celebrationLabel('snake'), '抬头回应');
    });

    test('拒绝未知物种', () {
      expect(
        () => PetActionCatalog.movementStyle('unicorn'),
        throwsArgumentError,
      );
      expect(
        () => PetActionCatalog.availableActions(
          speciesId: 'unicorn',
          experience: 10,
        ),
        throwsArgumentError,
      );
    });
  });
}
