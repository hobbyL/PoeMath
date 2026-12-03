import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_progress.dart';

void main() {
  group('PetProgress', () {
    test('阶段在0、10、160和700经验边界切换', () {
      expect(PetProgress.stageForExperience(0), PetStage.egg);
      expect(PetProgress.stageForExperience(9), PetStage.egg);
      expect(PetProgress.stageForExperience(10), PetStage.juvenile);
      expect(PetProgress.stageForExperience(159), PetStage.juvenile);
      expect(PetProgress.stageForExperience(160), PetStage.growing);
      expect(PetProgress.stageForExperience(699), PetStage.growing);
      expect(PetProgress.stageForExperience(700), PetStage.adult);
    });

    test('所有等级门槛准确映射到1至10级', () {
      for (var index = 0; index < PetProgress.levelThresholds.length; index++) {
        expect(
          PetProgress.levelForExperience(PetProgress.levelThresholds[index]),
          index + 1,
        );
      }
      expect(PetProgress.levelForExperience(999999), 10);
    });

    test('下一等级经验和当前等级进度准确', () {
      expect(PetProgress.experienceToNextLevel(0), 60);
      expect(PetProgress.experienceToNextLevel(30), 30);
      expect(PetProgress.levelProgress(30), 0.5);
      expect(PetProgress.experienceToNextLevel(2000), 0);
      expect(PetProgress.levelProgress(2000), 1);
    });

    test('负经验无效，超过等级曲线时按满级计算', () {
      expect(() => PetProgress.levelForExperience(-1), throwsRangeError);
      expect(PetProgress.boundedExperience(2500), 2000);
      expect(PetProgress.stageForExperience(2500), PetStage.adult);
    });
  });
}
