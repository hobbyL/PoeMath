/// Growth stage derived from cumulative learning experience.
enum PetStage { egg, juvenile, growing, adult }

/// Pure calculations for the pet's level and growth stage.
class PetProgress {
  const PetProgress._();

  /// Experience thresholds for levels 1 through 10.
  static const List<int> levelThresholds = [
    0,
    60,
    160,
    300,
    480,
    700,
    960,
    1260,
    1600,
    2000,
  ];

  static const int maxExperience = 2000;
  static const int maxLevel = 10;
  static const int hatchExperience = 10;
  static const int growingExperience = 160;
  static const int adultExperience = 700;

  static int boundedExperience(int experience) {
    if (experience < 0) {
      throw RangeError.range(experience, 0, null, 'experience');
    }
    return experience > maxExperience ? maxExperience : experience;
  }

  static int levelForExperience(int experience) {
    final bounded = boundedExperience(experience);
    for (var i = levelThresholds.length - 1; i >= 0; i--) {
      if (bounded >= levelThresholds[i]) return i + 1;
    }
    return 1;
  }

  static PetStage stageForExperience(int experience) {
    final bounded = boundedExperience(experience);
    if (bounded < hatchExperience) return PetStage.egg;
    if (bounded < growingExperience) return PetStage.juvenile;
    if (bounded < adultExperience) return PetStage.growing;
    return PetStage.adult;
  }

  static int experienceToNextLevel(int experience) {
    final bounded = boundedExperience(experience);
    final level = levelForExperience(bounded);
    if (level >= maxLevel) return 0;
    return levelThresholds[level] - bounded;
  }

  /// Progress through the current level, from 0.0 to 1.0.
  static double levelProgress(int experience) {
    final bounded = boundedExperience(experience);
    final level = levelForExperience(bounded);
    if (level >= maxLevel) return 1;
    final levelStart = levelThresholds[level - 1];
    final nextLevel = levelThresholds[level];
    return (bounded - levelStart) / (nextLevel - levelStart);
  }
}
