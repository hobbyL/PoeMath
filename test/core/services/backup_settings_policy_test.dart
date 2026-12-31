import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup/backup_settings_policy.dart';
import 'package:poemath/core/services/backup_credentials_cipher.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

int _unexpectedLocalRead() => throw StateError('本次恢复不应读取本机每组题数');

class _FailingCredentialStore extends SecureCredentialStore {
  String workerKey = 'local-worker';
  bool failNextWrite = true;
  Map<dynamic, dynamic>? settingsAtFailure;

  @override
  Future<String?> readWorkerTtsApiKey() async => workerKey;

  @override
  Future<void> saveWorkerTtsApiKey(String value) async {
    workerKey = value;
    if (failNextWrite) {
      failNextWrite = false;
      settingsAtFailure = HiveBoxes.settings.toMap();
      throw StateError('synthetic failure after settings restore');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('未初始化 Hive 即可过滤设置，不改写原载荷或合法服务地址', () {
    final incoming = <String, dynamic>{
      'theme_mode': 'dark',
      'page_animations_enabled': false,
      'tts_speed': 1,
      'assistant_bubble_dx': 12,
      'selected_grade': 99,
      'sound_enabled': 'false',
      'math_difficulty': 'unknown',
      'webdav_configs': 'device-local',
      'last_synced_at': '2026-12-08T09:00:00Z',
      'llm_provider_name': '显示名称',
      'llm_base_url': 'https://api.example.com',
      'llm_model': 'model',
    };
    final original = jsonEncode(incoming);
    final accepted = BackupSettingsPolicy.acceptedSettings(
      incoming,
      readLocalMathBatchSize: _unexpectedLocalRead,
    );
    expect(accepted, {
      'theme_mode': 'dark',
      'page_animations_enabled': false,
      'tts_speed': 1.0,
      'assistant_bubble_dx': 12.0,
      'llm_provider_name': '显示名称',
      'llm_base_url': 'https://api.example.com',
      'llm_model': 'model',
    });
    expect(accepted['tts_speed'], isA<double>());
    expect(accepted['assistant_bubble_dx'], isA<double>());
    expect(jsonEncode(incoming), original);
  });

  test('轮转状态仅接受严格版本化 JSON，坏值按 key 跳过', () {
    final key = AiGenerationRotationRepository.settingsKey;
    const valid =
        '{"schemaVersion":1,"profiles":{"default":{"wordProblemCursor":4,"pictureStoryCursor":7}}}';
    expect(
      BackupSettingsPolicy.acceptedSettings({
        key: valid,
        'theme_mode': 'dark',
      }, readLocalMathBatchSize: _unexpectedLocalRead),
      {key: valid, 'theme_mode': 'dark'},
    );

    for (final invalid in [
      '{',
      '{"schemaVersion":2,"profiles":{}}',
      '{"schemaVersion":1,"profiles":{"default":{"wordProblemCursor":-1,"pictureStoryCursor":0}}}',
      '{"schemaVersion":1,"profiles":{"default":{"wordProblemCursor":0,"pictureStoryCursor":0,"history":[]}}}',
    ]) {
      expect(
        BackupSettingsPolicy.acceptedSettings({
          key: invalid,
          'theme_mode': 'dark',
        }, readLocalMathBatchSize: _unexpectedLocalRead),
        {'theme_mode': 'dark'},
        reason: invalid,
      );
    }
  });

  test('应用题和看图表达目标可随备份恢复且校验 1 到 10', () {
    Map<String, Object> accept(Map<String, dynamic> settings) =>
        BackupSettingsPolicy.acceptedSettings(
          settings,
          readLocalMathBatchSize: _unexpectedLocalRead,
        );
    expect(
      accept({'daily_word_problem_goal': 7, 'daily_picture_story_goal': 1}),
      {'daily_word_problem_goal': 7, 'daily_picture_story_goal': 1},
    );
    expect(
      accept({'daily_word_problem_goal': 0, 'daily_picture_story_goal': 11}),
      isEmpty,
    );
  });

  test('看图说话评审开关随备份恢复并复用点评模型场景', () {
    const feedbackProvider = 'feedback-provider';
    final providers = jsonEncode([
      {
        'id': feedbackProvider,
        'name': '点评服务',
        'baseUrl': 'https://feedback.example.com/v1',
        'model': 'feedback-model',
      },
    ]);
    final accepted = BackupSettingsPolicy.acceptedSettings({
      'picture_story_ai_review_enabled': true,
      'llm_providers': providers,
      'llm_provider_picture_story_feedback': feedbackProvider,
      'llm_model_picture_story_feedback': 'feedback-model',
    }, readLocalMathBatchSize: _unexpectedLocalRead);

    expect(accepted, {
      'picture_story_ai_review_enabled': true,
      'llm_providers': providers,
      'llm_provider_picture_story_feedback': feedbackProvider,
      'llm_model_picture_story_feedback': 'feedback-model',
    });
    expect(
      BackupSettingsPolicy.acceptedSettings({
        'picture_story_ai_review_enabled': 'true',
      }, readLocalMathBatchSize: _unexpectedLocalRead),
      isEmpty,
    );
  });

  test('旧口算目标只在必要时读取本机题数，不缓存读值且不替代显式坏新键', () {
    var reads = 0;
    var localBatchSize = 20;
    Map<String, Object> accept(Map<String, dynamic> settings) =>
        BackupSettingsPolicy.acceptedSettings(
          settings,
          readLocalMathBatchSize: () {
            reads++;
            return localBatchSize;
          },
        );

    expect(accept({'daily_math_goal': 15}), {
      'daily_math_goal': 15,
      'daily_math_group_goal': 1,
    });
    expect(reads, 1);
    expect(accept({'daily_math_goal': 15, 'math_batch_size': 5}), {
      'daily_math_goal': 15,
      'math_batch_size': 5,
      'daily_math_group_goal': 3,
    });
    expect(
      accept({'daily_math_goal': 15, 'daily_math_group_goal': 'invalid'}),
      {'daily_math_goal': 15},
    );
    expect(accept({'daily_math_goal': 'invalid'}), isEmpty);
    expect(accept({}), isEmpty);
    expect(reads, 1);

    localBatchSize = 10;
    expect(accept({'daily_math_goal': 15, 'math_batch_size': 'invalid'}), {
      'daily_math_goal': 15,
      'daily_math_group_goal': 2,
    });
    expect(reads, 2);
  });

  test('无存储时仍区分坏厂商列表和主动清空，场景只绑定本次有效厂商', () {
    Map<String, Object> accept(Map<String, dynamic> settings) =>
        BackupSettingsPolicy.acceptedSettings(
          settings,
          readLocalMathBatchSize: _unexpectedLocalRead,
        );
    for (final raw in ['{', '{}', '[1]']) {
      expect(
        accept({
          'llm_providers': raw,
          'llm_active_provider_id': 'p',
          'llm_provider_assistant': 'p',
          'llm_model_assistant': 'model',
          'llm_provider_name': '显示名称',
        }),
        {'llm_provider_name': '显示名称'},
      );
    }
    expect(accept({'llm_providers': '[]'}), {'llm_providers': '[]'});

    final providers = jsonEncode([
      {
        'id': 'p',
        'name': '测试厂商',
        'baseUrl': 'https://api.example.com',
        'model': 'model',
      },
    ]);
    expect(
      accept({
        'llm_providers': providers,
        'llm_active_provider_id': 'local-only',
        'llm_provider_assistant': 'p',
        'llm_model_assistant': 'model',
        'llm_provider_math_explain': 'local-only',
        'llm_model_math_explain': 'model',
        'llm_provider_picture_story_feedback': '',
        'llm_model_picture_story_feedback': 'stale-model',
        ImageGenerationProviderConfig.providersSettingsKey: '{}',
        ImageGenerationProviderConfig.activeProviderSettingsKey: 'image',
      }),
      {
        'llm_providers': providers,
        'llm_provider_assistant': 'p',
        'llm_model_assistant': 'model',
        'llm_provider_picture_story_feedback': '',
        'llm_model_picture_story_feedback': '',
      },
    );
  });

  test('旧共享提示词不覆盖显式默认或类型损坏的独立项', () {
    expect(
      BackupSettingsPolicy.acceptedSettings({
        'llm_picture_story_prompt': '  原教学偏好  ',
        'llm_picture_story_image_prompt': '',
        'llm_picture_story_question_prompt': false,
      }, readLocalMathBatchSize: _unexpectedLocalRead),
      {
        'llm_picture_story_prompt': '  原教学偏好  ',
        'llm_picture_story_image_prompt': '',
      },
    );
    expect(
      BackupSettingsPolicy.acceptedSettings({
        'llm_picture_story_prompt': '  ',
      }, readLocalMathBatchSize: _unexpectedLocalRead),
      {
        'llm_picture_story_prompt': '  ',
        'llm_picture_story_image_prompt': '',
        'llm_picture_story_question_prompt': '',
      },
    );
  });

  group('备份服务接入设置迁移策略', () {
    late BackupService backup;

    setUp(() async {
      backup = BackupService();
      await setUpHiveForTesting();
      await unlockParentForTesting();
    });
    tearDown(() async {
      lockParentForTesting();
      await tearDownHiveForTesting();
    });

    test('同一服务在 Box 重开后使用当前本机题数折算部分旧备份', () async {
      const legacy = '{"version":1,"settings":{"daily_math_goal":15}}';
      await HiveBoxes.settings.put('math_batch_size', 20);
      await backup.restoreFromJson(legacy);
      expect(HiveBoxes.settings.get('daily_math_group_goal'), 1);

      await HiveBoxes.close();
      await HiveBoxes.init();
      await unlockParentForTesting();
      await HiveBoxes.settings.put('math_batch_size', 10);
      await backup.restoreFromJson(legacy);
      expect(HiveBoxes.settings.get('daily_math_group_goal'), 2);
      expect(HiveBoxes.settings.get('math_batch_size'), 10);
    });

    test('设置已落盘后凭据失败，回滚恢复原始坏值及键缺失状态', () async {
      await HiveBoxes.settings.putAll({
        'theme_mode': 'light',
        'math_batch_size': 20,
        'selected_grade': 99,
        'llm_providers': 'historical broken providers',
        ImageGenerationProviderConfig.providersSettingsKey: '{}',
        'webdav_configs': 'device-local',
        'last_synced_at': 'local-timeline',
      });
      final before = HiveBoxes.settings.toMap();
      final metadata = HiveBoxes.meta.toMap();
      final store = _FailingCredentialStore();
      backup = BackupService(secureStore: store);
      final credentials = await encryptCredentials({
        kCredKeyWorkerTtsApiKey: 'backup-worker',
      }, 'test-passphrase');
      final incoming = jsonEncode({
        'version': 1,
        'settings': {
          'theme_mode': 'dark',
          'selected_grade': 3,
          'daily_math_goal': 15,
          'llm_picture_story_prompt': '一段教学偏好',
          'llm_providers': '[]',
          'webdav_configs': 'incoming-device-binding',
        },
        'credentials': credentials,
      });
      await expectLater(
        backup.restoreFromJson(incoming, passphrase: 'test-passphrase'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'synthetic failure after settings restore',
          ),
        ),
      );
      final intermediate = store.settingsAtFailure!;
      expect(intermediate['theme_mode'], 'dark');
      expect(intermediate['selected_grade'], 3);
      expect(intermediate['daily_math_group_goal'], 1);
      expect(intermediate['llm_providers'], '[]');
      expect(intermediate['llm_picture_story_question_prompt'], '一段教学偏好');
      expect(
        intermediate.containsKey('llm_picture_story_image_prompt'),
        isTrue,
      );
      expect(intermediate['webdav_configs'], 'device-local');
      expect(HiveBoxes.settings.toMap(), before);
      expect(HiveBoxes.meta.toMap(), metadata);
      expect(store.workerKey, 'local-worker');
    });
  });
}
