import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';
import 'package:poemath/data/settings_constraints.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  late AiGenerationRotationRepository repository;

  setUp(() async {
    ProfileScope.reset();
    await setUpHiveForTesting();
    repository = AiGenerationRotationRepository();
  });

  tearDown(() async {
    ProfileScope.reset();
    await tearDownHiveForTesting();
  });

  test('两个游标按档案隔离且存储内容不包含题目历史', () async {
    expect(
      await repository.reserveWordProblemPositions(
        profileId: 'default',
        count: 3,
      ),
      0,
    );
    expect(
      await repository.reservePictureStoryPositions(
        profileId: 'default',
        count: 2,
      ),
      0,
    );
    expect(
      await repository.reserveWordProblemPositions(
        profileId: 'default',
        count: 1,
      ),
      3,
    );
    expect(
      await repository.reserveWordProblemPositions(profileId: '孩子_二', count: 1),
      0,
    );

    final raw = HiveBoxes.settings.get(
      AiGenerationRotationRepository.settingsKey,
    ) as String;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded.keys, {'schemaVersion', 'profiles'});
    expect(decoded['profiles'], {
      'default': {'wordProblemCursor': 4, 'pictureStoryCursor': 2},
      '孩子_二': {'wordProblemCursor': 1, 'pictureStoryCursor': 0},
    });
    expect(raw, isNot(contains('question')));
    expect(raw, isNot(contains('image')));
    expect(AiGenerationRotationRepository.accepts(raw), isTrue);
  });

  test('并发预留串行读改写，不覆盖游标', () async {
    final starts = await Future.wait([
      for (var i = 0; i < 24; i++)
        repository.reserveWordProblemPositions(profileId: 'default', count: 1),
    ]);

    expect(starts, List.generate(24, (index) => index));
    final state = jsonDecode(
      HiveBoxes.settings.get(AiGenerationRotationRepository.settingsKey)
          as String,
    ) as Map<String, dynamic>;
    expect((state['profiles'] as Map)['default']['wordProblemCursor'], 24);
  });

  test('损坏的本地状态从零恢复并被替换为合法紧凑状态', () async {
    await HiveBoxes.settings.put(
      AiGenerationRotationRepository.settingsKey,
      '{bad json',
    );

    expect(
      await repository.reservePictureStoryPositions(
        profileId: 'default',
        count: 1,
      ),
      0,
    );
    final raw = HiveBoxes.settings.get(
      AiGenerationRotationRepository.settingsKey,
    ) as String;
    expect(AiGenerationRotationRepository.accepts(raw), isTrue);
    expect(jsonDecode(raw), {
      'schemaVersion': 1,
      'profiles': {
        'default': {'wordProblemCursor': 0, 'pictureStoryCursor': 1},
      },
    });
  });

  test('拒绝未知版本、未知字段、非法游标和过多档案', () {
    final valid = <String, Object>{
      'schemaVersion': 1,
      'profiles': {
        'default': {'wordProblemCursor': 1, 'pictureStoryCursor': 2},
      },
    };
    expect(
      SettingsConstraints.accepts(
        AiGenerationRotationRepository.settingsKey,
        jsonEncode(valid),
      ),
      isTrue,
    );

    final tooManyProfiles = Map.fromEntries(
      List.generate(
        65,
        (index) => MapEntry('profile$index', {
          'wordProblemCursor': 0,
          'pictureStoryCursor': 0,
        }),
      ),
    );
    for (final invalid in <String>[
      jsonEncode({...valid, 'schemaVersion': 2}),
      jsonEncode({...valid, 'extra': true}),
      jsonEncode({
        'schemaVersion': 1,
        'profiles': {
          'default': {'wordProblemCursor': -1, 'pictureStoryCursor': 0},
        },
      }),
      jsonEncode({
        'schemaVersion': 1,
        'profiles': {
          'default': {
            'wordProblemCursor': 0,
            'pictureStoryCursor': 0,
            'history': <Object?>[],
          },
        },
      }),
      jsonEncode({
        'schemaVersion': 1,
        'profiles': {
          'bad\nprofile': {'wordProblemCursor': 0, 'pictureStoryCursor': 0},
        },
      }),
      jsonEncode({
        'schemaVersion': 1,
        'profiles': {
          '   ': {'wordProblemCursor': 0, 'pictureStoryCursor': 0},
        },
      }),
      jsonEncode({
        'schemaVersion': 1,
        'profiles': {
          List.filled(129, 'p').join(): {
            'wordProblemCursor': 0,
            'pictureStoryCursor': 0,
          },
        },
      }),
      jsonEncode({'schemaVersion': 1, 'profiles': tooManyProfiles}),
    ]) {
      expect(
        SettingsConstraints.accepts(
          AiGenerationRotationRepository.settingsKey,
          invalid,
        ),
        isFalse,
        reason: invalid,
      );
    }
    for (final invalidType in <Object>[1, false]) {
      expect(
        SettingsConstraints.accepts(
          AiGenerationRotationRepository.settingsKey,
          invalidType,
        ),
        isFalse,
      );
    }
  });
}
