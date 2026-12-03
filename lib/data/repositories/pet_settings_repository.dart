import 'package:poemath/data/hive/hive_boxes.dart';

enum PetMotionMode { automatic, saving, still }

class PetPreferences {
  const PetPreferences({
    this.visible = true,
    this.motion = PetMotionMode.automatic,
    this.widthFraction = 0,
    this.heightFraction = .72,
  });
  final bool visible;
  final PetMotionMode motion;
  final double widthFraction, heightFraction;
}

class PetSettingsRepository {
  static const visibleKey = 'pet_visible';
  static const motionKey = 'pet_motion';
  // Device-local position is deliberately absent from the backup whitelist.
  static const positionKey = 'pet_position_local';

  PetPreferences get() {
    final box = HiveBoxes.settings;
    final mode = box.get(motionKey);
    final position = box.get(positionKey);
    final rawWidth = position is Map ? position['width'] : null;
    final rawHeight = position is Map ? position['height'] : null;
    return PetPreferences(
      visible: box.get(visibleKey) != false,
      motion:
          PetMotionMode.values.where((m) => m.name == mode).firstOrNull ??
          PetMotionMode.automatic,
      // Existing installations stored a side rather than a horizontal ratio.
      widthFraction: rawWidth is num && rawWidth.isFinite
          ? rawWidth.toDouble().clamp(0, 1)
          : position is Map && position['right'] == true
          ? 1
          : 0,
      heightFraction: rawHeight is num && rawHeight.isFinite
          ? rawHeight.toDouble().clamp(0, 1)
          : .72,
    );
  }

  Future<void> setVisible(bool visible) =>
      HiveBoxes.settings.put(visibleKey, visible);
  Future<void> setMotion(PetMotionMode mode) =>
      HiveBoxes.settings.put(motionKey, mode.name);
  Future<void> setPosition({required double width, required double height}) {
    if (!width.isFinite || !height.isFinite) {
      throw ArgumentError('伙伴位置必须为有限数值');
    }
    return HiveBoxes.settings.put(positionKey, {
      'width': width.clamp(0, 1),
      'height': height.clamp(0, 1),
    });
  }
}
