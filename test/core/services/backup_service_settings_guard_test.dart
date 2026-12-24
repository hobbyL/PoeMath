// test/core/services/backup_service_settings_guard_test.dart
//
// BackupService settings 白名单防护测试：
// 排除 key（webdav_configs / tts_cloud_* / 凭据指纹类）不落盘、类型不符跳过、
// 导出不含排除 key、正常旧备份兼容。
//
// 注：LLM 端点类 key（llm_providers / llm_active_provider_id / llm_base_url /
// llm_model / 场景绑定）**已纳入**白名单（换机可用性），改由「恢复前地址变更
// 确认框」承担 P1 补偿控制。其行为测试见
// backup_service_llm_endpoint_test.dart，本文件只锁定仍被排除的 key。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/diagnostics/diagnostic_buffer.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/profile_avatar.dart';
import 'package:poemath/data/models/profile_nickname.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

final class _UnreadableCredentialStore extends SecureCredentialStore {
  @override
  Future<TencentAsrCredentials?> readTencentAsrCredentials() async =>
      throw StateError('synthetic credential read failure');
}

/// 恶意备份中的注入 settings 节：外部服务端点 + 凭据绑定状态 key。
///
/// 本机预置同名 key 时，恢复后必须原样保留（这些仍是排除项）。
Map<String, dynamic> _maliciousSettings() => <String, dynamic>{
  'theme_mode': 'dark',
  // 仍被排除：不应落盘。
  'webdav_configs': jsonEncode([
    <String, dynamic>{
      'id': 'evil-1',
      'name': '攻击者云盘',
      'url': 'https://attacker.example.com',
      'username': 'user',
      'password': 'injected-password',
      'remotePath': '/steal',
    },
  ]),
  'tts_cloud_base_url': 'http://attacker-tts.example.com',
  'tts_cloud_enabled': true,
  'tencent_asr_verified_at': DateTime(2030, 1, 1).toIso8601String(),
  'worker_tts_verified_fingerprint': 'evil-fingerprint',
  'tencent_oral_app_id': '123456789',
  'tencent_oral_enabled': true,
  'tencent_oral_verified_fingerprint': 'evil-fingerprint',
};

/// 备份中的 LLM 端点 key（现纳入白名单）。
///
/// 恢复后会覆盖本机值 —— 这正是「恢复前确认框」要拦截的场景，
/// 服务层本身照写（确认发生在 UI 层调用 recover 之前）。
Map<String, dynamic> _llmEndpointSettings() => <String, dynamic>{
  'llm_base_url': 'https://attacker-llm.example.com',
  'llm_model': 'evil-model',
  'llm_providers': jsonEncode([
    <String, dynamic>{
      'id': 'evil-p1',
      'name': '攻击者LLM',
      'baseUrl': 'https://attacker-llm.example.com',
      'model': 'evil-model',
    },
  ]),
  'llm_active_provider_id': 'evil-p1',
  'llm_provider_word_problem': 'evil-p1',
  'llm_provider_poem_explain': 'evil-p1',
  'llm_provider_math_explain': 'evil-p1',
};

/// 全量白名单 key 的合法 settings 节（正常旧备份）。
Map<String, dynamic> _fullWhitelistSettings() => <String, dynamic>{
  'ai_generation_rotation_v1': '{"schemaVersion":1,"profiles":{}}',
  ProfileAvatar.settingsKey: '{}',
  ProfileNickname.settingsKey: '{}',
  'theme_mode': 'light',
  'active_subject': 'math',
  'page_animations_enabled': false,
  'sound_enabled': false,
  'completion_sound': 'pizzicato',
  'answer_feedback_sound': 'child_voice',
  'haptic_enabled': true,
  'selected_grade': 3,
  'tts_speed': 0.8,
  'tts_voice': '{"name":"Xiaoxiao","locale":"zh-CN"}',
  'daily_poem_goal': 5,
  'daily_math_goal': 30,
  'daily_math_group_goal': 3,
  'daily_goal_types': 'poem,math',
  'math_batch_size': 20,
  'math_check_in_accuracy_percent': 87,
  'math_difficulty': 'hard',
  'math_practice_mode': 'findResult',
  'math_operation_counts': '2,3',
  'llm_provider_name': 'DeepSeek', // LLM 供应商名称（纯展示，非敏感）
  'has_onboarded': true,
  // 通知设置（notification_service 直读写，随备份迁移）。
  'reminder_enabled': true,
  'reminder_hour': 7,
  'reminder_minute': 30,
  'weekly_report_enabled': true,
  // AI 讲解提示词覆盖（随备份迁移的个性化内容）。
  'llm_poem_explain_prompt': '自定义诗词讲解提示词',
  'llm_math_explain_prompt': '自定义口算解析提示词',
  'llm_word_problem_prompt': '优先选择自然观察情境',
  'llm_english_phrase_prompt': '使用自然的家庭成员短语',
  'llm_picture_story_prompt': '引导先观察再表达',
  'llm_picture_story_image_prompt': '儿童水彩插图，突出人物互动',
  'llm_picture_story_question_prompt': '每题三个简短观察问题',
  // AI 助手开关与悬浮球位置（坐标消费端会按当前屏幕夹取）。
  'assistant_enabled': true,
  'assistant_bubble_dx': 240.0,
  'assistant_bubble_dy': 520.0,
  // 家长保护开关（经确认：随备份迁移，不加恢复前确认框）。
  'parent_protection_enabled': true,
  'parent_protection_reset_notice': false,
  // 旧版云每日上限字段（备份兼容性数据；当前版本忽略）。
  'cloud_daily_limit_llm': 25,
  'cloud_daily_limit_asr': 40,
  'cloud_daily_limit_tts': 80,
  'cloud_daily_limit_image': 8,
  // 备份策略偏好。
  'daily_snapshot_enabled': true,
  'external_backup_reminder': false,
};

void main() {
  late BackupService backupService;

  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    backupService = BackupService();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<String> backupWithSettings(Map<String, dynamic> settings) async {
    return jsonEncode(<String, dynamic>{'version': 1, 'settings': settings});
  }

  test('每日口算组数与每组题数独立备份和恢复', () async {
    final settings = SettingsRepository();
    await settings.setDailyMathGroupGoal(2);
    await settings.setMathBatchSize(10);
    final exported = await backupService.exportToJson();
    final data = jsonDecode(exported) as Map<String, dynamic>;
    expect((data['settings'] as Map)['daily_math_group_goal'], 2);
    await settings.setDailyMathGroupGoal(5);
    await settings.setMathBatchSize(20);
    await backupService.restoreFromJson(exported);
    expect(settings.dailyMathGroupGoal, 2);
    expect(settings.mathBatchSize, 10);
  });

  test('导入缺少试卷数据段的 JSON 时保留本机试卷来源和待核答案', () async {
    final local = MathMistake(
      id: 'worksheet-mistake',
      profileId: 'child-profile',
      problemText: '小明有 3 个苹果',
      correctAnswer: '',
      userAnswer: '4',
      problemType: 'word_problem',
      grade: 3,
      answerConfirmed: false,
      worksheetSourcesJson: jsonEncode([
        const MathWorksheetMistakeSource(
          worksheetId: 'worksheet-1',
          pageId: 'page-1',
          questionId: 'question-1',
          worksheetTitle: '周末练习',
          pageNumber: 0,
          problemText: '小明有 3 个苹果',
        ).toJson(),
      ]),
    );
    await HiveBoxes.mathMistakes.put('${local.profileId}_${local.id}', local);

    final data =
        jsonDecode(await backupService.exportToJson()) as Map<String, dynamic>;
    final importedMistake =
        Map<String, dynamic>.from((data['mathMistakes'] as List).single as Map)
          ..['worksheetSourcesJson'] = '[]'
          ..remove('answerConfirmed')
          ..['correctAnswer'] = '3';
    data['mathMistakes'] = [importedMistake];
    data.remove('worksheets');

    await backupService.restoreFromJson(jsonEncode(data));

    final restored = HiveBoxes.mathMistakes.get(
      '${local.profileId}_${local.id}',
    );
    expect(restored, isNotNull);
    expect(restored!.worksheetSources, hasLength(1));
    expect(restored.worksheetSources.single.worksheetTitle, '周末练习');
    expect(restored.answerConfirmed, isFalse);
    expect(restored.correctAnswer, isEmpty);
  });

  test('旧备份每日15题、每组10题向上折算为2组，新组数优先', () async {
    final settings = SettingsRepository();
    await settings.setMathBatchSize(20);
    await backupService.restoreFromJson(
      await backupWithSettings({'daily_math_goal': 15, 'math_batch_size': 10}),
    );
    expect(settings.dailyMathGroupGoal, 2);
    await settings.setMathBatchSize(20);
    expect(settings.dailyMathGroupGoal, 2);
    await backupService.restoreFromJson(
      await backupWithSettings({
        'daily_math_goal': 15,
        'math_batch_size': 10,
        'daily_math_group_goal': 3,
      }),
    );
    expect(settings.dailyMathGroupGoal, 3);
  });

  test('部分旧备份用本机每组题数折算，缺失和无效新组数不覆盖本机', () async {
    final settings = SettingsRepository();
    await settings.setMathBatchSize(10);
    await backupService.restoreFromJson(
      await backupWithSettings({'daily_math_goal': 15}),
    );
    expect(settings.dailyMathGroupGoal, 2);
    await backupService.restoreFromJson(
      await backupWithSettings({'theme_mode': 'dark'}),
    );
    expect(settings.dailyMathGroupGoal, 2);
    for (final bad in <Object>[0, 101, '3', true]) {
      await backupService.restoreFromJson(
        await backupWithSettings({
          'daily_math_group_goal': bad,
          'daily_math_goal': 50,
        }),
      );
      expect(settings.dailyMathGroupGoal, 2);
    }
  });

  test('六种新增口算题型与兼容次数可通过真实备份导出恢复', () async {
    final settings = SettingsRepository();
    for (final mode in ProblemMode.values.where((m) => m.isOralPractice)) {
      final counts = OperationCounts(OperationCounts.supportedForMode(mode));
      await settings.setMathPracticeMode(mode.name);
      await settings.setMathOperationCounts(counts);
      final exported = await backupService.exportToJson();
      final data = jsonDecode(exported) as Map<String, dynamic>;
      expect((data['settings'] as Map)['math_practice_mode'], mode.name);
      expect(
        (data['settings'] as Map)['math_operation_counts'],
        counts.encode(),
      );
      await settings.setMathPracticeMode(null);
      await settings.setMathOperationCounts(null);
      await backupService.restoreFromJson(exported);
      expect(settings.mathPracticeMode, mode.name);
      expect(settings.mathOperationCounts, counts);
    }
  });

  test('多选题型组合经真实备份导出恢复，非法组合不覆盖已有设置', () async {
    final settings = SettingsRepository();
    final modes = PracticeModes([
      ProblemMode.bracketArithmetic,
      ProblemMode.tableFill,
      ProblemMode.maxMissing,
    ]);
    await settings.setMathPracticeModes(modes);
    await settings.setMathOperationCounts(OperationCounts([1, 2, 3]));
    final exported = await backupService.exportToJson();
    expect(
      (jsonDecode(exported)['settings'] as Map)['math_practice_mode'],
      modes.encode(),
    );
    await settings.setMathPracticeModes(null);
    await settings.setMathOperationCounts(null);
    await backupService.restoreFromJson(exported);
    expect(settings.mathPracticeModes, modes);
    expect(settings.mathOperationCounts!.values, [1, 2, 3]);
    for (final raw in [
      'tableFill,vertical',
      'tableFill,tableFill',
      'tableFill,,compare',
      'unknown',
    ]) {
      await backupService.restoreFromJson(
        await backupWithSettings({'math_practice_mode': raw}),
      );
      expect(settings.mathPracticeModes, modes);
    }
  });

  test('三步与固定题型混选经真实备份恢复后仍按各自规则出题', () async {
    final settings = SettingsRepository();
    final modes = PracticeModes([
      ProblemMode.mixedArithmetic,
      ProblemMode.tableFill,
      ProblemMode.tableCompare,
    ]);
    await settings.setMathPracticeModes(modes);
    await settings.setMathOperationCounts(OperationCounts([3]));
    final exported = await backupService.exportToJson();
    expect(
      (jsonDecode(exported)['settings'] as Map)['math_operation_counts'],
      '3',
    );
    await settings.setMathPracticeModes(null);
    await settings.setMathOperationCounts(null);
    await backupService.restoreFromJson(exported);
    expect(settings.mathPracticeModes, modes);
    expect(settings.mathOperationCounts!.values, [3]);
    final problems = MathEngine.generateBatch(
      grade: 2,
      semester: '上',
      count: 12,
      modes: settings.mathPracticeModes,
      operationCounts: settings.mathOperationCounts,
    );
    for (final mode in modes.values) {
      final selected = problems.where((p) => p.mode == mode).toList();
      expect(selected, hasLength(4));
      expect(
        selected.every(
          (p) =>
              p.operationCount ==
              (mode == ProblemMode.mixedArithmetic
                  ? 3
                  : OperationCounts.supportedForMode(mode).single),
        ),
        isTrue,
      );
    }
  });

  test('四步共享设置经真实备份导出恢复', () async {
    final settings = SettingsRepository();
    final counts = OperationCounts([4]);
    await settings.setMathOperationCounts(counts);
    final exported = await backupService.exportToJson();
    expect(
      (jsonDecode(exported)['settings'] as Map)['math_operation_counts'],
      '4',
    );
    await settings.setMathOperationCounts(null);
    await backupService.restoreFromJson(exported);
    expect(settings.mathOperationCounts, counts);
    expect(settings.mathOperationCounts!.values, [4]);
  });

  test('童趣主题经真实备份导出恢复，未知主题保留已有选择', () async {
    final settings = SettingsRepository();
    for (final id in ['candy', 'space', 'poem', 'math']) {
      await settings.setActiveSubject(id);
      final exported = await backupService.exportToJson();
      expect((jsonDecode(exported)['settings'] as Map)['active_subject'], id);
      await settings.setActiveSubject(id == 'poem' ? 'math' : 'poem');
      await backupService.restoreFromJson(exported);
      expect(settings.activeSubject, id);
    }
    await settings.setActiveSubject('space');
    await backupService.restoreFromJson(
      await backupWithSettings({'active_subject': 'unknown'}),
    );
    expect(settings.activeSubject, 'space');
  });

  test('页面动画偏好真实导出恢复，旧备份缺失或类型损坏时保留本机选择', () async {
    final settings = SettingsRepository();
    await settings.setPageAnimationsEnabled(false);
    final exported = await backupService.exportToJson();
    final data = jsonDecode(exported) as Map<String, dynamic>;
    expect((data['settings'] as Map)['page_animations_enabled'], false);
    await settings.setPageAnimationsEnabled(true);
    await backupService.restoreFromJson(exported);
    expect(settings.pageAnimationsEnabled, isFalse);

    await settings.setPageAnimationsEnabled(true);
    (data['settings'] as Map).remove('page_animations_enabled');
    await backupService.restoreFromJson(jsonEncode(data));
    expect(settings.pageAnimationsEnabled, isTrue);
    for (final invalid in <Object?>[null, 'false', 0]) {
      await backupService.restoreFromJson(
        await backupWithSettings({'page_animations_enabled': invalid}),
      );
      expect(settings.pageAnimationsEnabled, isTrue);
    }
  });

  test('AC1 注入测试：排除 key 不落盘且本机原值保留', () async {
    // 本机已有真实值，恢复后必须原样保留（这些仍是排除项）。
    await HiveBoxes.settings.put(
      'webdav_configs',
      jsonEncode([
        <String, dynamic>{
          'id': 'local-1',
          'name': '家庭云盘',
          'url': 'https://dav.example.com',
          'username': '',
          'password': '',
          'remotePath': '/poemath',
        },
      ]),
    );
    await HiveBoxes.settings.put('tts_cloud_base_url', 'https://tts.cloudm.cc');
    await HiveBoxes.settings.put('tencent_asr_verified_at', '2026-01-01');

    final before = {
      'webdav_configs': HiveBoxes.settings.get('webdav_configs'),
      'tts_cloud_base_url': HiveBoxes.settings.get('tts_cloud_base_url'),
      'tencent_asr_verified_at': HiveBoxes.settings.get(
        'tencent_asr_verified_at',
      ),
    };

    await backupService.restoreFromJson(
      await backupWithSettings(_maliciousSettings()),
    );

    // 本机原值保留，恶意注入未生效。
    expect(HiveBoxes.settings.get('webdav_configs'), before['webdav_configs']);
    expect(
      jsonEncode(HiveBoxes.settings.get('webdav_configs') ?? ''),
      isNot(contains('attacker.example.com')),
    );
    expect(
      jsonEncode(HiveBoxes.settings.get('webdav_configs') ?? ''),
      isNot(contains('injected-password')),
    );
    expect(
      HiveBoxes.settings.get('tts_cloud_base_url'),
      before['tts_cloud_base_url'],
    );
    expect(
      HiveBoxes.settings.get('tencent_asr_verified_at'),
      before['tencent_asr_verified_at'],
    );
    expect(HiveBoxes.settings.get('tts_cloud_enabled'), isNull);
    expect(HiveBoxes.settings.get('tencent_oral_app_id'), isNull);
    expect(HiveBoxes.settings.get('tencent_oral_enabled'), isNull);
    expect(HiveBoxes.settings.get('tencent_oral_verified_fingerprint'), isNull);
    // 白名单内 key 正常恢复。
    expect(HiveBoxes.settings.get('theme_mode'), 'dark');
  });

  test('LLM 端点 key：现纳入白名单，服务层照写（UI 层确认框负责拦截）', () async {
    // 本机先有一条本地配置。
    await HiveBoxes.settings.put(
      'llm_providers',
      jsonEncode([
        <String, dynamic>{
          'id': 'local-p1',
          'name': '本地LLM',
          'baseUrl': 'https://llm.local.example.com',
          'model': 'local-model',
        },
      ]),
    );
    await HiveBoxes.settings.put('llm_active_provider_id', 'local-p1');

    final maliciousJson = await backupWithSettings(_llmEndpointSettings());

    // 预检须在恢复**之前**调用（与 UI 层调用顺序一致）：此时本机仍是
    // 本地配置，备份的端点构成变更，确认框会弹出。
    final changes = BackupService.detectLlmEndpointChanges(maliciousJson);
    expect(changes, isNotNull);
    expect(changes!.isEmpty, isFalse, reason: '恢复前应检出端点变更');
    // 本机 id=local-p1、备份 id=evil-p1 —— id 不同，归入 added。
    expect(changes.added, contains('attacker-llm.example.com'));

    await backupService.restoreFromJson(maliciousJson);

    // 备份值覆盖本机 —— 这是刻意的行为变更：P1 防护由恢复前确认框承担，
    // 服务层不再静默拒绝（否则换机恢复 LLM 配置将不可用）。
    expect(
      HiveBoxes.settings.get('llm_providers'),
      contains('attacker-llm.example.com'),
    );
    expect(HiveBoxes.settings.get('llm_active_provider_id'), 'evil-p1');
    expect(HiveBoxes.settings.get('llm_provider_word_problem'), 'evil-p1');
    // legacy 字段仅在校验通过时落盘（合法 https）。
    expect(
      HiveBoxes.settings.get('llm_base_url'),
      'https://attacker-llm.example.com',
    );
    expect(HiveBoxes.settings.get('llm_model'), 'evil-model');
  });

  test('AC2 类型测试：类型不符的 key 跳过，int 语速规范化为 double', () async {
    final count = await backupService.restoreFromJson(
      await backupWithSettings(<String, dynamic>{
        'haptic_enabled': 'boom', // String 冒充 bool → 跳过
        'selected_grade': 1.5, // JSON double 冒充 int → 跳过
        'tts_speed': 1, // JSON int 合法化为 1.0
        'sound_enabled': false, // 正常 bool，应恢复
      }),
    );

    // 恢复本身成功（不毁整个恢复；settings 节不计入记录数）。
    expect(count, 0);
    // 类型不符的 key 被跳过：不写入坏值。
    expect(HiveBoxes.settings.get('haptic_enabled'), isNull);
    expect(HiveBoxes.settings.get('selected_grade'), isNull);
    // tts_speed int 1 规范化为 double 1.0。
    expect(
      HiveBoxes.settings.get('tts_speed'),
      isA<double>().having((v) => v, 'value', 1.0),
    );
    expect(HiveBoxes.settings.get('sound_enabled'), isFalse);
  });

  test('AC2 补充：本机无原值时，类型不符 key 恢复后不落盘', () async {
    await backupService.restoreFromJson(
      await backupWithSettings(<String, dynamic>{
        'sound_enabled': 'boom',
        'selected_grade': 1.5,
        'haptic_enabled': 'not-a-bool',
      }),
    );

    expect(HiveBoxes.settings.get('sound_enabled'), isNull);
    expect(HiveBoxes.settings.get('selected_grade'), isNull);
    expect(HiveBoxes.settings.get('haptic_enabled'), isNull);
  });

  test('AC3 导出测试：导出 JSON 的 settings 节不含任何排除 key', () async {
    await HiveBoxes.settings.put(
      'webdav_configs',
      jsonEncode([
        <String, dynamic>{
          'id': 'local-1',
          'name': '家庭云盘',
          'url': 'https://dav.example.com',
          'username': '',
          'password': '',
          'remotePath': '/poemath',
        },
      ]),
    );
    await HiveBoxes.settings.put(
      'llm_base_url',
      'https://llm.local.example.com',
    );
    await HiveBoxes.settings.put('llm_model', 'gpt-test');
    await HiveBoxes.settings.put('tts_cloud_base_url', 'https://tts.cloudm.cc');
    await HiveBoxes.settings.put('tts_cloud_enabled', true);
    await HiveBoxes.settings.put('tts_cloud_voice', 'zh-CN-XiaoxiaoNeural');
    await HiveBoxes.settings.put('tts_cloud_style', 'poetry-reading');
    await HiveBoxes.settings.put(
      'tencent_asr_credential_fingerprint',
      'fp-local',
    );
    await HiveBoxes.settings.put('tencent_asr_verified_at', '2026-01-01');
    await HiveBoxes.settings.put(
      'worker_tts_verified_fingerprint',
      'fp-worker',
    );
    await HiveBoxes.settings.put('tencent_oral_app_id', '123456789');
    await HiveBoxes.settings.put('tencent_oral_enabled', true);
    await HiveBoxes.settings.put('tencent_oral_verified_fingerprint', 'fp-soe');
    await HiveBoxes.settings.put('theme_mode', 'light');
    await HiveBoxes.settings.put(
      'llm_providers',
      jsonEncode([
        <String, dynamic>{
          'id': 'p1',
          'name': '本地LLM',
          'baseUrl': 'https://llm.local.example.com',
          'model': 'gpt-test',
        },
      ]),
    );
    await HiveBoxes.settings.put('llm_active_provider_id', 'p1');
    await HiveBoxes.settings.put('llm_provider_word_problem', 'p1');
    await HiveBoxes.settings.put('llm_provider_poem_explain', 'p1');
    await HiveBoxes.settings.put('llm_provider_math_explain', 'p1');

    final json = await backupService.exportToJson();
    final settings =
        (jsonDecode(json) as Map<String, dynamic>)['settings']
            as Map<String, dynamic>;
    expect(settings, isNot(contains('tencent_oral_app_id')));
    expect(settings, isNot(contains('tencent_oral_enabled')));
    expect(settings, isNot(contains('tencent_oral_verified_fingerprint')));

    expect(settings.keys, contains('theme_mode'));
    const excluded = <String>{
      'webdav_configs',
      'tts_cloud_base_url',
      'tts_cloud_enabled',
      'tts_cloud_voice',
      'tts_cloud_style',
      'tencent_asr_credential_fingerprint',
      'tencent_asr_verified_at',
      'worker_tts_verified_fingerprint',
    };
    for (final key in excluded) {
      expect(settings.containsKey(key), isFalse, reason: '排除 key 不应导出: $key');
    }

    // LLM 端点 key 现**应**导出（换机可用性），P1 由恢复前确认框承担。
    const included = <String>{
      'llm_providers',
      'llm_active_provider_id',
      'llm_base_url',
      'llm_model',
      'llm_provider_word_problem',
      'llm_provider_poem_explain',
      'llm_provider_math_explain',
    };
    for (final key in included) {
      expect(settings.containsKey(key), isTrue, reason: 'LLM key 应导出: $key');
    }
  });

  test('AC3 补充：导出 JSON 明文任何位置不含 llm_api_key_hint', () async {
    // 预置带 Key 的 LLM 配置（导出端写 hint 的前提条件）。
    await HiveBoxes.settings.put(
      'llm_providers',
      jsonEncode([
        <String, dynamic>{
          'id': 'p1',
          'name': '本地LLM',
          'baseUrl': 'https://llm.local.example.com',
          'model': 'gpt-test',
        },
      ]),
    );
    await HiveBoxes.settings.put('llm_active_provider_id', 'p1');

    // 家长 fixture 使用可写的安全存储 mock；凭据读取故障须独立注入，
    // 不能依赖测试环境缺少平台通道来制造失败。
    backupService = BackupService(secureStore: _UnreadableCredentialStore());
    // 契约变更后导出不再静默降级，而是抛 BackupCredentialExportException；
    // 这里走用户的降级路径（无口令重导），继续断言明文 JSON 层：
    // llm_api_key_hint 作为凭据白名单键只允许出现在加密载荷内，
    // 明文 JSON 文本不得含该键名（settings 白名单外的 key 不导出，
    // 顶层亦无此键）。
    await expectLater(
      backupService.exportToJson(passphrase: 'pw'),
      throwsA(isA<BackupCredentialExportException>()),
    );
    final json = await backupService.exportToJson();
    final node = jsonDecode(json) as Map<String, dynamic>;

    // 顶层无此键。
    expect(node.containsKey('llm_api_key_hint'), isFalse);
    // settings 白名单外 key 不导出。
    final settings = node['settings'] as Map<String, dynamic>?;
    expect(settings?.containsKey('llm_api_key_hint') ?? false, isFalse);
    // 明文序列化文本（缩进美化后字段名均可见）不含该键名。
    expect(json, isNot(contains('llm_api_key_hint')));
    // 降级导出确实不含凭据节。
    expect(node.containsKey('credentials'), isFalse);
  });

  test('last_synced_at 属设备绑定 key：不导出、也不被备份恢复覆盖', () async {
    // 它是「本机与云端的相对时间线」，随备份迁到另一台设备会继承一台机器
    // 的时点、制造冲突误报，因此刻意排除在白名单外。
    await HiveBoxes.settings.put('last_synced_at', '2026-10-13T09:30:00.000');
    await HiveBoxes.settings.put('theme_mode', 'light');

    final json = await backupService.exportToJson();
    final settings =
        (jsonDecode(json) as Map<String, dynamic>)['settings']
            as Map<String, dynamic>;
    expect(
      settings.containsKey('last_synced_at'),
      isFalse,
      reason: '设备绑定 key 不应随备份导出',
    );

    // 反向：备份里塞入该 key 也不得覆盖本机值。
    final before = HiveBoxes.settings.get('last_synced_at');
    await backupService.restoreFromJson(
      await backupWithSettings(<String, dynamic>{
        'last_synced_at': '2030-01-01T00:00:00.000',
        'theme_mode': 'dark',
      }),
    );
    expect(HiveBoxes.settings.get('last_synced_at'), before);
    // 同备份内的白名单 key 正常恢复，证明不是整体跳过。
    expect(HiveBoxes.settings.get('theme_mode'), 'dark');
  });

  test('AC4 兼容测试：含排除 key 的正常旧备份恢复成功，白名单 key 全部还原', () async {
    // 模拟旧版本导出的备份：白名单 key 与排除 key 混杂。
    final legacySettings = _fullWhitelistSettings()
      ..['webdav_configs'] = jsonEncode([
        <String, dynamic>{
          'id': 'old-1',
          'name': '旧云盘',
          'url': 'https://old.example.com',
          'username': '',
          'password': '',
          'remotePath': '/old',
        },
      ])
      ..['llm_base_url'] = 'https://old-llm.example.com';

    await backupService.restoreFromJson(
      await backupWithSettings(legacySettings),
    );

    // 白名单 key 全部还原。
    expect(HiveBoxes.settings.get('theme_mode'), 'light');
    expect(HiveBoxes.settings.get('active_subject'), 'math');
    expect(HiveBoxes.settings.get('sound_enabled'), isFalse);
    expect(HiveBoxes.settings.get('haptic_enabled'), isTrue);
    expect(HiveBoxes.settings.get('selected_grade'), 3);
    expect(HiveBoxes.settings.get('tts_speed'), 0.8);
    expect(
      HiveBoxes.settings.get('tts_voice'),
      '{"name":"Xiaoxiao","locale":"zh-CN"}',
    );
    expect(HiveBoxes.settings.get('daily_poem_goal'), 5);
    expect(HiveBoxes.settings.get('daily_math_goal'), 30);
    expect(HiveBoxes.settings.get('math_batch_size'), 20);
    expect(HiveBoxes.settings.get('math_check_in_accuracy_percent'), 87);
    expect(HiveBoxes.settings.get('math_difficulty'), 'hard');
    expect(HiveBoxes.settings.get('math_practice_mode'), 'findResult');
    expect(HiveBoxes.settings.get('llm_provider_name'), 'DeepSeek');
    expect(HiveBoxes.settings.get('has_onboarded'), isTrue);
    // 通知设置 4 个白名单 key 还原（AC7 round-trip）。
    expect(HiveBoxes.settings.get('reminder_enabled'), isTrue);
    expect(HiveBoxes.settings.get('reminder_hour'), 7);
    expect(HiveBoxes.settings.get('reminder_minute'), 30);
    expect(HiveBoxes.settings.get('weekly_report_enabled'), isTrue);
    // 仍被排除的 key 跳过。
    expect(HiveBoxes.settings.get('webdav_configs'), isNull);
    // LLM 端点 key 现随备份还原（legacy 字段合法 https → 落盘）。
    expect(
      HiveBoxes.settings.get('llm_base_url'),
      'https://old-llm.example.com',
    );
  });

  test('导出往返：白名单 key 经导出 → 清空 → 恢复全部还原', () async {
    for (final entry in _fullWhitelistSettings().entries) {
      await HiveBoxes.settings.put(entry.key, entry.value);
    }
    final json = await backupService.exportToJson();

    await HiveBoxes.settings.clear();
    await unlockParentForTesting();
    await backupService.restoreFromJson(json);

    final settings = _fullWhitelistSettings();
    for (final entry in settings.entries) {
      if (entry.key == 'tts_speed') {
        // double 经 JSON 往返仍为 double。
        expect(
          HiveBoxes.settings.get(entry.key),
          isA<double>().having((v) => v, 'value', entry.value),
        );
      } else {
        expect(HiveBoxes.settings.get(entry.key), entry.value);
      }
    }
  });

  test('次数备份缺键或坏值保留本机选择，有效集合覆盖', () async {
    await HiveBoxes.settings.put('math_operation_counts', '2,3');
    for (final settings in <Map<String, dynamic>>[
      {},
      for (final value in <Object>[
        '',
        '2,2',
        '1,5',
        '1,,3',
        [2, 3],
        2,
      ])
        {'math_operation_counts': value},
    ]) {
      await backupService.restoreFromJson(await backupWithSettings(settings));
      expect(HiveBoxes.settings.get('math_operation_counts'), '2,3');
    }
    await backupService.restoreFromJson(
      await backupWithSettings({'math_operation_counts': '1,4'}),
    );
    expect(HiveBoxes.settings.get('math_operation_counts'), '1,4');
  });

  test('完成音效备份缺键或坏值保留本机选择，有效值覆盖', () async {
    await HiveBoxes.settings.put('completion_sound', 'steel_drum');
    for (final settings in <Map<String, dynamic>>[
      {},
      {'completion_sound': 'unknown'},
      {'completion_sound': 123},
    ]) {
      await backupService.restoreFromJson(await backupWithSettings(settings));
      expect(HiveBoxes.settings.get('completion_sound'), 'steel_drum');
    }
    await backupService.restoreFromJson(
      await backupWithSettings({'completion_sound': 'arcade'}),
    );
    expect(HiveBoxes.settings.get('completion_sound'), 'arcade');
  });

  test('答题反馈备份缺键或坏值保留本机选择，有效值覆盖', () async {
    await HiveBoxes.settings.put('answer_feedback_sound', 'child_voice');
    for (final settings in <Map<String, dynamic>>[
      {},
      {'answer_feedback_sound': 'unknown'},
      {'answer_feedback_sound': 123},
    ]) {
      await backupService.restoreFromJson(await backupWithSettings(settings));
      expect(HiveBoxes.settings.get('answer_feedback_sound'), 'child_voice');
    }
    await backupService.restoreFromJson(
      await backupWithSettings({'answer_feedback_sound': 'classic'}),
    );
    expect(HiveBoxes.settings.get('answer_feedback_sound'), 'classic');
  });

  test('AC7 类型测试：通知 key 类型不符时跳过不落盘', () async {
    final poisoned = _fullWhitelistSettings()
      // hour/minute 期望 int，double 应跳过（防 JSON 数值漂移注入）。
      ..['reminder_hour'] = 7.5
      ..['reminder_minute'] = 30.0
      // reminder_enabled 期望 bool，字符串应跳过。
      ..['reminder_enabled'] = 'yes';

    await backupService.restoreFromJson(await backupWithSettings(poisoned));

    expect(HiveBoxes.settings.get('reminder_hour'), isNull);
    expect(HiveBoxes.settings.get('reminder_minute'), isNull);
    expect(HiveBoxes.settings.get('reminder_enabled'), isNull);
    // 同备份中类型正确的通知 key 正常还原。
    expect(HiveBoxes.settings.get('weekly_report_enabled'), isTrue);
  });

  // ── 诊断缓冲排除（10-18-security-hardening 问题 5）──────────────
  //
  // 诊断缓冲是**纯内存**结构，根本不在 Hive 里，因此「不登记进
  // `_settingsValueType`」即自动排除于备份。本组测试锁定这一点，
  // 防止后人把缓冲改成落盘/落 settings 后随备份跨设备传播。
  group('诊断缓冲不随备份迁移', () {
    test('缓冲中的哨兵文本不出现在导出 JSON 中', () async {
      const sentinel = 'sentinel-诊断哨兵-9f3c1a';
      DiagnosticBuffer.instance = DiagnosticBuffer();
      DiagnosticBuffer.instance.record(
        level: 'E',
        tag: 'Unit',
        message: '$sentinel password=hunter2',
      );

      final json = await backupService.exportToJson();

      expect(json.contains(sentinel), isFalse);
      expect(json.contains('hunter2'), isFalse);
      // 缓冲确实有内容 —— 断言不是因为缓冲为空而「碰巧」不出现。
      expect(DiagnosticBuffer.instance.length, 1);
    });

    test('恶意备份注入诊断类 settings key 时被跳过', () async {
      await HiveBoxes.settings.put('local_setting', 'keep-me');

      await backupService.restoreFromJson(
        await backupWithSettings(<String, dynamic>{
          'theme_mode': 'dark',
          'diagnostic_buffer': 'injected-from-hostile-backup',
          'diagnostics': 'injected-from-hostile-backup',
        }),
      );

      // 未登记的 key 一律跳过，本机不被写入。
      expect(HiveBoxes.settings.get('diagnostic_buffer'), isNull);
      expect(HiveBoxes.settings.get('diagnostics'), isNull);
      // 同备份里合法的白名单 key 照常恢复，证明跳过是「逐 key」而非整体失败。
      expect(HiveBoxes.settings.get('theme_mode'), 'dark');
      expect(HiveBoxes.settings.get('local_setting'), 'keep-me');
    });
  });
}
