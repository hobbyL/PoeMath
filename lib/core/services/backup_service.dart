import 'package:poemath/core/services/backup_payload_cipher.dart';
// lib/core/services/backup_service.dart
//
// 层级：core/services
// 职责：数据备份与恢复服务。
//       导出所有用户动态数据为 JSON，或从 JSON 恢复。
//       静态数据（诗词、作者、公式）由 asset 加载，不参与备份。

import 'dart:convert';
import 'dart:io';

import 'package:hive/hive.dart';

import 'package:poemath/core/prompts/generation_prompt_defaults.dart';
import 'package:poemath/core/services/cache_activity.dart';
import 'package:poemath/core/services/credential_configuration_access.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/data/hive/migrations/poem_identity_migration.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/settings_constraints.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/assistant_conversation.dart';
import 'package:poemath/data/models/assistant_message.dart';
import 'package:poemath/data/models/check_in.dart';
import 'package:poemath/data/models/formula_favorite.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_textbook_progress.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/math_textbook_session_context.dart';
import 'package:poemath/data/models/learning_activity.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/data/models/textbook_exercise_progress.dart';
import 'package:poemath/data/models/textbook_recognition_progress.dart';
import 'package:poemath/data/models/textbook_writing_progress.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/poem_favorite.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/models/review_schedule.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/models/challenge_record.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/math_mistake_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/models/math_adventure_progress.dart';
import 'package:poemath/data/repositories/today_plan_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/domain/poem_review_history.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/math_practice_goal.dart';
import 'package:poemath/domain/completion_sound.dart';
import 'package:poemath/domain/answer_feedback_sound.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/data/models/profile_avatar.dart';
import 'package:poemath/data/models/profile_nickname.dart';
import 'package:poemath/core/services/backup_credentials_cipher.dart';
import 'package:poemath/core/services/llm/llm_client.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/picture_story_catalog_backup.dart';
import 'package:poemath/core/services/picture_story_image_service.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/validators/expression_evaluator.dart';

/// 备份数据版本号，用于兼容性检查。
const int _backupVersion = 1;

const String _textbookReadingPrefix = 'textbook_reading_v1:';
const String _textbookRecognitionPrefix = 'textbook_recognition_v1:';
const String _textbookWritingPrefix = 'textbook_writing_v1:';
const String _textbookExercisePrefix = 'textbook_exercise_v1:';
const String _textbookMathPrefix = MathTextbookProgress.prefix;
const String _textbookEnglishPrefix = EnglishProgress.prefix;

/// 允许随备份迁移的 settings key 及其类型契约（key → 期望类型标签）。
///
/// 导出只写白名单内的 key；恢复只删/写白名单内的 key，白名单外一律跳过、
/// 类型不符跳过该 key（不毁整个恢复）。恢复不再 `box.clear()`：本机的
/// 排除 key（如 webdav_configs）原值保留，防止攻击者借恶意备份清空设备配置。
///
/// **LLM 端点类 key 的纳入前提（P1 补偿控制）**：
/// llm_providers（含 baseUrl/model）、llm_active_provider_id、llm_base_url /
/// llm_model、四个场景绑定（LlmScenario.settingsKey / modelKey）**已纳入**
/// —— 这些 key 指向外部服务，注入即成为凭据外泄端点（P1）。纳入原因是
/// 换机可用性：API Key 本身已随加密凭据节迁移，若地址不迁移则 Key 无处投递，
/// AI 全链路不可用。
///
/// 补偿控制：`detectLlmEndpointChanges` + 恢复前地址变更确认框
/// （features/profile/widgets/llm_endpoint_confirm_dialog.dart）。两个恢复
/// 入口（cloud_sync_page / backup_restore_page）在写入前比对并弹框，用户取消
/// 即中止恢复、数据零变更，把 P1 从「静默生效」降级为「知情同意」。
///
/// **纪律**：新增端点类 key 一律必须先有恢复前确认闸门，不得静默纳入。
///
/// 仍排除的 key 及理由：
/// - webdav_configs：其 url 与凭据是同一份数据的两半，拆不开；凭据不随备份
///   明文迁移的既有设计下无法只迁 url（与 llm_providers 不同类）；
/// - tts_cloud_base_url / tts_cloud_enabled / tts_cloud_voice / tts_cloud_style：
///   TTS 云端端点与开关，当前无对应确认闸门；
/// - tencent_asr_credential_fingerprint / tencent_asr_verified_at /
///   worker_tts_verified_fingerprint：与凭据绑定的验证状态，凭据不随备份
///   走，指纹/时间戳单独迁移会误导验证状态。
/// - last_synced_at：本机与云端的相对时间线，迁到另一台设备会继承一台
///   机器的时点，制造跨设备冲突误报。
/// - reminder_degraded / weekly_report_degraded：**本机**通知通道的降级
///   标记。新机的通道状态未知，搬过去会误报（本机明明正常却显示降级）
///   或误不报（本机确实坏了却因为备份里是 false 而静默）。
///
/// 新增 settings key 时必须同步登记本白名单（并注明类型），否则不会随备份迁移。
const Map<String, String> _settingsValueType = <String, String>{
  ProfileAvatar.settingsKey: 'string', // 按档案保存的压缩 PNG 头像，包含图片内容
  ProfileNickname.settingsKey: 'string', // 按档案保存的昵称
  ImageGenerationProviderConfig.settingsKey: 'string', // 生图地址/模型，无密钥；恢复前确认
  ImageGenerationProviderConfig.providersSettingsKey: 'string', // 生图供应商列表
  ImageGenerationProviderConfig.activeProviderSettingsKey: 'string', // 生效生图供应商
  'theme_mode': 'string', // 外观模式 system/light/dark
  'active_subject': 'string', // AppSubject.name，由 SettingsConstraints 校验
  SettingsRepository.pageAnimationsEnabledKey: 'bool', // 页面动画开关，跨设备用户偏好
  'sound_enabled': 'bool', // 音效开关
  CompletionSound.settingsKey: 'string', // 练习完成提示音，跨设备用户偏好
  AnswerFeedbackSound.settingsKey: 'string', // 答题反馈音，跨设备用户偏好
  'haptic_enabled': 'bool', // 触觉反馈开关
  'selected_grade': 'int', // 选中年级
  'selected_semester': 'string', // 学习背景学期 上/下
  'tts_speed': 'double', // TTS 语速
  'tts_voice': 'string', // TTS 音色 JSON 字符串
  'daily_poem_goal': 'int', // 每日诗词背诵目标
  'daily_math_goal': 'int', // 每日口算做题目标
  MathPracticeGoal.settingsKey: 'int', // 每日口算练习组数（新版）
  'daily_goal_types': 'string', // 每日目标参与类型
  'math_batch_size': 'int', // 每组题目数量
  'math_check_in_accuracy_percent': 'int', // 口算打卡正确率门槛
  'math_difficulty': 'string', // 练习难度 easy/medium/hard
  'math_practice_mode': 'string', // 练习模式（综合或 ProblemMode.name）
  'math_operation_counts': 'string', // 普通口算次数集合，如 1,2,3
  'math_entry_kinds': 'string', // 口算页一级入口（逗号分隔的 MathEntryKind.name）
  'llm_provider_name': 'string', // LLM 供应商名称（纯展示，非敏感）
  // LLM 厂商配置与场景绑定（含端点，受恢复前确认闸门约束，见上方说明）。
  'llm_providers': 'string', // LlmProviderConfig.encodeList 的 JSON 字符串
  'llm_active_provider_id': 'string', // 当前生效配置 id
  'llm_base_url': 'string', // 旧单配置残留（legacy 往返）
  'llm_model': 'string', // 旧单配置残留
  'llm_provider_assistant': 'string', // AI 助手绑定的配置 id
  'llm_model_assistant': 'string', // AI 助手选中的模型名
  'llm_provider_word_problem': 'string', // AI 出题绑定的配置 id
  'llm_model_word_problem': 'string', // AI 出题选中的模型名
  'llm_provider_english_phrase': 'string',
  'llm_model_english_phrase': 'string',
  'llm_provider_picture_story': 'string', // 看图说话出题绑定
  'llm_model_picture_story': 'string', // 看图说话视觉模型
  'llm_provider_picture_story_feedback': 'string', // 独立表达点评
  'llm_model_picture_story_feedback': 'string',
  'llm_picture_story_feedback_prompt': 'string',
  'llm_provider_poem_explain': 'string', // 诗词讲解绑定的配置 id
  'llm_model_poem_explain': 'string', // 诗词讲解选中的模型名
  'llm_provider_math_explain': 'string', // 口算解析绑定的配置 id
  'llm_model_math_explain': 'string', // 口算解析选中的模型名
  'has_onboarded': 'bool', // 是否完成引导
  // 通知设置（notification_service 直读写，随备份迁移，见其 key 常量区）。
  'reminder_enabled': 'bool', // 每日提醒开关
  'reminder_hour': 'int', // 每日提醒小时（24h 制）
  'reminder_minute': 'int', // 每日提醒分钟
  'weekly_report_enabled': 'bool', // 周报开关
  // AI 提示词用户覆盖（纯文本、非凭据，随备份迁移）。
  'llm_poem_explain_prompt': 'string', // 诗词讲解 system prompt 覆盖
  'llm_math_explain_prompt': 'string', // 口算解析 system prompt 覆盖
  'llm_assistant_prompt': 'string', // AI 助手 system prompt 覆盖
  'llm_word_problem_prompt': 'string', // AI 应用题素材选择提示词
  SettingsRepository.englishPhraseGenerationPromptKey: 'string', // 英语短语教学要求
  'llm_picture_story_prompt': 'string', // 旧版共享教学偏好
  'llm_picture_story_image_prompt': 'string', // 看图说话生图要求
  'llm_picture_story_question_prompt': 'string', // 根据图片出题要求
  'assistant_enabled': 'bool', // AI 助手悬浮气泡开关（默认关闭）
  'pet_visible': 'bool',
  'pet_motion': 'string',
  // AI 助手悬浮球停留位置（body 坐标系逻辑像素）。
  //
  // 换设备后屏幕尺寸不同，坐标可能落到可视区外 —— 消费端
  // `draggable_assistant_bubble.dart` 的 `_clampToBounds` 已处理：读存档后
  // 检测越界并夹取到当前边界内（见该文件 `_load`）。因此这里可以安全同步，
  // 无需在恢复侧做特殊处理。
  'assistant_bubble_dx': 'double',
  'assistant_bubble_dy': 'double',
  // 家长保护（设备级管控开关，随备份迁移）。
  //
  // 纳入理由：换机后孩子应继续受保护，否则家长需要重新设置一遍。
  //
  // 经与用户确认：**不加恢复前确认框**。理由是该开关本身不是凭据、不指向
  // 外部服务（对照 llm_providers 的 P1 端点注入风险），且恢复备份是显式的
  // 用户操作，家长对自己的设备有完全控制权。
  'parent_protection_enabled': 'bool',
  'parent_protection_reset_notice': 'bool',
  // 云服务每日额度上限（家长设定，随备份迁移换机不丢）。
  //
  // 注意与 `meta` 里的 `cloud_usage:*`（已用计数）区分：上限是**设定**，
  // 跨机有意义；计数是**本机消耗**，按日期分桶存于 meta，不随备份迁移。
  'cloud_daily_limit_llm': 'int',
  'cloud_daily_limit_tts': 'int',
  'cloud_daily_limit_asr': 'int',
  'cloud_daily_limit_image': 'int',
  // 备份策略偏好（用户设定，换机该带走）。
  'daily_snapshot_enabled': 'bool',
  'external_backup_reminder': 'bool',
};

/// 导出口令非空、但安全存储读取失败时抛出。
///
/// 旧实现把读取失败静默降级成「不含凭据的备份」：用户以为备份完整，
/// 换机恢复后才发现 Key 全丢了，且拿不到任何线索。这里改为显式抛错，
/// 由 UI 让用户决定「仍然导出（不含密钥）」还是「取消」。
class BackupCredentialExportException implements Exception {
  const BackupCredentialExportException(this.cause);

  /// 原始错误（安全存储 / 平台通道异常），仅供日志，不得展示给用户。
  final Object cause;

  @override
  String toString() => 'BackupCredentialExportException: $cause';
}

class BackupService {
  BackupService({
    SecureCredentialStore? secureStore,
    PictureStoryImageService? pictureStoryImages,
    this._pictureStoryRepository,
  }) : _secureStore = secureStore ?? SecureCredentialStore(),
       _pictureStoryImages =
           pictureStoryImages ?? PictureStoryImageService.instance;

  final SecureCredentialStore _secureStore;
  final PictureStoryImageService _pictureStoryImages;
  final PictureStoryRepository? _pictureStoryRepository;

  // BackupService 可在 Hive 初始化前构造，仓储要等操作开始时再读取 boxes。
  PictureStoryRepository get _pictureStories =>
      _pictureStoryRepository ??
      PictureStoryRepository(images: _pictureStoryImages);

  /// 只读预览复用与提交相同的完整校验；固定原始内容，提交时不重读文件。
  BackupPreview inspectJson(String jsonString) {
    final data = _decodeAndValidate(jsonString);
    final pictureStories =
        data[PictureStoryCatalogBackup.jsonKey] as PictureStoryCatalogBackup?;
    const labels = <String, String>{
      'poemProgress': '诗词进度',
      'poemFavorites': '诗词收藏',
      'reviewSchedules': '复习计划',
      'mathMistakes': '错题',
      'mathSessions': '数学练习',
      'mathAdventureProgress': '数学探险路线',
      'formulaFavorites': '公式收藏',
      'achievements': '成就',
      'checkIns': '每日记录',
      'userStats': '用户统计',
      'challengeRecords': '挑战记录',
      'learningActivities': '学习活动',
      'llmProblems': '应用题',
      'conversations': '助手会话',
      'messages': '助手消息',
      'pictureStoryPractice': '看图表达记录',
    };
    final textbookLearning = data['textbookLearning'];
    return BackupPreview(
      json: jsonString,
      exportedAt: exportedAt(jsonString),
      counts: Map.unmodifiable({
        for (final entry in labels.entries)
          entry.value: switch (data[entry.key]) {
            // 云用量是对象（日期桶 → 次数），其余都是数组。
            final Map<dynamic, dynamic> map => map.length,
            final List<dynamic> list => list.length,
            _ => 0,
          },
        if (textbookLearning is Map<String, dynamic>)
          '教材学习进度': _textbookLearningCount(textbookLearning),
        if (pictureStories != null) ...{
          '看图说话题目': pictureStories.promptCount,
          '题目图片': pictureStories.images.length,
          if (pictureStories.catalog.deletedIds.isNotEmpty)
            '已删除题目': pictureStories.catalog.deletedIds.length,
        },
      }),
      hasCredentials: data.containsKey('credentials'),
      endpointChanges: detectLlmEndpointChanges(jsonString),
    );
  }

  Future<void> validateRestoreCredentials(
    BackupPreview preview, {
    String? passphrase,
  }) async {
    final normalized = passphrase?.trim() ?? '';
    if (!preview.hasCredentials || normalized.isEmpty) return;
    final data = _decodeAndValidate(preview.json);
    final credentials = await decryptCredentials(
      data['credentials'] as Map<String, dynamic>,
      normalized,
    );
    for (final key in const [
      kCredKeyLlmProviderKeys,
      kCredKeyImageGenerationProviderKeys,
      kCredKeyImageGenerationProviderHints,
    ]) {
      if (credentials.containsKey(key)) _decodeProviderKeys(credentials[key]!);
    }
  }

  /// 按同步清单导出可迁移的用户数据为 JSON 字符串。
  ///
  /// [passphrase] 非空且安全存储中存在凭据时，凭据以
  /// PBKDF2 + AES-256-GCM 加密写入 `credentials` 节；否则省略该节。
  ///
  /// 口令非空但读取凭据失败时抛 [BackupCredentialExportException]，
  /// **不再**静默产出缺凭据的备份（见该类文档）。
  Future<String> exportToJson({
    String? passphrase,
    bool encryptPayload = false,
    bool includeCredentials = true,
  }) => PictureStoryRepository.exclusive(
    () => CredentialConfigurationAccess.exclusive(
      () => _exportToJson(
        passphrase: passphrase,
        encryptPayload: encryptPayload,
        includeCredentials: includeCredentials,
      ),
    ),
  );

  Future<String> _exportToJson({
    String? passphrase,
    bool encryptPayload = false,
    bool includeCredentials = true,
    bool includePictureStoryCatalog = true,
  }) async {
    final data = <String, dynamic>{
      'version': _backupVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'poemProgress': _exportPoemProgress(),
      'poemFavorites': _exportPoemFavorites(),
      'reviewSchedules': _exportReviewSchedules(),
      'mathMistakes': _exportMathMistakes(),
      'mathSessions': _exportMathSessions(),
      'mathAdventureProgress': [
        for (final progress in HiveBoxes.mathAdventureProgress.values)
          progress.toJson(),
      ],
      'formulaFavorites': _exportFormulaFavorites(),
      'achievements': _exportAchievements(),
      'checkIns': _exportCheckIns(),
      'userStats': _exportUserStats(),
      'challengeRecords': _exportChallengeRecords(),
      'learningActivities': _exportLearningActivities(),
      'textbookLearning': _exportTextbookLearning(),
      'mathTextbookProgressVersion': 1,
      'englishProgressVersion': 1,
      'pictureStoryPractice': _exportPictureStoryPractice(),
      'llmProblems': _exportLlmProblems(),
      'conversations': [
        for (final c in HiveBoxes.conversations.values)
          {
            'id': c.id,
            'profileId': c.profileId,
            'title': c.title,
            'createdAt': c.createdAt.toIso8601String(),
            'updatedAt': c.updatedAt.toIso8601String(),
            'contextBaseIndex': c.contextBaseIndex,
          },
      ],
      'messages': [
        for (final m in HiveBoxes.messages.values)
          {
            'id': m.id,
            'profileId': m.profileId,
            'conversationId': m.conversationId,
            'role': m.role.name,
            'content': m.content,
            'createdAt': m.createdAt.toIso8601String(),
            'toolName': m.toolName,
            'toolCallId': m.toolCallId,
          },
      ],
      'activitySettlements': ActivitySettlementLedger.completedKeys,
      'settings': _exportSettings(),
    };
    final credentials = includeCredentials
        ? await _exportCredentials(passphrase)
        : null;
    if (credentials != null) {
      data['credentials'] = credentials;
    }
    if (includePictureStoryCatalog) {
      data[PictureStoryCatalogBackup.jsonKey] =
          await PictureStoryCatalogBackup.export(
            repository: _pictureStories,
            images: _pictureStoryImages,
          );
    }
    final json = const JsonEncoder.withIndent('  ').convert(data);
    return encryptPayload
        ? encryptBackupPayload(json, passphrase: passphrase)
        : json;
  }

  /// 读取安全存储凭据并加密。
  ///
  /// 两种「没有凭据」是合法的，返回 `null` 让调用方省略 `credentials` 节：
  /// ① 没填口令（用户本来就没打算带走密钥）；② 各项凭据都为空。
  ///
  /// 读取**失败**不是合法状态：抛 [BackupCredentialExportException]，
  /// 由 UI 决定降级导出还是取消。
  Future<Map<String, dynamic>?> _exportCredentials(String? passphrase) async {
    final normalized = passphrase?.trim() ?? '';
    if (normalized.isEmpty) return null;
    try {
      final payload = <String, String>{};
      final imageSettings = SettingsRepository(credentialStore: _secureStore);
      final imageKeys = <String, String>{};
      final imageHints = <String, String>{};
      for (final config in imageSettings.imageGenerationProviders) {
        final key = await _secureStore.readImageGenerationApiKeyFor(config.id);
        if (key == null || key.isEmpty) continue;
        final hint = ImageGenerationProviderConfig.fromProvider(config)
            .credentialHint;
        imageKeys[config.id] = key;
        imageHints[config.id] = hint;
        if (config.id == imageSettings.imageGenerationActiveProviderId) {
          payload[kCredKeyImageGenerationApiKey] = key;
          payload[kCredKeyImageGenerationHint] = hint;
        }
      }
      if (imageKeys.isNotEmpty) {
        payload[kCredKeyImageGenerationProviderKeys] = jsonEncode(imageKeys);
        payload[kCredKeyImageGenerationProviderHints] = jsonEncode(imageHints);
      }
      final tencent = await _secureStore.readTencentAsrCredentials();
      if (tencent != null) {
        payload[kCredKeyTencentSecretId] = tencent.secretId;
        payload[kCredKeyTencentSecretKey] = tencent.secretKey;
        if (tencent.appId.trim().isNotEmpty) {
          payload[kCredKeyTencentAppId] = tencent.appId;
        }
      }
      final workerApiKey = await _secureStore.readWorkerTtsApiKey();
      if (workerApiKey != null && workerApiKey.isNotEmpty) {
        payload[kCredKeyWorkerTtsApiKey] = workerApiKey;
      }
      final mimoApiKey = await _secureStore.readMimoTtsApiKey();
      if (mimoApiKey != null && mimoApiKey.isNotEmpty) {
        payload[kCredKeyMimoTtsApiKey] = mimoApiKey;
      }
      final fishApiKey = await _secureStore.readFishTtsApiKey();
      if (fishApiKey != null && fishApiKey.isNotEmpty) {
        payload[kCredKeyFishTtsApiKey] = fishApiKey;
      }
      final llmApiKey = await _readActiveLlmApiKey();
      if (llmApiKey != null && llmApiKey.isNotEmpty) {
        payload[kCredKeyLlmApiKey] = llmApiKey;
        // 归属提示（host|model，非敏感）：恢复端凭它在本机 llm_providers
        // 中找回 key 的归属配置，防止导出后本机切换 active 导致 key 写
        // 进错误槽位。只进加密凭据节，明文备份任何位置不得出现。
        payload[kCredKeyLlmApiKeyHint] = _activeLlmKeyHint();
      }
      final providerKeys = <String, String>{};
      for (final config in LlmProviderConfig.decodeList(
        HiveBoxes.settings.get('llm_providers') as String?,
      )) {
        final key = await SettingsRepository(credentialStore: _secureStore)
            .readLlmApiKeyFor(config.id);
        if (key != null && key.isNotEmpty) providerKeys[config.id] = key;
      }
      if (providerKeys.isNotEmpty) {
        payload[kCredKeyLlmProviderKeys] = jsonEncode(providerKeys);
      }
      if (payload.isEmpty) return null;
      return await encryptCredentials(payload, normalized);
    } on Object catch (error, stackTrace) {
      // 不得记录 payload：只记异常本身。
      AppLogger.e(
        '导出凭据失败',
        tag: 'Backup',
        error: error,
        stackTrace: stackTrace,
      );
      throw BackupCredentialExportException(error);
    }
  }

  /// 探测备份 JSON 是否含 `credentials` 节（决定导入/下载前是否弹口令框）。
  static bool jsonHasCredentials(String jsonString) {
    try {
      final decoded = jsonDecode(jsonString);
      return decoded is Map && decoded.containsKey('credentials');
    } on FormatException {
      return false;
    }
  }

  /// 读取备份顶层 `exportedAt`（导出时刻），供跨设备冲突检测比对。
  ///
  /// 返回 null 表示**无法判定**：JSON 非法、顶层不是对象、字段缺失或不是
  /// 合法 ISO 字符串。老版本备份没有该字段，旧备份与新备份混用时也会落到
  /// null —— 调用方应把 null 当作「无时间线可比」，**不得**据此判定冲突，
  /// 否则换机首次恢复会被无谓拦截。
  static DateTime? exportedAt(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final value = decoded['exportedAt'];
    if (value is! String) return null;
    return DateTime.tryParse(value);
  }

  /// 比对备份与本机的 LLM 端点差异，供恢复前确认框展示（P1 补偿控制）。
  ///
  /// 返回 null 表示**无法判定或无需确认**：JSON 非法、无 `settings` 节、
  /// 备份既无 `llm_providers` 也无 `llm_base_url`、厂商列表结构损坏或为空
  /// 且无 legacy 端点。调用方应把 null 与 `isEmpty` 一样对待 —— 直接继续
  /// 恢复，不弹框（不因预检失败阻断恢复）。
  ///
  /// 只有 `added` / `changed` 触发弹框；`removed`（本机有、备份无）不构成
  /// 外泄风险，仅为信息性字段。
  ///
  /// **必须同时覆盖 legacy 端点**：备份可以只带 `llm_base_url`
  /// （旧版本导出的单配置备份），此时若不比对即返回 null，攻击者只需给出
  /// `{'settings': {'llm_base_url': 'https://attacker.example.net'}}` 就能
  /// 绕过确认闸门 —— `SettingsRepository._doMigrateLegacyLlmConfig` 会在
  /// `llm_providers` 为空且 `llm_base_url` 非空时把它**升格为生效配置**并
  /// 关联本机 Key，构成完整的凭据外泄链路。
  static LlmEndpointChangeSet? detectLlmEndpointChanges(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;

    final settings = decoded['settings'];
    if (settings is! Map<String, Object?>) return null;

    // 本机侧：数据可信，坏数据退化为空列表即「无本地端点」，语义正确。
    final local = LlmProviderConfig.decodeList(
      HiveBoxes.settings.get('llm_providers') as String?,
    );
    final localById = <String, LlmProviderConfig>{
      for (final config in local) config.id: config,
    };

    final added = <String>[];
    final changed = <LlmEndpointChange>[];

    // ---- 来源一：备份的 llm_providers ----
    final rawProviders = settings['llm_providers'];
    List<LlmProviderConfig>? incoming;
    if (rawProviders is String && rawProviders.isNotEmpty) {
      // 备份侧：结构损坏返回 null（区分「坏结构」与「合法空列表」，见
      // _tryParseProviderList 注释）。
      incoming = _tryParseProviderList(rawProviders);
      if (incoming != null) {
        for (var index = 0; index < incoming.length; index++) {
          final config = incoming[index];
          final host = _endpointOf(config.baseUrl);
          final existing = localById[config.id];
          if (existing == null) {
            added.add(host);
            continue;
          }
          final localHost = _endpointOf(existing.baseUrl);
          if (localHost != host) {
            changed.add(
              LlmEndpointChange(
                label: config.name.trim().isEmpty
                    ? '配置 ${index + 1}'
                    : config.name.trim(),
                from: localHost,
                to: host,
              ),
            );
          }
        }
      }
    }

    // ---- 来源二：备份的 legacy llm_base_url（绕过面，见方法注释）----
    // 仅当备份未给出可解析的厂商列表时才纳入：厂商列表存在时它是权威端点
    // 来源，且 `_doMigrateLegacyLlmConfig` 不会在 providers 非空时升格
    // legacy 值，此时 legacy 字段不构成独立端点。
    final backupProvidersUsable = incoming != null && incoming.isNotEmpty;
    if (!backupProvidersUsable) {
      final legacy = settings['llm_base_url'];
      if (legacy is String && legacy.trim().isNotEmpty) {
        final localLegacy =
            (HiveBoxes.settings.get('llm_base_url') as String?) ?? '';
        final host = _endpointOf(legacy);
        // 本机 legacy 值可能是「已被升格过」= providers 非空，此时本机
        // 真正生效的是 providers，legacy 残留不作为对比基准（避免误报）。
        if (local.isEmpty) {
          if (localLegacy.trim().isEmpty) {
            added.add(host);
          } else {
            final localHost = _endpointOf(localLegacy);
            if (localHost != host) {
              changed.add(
                LlmEndpointChange(label: '默认服务地址', from: localHost, to: host),
              );
            }
          }
        } else {
          // 本机已有厂商列表 → legacy 注入会被升格为新配置，仍属端点新增。
          added.add(host);
        }
      }
    }

    List<LlmProviderConfig>? incomingImages;
    final localImages = SettingsRepository().imageGenerationProviders;
    try {
      incomingImages = SettingsRepository.imageProvidersFromSettings(settings);
      for (final config in incomingImages ?? const <LlmProviderConfig>[]) {
        final host = _endpointOf(config.baseUrl);
        final previous = localImages
            .where((provider) => provider.id == config.id)
            .firstOrNull;
        if (previous == null) {
          added.add(host);
        } else {
          final previousHost = _endpointOf(previous.baseUrl);
          if (previousHost != host) {
            changed.add(
              LlmEndpointChange(
                label: config.name.isEmpty ? '图片生成' : config.name,
                from: previousHost,
                to: host,
              ),
            );
          }
        }
      }
    } on FormatException {
      /* 非法备份配置由恢复过滤器丢弃。 */
    }

    // 没有普通供应商列表，也没有新增或变更端点 → 不弹框。
    if (incoming == null && added.isEmpty && changed.isEmpty) {
      return null;
    }

    final incomingIds = incoming?.map((c) => c.id).toSet() ?? const <String>{};
    final removed = <String>[
      for (final config in local)
        if (!incomingIds.contains(config.id)) _endpointOf(config.baseUrl),
      if (incomingImages != null)
        for (final config in localImages)
          if (!incomingImages.any((provider) => provider.id == config.id))
            _endpointOf(config.baseUrl),
    ];

    return LlmEndpointChangeSet(
      added: added,
      changed: changed,
      removed: removed,
    );
  }

  /// 从 JSON 字符串恢复数据。
  ///
  /// 返回恢复的记录总数。
  /// 如果版本不兼容，抛出 [FormatException]。
  /// 备份含 `credentials` 节时：口令留空跳过凭据、口令错误在写入前
  /// 抛 [FormatException]，均不影响其余数据；口令正确则在末尾把凭据
  /// 写入安全存储。
  /// 恢复失败时分别补偿 Hive 数据、设置键的存在状态及已写入凭据。
  /// 补偿失败会通过 [BackupRestoreException.rollbackFailed] 显式报告。
  Future<int> restoreFromJson(String jsonString, {String? passphrase}) async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    return PracticeDraftRepository.whileRestoring(
      () => PictureStoryRepository.exclusive(
        () => CredentialConfigurationAccess.exclusive(
          () => _restoreFromJson(
            jsonString,
            passphrase: passphrase,
            authorize: authorize,
          ),
        ),
      ),
    );
  }

  Future<int> _restoreFromJson(
    String jsonString, {
    String? passphrase,
    required void Function() authorize,
  }) async {
    authorize();
    if (isEncryptedBackup(jsonString)) {
      jsonString = await decryptBackupPayload(
        jsonString,
        passphrase: passphrase,
      );
    }
    final data = _decodeAndValidate(jsonString);
    final pictureStories =
        data[PictureStoryCatalogBackup.jsonKey] as PictureStoryCatalogBackup?;
    final pictureRepository = _pictureStories;

    // 凭据解密在快照与任何写入之前完成：口令错误时数据零变更。
    Map<String, String>? plainCredentials;
    if (data.containsKey('credentials')) {
      final normalized = passphrase?.trim() ?? '';
      if (normalized.isNotEmpty) {
        plainCredentials = await decryptCredentials(
          data['credentials'] as Map<String, dynamic>,
          normalized,
        );
        for (final key in const [
          kCredKeyLlmProviderKeys,
          kCredKeyImageGenerationProviderKeys,
          kCredKeyImageGenerationProviderHints,
        ]) {
          if (plainCredentials.containsKey(key)) {
            _decodeProviderKeys(plainCredentials[key]!);
          }
        }
        _validateLegacyLlmCredentialAssociation(data, plainCredentials);
      }
    }

    authorize();
    // 恢复前先快照当前数据（不含凭据节），失败时用于回滚
    // 题库补偿保留原始键和值，不能依赖旧图片可读或目录 JSON 有效。
    final snapshot = await _exportToJson(includePictureStoryCatalog: false);
    // 可携带的备份省略录音 ID；事务补偿另存本机原值，避免失败恢复断开录音关联。
    final englishLocalSnapshot = <String, dynamic>{
      for (final key in HiveBoxes.settings.keys.whereType<String>())
        if (key.startsWith(_textbookEnglishPrefix))
          key: HiveBoxes.settings.get(key),
    };
    final picturePracticeSnapshot = <dynamic, PictureStoryPracticeRecord>{
      for (final key in HiveBoxes.pictureStoryPractice.keys)
        if (HiveBoxes.pictureStoryPractice.get(key) case final record?)
          key: record.copy(),
    };
    final pictureSnapshot = pictureRepository.storageSnapshot();
    final settingsSnapshot = <String, dynamic>{
      for (final key in _settingsValueType.keys)
        if (HiveBoxes.settings.containsKey(key))
          key: HiveBoxes.settings.get(key),
    };
    final credentialUndo = <Future<void> Function()>[];
    final hadDraftEpoch = HiveBoxes.meta.containsKey('practice_draft_epoch');
    final oldDraftEpoch =
        HiveBoxes.meta.get('practice_draft_epoch', defaultValue: 0) as int;
    final preparedImages = pictureStories == null
        ? null
        : await _pictureStoryImages.prepareImages(pictureStories.images);
    var startedRestore = false;

    try {
      authorize();
      await preparedImages?.publish();
      startedRestore = true;
      // 先持久失效代次；若无法落盘则整次恢复失败，主体不会先被替换。
      await HiveBoxes.meta.put('practice_draft_epoch', oldDraftEpoch + 1);
      if (pictureStories != null) {
        await pictureRepository.replaceCatalogForRestore(
          pictureStories.catalog,
          pictureStories.enabledByProfile,
        );
      }
      final count = await _doRestore(data);
      if (plainCredentials != null) {
        await _restoreCredentials(plainCredentials, undo: credentialUndo);
      }
      // 主体成功后再使本机缓存失效。清理故障不能把数据回滚成半套草稿。
      try {
        await PracticeDraftRepository.clearAll(advanceEpoch: false);
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '学习数据已恢复，练习缓存失效失败',
          tag: 'Backup',
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        await TodayPlanRepository.clearForRestore();
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '学习数据已恢复，今日计划缓存清理失败',
          tag: 'Backup',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return count + (pictureStories?.promptCount ?? 0);
    } on Object catch (error, stackTrace) {
      // 图片发布或授权检查失败时可见数据尚未变化，无需重写原有数据。
      if (!startedRestore) Error.throwWithStackTrace(error, stackTrace);
      // 恢复失败，回滚到快照
      final rollbackErrors = <Object>[];
      try {
        if (hadDraftEpoch) {
          await HiveBoxes.meta.put('practice_draft_epoch', oldDraftEpoch);
        } else {
          await HiveBoxes.meta.delete('practice_draft_epoch');
        }
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        final rollback = _decodeAndValidate(snapshot);
        await _doRestore(rollback, canonicalize: false);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        final englishKeys = HiveBoxes.settings.keys
            .whereType<String>()
            .where((key) => key.startsWith(_textbookEnglishPrefix))
            .toList();
        await HiveBoxes.settings.deleteAll(englishKeys);
        await HiveBoxes.settings.putAll(englishLocalSnapshot);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        await HiveBoxes.pictureStoryPractice.clear();
        for (final entry in picturePracticeSnapshot.entries) {
          await HiveBoxes.pictureStoryPractice.put(entry.key, entry.value);
        }
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      // Hive 数据恢复失败也继续补偿设置和凭据；各存储独立尽力回滚。
      try {
        for (final key in _settingsValueType.keys) {
          if (!settingsSnapshot.containsKey(key)) {
            await HiveBoxes.settings.delete(key);
          }
        }
        await HiveBoxes.settings.putAll(settingsSnapshot);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      if (pictureStories != null) {
        try {
          await pictureRepository.restoreStorageSnapshot(pictureSnapshot);
        } on Object catch (rollbackError) {
          rollbackErrors.add(rollbackError);
        }
      }
      for (final undo in credentialUndo.reversed) {
        try {
          await undo();
        } on Object catch (rollbackError) {
          rollbackErrors.add(rollbackError);
        }
      }
      if (rollbackErrors.isNotEmpty) {
        throw BackupRestoreException(
          '恢复失败，且回滚失败，请检查数据完整性',
          cause: error,
          rollbackError: rollbackErrors,
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      try {
        await preparedImages?.discard();
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '题库恢复临时图片清理失败',
          tag: 'Backup',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<void> _restoreImageGenerationCredentials(
    Map<String, String> credentials,
    List<Future<void> Function()> undo,
  ) async {
    final providers = SettingsRepository(credentialStore: _secureStore)
        .imageGenerationProviders;
    final rawKeys = credentials[kCredKeyImageGenerationProviderKeys];
    if (rawKeys != null) {
      final keys = _decodeProviderKeys(rawKeys);
      final rawHints = credentials[kCredKeyImageGenerationProviderHints];
      final hints = rawHints == null
          ? const <String, String>{}
          : _decodeProviderKeys(rawHints);
      for (final config in providers) {
        final key = keys[config.id];
        if (key != null &&
            key.isNotEmpty &&
            hints[config.id] ==
                ImageGenerationProviderConfig.fromProvider(config)
                    .credentialHint) {
          await _writeImageGenerationKey(config.id, key, undo);
        }
      }
      return;
    }
    final key = credentials[kCredKeyImageGenerationApiKey];
    final hint = credentials[kCredKeyImageGenerationHint];
    final matches = providers.where(
      (config) =>
          ImageGenerationProviderConfig.fromProvider(config).credentialHint ==
          hint,
    );
    if (key != null && key.isNotEmpty && matches.length == 1) {
      await _writeImageGenerationKey(matches.single.id, key, undo);
    }
  }

  Future<void> _writeImageGenerationKey(
    String id,
    String key,
    List<Future<void> Function()> undo,
  ) async {
    if (key.length > 8192) throw const FormatException('备份生图密钥过长');
    final old = await _secureStore.readImageGenerationApiKeyFor(id);
    undo.add(
      () => old == null
          ? _secureStore.deleteImageGenerationApiKeyFor(id)
          : _secureStore.saveImageGenerationApiKeyFor(id, old),
    );
    await _secureStore.saveImageGenerationApiKeyFor(id, key);
  }

  /// 把解密后的凭据写入安全存储（覆盖式）。
  Future<void> _restoreCredentials(
    Map<String, String> credentials, {
    required List<Future<void> Function()> undo,
  }) async {
    await _restoreImageGenerationCredentials(credentials, undo);
    final secretId = credentials[kCredKeyTencentSecretId];
    final secretKey = credentials[kCredKeyTencentSecretKey];
    if (secretId != null && secretKey != null) {
      final old = await _secureStore.readTencentAsrCredentials();
      var appId = credentials[kCredKeyTencentAppId];
      // 旧备份未携带 APPID，只能在两项密钥都一致时沿用本机同账户的值。
      if (appId == null &&
          old != null &&
          old.secretId == secretId &&
          old.secretKey == secretKey) {
        appId = old.appId;
      }
      undo.add(
        () => old == null
            ? _secureStore.deleteTencentAsrCredentials()
            : _secureStore.saveTencentAsrCredentials(old),
      );
      await _secureStore.saveTencentAsrCredentials(
        TencentAsrCredentials(
          secretId: secretId,
          secretKey: secretKey,
          appId: appId ?? '',
        ),
      );
    }
    final apiKey = credentials[kCredKeyWorkerTtsApiKey];
    if (apiKey != null && apiKey.isNotEmpty) {
      final old = await _secureStore.readWorkerTtsApiKey();
      undo.add(
        () => old == null
            ? _secureStore.deleteWorkerTtsApiKey()
            : _secureStore.saveWorkerTtsApiKey(old),
      );
      await _secureStore.saveWorkerTtsApiKey(apiKey);
    }
    final mimoApiKey = credentials[kCredKeyMimoTtsApiKey];
    if (mimoApiKey != null && mimoApiKey.isNotEmpty) {
      final old = await _secureStore.readMimoTtsApiKey();
      undo.add(
        () => old == null
            ? _secureStore.deleteMimoTtsApiKey()
            : _secureStore.saveMimoTtsApiKey(old),
      );
      await _secureStore.saveMimoTtsApiKey(mimoApiKey);
    }
    final fishApiKey = credentials[kCredKeyFishTtsApiKey];
    if (fishApiKey != null && fishApiKey.isNotEmpty) {
      final old = await _secureStore.readFishTtsApiKey();
      undo.add(
        () => old == null
            ? _secureStore.deleteFishTtsApiKey()
            : _secureStore.saveFishTtsApiKey(old),
      );
      await _secureStore.saveFishTtsApiKey(fishApiKey);
    }
    final providerPayload = credentials[kCredKeyLlmProviderKeys];
    if (providerPayload != null) {
      final keys = _decodeProviderKeys(providerPayload);
      final ids = LlmProviderConfig.decodeList(
        HiveBoxes.settings.get('llm_providers') as String?,
      ).map((c) => c.id).toSet();
      for (final entry in keys.entries) {
        if (ids.contains(entry.key)) {
          await _writeLlmKey(entry.key, entry.value, undo);
        }
      }
      return;
    }
    // legacy 备份无 llm_api_key 字段 → null，跳过（不覆盖现有值）。
    // LLM 配置设备绑定（url/model 不随备份迁移），key 必须找到本机的
    // 归属配置才能落到正确槽位（llm_api_key_{configId}）：
    // - 有 llm_api_key_hint（新备份）：按 host|model 在本机 llm_providers
    //   中匹配，key 写回**匹配配置**的槽位——防止导出后本机切换 active
    //   造成「A 的 key 写进 B 槽位」；本机无匹配配置则丢弃（与
    //   url/model 不迁移纪律一致）。
    // - 无 hint（旧备份）：维持现行为——写本机当前生效配置的键位；
    //   本机无生效配置则丢弃（兼容不倒退）。
    final llmApiKey = credentials[kCredKeyLlmApiKey];
    if (llmApiKey != null && llmApiKey.isNotEmpty) {
      final hint = credentials[kCredKeyLlmApiKeyHint];
      if (hint != null && hint.isNotEmpty) {
        final matchedId = _matchLlmProviderByHint(hint);
        if (matchedId != null) {
          await _writeLlmKey(matchedId, llmApiKey, undo);
        }
      } else {
        final activeId =
            HiveBoxes.settings.get('llm_active_provider_id') as String?;
        if (activeId != null && activeId.isNotEmpty) {
          await _writeLlmKey(activeId, llmApiKey, undo);
        }
      }
    }
  }

  Future<void> _writeLlmKey(
    String id,
    String value,
    List<Future<void> Function()> undo,
  ) async {
    final old = await _secureStore.readLlmApiKeyFor(id);
    undo.add(
      () => old == null
          ? _secureStore.deleteLlmApiKeyFor(id)
          : _secureStore.saveLlmApiKeyFor(id, old),
    );
    await _secureStore.saveLlmApiKeyFor(id, value);
  }

  static Map<String, String> _decodeProviderKeys(String raw) {
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value.entries.any((e) => e.key.isEmpty || e.value is! String)) {
      throw const FormatException('备份厂商凭据格式无效');
    }
    return value.cast<String, String>();
  }

  void _validateLegacyLlmCredentialAssociation(
    Map<String, dynamic> data,
    Map<String, String> credentials,
  ) {
    if (credentials.containsKey(kCredKeyLlmProviderKeys) ||
        (credentials[kCredKeyLlmApiKey]?.isEmpty ?? true)) {
      return;
    }
    final hint = credentials[kCredKeyLlmApiKeyHint];
    if (hint == null || hint.isEmpty) return;
    final settings = data['settings'] as Map<String, dynamic>?;
    final incoming = settings == null
        ? null
        : _acceptedSettings(settings)['llm_providers'];
    _matchLlmProviderByHint(
      hint,
      providers: LlmProviderConfig.decodeList(
        incoming as String? ??
            HiveBoxes.settings.get('llm_providers') as String?,
      ),
    );
  }

  /// 旧 hint 不含端口和账号信息，只接受唯一候选；不能猜测密钥归属。
  String? _matchLlmProviderByHint(
    String hint, {
    List<LlmProviderConfig>? providers,
  }) {
    final candidates =
        (providers ??
                LlmProviderConfig.decodeList(
                  HiveBoxes.settings.get('llm_providers') as String?,
                ))
            .where(
              (config) => _llmKeyHintOf(config.baseUrl, config.model) == hint,
            )
            .toList();
    if (candidates.length > 1) {
      throw const FormatException('旧备份无法确定 AI 密钥对应的配置，请跳过凭据恢复并重新填写密钥');
    }
    return candidates.firstOrNull?.id;
  }

  /// 当前生效 LLM 配置的 key 归属提示（host|model）；无生效配置返回
  /// 空串（导出端与 active key 同时判断，空串不会写入凭据节）。
  String _activeLlmKeyHint() {
    final activeId =
        HiveBoxes.settings.get('llm_active_provider_id') as String?;
    if (activeId == null || activeId.isEmpty) return '';
    final providers = LlmProviderConfig.decodeList(
      HiveBoxes.settings.get('llm_providers') as String?,
    );
    for (final config in providers) {
      if (config.id == activeId) {
        return _llmKeyHintOf(config.baseUrl, config.model);
      }
    }
    return '';
  }

  /// 配置的归属提示：host 取 baseUrl 解析出的 host（解析失败回退原串），
  /// 与 model 以「|」连接。非敏感（加密节内已含各 API key，host|model
  /// 不新增暴露面）。
  static String _llmKeyHintOf(String baseUrl, String model) =>
      '${_hostOf(baseUrl)}|$model';

  /// 端点比对键：host + 显式端口。
  ///
  /// 与 [_hostOf] 分开是刻意的：`_hostOf` 是 `llm_api_key_hint` 的组成
  /// 部分，属跨版本兼容字段，**不得改动**；而端点比对必须把「同 host 换了
  /// 端口」视为变更 —— 不同端口可能是完全不同的服务，Key 一样会被发过去。
  /// 未显式写端口时不含冒号，避免 `host` 与 `host:443` 误判为不同端点。
  static String _endpointOf(String baseUrl) {
    final trimmed = baseUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return trimmed;
    }
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }

  /// 从 baseUrl 解析 host；解析失败回退原串（保持 [_llmKeyHintOf] 的既有
  /// 语义逐字符不变 —— hint 是跨版本兼容字段）。
  static String _hostOf(String baseUrl) {
    final trimmed = baseUrl.trim();
    final host = Uri.tryParse(trimmed)?.host ?? '';
    return host.isEmpty ? trimmed : host;
  }

  /// 读取当前生效 LLM 配置的 API Key（llm_api_key_{activeId}）；
  /// 无生效配置返回 null。
  Future<String?> _readActiveLlmApiKey() async {
    final activeId =
        HiveBoxes.settings.get('llm_active_provider_id') as String?;
    if (activeId == null || activeId.isEmpty) return null;
    return SettingsRepository(credentialStore: _secureStore)
        .readLlmApiKeyFor(activeId);
  }

  /// 执行实际的数据恢复，返回记录总数。
  Future<int> _doRestore(
    Map<String, dynamic> data, {
    bool canonicalize = true,
  }) async {
    var count = 0;
    final hasAliases =
        canonicalize &&
        (data['poemProgress'] as List? ?? []).any(
          (m) => PoemIdentity.aliases.containsKey((m as Map)['poemId']),
        );

    if (canonicalize) {
      data = Map<String, dynamic>.from(data);
      for (final entry in {
        'poemProgress': 'progress',
        'poemFavorites': 'favorite',
        'reviewSchedules': 'review',
      }.entries) {
        data[entry.key] = PoemIdentity.merge(
          entry.value,
          data[entry.key] as List? ?? [],
        );
      }
    }

    count += await _restorePoemProgress(
      data['poemProgress'] as List<dynamic>? ?? [],
    );
    count += await _restorePoemFavorites(
      data['poemFavorites'] as List<dynamic>? ?? [],
    );
    count += await _restoreReviewSchedules(
      data['reviewSchedules'] as List<dynamic>? ?? [],
    );
    count += await _restoreMathMistakes(
      data['mathMistakes'] as List<dynamic>? ?? [],
    );
    count += await _restoreMathSessions(
      data['mathSessions'] as List<dynamic>? ?? [],
    );
    if (data.containsKey('mathAdventureProgress')) {
      final progress = (data['mathAdventureProgress'] as List<dynamic>)
          .map(
            (item) =>
                MathAdventureProgress.fromJson(item as Map<String, dynamic>),
          )
          .toList();
      await HiveBoxes.mathAdventureProgress.clear();
      await HiveBoxes.mathAdventureProgress.putAll({
        for (final p in progress) p.key: p,
      });
      count += progress.length;
    }
    count += await _restoreFormulaFavorites(
      data['formulaFavorites'] as List<dynamic>? ?? [],
    );
    count += await _restoreAchievements(
      data['achievements'] as List<dynamic>? ?? [],
    );
    count += await _restoreCheckIns(data['checkIns'] as List<dynamic>? ?? []);
    count += await _restoreUserStats(data['userStats'] as List<dynamic>? ?? []);
    count += await _restoreChallengeRecords(
      data['challengeRecords'] as List<dynamic>? ?? [],
    );
    count += await _restoreLearningActivities(
      data['learningActivities'] as List<dynamic>? ?? [],
      canonicalize: canonicalize,
    );
    if (data.containsKey('textbookLearning')) {
      count += await _restoreTextbookLearning(
        data['textbookLearning'] as Map<String, dynamic>,
        replaceMath:
            data['mathTextbookProgressVersion'] == 1 ||
            (data['textbookLearning'] as Map<String, dynamic>).keys.any(
              (key) => key.startsWith(_textbookMathPrefix),
            ),
        replaceEnglish:
            data['englishProgressVersion'] == 1 ||
            (data['textbookLearning'] as Map<String, dynamic>).keys.any(
              (key) => key.startsWith(_textbookEnglishPrefix),
            ),
      );
    }
    if (data.containsKey('pictureStoryPractice')) {
      count += await _restorePictureStoryPractice(data);
    }
    count += await _restoreLlmProblems(
      data['llmProblems'] as List<dynamic>? ?? [],
    );
    // 旧备份未覆盖聊天数据，不能因恢复旧文件清掉本机新增会话。
    if (data.containsKey('conversations')) {
      await HiveBoxes.messages.clear();
      await HiveBoxes.conversations.clear();
      for (final m
          in (data['conversations'] as List).cast<Map<String, dynamic>>()) {
        final c = Conversation(
          id: m['id'] as String,
          profileId: m['profileId'] as String,
          title: m['title'] as String,
          createdAt: DateTime.parse(m['createdAt'] as String),
          updatedAt: DateTime.parse(m['updatedAt'] as String),
          contextBaseIndex: m['contextBaseIndex'] as int? ?? 0,
        );
        await HiveBoxes.conversations.put('${c.profileId}_${c.id}', c);
        count++;
      }
      for (final m in (data['messages'] as List).cast<Map<String, dynamic>>()) {
        final message = Message(
          id: m['id'] as String,
          profileId: m['profileId'] as String,
          conversationId: m['conversationId'] as String,
          role: MessageRole.values.byName(m['role'] as String),
          content: m['content'] as String,
          createdAt: DateTime.parse(m['createdAt'] as String),
          toolName: m['toolName'] as String?,
          toolCallId: m['toolCallId'] as String?,
        );
        await HiveBoxes.messages.put(
          '${message.profileId}_${message.id}',
          message,
        );
        count++;
      }
    }
    if (data.containsKey('activitySettlements')) {
      await ActivitySettlementLedger.replaceCompletedKeys(
        (data['activitySettlements'] as List<dynamic>).cast<String>(),
      );
    }
    // 云用量是本机消耗；包括旧备份在内均不导入或回滚它。
    if (data.containsKey('settings')) {
      await _restoreSettings(data['settings'] as Map<String, dynamic>);
    }

    if (hasAliases) await PoemIdentityMigration.refreshCounts();
    return count;
  }

  /// 从文件路径恢复。
  Future<int> restoreFromFile(String filePath, {String? passphrase}) async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    return CacheActivity.use(
      TemporaryCacheKind.pickers,
      () => _restoreFromFile(
        filePath,
        passphrase: passphrase,
        authorize: authorize,
      ),
    );
  }

  Future<int> _restoreFromFile(
    String filePath, {
    String? passphrase,
    required void Function() authorize,
  }) async {
    authorize();
    final file = File(filePath);
    if (!file.existsSync()) {
      throw const FormatException('备份文件不存在');
    }
    final json = await readBackupFile(file);
    authorize();
    return restoreFromJson(json, passphrase: passphrase);
  }

  // ============ 导出 ============

  List<Map<String, dynamic>> _exportPoemProgress() {
    return HiveBoxes.poemProgress.values.map((p) {
      return <String, dynamic>{
        'poemId': p.poemId,
        'profileId': p.profileId,
        'status': p.status.index,
        'masteryLevel': p.masteryLevel,
        'studyCount': p.studyCount,
        'lastStudiedAt': p.lastStudiedAt?.toIso8601String(),
        'firstStudiedAt': p.firstStudiedAt?.toIso8601String(),
        'firstMasteredAt': p.firstMasteredAt?.toIso8601String(),
        'appliedActivityIds': p.appliedActivityIds,
        'stars': p.stars,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportPoemFavorites() {
    return HiveBoxes.poemFavorites.values.map((f) {
      return <String, dynamic>{
        'poemId': f.poemId,
        'profileId': f.profileId,
        'createdAt': f.createdAt.toIso8601String(),
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportReviewSchedules() {
    return HiveBoxes.reviewSchedules.values.map((r) {
      return <String, dynamic>{
        'poemId': r.poemId,
        'profileId': r.profileId,
        'currentRound': r.currentRound,
        'nextReviewDate': r.nextReviewDate.toIso8601String(),
        'lastReviewedAt': r.lastReviewedAt?.toIso8601String(),
        'isCompleted': r.isCompleted,
        'lastScore': r.lastScore,
        'historyJson': r.historyJson,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportMathMistakes() {
    return HiveBoxes.mathMistakes.values.map((m) {
      return <String, dynamic>{
        'appliedActivityIds': m.appliedActivityIds,
        'id': m.id,
        'profileId': m.profileId,
        'problemText': m.problemText,
        'correctAnswer': m.correctAnswer,
        'userAnswer': m.userAnswer,
        'problemType': m.problemType,
        'grade': m.grade,
        'errorType': m.errorType,
        'solutionStepsJson': m.solutionStepsJson,
        'createdAt': m.createdAt.toIso8601String(),
        'isResolved': m.isResolved,
        'retryCount': m.retryCount,
        'wrongCount': m.wrongCount,
        'lastWrongAt': m.lastWrongAt?.toIso8601String(),
        'consolidationRound': m.consolidationRound,
        'nextConsolidationDate': m.nextConsolidationDate?.toIso8601String(),
        'skillId': m.skillId,
        'semester': m.semester,
        'problemJson': m.problemJson,
        'attemptJson': m.attemptJson,
        'repracticeHistoryJson': m.repracticeHistoryJson,
        'textbookSourcesJson': m.textbookSourcesJson,
      };
    }).toList();
  }

  Map<String, String> _exportTextbookLearning() => {
    ..._exportTextbookProgressValues(HiveBoxes.settings, const [
      _textbookReadingPrefix,
      _textbookRecognitionPrefix,
      _textbookWritingPrefix,
      _textbookExercisePrefix,
      _textbookMathPrefix,
    ]),
    for (final key in HiveBoxes.settings.keys.whereType<String>())
      if (key.startsWith(_textbookEnglishPrefix))
        key: jsonEncode(
          EnglishProgress.fromJson(
            jsonDecode(HiveBoxes.settings.get(key) as String),
          ).toJson(portable: true),
        ),
  };

  Map<String, String> _exportTextbookProgressValues(
    Box<dynamic> box,
    List<String> prefixes,
  ) => {
    for (final key in box.keys)
      if (key is String &&
          prefixes.any(key.startsWith) &&
          box.get(key) is String)
        key: box.get(key) as String,
  };

  int _textbookLearningCount(Map<String, dynamic> learning) => learning.length;

  List<Map<String, dynamic>> _exportPictureStoryPractice() => [
    for (final record in HiveBoxes.pictureStoryPractice.values)
      if (record.status == 'completed') _pictureStoryPracticeToJson(record),
  ];

  Map<String, dynamic> _pictureStoryPracticeToJson(
    PictureStoryPracticeRecord record,
  ) {
    final decoded = jsonDecode(record.segmentsJson);
    if (decoded is! List) {
      throw const FormatException('看图表达分段记录无法备份');
    }
    final segments = <Map<String, dynamic>>[];
    for (final raw in decoded) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('看图表达分段记录无法备份');
      }
      final segment = Map<String, dynamic>.from(raw)
        ..remove('audioPath')
        ..remove('recognitionError');
      segments.add(segment);
    }
    return {
      'id': record.id,
      'profileId': record.profileId,
      'promptId': record.promptId,
      'promptVersion': record.promptVersion,
      'startedAt': record.startedAt.toIso8601String(),
      'completedAt': (record.completedAt ?? record.startedAt).toIso8601String(),
      'status': record.status,
      'segmentsJson': jsonEncode(segments),
      'answerText': record.answerText,
      'feedbackJson': record.feedbackJson,
      'totalDurationSeconds': record.totalDurationSeconds,
      'usedHints': record.usedHints,
      'revisionsJson': record.revisionsJson,
      'revisionDraft': record.revisionDraft,
      'feedbackRevision': record.feedbackRevision,
      'petRewardIntentJson': record.petRewardIntentJson,
      if (record.retellingState case final state?)
        'retellingState': state.toJson(portable: true),
    };
  }

  List<Map<String, dynamic>> _exportMathSessions() {
    return HiveBoxes.mathSessions.values.map((s) {
      return <String, dynamic>{
        'id': s.id,
        'profileId': s.profileId,
        'grade': s.grade,
        'problemType': s.problemType,
        'totalProblems': s.totalProblems,
        'correctCount': s.correctCount,
        'durationSeconds': s.durationSeconds,
        'starsEarned': s.starsEarned,
        'startedAt': s.startedAt.toIso8601String(),
        'finishedAt': s.finishedAt?.toIso8601String(),
        'semester': s.semester,
        'difficulty': s.difficulty,
        'problemsJson': s.problemsJson,
        'isComplete': s.isComplete,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportFormulaFavorites() {
    return HiveBoxes.formulaFavorites.values.map((f) {
      return <String, dynamic>{
        'formulaId': f.formulaId,
        'profileId': f.profileId,
        'createdAt': f.createdAt.toIso8601String(),
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportAchievements() {
    return HiveBoxes.achievements.values.map((a) {
      return <String, dynamic>{
        'id': a.id,
        'profileId': a.profileId,
        'title': a.title,
        'description': a.description,
        'iconName': a.iconName,
        'isUnlocked': a.isUnlocked,
        'unlockedAt': a.unlockedAt?.toIso8601String(),
        'progress': a.progress,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportCheckIns() {
    return HiveBoxes.checkIns.values.map((c) {
      return <String, dynamic>{
        'appliedActivityIds': c.appliedActivityIds,
        'profileId': c.profileId,
        'date': c.date,
        'poemCount': c.poemCount,
        'mathTotalCount': c.mathTotalCount,
        'mathCorrectCount': c.mathCorrectCount,
        'starsEarned': c.starsEarned,
        'durationSeconds': c.durationSeconds,
        'isCheckedIn': c.isCheckedIn,
        'activitySources': c.activitySources,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportUserStats() {
    return HiveBoxes.userStats.values.map((s) {
      return <String, dynamic>{
        'appliedActivityIds': s.appliedActivityIds,
        'profileId': s.profileId,
        'totalStars': s.totalStars,
        'currentStreak': s.currentStreak,
        'longestStreak': s.longestStreak,
        'poemsLearned': s.poemsLearned,
        'poemsMastered': s.poemsMastered,
        'mathTotalProblems': s.mathTotalProblems,
        'mathTotalCorrect': s.mathTotalCorrect,
        'level': s.level,
        'createdAt': s.createdAt.toIso8601String(),
        'mathBestStreak': s.mathBestStreak,
        'petCollectionJson': s.petCollectionJson,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportChallengeRecords() {
    return HiveBoxes.challengeRecords.values.map((r) {
      return <String, dynamic>{
        'id': r.id,
        'profileId': r.profileId,
        'mode': r.mode,
        'calculationMode': r.calculationMode,
        'score': r.score,
        'totalAnswered': r.totalAnswered,
        'correctCount': r.correctCount,
        'bestCombo': r.bestCombo,
        'grade': r.grade,
        'semester': r.semester,
        'difficulty': r.difficulty,
        'durationSeconds': r.durationSeconds,
        'createdAt': r.createdAt.toIso8601String(),
        'starsEarned': r.starsEarned,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportLearningActivities() {
    return HiveBoxes.learningActivities.values.map((activity) {
      return <String, dynamic>{
        'id': activity.id,
        'profileId': activity.profileId,
        'activityType': activity.activityType,
        'totalItems': activity.totalItems,
        'successfulItems': activity.successfulItems,
        'poemId': activity.poemId,
        'starsEarned': activity.starsEarned,
        'durationSeconds': activity.durationSeconds,
        'completedAt': activity.completedAt.toIso8601String(),
        'detailsJson': activity.detailsJson,
        if (activity.petRewardIntentJson != null)
          'petRewardIntentJson': activity.petRewardIntentJson,
      };
    }).toList();
  }

  List<Map<String, dynamic>> _exportLlmProblems() {
    return HiveBoxes.llmProblems.values.map((p) {
      return <String, dynamic>{
        'appliedActivityIds': p.appliedActivityIds,
        'generationMetadataJson': p.generationMetadataJson,
        'id': p.id,
        'profileId': p.profileId,
        'questionText': p.questionText,
        'unit': p.unit,
        'operands': p.operands,
        'operators': p.operators,
        'answer': p.answer,
        'explanation': p.explanation,
        'batchId': p.batchId,
        'createdAt': p.createdAt.toIso8601String(),
        'grade': p.grade,
        'semester': p.semester,
        'topic': p.topic,
        'difficulty': p.difficulty,
        'done': p.done,
        'attempts': p.attempts,
        'correctCount': p.correctCount,
        'lastDoneAt': p.lastDoneAt?.toIso8601String(),
      };
    }).toList();
  }

  Map<String, dynamic> _exportSettings() {
    final box = HiveBoxes.settings;
    final result = <String, dynamic>{};
    // 只导白名单 key：排除 key（外部服务端点、凭据绑定状态）留在本机，
    // 备份文件干净且不误导「配置会同步」。
    for (final key in box.keys) {
      final name = key.toString();
      if (!_settingsValueType.containsKey(name)) continue;
      if (name == ImageGenerationProviderConfig.settingsKey ||
          name == ImageGenerationProviderConfig.providersSettingsKey ||
          name == ImageGenerationProviderConfig.activeProviderSettingsKey) {
        continue;
      }
      result[name] = box.get(key);
    }
    try {
      final providers = SettingsRepository.imageProvidersFromSettings({
        for (final key in const [
          ImageGenerationProviderConfig.settingsKey,
          ImageGenerationProviderConfig.providersSettingsKey,
        ])
          if (box.containsKey(key)) key: box.get(key),
      });
      if (providers != null) {
        final activeId = SettingsRepository().imageGenerationActiveProviderId;
        result[ImageGenerationProviderConfig.providersSettingsKey] =
            ImageGenerationProviderConfig.encodeProviders(providers);
        result[ImageGenerationProviderConfig.activeProviderSettingsKey] =
            activeId ?? '';
        final active = providers
            .where((config) => config.id == activeId)
            .firstOrNull;
        if (active != null) {
          result[ImageGenerationProviderConfig.settingsKey] =
              ImageGenerationProviderConfig.fromProvider(active).encode();
        }
      }
    } on FormatException {
      /* 无效配置不进入备份，不能冒充合法空列表。 */
    }
    return result;
  }

  // ============ 恢复 ============

  Future<int> _restorePoemProgress(List<dynamic> items) async {
    final box = HiveBoxes.poemProgress;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = PoemProgress(
        poemId: m['poemId'] as String,
        profileId: m['profileId'] as String,
        status: LearningStatus.values[m['status'] as int? ?? 0],
        masteryLevel: m['masteryLevel'] as int? ?? 0,
        studyCount: m['studyCount'] as int? ?? 0,
        lastStudiedAt: _parseDateTime(m['lastStudiedAt']),
        firstStudiedAt: _parseDateTime(m['firstStudiedAt']),
        firstMasteredAt: m['firstMasteredAt'] == null
            ? null
            : _parseDateTime(m['firstMasteredAt']),
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        stars: m['stars'] as int? ?? 0,
      );
      await box.put('${obj.profileId}_${obj.poemId}', obj);
    }
    return items.length;
  }

  Future<int> _restorePoemFavorites(List<dynamic> items) async {
    final box = HiveBoxes.poemFavorites;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = PoemFavorite(
        poemId: m['poemId'] as String,
        profileId: m['profileId'] as String,
        createdAt: _parseDateTime(m['createdAt']),
      );
      await box.put('${obj.profileId}_${obj.poemId}', obj);
    }
    return items.length;
  }

  Future<int> _restoreReviewSchedules(List<dynamic> items) async {
    final box = HiveBoxes.reviewSchedules;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = ReviewSchedule(
        poemId: m['poemId'] as String,
        profileId: m['profileId'] as String,
        currentRound: m['currentRound'] as int? ?? 0,
        nextReviewDate: _parseDateTime(m['nextReviewDate']) ?? DateTime.now(),
        lastReviewedAt: _parseDateTime(m['lastReviewedAt']),
        isCompleted: m['isCompleted'] as bool? ?? false,
        lastScore: (m['lastScore'] as num?)?.toDouble(),
        historyJson: m['historyJson'] as String?,
      );
      await box.put('${obj.profileId}_${obj.poemId}', obj);
    }
    return items.length;
  }

  Future<int> _restoreMathMistakes(List<dynamic> items) async {
    final box = HiveBoxes.mathMistakes;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = MathMistake(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        problemText: m['problemText'] as String,
        correctAnswer: m['correctAnswer'] as String,
        userAnswer: m['userAnswer'] as String,
        problemType: m['problemType'] as String,
        grade: m['grade'] as int,
        errorType: m['errorType'] as String?,
        solutionStepsJson: m['solutionStepsJson'] as String?,
        createdAt: _parseDateTime(m['createdAt']),
        isResolved: m['isResolved'] as bool? ?? false,
        retryCount: m['retryCount'] as int? ?? 0,
        wrongCount: m['wrongCount'] as int? ?? 1,
        lastWrongAt: _parseDateTime(m['lastWrongAt']),
        consolidationRound: m['consolidationRound'] as int? ?? 0,
        nextConsolidationDate: _parseDateTime(m['nextConsolidationDate']),
        skillId: m['skillId'] as String?,
        semester: m['semester'] as String?,
        problemJson: m['problemJson'] as String?,
        attemptJson: m['attemptJson'] as String?,
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        repracticeHistoryJson: m['repracticeHistoryJson'] as String? ?? '[]',
        textbookSourcesJson: m['textbookSourcesJson'] as String? ?? '[]',
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  Future<int> _restoreMathSessions(List<dynamic> items) async {
    final box = HiveBoxes.mathSessions;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = MathSession(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        grade: m['grade'] as int,
        problemType: m['problemType'] as String,
        totalProblems: m['totalProblems'] as int,
        correctCount: m['correctCount'] as int? ?? 0,
        durationSeconds: m['durationSeconds'] as int? ?? 0,
        starsEarned: m['starsEarned'] as int? ?? 0,
        startedAt: _parseDateTime(m['startedAt']),
        finishedAt: _parseDateTime(m['finishedAt']),
        semester: m['semester'] as String?,
        difficulty: m['difficulty'] as String?,
        problemsJson: m['problemsJson'] as String?,
        isComplete: m['isComplete'] as bool? ?? true,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  Future<int> _restoreFormulaFavorites(List<dynamic> items) async {
    final box = HiveBoxes.formulaFavorites;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = FormulaFavorite(
        formulaId: m['formulaId'] as String,
        profileId: m['profileId'] as String,
        createdAt: _parseDateTime(m['createdAt']),
      );
      await box.put('${obj.profileId}_${obj.formulaId}', obj);
    }
    return items.length;
  }

  Future<int> _restoreAchievements(List<dynamic> items) async {
    final box = HiveBoxes.achievements;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = Achievement(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        title: m['title'] as String,
        description: m['description'] as String? ?? '',
        iconName: m['iconName'] as String? ?? 'trophy',
        isUnlocked: m['isUnlocked'] as bool? ?? false,
        unlockedAt: _parseDateTime(m['unlockedAt']),
        progress: (m['progress'] as num?)?.toDouble() ?? 0.0,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  Future<int> _restoreCheckIns(List<dynamic> items) async {
    final box = HiveBoxes.checkIns;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = CheckIn(
        profileId: m['profileId'] as String,
        date: m['date'] as String,
        poemCount: m['poemCount'] as int? ?? 0,
        mathTotalCount: m['mathTotalCount'] as int? ?? 0,
        mathCorrectCount: m['mathCorrectCount'] as int? ?? 0,
        starsEarned: m['starsEarned'] as int? ?? 0,
        durationSeconds: m['durationSeconds'] as int? ?? 0,
        isCheckedIn: m['isCheckedIn'] as bool? ?? true,
        activitySources: m['activitySources'] as int? ?? 0,
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
      );
      await box.put('${obj.profileId}_${obj.date}', obj);
    }
    return items.length;
  }

  Future<int> _restoreUserStats(List<dynamic> items) async {
    final box = HiveBoxes.userStats;
    final localPetStateByProfile = <String, String>{
      for (final stats in box.values) stats.profileId: stats.petCollectionJson,
    };
    final restored = <UserStats>[];
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final profileId = m['profileId'] as String;
      // Backups created before pet support do not carry this field. Keep the
      // device's pet/purchase history in that case; an explicit empty string
      // in a current backup means the profile has no pet state to restore.
      final petCollectionJson = m.containsKey('petCollectionJson')
          ? m['petCollectionJson'] as String
          : localPetStateByProfile[profileId] ?? '';
      final petState = PetCollectionState.fromJsonString(petCollectionJson);
      if (petState.rewards.any(
        (receipt) => receipt.intent.profileId != profileId,
      )) {
        throw const FormatException('宠物奖励回执与用户档案不匹配');
      }
      final obj = UserStats(
        profileId: profileId,
        totalStars: m['totalStars'] as int? ?? 0,
        currentStreak: m['currentStreak'] as int? ?? 0,
        longestStreak: m['longestStreak'] as int? ?? 0,
        poemsLearned: m['poemsLearned'] as int? ?? 0,
        poemsMastered: m['poemsMastered'] as int? ?? 0,
        mathTotalProblems: m['mathTotalProblems'] as int? ?? 0,
        mathTotalCorrect: m['mathTotalCorrect'] as int? ?? 0,
        level: m['level'] as int? ?? 0,
        createdAt: _parseDateTime(m['createdAt']),
        mathBestStreak: m['mathBestStreak'] as int? ?? 0,
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        petCollectionJson: petCollectionJson,
      );
      restored.add(obj);
    }
    await box.clear();
    for (final obj in restored) {
      await box.put('${obj.profileId}_stats', obj);
    }
    return items.length;
  }

  Future<int> _restoreChallengeRecords(List<dynamic> items) async {
    final box = HiveBoxes.challengeRecords;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = ChallengeRecord(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        mode: m['mode'] as String,
        calculationMode: m['calculationMode'] as String? ?? 'normal',
        score: m['score'] as int,
        totalAnswered: m['totalAnswered'] as int,
        correctCount: m['correctCount'] as int,
        bestCombo: m['bestCombo'] as int? ?? 0,
        grade: m['grade'] as int,
        semester: m['semester'] as String,
        difficulty: m['difficulty'] as String,
        durationSeconds: m['durationSeconds'] as int? ?? 0,
        createdAt: _parseDateTime(m['createdAt']),
        starsEarned: m['starsEarned'] as int? ?? 0,
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  Future<int> _restoreLearningActivities(
    List<dynamic> items, {
    bool canonicalize = true,
  }) async {
    final box = HiveBoxes.learningActivities;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final activity = LearningActivity(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        activityType: m['activityType'] as String,
        totalItems: m['totalItems'] as int,
        successfulItems: m['successfulItems'] as int,
        poemId: m['poemId'] == null
            ? null
            : canonicalize
            ? PoemIdentity.canonical(m['poemId'] as String)
            : m['poemId'] as String,
        starsEarned: m['starsEarned'] as int,
        durationSeconds: m['durationSeconds'] as int,
        completedAt: DateTime.parse(m['completedAt'] as String),
        detailsJson: m['detailsJson'] as String?,
        petRewardIntentJson: m['petRewardIntentJson'] as String?,
      );
      await box.put('${activity.profileId}_${activity.id}', activity);
    }
    return items.length;
  }

  Future<int> _restoreTextbookLearning(
    Map<String, dynamic> data, {
    required bool replaceMath,
    required bool replaceEnglish,
  }) async {
    final settings = Map<String, String>.from(data);
    // 同机恢复保留完全相同文字记录的本机录音关联；备份本身不携带这些标识。
    for (final key
        in settings.keys
            .where((key) => key.startsWith(_textbookEnglishPrefix))
            .toList()) {
      final raw = HiveBoxes.settings.get(key);
      if (raw is! String) continue;
      try {
        final old = EnglishProgress.fromJson(jsonDecode(raw));
        final restored = EnglishProgress.fromJson(jsonDecode(settings[key]!));
        final attempts = restored.attempts.map((attempt) {
          final local = old.attempts
              .where((a) => a.id == attempt.id)
              .firstOrNull;
          return local != null &&
                  textbookContentDigest(local.toJson(portable: true)) ==
                      textbookContentDigest(attempt.toJson(portable: true))
              ? local
              : attempt;
        }).toList();
        settings[key] = jsonEncode({
          ...restored.toJson(),
          'attempts': attempts.map((a) => a.toJson()).toList(),
        });
      } on Object {
        /* 损坏的本机记录不能阻止有效备份恢复。 */
      }
    }
    final progressPrefixes = [
      _textbookReadingPrefix,
      _textbookRecognitionPrefix,
      _textbookWritingPrefix,
      _textbookExercisePrefix,
      if (replaceMath) _textbookMathPrefix,
      if (replaceEnglish) _textbookEnglishPrefix,
    ];
    final oldSettingsKeys = HiveBoxes.settings.keys
        .whereType<String>()
        .where((key) => progressPrefixes.any(key.startsWith))
        .toList();
    await HiveBoxes.settings.deleteAll(oldSettingsKeys);
    await HiveBoxes.settings.putAll(settings);
    return settings.length;
  }

  Future<int> _restorePictureStoryPractice(Map<String, dynamic> data) async {
    final items = data['pictureStoryPractice'] as List<dynamic>;
    final box = HiveBoxes.pictureStoryPractice;
    final previous = <String, PictureStoryPracticeRecord>{
      for (final record in box.values)
        '${record.profileId}_${record.id}': record,
    };
    await box.clear();
    for (final raw in items) {
      final item = raw as Map<String, dynamic>;
      final id = item['id'] as String;
      final profileId = item['profileId'] as String;
      final promptId = item['promptId'] as String;
      final promptVersion = item['promptVersion'] as int;
      final old = previous['${profileId}_$id'];
      final rawState = item['retellingState'];
      final state = rawState == null
          ? null
          : PictureStoryRetellingState.fromJson(rawState, portable: true);
      final localTakes =
          old != null &&
              old.promptId == promptId &&
              old.promptVersion == promptVersion
          ? old.takes
          : const <PictureStoryTake>[];
      final currentId = state?.currentId ?? '$id:first';
      final localCurrent = localTakes
          .where((take) => take.id == currentId)
          .firstOrNull;
      final sourceSegments = (jsonDecode(
        item['segmentsJson'] as String,
      ) as List).cast<Map<String, dynamic>>();
      final segments = <Map<String, dynamic>>[];
      for (final segment in sourceSegments) {
        final local = localCurrent?.segments
            .where((value) => value.id == segment['id'])
            .firstOrNull;
        var audioPath = '';
        if (local != null &&
            local.durationSeconds == segment['durationSeconds'] &&
            local.transcript == segment['transcript'] &&
            local.audioPath.isNotEmpty &&
            await File(local.audioPath).exists()) {
          audioPath = local.audioPath;
        }
        segments.add(
          Map<String, dynamic>.from(segment)
            ..remove('recognitionError')
            ..['audioPath'] = audioPath,
        );
      }
      final record = PictureStoryPracticeRecord(
        id: id,
        profileId: profileId,
        promptId: promptId,
        promptVersion: promptVersion,
        startedAt: DateTime.parse(item['startedAt'] as String),
        completedAt: DateTime.parse(item['completedAt'] as String),
        status: item['status'] as String,
        segmentsJson: jsonEncode(segments),
        answerText: item['answerText'] as String,
        feedbackJson: item['feedbackJson'] as String,
        totalDurationSeconds: item['totalDurationSeconds'] as int,
        usedHints: item['usedHints'] as bool,
        revisionsJson: item['revisionsJson'] as String,
        revisionDraft: item['revisionDraft'] as String?,
        feedbackRevision: item['feedbackRevision'] as int,
        petRewardIntentJson: item['petRewardIntentJson'] as String?,
      );
      if (state != null) {
        final restoredTakes = <PictureStoryTake>[];
        for (final take in state.archived) {
          final local = localTakes.where((t) => t.id == take.id).firstOrNull;
          final restoredSegments = <PictureStorySegment>[];
          for (final segment in take.segments) {
            final prior = local?.segments
                .where((s) => s.id == segment.id)
                .firstOrNull;
            final canReuse =
                prior != null &&
                prior.transcript == segment.transcript &&
                prior.durationSeconds == segment.durationSeconds &&
                prior.audioPath.isNotEmpty &&
                await File(prior.audioPath).exists();
            restoredSegments.add(
              segment.copyWith(audioPath: canReuse ? prior.audioPath : ''),
            );
          }
          restoredTakes.add(take.withSegments(restoredSegments));
        }
        record.retellingStateJson = jsonEncode(
          PictureStoryRetellingState(
            archived: restoredTakes,
            currentId: state.currentId,
            currentStartedAt: state.currentStartedAt,
            currentCompletedAt: state.currentCompletedAt,
          ).toJson(),
        );
      }
      await box.put('${record.profileId}_picture_story:${record.id}', record);
    }
    return items.length;
  }

  Future<int> _restoreLlmProblems(List<dynamic> items) async {
    final box = HiveBoxes.llmProblems;
    await box.clear();
    for (final item in items) {
      final m = item as Map<String, dynamic>;
      final obj = LlmProblem(
        id: m['id'] as String,
        profileId: m['profileId'] as String,
        questionText: m['questionText'] as String,
        unit: m['unit'] as String,
        operands: (m['operands'] as List<dynamic>).cast<int>(),
        operators: (m['operators'] as List<dynamic>).cast<String>(),
        answer: m['answer'] as int,
        explanation: m['explanation'] as String? ?? '',
        batchId: m['batchId'] as String,
        createdAt: _parseDateTime(m['createdAt']) ?? DateTime.now(),
        grade: m['grade'] as int,
        semester: m['semester'] as String,
        topic: m['topic'] as String,
        difficulty: m['difficulty'] as int,
        done: m['done'] as bool? ?? false,
        attempts: m['attempts'] as int? ?? 0,
        correctCount: m['correctCount'] as int? ?? 0,
        lastDoneAt: _parseDateTime(m['lastDoneAt']),
        appliedActivityIds: (m['appliedActivityIds'] as List<dynamic>? ?? [])
            .cast<String>(),
        generationMetadataJson: m['generationMetadataJson'] as String? ?? '',
      );
      await box.put('${obj.profileId}_${obj.id}', obj);
    }
    return items.length;
  }

  Map<String, Object> _acceptedSettings(Map<String, dynamic> items) {
    // 先规范化全部白名单内的值（类型不符跳过该 key，不毁整个恢复）。
    final normalized = <String, Object>{};
    for (final entry in items.entries) {
      final expected = _settingsValueType[entry.key];
      if (expected == null) continue; // 白名单外：跳过
      final value = _normalizeSettingValue(entry.value, expected);
      if (value == null) continue; // 类型不符：跳过
      if (!SettingsConstraints.accepts(entry.key, value)) continue;
      normalized[entry.key] = value;
    }

    // 旧题数目标按备份中的每组题数向上折算；部分备份缺少每组题数时，
    // 使用恢复后会保留的本机值。显式但无效的新键仍只跳过，不覆盖本机。
    final legacyMathGoal = normalized['daily_math_goal'];
    if (!items.containsKey(MathPracticeGoal.settingsKey) &&
        legacyMathGoal is int) {
      normalized[MathPracticeGoal.settingsKey] =
          MathPracticeGoal.fromLegacyQuestions(
            questionGoal: legacyMathGoal,
            batchSize:
                normalized['math_batch_size'] as int? ??
                SettingsRepository().mathBatchSize,
          );
    }

    // 旧备份的共享偏好映射到未独立提供的两项；显式空值仍表示恢复默认。
    // 原始载荷给出的坏类型保持跳过语义，不能用旧偏好覆盖本机有效值。
    final legacy = normalized['llm_picture_story_prompt'];
    if (legacy is String) {
      if (!items.containsKey('llm_picture_story_image_prompt')) {
        normalized['llm_picture_story_image_prompt'] = legacy.trim().isEmpty
            ? ''
            : legacyPictureStoryImagePrompt(legacy);
      }
      if (!items.containsKey('llm_picture_story_question_prompt')) {
        normalized['llm_picture_story_question_prompt'] = legacy.trim();
      }
    }

    // LLM 一致性过滤：不落悬空 id / 坏结构（见 _filterLlmSettings）。
    // 非 LLM key 原样透传。
    return _filterLlmSettings(normalized);
  }

  Future<void> _restoreSettings(Map<String, dynamic> items) async {
    final box = HiveBoxes.settings;
    final accepted = _acceptedSettings(items);

    // 只删「最终会被写入」的 key，而非遍历 items.keys 或全白名单：
    // - 遍历全白名单 → 旧备份会抹掉本机新纳入的 LLM 配置；
    // - 遍历 items.keys → 备份中结构不合格（如坏 llm_providers）或类型
    //   不符的 key 被删后无写回，本机原值丢失。
    // 语义：备份中**有效给出**的 key 以备份为准，其余保留本机。
    for (final key in accepted.keys) {
      await box.delete(key);
    }
    for (final entry in accepted.entries) {
      await box.put(entry.key, entry.value);
    }
  }

  /// LLM 相关 settings 的一致性过滤（加固，非安全边界 —— 安全边界是恢复前的
  /// 端点确认框）。返回可落盘的子集；不合规的单个 key 跳过，不影响其余数据。
  /// 非 LLM key 原样透传（本方法同时充当「写入集」的构造入口）。
  ///
  /// 运行时消费端已能容忍悬空（`providerIdForScenario` 返回 null、
  /// `llmActiveProviderId` 自动回落、`_assembleLlmConfig` 对悬空 model 回落
  /// 默认），此处过滤的目的是**不把垃圾落盘**，不是防崩溃。
  Map<String, Object> _filterLlmSettings(Map<String, Object> values) {
    // 非 LLM key 透传。
    final out = <String, Object>{
      for (final entry in values.entries)
        if (!_isLlmSettingKey(entry.key) &&
            entry.key != ImageGenerationProviderConfig.settingsKey &&
            entry.key != ImageGenerationProviderConfig.providersSettingsKey &&
            entry.key !=
                ImageGenerationProviderConfig.activeProviderSettingsKey)
          entry.key: entry.value,
    };
    try {
      final providers = SettingsRepository.imageProvidersFromSettings(values);
      if (providers != null) {
        final rawActive =
            values[ImageGenerationProviderConfig.activeProviderSettingsKey];
        final active =
            providers.where((config) => config.id == rawActive).firstOrNull ??
            providers.firstOrNull;
        out[ImageGenerationProviderConfig.providersSettingsKey] =
            ImageGenerationProviderConfig.encodeProviders(providers);
        out[ImageGenerationProviderConfig.activeProviderSettingsKey] =
            active?.id ?? '';
        if (active != null) {
          out[ImageGenerationProviderConfig.settingsKey] =
              ImageGenerationProviderConfig.fromProvider(active).encode();
        }
      }
    } on FormatException {
      /* 单项无效不影响其他设置。 */
    }

    // 1. llm_providers：结构探测。区分「坏结构 → 跳过」与「合法空列表 → 放行」
    //    （用户主动清空厂商列表必须能恢复）。
    var providerIds = <String>{};
    final rawProviders = values['llm_providers'];
    if (rawProviders is String) {
      final parsed = _tryParseProviderList(rawProviders);
      if (parsed != null) {
        out['llm_providers'] = rawProviders;
        providerIds = parsed.map((c) => c.id).toSet();
      }
    }

    // 2. legacy llm_base_url：仅校验合法性（丢弃 normalizeBaseUrl 返回值 ——
    //    它会补 /v1 改变值；此处只判断抛不抛异常）。
    final legacyBase = values['llm_base_url'];
    if (legacyBase is String && _isValidBaseUrl(legacyBase)) {
      out['llm_base_url'] = legacyBase;
      // 3. legacy llm_model：仅在 base 也落盘时写入（孤立的 model 无意义）。
      final legacyModel = values['llm_model'];
      if (legacyModel is String) out['llm_model'] = legacyModel;
    }

    // 4. active 与场景绑定：值须 ∈ 本次落盘的厂商 id 集合。
    final activeId = values['llm_active_provider_id'];
    if (activeId is String && providerIds.contains(activeId)) {
      out['llm_active_provider_id'] = activeId;
    }
    for (final scenario in LlmScenario.values) {
      final boundId = values[scenario.settingsKey];
      if (scenario == LlmScenario.pictureStoryFeedback && boundId == '') {
        out[scenario.settingsKey] = '';
        out[scenario.modelKey] = '';
        continue;
      }
      if (boundId is! String || !providerIds.contains(boundId)) continue;
      out[scenario.settingsKey] = boundId;
      // 5. 场景 model：仅在绑定也落盘时写入（boundId 已校验存在）。
      final model = values[scenario.modelKey];
      if (model is String) out[scenario.modelKey] = model;
    }

    return out;
  }

  /// 该 key 是否属于「受一致性过滤约束的 LLM 配置类 key」。
  ///
  /// 注意与 `llm_provider_name` / `llm_*_prompt` 区分：后者是纯展示名与
  /// 提示词文本，不指向外部服务，不受过滤约束（照常透传）。
  static bool _isLlmSettingKey(String key) {
    if (key.startsWith('llm_provider_') || key.startsWith('llm_model_')) {
      // llm_provider_name 是纯展示名，不是场景绑定 —— 透传。
      return key != 'llm_provider_name';
    }
    return key == 'llm_providers' ||
        key == 'llm_active_provider_id' ||
        key == 'llm_base_url' ||
        key == 'llm_model';
  }

  /// 结构探测 `llm_providers` 字符串：坏结构返回 null，合法（含空列表）
  /// 返回配置列表。
  ///
  /// **不得**改用 `LlmProviderConfig.decodeList(...).isEmpty` 判定 ——
  /// decodeList 对坏 JSON / 坏条目同样返回空列表（见其注释「坏数据回退空
  /// 列表」），会与「用户主动清空厂商列表」混淆，导致清空操作恢复失效。
  static List<LlmProviderConfig>? _tryParseProviderList(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded
          .map((e) => LlmProviderConfig.fromJson(e as Map<String, dynamic>))
          .toList();
    } on Object {
      // TypeError 是 Error 不是 Exception，须捕 Object 兜全。
      return null;
    }
  }

  /// 校验 baseUrl 合法性；不改变值（规范化由写入侧负责）。
  static bool _isValidBaseUrl(String raw) {
    try {
      LlmClient.normalizeBaseUrl(raw);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// 按白名单类型契约规范化 settings 值；类型不符返回 null（跳过该 key）。
  ///
  /// - 'string'：仅接受 String；
  /// - 'bool'：仅接受 bool；
  /// - 'int'：仅接受 int（JSON 的 1.5 解出 double → 拒绝）；
  /// - 'double'：接受任意 num 并 `toDouble()`（JSON 整数 1 合法化为 1.0）。
  Object? _normalizeSettingValue(Object? value, String expected) {
    switch (expected) {
      case 'string':
        return value is String ? value : null;
      case 'bool':
        return value is bool ? value : null;
      case 'int':
        return value is int ? value : null;
      case 'double':
        return value is num ? value.toDouble() : null;
    }
    return null;
  }

  // ============ 工具 ============

  Map<String, dynamic> _decodeAndValidate(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      throw const FormatException('无效的备份文件格式');
    }

    if (decoded is! Map<Object?, Object?>) {
      throw const FormatException('备份文件顶层必须是 JSON 对象');
    }

    final data = <String, dynamic>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) {
        throw const FormatException('备份文件包含无效的顶层键');
      }
      data[entry.key as String] = entry.value;
    }

    if (['format', 'kdf', 'ciphertext'].any(data.containsKey)) {
      throw const FormatException('请先验证并解密整包加密备份');
    }
    final version = data['version'];
    if (version != null && (version is! int || version < 0)) {
      throw const FormatException('备份文件版本号无效');
    }
    if (version is int && version > _backupVersion) {
      throw FormatException('备份文件版本 ($version) 高于当前支持版本');
    }
    _validateOptionalDate(data, 'exportedAt', 'top-level');

    _validateList(data, 'poemProgress', _validatePoemProgress);
    _validateList(data, 'poemFavorites', _validatePoemFavorite);
    _validateList(data, 'reviewSchedules', _validateReviewSchedule);
    _validateList(data, 'mathMistakes', _validateMathMistake);
    _validateList(data, 'mathSessions', _validateMathSession);
    final adventureKeys = <String>{};
    _validateList(data, 'mathAdventureProgress', (item, path) {
      final progress = MathAdventureProgress.fromJson(item);
      if (!adventureKeys.add(progress.key)) _invalidField(path, '探险路线重复');
    });
    _validateList(data, 'formulaFavorites', _validateFormulaFavorite);
    _validateList(data, 'achievements', _validateAchievement);
    _validateList(data, 'checkIns', _validateCheckIn);
    _validateList(data, 'userStats', _validateUserStats);
    _validateList(data, 'challengeRecords', _validateChallengeRecord);
    _validateList(data, 'learningActivities', _validateLearningActivity);
    _validateTextbookLearning(data);
    _validatePictureStoryPractice(data);
    _validateList(data, 'llmProblems', _validateLlmProblem);
    _validateAssistantData(data);
    _validateUniqueLearningActivityIds(data);
    _validateActivitySettlements(data);
    _validateCloudUsage(data);
    if (data.containsKey(PictureStoryCatalogBackup.jsonKey)) {
      // 下游只消费已经验证的类型，图片不会重复解码分配。
      data[PictureStoryCatalogBackup.jsonKey] =
          PictureStoryCatalogBackup.fromJson(
            data[PictureStoryCatalogBackup.jsonKey],
          );
    }

    if (data.containsKey('settings')) {
      final settings = data['settings'];
      if (settings is! Map<Object?, Object?>) {
        _invalidField('settings', '必须是 JSON 对象');
      }
      _validateJsonObject(settings, 'settings');
    }

    if (data.containsKey('credentials')) {
      final credentials = data['credentials'];
      if (credentials is! Map<Object?, Object?>) {
        _invalidField('credentials', '必须是 JSON 对象');
      }
    }

    return data;
  }

  void _validateAssistantData(Map<String, dynamic> data) {
    if (!data.containsKey('conversations') && !data.containsKey('messages')) {
      return;
    }
    if (!data.containsKey('conversations') || !data.containsKey('messages')) {
      _invalidField('conversations/messages', '会话和消息须一起提供');
    }
    final conversations = <String, int>{};
    final boundaries = <String, int>{};
    _validateList(data, 'conversations', (m, path) {
      for (final key in [
        'id',
        'profileId',
        'title',
        'createdAt',
        'updatedAt',
      ]) {
        _requiredString(m, key, path);
      }
      _validateOptionalDate(m, 'createdAt', path);
      _validateOptionalDate(m, 'updatedAt', path);
      _optionalNonNegativeInt(m, 'contextBaseIndex', path);
      final key = '${m['profileId']}_${m['id']}';
      if (conversations.containsKey(key)) _invalidField(path, '会话 ID 重复');
      conversations[key] = 0;
      boundaries[key] = m['contextBaseIndex'] as int? ?? 0;
    });
    final ids = <String>{};
    _validateList(data, 'messages', (m, path) {
      for (final key in [
        'id',
        'profileId',
        'conversationId',
        'role',
        'createdAt',
      ]) {
        _requiredString(m, key, path);
      }
      if (m['content'] is! String) _invalidField(path, '消息内容类型无效');
      if (!MessageRole.values.map((r) => r.name).contains(m['role'])) {
        _invalidField(path, '消息角色无效');
      }
      for (final key in ['toolName', 'toolCallId']) {
        if (m[key] != null && m[key] is! String) {
          _invalidField(path, '工具字段类型无效');
        }
      }
      _validateOptionalDate(m, 'createdAt', path);
      if (!ids.add('${m['profileId']}_${m['id']}')) {
        _invalidField(path, '消息 ID 重复');
      }
      final parent = '${m['profileId']}_${m['conversationId']}';
      if (!conversations.containsKey(parent)) _invalidField(path, '消息对应会话不存在');
      conversations[parent] = conversations[parent]! + 1;
    });
    for (final entry in boundaries.entries) {
      if (entry.value > conversations[entry.key]!) {
        _invalidField('contextBaseIndex', '超出消息范围');
      }
    }
  }

  void _validateActivitySettlements(Map<String, dynamic> data) {
    if (!data.containsKey('activitySettlements')) return;
    final value = data['activitySettlements'];
    if (value is! List<Object?>) {
      _invalidField('activitySettlements', '必须是 JSON 数组');
    }

    final keys = <String>{};
    for (var index = 0; index < value.length; index++) {
      final key = value[index];
      if (key is! String || !ActivitySettlementLedger.isSettlementKey(key)) {
        _invalidField('activitySettlements[$index]', '不是有效的活动结算标记');
      }
      if (!keys.add(key)) {
        _invalidField('activitySettlements[$index]', '活动结算标记重复');
      }
    }
  }

  /// 云用量计数节：`{ "cloud_usage:YYYY-MM-DD:<kind>": 次数 }`。
  ///
  /// 非法条目在这里就拒掉（而不是恢复时静默跳过），因为它是**数字**契约：
  /// 负数或非整数说明备份被改过，此时拒绝整份备份比带着坏数据恢复更安全。
  void _validateCloudUsage(Map<String, dynamic> data) {
    if (!data.containsKey('cloudUsage')) return;
    final value = data['cloudUsage'];
    if (value is! Map<String, dynamic>) {
      _invalidField('cloudUsage', '必须是 JSON 对象');
    }
    for (final entry in value.entries) {
      final key = entry.key;
      if (!key.startsWith('cloud_usage:')) {
        _invalidField('cloudUsage.$key', '不是有效的云用量键');
      }
      final count = entry.value;
      if (count is! int || count < 0) {
        _invalidField('cloudUsage.$key', '次数必须是非负整数');
      }
      final parts = key.split(':');
      if (parts.length != 3 || DateTime.tryParse(parts[1]) == null) {
        _invalidField('cloudUsage.$key', '日期段不是有效的 YYYY-MM-DD');
      }
      if (!CloudUsageKind.values.any((kind) => kind.key == parts[2])) {
        _invalidField('cloudUsage.$key', '不是受支持的用量类别');
      }
    }
  }

  void _validateList(
    Map<String, dynamic> data,
    String key,
    void Function(Map<String, dynamic> item, String path) validator,
  ) {
    if (!data.containsKey(key)) return;
    final value = data[key];
    if (value is! List<Object?>) {
      _invalidField(key, '必须是 JSON 数组');
    }

    for (var index = 0; index < value.length; index++) {
      final rawItem = value[index];
      if (rawItem is! Map<Object?, Object?>) {
        _invalidField('$key[$index]', '必须是 JSON 对象');
      }
      final item = <String, dynamic>{};
      for (final entry in rawItem.entries) {
        if (entry.key is! String) {
          _invalidField('$key[$index]', '包含无效字段名');
        }
        item[entry.key as String] = entry.value;
      }
      validator(item, '$key[$index]');
    }
  }

  void _validatePoemProgress(Map<String, dynamic> item, String path) {
    _validateAppliedActivityIds(item, path);
    _requiredString(item, 'poemId', path);
    _requiredString(item, 'profileId', path);
    _optionalInt(
      item,
      'status',
      path,
      min: 0,
      max: LearningStatus.values.length - 1,
    );
    _optionalInt(item, 'masteryLevel', path, min: 0, max: 5);
    _optionalNonNegativeInt(item, 'studyCount', path);
    _optionalNonNegativeInt(item, 'stars', path);
    _validateOptionalDate(item, 'lastStudiedAt', path);
    _validateOptionalDate(item, 'firstStudiedAt', path);
    _validateOptionalDate(item, 'firstMasteredAt', path);
  }

  void _validatePoemFavorite(Map<String, dynamic> item, String path) {
    _requiredString(item, 'poemId', path);
    _requiredString(item, 'profileId', path);
    _validateOptionalDate(item, 'createdAt', path);
  }

  void _validateReviewSchedule(Map<String, dynamic> item, String path) {
    _optionalNullableString(item, 'historyJson', path);
    try {
      PoemReviewHistory.decode(item['historyJson'] as String?);
    } on FormatException {
      _invalidField('$path.historyJson', '复习历史格式无效');
    }
    _requiredString(item, 'poemId', path);
    _requiredString(item, 'profileId', path);
    _optionalInt(
      item,
      'currentRound',
      path,
      min: 0,
      max: ReviewSchedule.intervals.length,
    );
    _validateOptionalDate(item, 'nextReviewDate', path);
    _validateOptionalDate(item, 'lastReviewedAt', path);
    _optionalBool(item, 'isCompleted', path);
    _optionalScore(item, 'lastScore', path);
  }

  void _validateAppliedActivityIds(Map<String, dynamic> item, String path) {
    final ids = item['appliedActivityIds'];
    if (ids != null &&
        (ids is! List ||
            ids.any((id) => id is! String || id.trim().isEmpty) ||
            ids.toSet().length != ids.length)) {
      _invalidField('$path.appliedActivityIds', '必须为非空活动 ID 字符串数组');
    }
  }

  void _validateMathMistake(Map<String, dynamic> item, String path) {
    _validateAppliedActivityIds(item, path);
    for (final key in <String>[
      'id',
      'profileId',
      'problemText',
      'correctAnswer',
      'userAnswer',
      'problemType',
    ]) {
      _requiredString(item, key, path);
    }
    _requiredInt(item, 'grade', path);
    _optionalNullableString(item, 'errorType', path);
    _optionalNullableString(item, 'solutionStepsJson', path);
    _validateOptionalDate(item, 'createdAt', path);
    _optionalBool(item, 'isResolved', path);
    _optionalNonNegativeInt(item, 'retryCount', path);
    _optionalNonNegativeInt(item, 'wrongCount', path);
    _validateOptionalDate(item, 'lastWrongAt', path);
    _optionalInt(
      item,
      'consolidationRound',
      path,
      min: 0,
      max: MathMistakeRepository.consolidationIntervals.length,
    );
    _validateOptionalDate(item, 'nextConsolidationDate', path);
    for (final key in ['skillId', 'semester', 'problemJson', 'attemptJson']) {
      _optionalNullableString(item, key, path);
    }
    _optionalNullableString(item, 'repracticeHistoryJson', path);
    _optionalNullableString(item, 'textbookSourcesJson', path);
    try {
      MathMistake.decodeTextbookSources(
        item['textbookSourcesJson'] as String? ?? '[]',
      );
    } on Object {
      _invalidField('$path.textbookSourcesJson', '教材错题来源快照无效');
    }
    try {
      final rawHistory = jsonDecode(
        item['repracticeHistoryJson'] as String? ?? '[]',
      );
      if (rawHistory is! List || rawHistory.length > 20000) {
        _invalidField('$path.repracticeHistoryJson', '重练历史必须是有限数组');
      }
      for (final result in rawHistory) {
        MathRepracticeResult.fromJson(result);
      }
    } on Object {
      _invalidField('$path.repracticeHistoryJson', '重练历史格式无效');
    }
    if (item['semester'] != null) {
      _optionalEnumString(item, 'semester', path, const {'上', '下'});
    }
    if (item['problemJson'] != null) {
      try {
        MathProblem.fromJson(
          jsonDecode(item['problemJson'] as String) as Map<String, dynamic>,
        );
      } catch (_) {
        _invalidField('$path.problemJson', '题目快照无效');
      }
    }
    if (item['attemptJson'] != null) {
      try {
        if (jsonDecode(item['attemptJson'] as String)
            is! Map<String, dynamic>) {
          _invalidField('$path.attemptJson', '过程作答必须为对象');
        }
      } catch (_) {
        _invalidField('$path.attemptJson', '过程作答无效');
      }
    }
  }

  void _validateMathSession(Map<String, dynamic> item, String path) {
    _optionalBool(item, 'isComplete', path);
    for (final key in <String>['id', 'profileId', 'problemType']) {
      _requiredString(item, key, path);
    }
    _requiredInt(item, 'grade', path);
    _requiredNonNegativeInt(item, 'totalProblems', path);
    _optionalNonNegativeInt(item, 'correctCount', path);
    _optionalNonNegativeInt(item, 'durationSeconds', path);
    _optionalNonNegativeInt(item, 'starsEarned', path);
    _validateOptionalDate(item, 'startedAt', path);
    _validateOptionalDate(item, 'finishedAt', path);
    _optionalNullableString(item, 'semester', path);
    _optionalNullableString(item, 'difficulty', path);
    if (item['semester'] != null) {
      _optionalEnumString(item, 'semester', path, const <String>{'上', '下'});
    }
    if (item['difficulty'] != null) {
      _optionalEnumString(item, 'difficulty', path, const <String>{
        'easy',
        'medium',
        'hard',
      });
    }
    _optionalNullableString(item, 'problemsJson', path);
    final details = item['problemsJson'] as String?;
    if (details != null &&
        (item['problemType'] == 'textbook' ||
            details.contains('"textbookContext"'))) {
      try {
        if (utf8.encode(details).length > 8 * 1024 * 1024) {
          throw const FormatException('练习快照超过容量');
        }
        final records = jsonDecode(details);
        if (records is! List || records.length > 1000) {
          throw const FormatException('题目数量无效');
        }
        var correct = 0;
        for (final raw in records) {
          if (raw is! Map<String, dynamic>) {
            throw const FormatException('题目须为对象');
          }
          final context = MathTextbookSessionContext.fromJson(
            raw['textbookContext'],
          );
          final answer = context.item.exercise.fields
              .map((field) => context.answers[field.id]!)
              .join('；');
          if (raw['c'] != context.correct || raw['u'] != answer) {
            throw const FormatException('作答与快照判分不一致');
          }
          if (context.correct) correct++;
        }
        if (records.length != item['totalProblems'] ||
            correct != (item['correctCount'] ?? 0)) {
          throw const FormatException('题目快照与统计不一致');
        }
      } on Object {
        _invalidField('$path.problemsJson', '数学教材练习快照无效');
      }
    }
  }

  void _validateFormulaFavorite(Map<String, dynamic> item, String path) {
    _requiredString(item, 'formulaId', path);
    _requiredString(item, 'profileId', path);
    _validateOptionalDate(item, 'createdAt', path);
  }

  void _validateAchievement(Map<String, dynamic> item, String path) {
    _requiredString(item, 'id', path);
    _requiredString(item, 'profileId', path);
    _requiredString(item, 'title', path);
    _optionalNullableString(item, 'description', path);
    _optionalNullableString(item, 'iconName', path);
    _optionalBool(item, 'isUnlocked', path);
    _validateOptionalDate(item, 'unlockedAt', path);
    final progress = item['progress'];
    if (progress != null &&
        (progress is! num || progress < 0 || progress > 1)) {
      _invalidField('$path.progress', '必须是 0 到 1 之间的数字');
    }
  }

  void _validateCheckIn(Map<String, dynamic> item, String path) {
    _validateAppliedActivityIds(item, path);
    _requiredString(item, 'profileId', path);
    _requiredString(item, 'date', path);
    for (final key in <String>[
      'poemCount',
      'mathTotalCount',
      'mathCorrectCount',
      'starsEarned',
      'durationSeconds',
    ]) {
      _optionalNonNegativeInt(item, key, path);
    }
    _optionalBool(item, 'isCheckedIn', path);
    final sources = item['activitySources'];
    if (sources != null &&
        (sources is! int || sources < 0 || (sources & ~3) != 0)) {
      _invalidField('$path.activitySources', '包含未知来源标记');
    }
  }

  void _validateUserStats(Map<String, dynamic> item, String path) {
    _validateAppliedActivityIds(item, path);
    final profileId = _requiredString(item, 'profileId', path);
    for (final key in <String>[
      'totalStars',
      'currentStreak',
      'longestStreak',
      'poemsLearned',
      'poemsMastered',
      'mathTotalProblems',
      'mathTotalCorrect',
      'mathBestStreak',
    ]) {
      _optionalNonNegativeInt(item, key, path);
    }
    _optionalInt(
      item,
      'level',
      path,
      min: 0,
      max: UserStats.levelNames.length - 1,
    );
    _validateOptionalDate(item, 'createdAt', path);
    if (item.containsKey('petCollectionJson')) {
      final raw = item['petCollectionJson'];
      if (raw is! String) {
        _invalidField('$path.petCollectionJson', '必须是字符串');
      }
      final petState = PetCollectionState.fromJsonString(raw);
      if (petState.rewards.any(
        (receipt) => receipt.intent.profileId != profileId,
      )) {
        _invalidField('$path.petCollectionJson', '奖励回执属于其他用户档案');
      }
    }
  }

  void _validateChallengeRecord(Map<String, dynamic> item, String path) {
    _optionalEnumString(item, 'calculationMode', path, const {
      'normal',
      'vertical',
    });
    for (final key in <String>[
      'id',
      'profileId',
      'mode',
      'semester',
      'difficulty',
    ]) {
      _requiredString(item, key, path);
    }
    _optionalEnumString(item, 'mode', path, const <String>{
      'fixed',
      'extending',
    });
    _optionalEnumString(item, 'semester', path, const <String>{'上', '下'});
    _optionalEnumString(item, 'difficulty', path, const <String>{
      'easy',
      'medium',
      'hard',
    });
    for (final key in <String>[
      'score',
      'totalAnswered',
      'correctCount',
      'bestCombo',
      'grade',
      'durationSeconds',
    ]) {
      _requiredNonNegativeInt(item, key, path);
    }
    _optionalNonNegativeInt(item, 'starsEarned', path);
    _validateOptionalDate(item, 'createdAt', path);
  }

  void _validateLearningActivity(Map<String, dynamic> item, String path) {
    _optionalNullableString(item, 'detailsJson', path);
    _optionalNullableString(item, 'petRewardIntentJson', path);
    try {
      PoemPracticeDetails.decode(item['detailsJson'] as String?);
    } on FormatException {
      _invalidField('$path.detailsJson', '诗词练习明细格式无效');
    }
    _requiredString(item, 'id', path);
    _requiredString(item, 'profileId', path);
    final activityType = _requiredString(item, 'activityType', path);
    final allowedTypes = LearningActivityType.values
        .map((type) => type.name)
        .toSet();
    if (!allowedTypes.contains(activityType)) {
      _invalidField('$path.activityType', '不是受支持的枚举值');
    }

    final totalItems = _requiredInt(item, 'totalItems', path);
    final successfulItems = _requiredInt(item, 'successfulItems', path);
    final starsEarned = _requiredInt(item, 'starsEarned', path);
    final durationSeconds = _requiredInt(item, 'durationSeconds', path);
    if (totalItems < 0) {
      _invalidField('$path.totalItems', '不能为负数');
    }
    if (successfulItems < 0 || successfulItems > totalItems) {
      _invalidField('$path.successfulItems', '必须介于 0 和总数之间');
    }
    if (starsEarned < 0 || starsEarned > 3) {
      _invalidField('$path.starsEarned', '必须介于 0 和 3 之间');
    }
    if (durationSeconds < 0) {
      _invalidField('$path.durationSeconds', '不能为负数');
    }

    _optionalNullableString(item, 'poemId', path);
    final poemId = item['poemId'];
    if (poemId is String && poemId.isEmpty) {
      _invalidField('$path.poemId', '不能是空字符串');
    }
    final requiresPoem =
        activityType == LearningActivityType.poemRecitation.name ||
        activityType == LearningActivityType.poemQuiz.name ||
        activityType == LearningActivityType.poemDictation.name ||
        activityType == LearningActivityType.readAlong.name;
    if (requiresPoem && poemId is! String) {
      _invalidField('$path.poemId', '诗词活动必须提供诗词 ID');
    }

    final completedAt = item['completedAt'];
    if (completedAt is! String || DateTime.tryParse(completedAt) == null) {
      _invalidField('$path.completedAt', '必须是有效的 ISO 日期字符串');
    }
    final petRewardIntentJson = item['petRewardIntentJson'];
    if (petRewardIntentJson is String) {
      try {
        final intent = PetRewardIntent.fromJson(
          jsonDecode(petRewardIntentJson),
        );
        if (!intent.evidence.qualifies ||
            intent.activityId != item['id'] ||
            intent.profileId != item['profileId'] ||
            intent.activityType.name != activityType ||
            !intent.completedAt.isAtSameMomentAs(DateTime.parse(completedAt))) {
          _invalidField('$path.petRewardIntentJson', '与活动事实不匹配');
        }
      } on FormatException catch (error) {
        _invalidField('$path.petRewardIntentJson', error.message);
      }
    }
  }

  void _validateTextbookLearning(Map<String, dynamic> data) {
    if (data.containsKey('englishProgressVersion') &&
        (data['englishProgressVersion'] != 1 ||
            !data.containsKey('textbookLearning'))) {
      _invalidField('englishProgressVersion', '英语进度版本或数据段无效');
    }
    if (data.containsKey('mathTextbookProgressVersion') &&
        (data['mathTextbookProgressVersion'] != 1 ||
            !data.containsKey('textbookLearning'))) {
      _invalidField('mathTextbookProgressVersion', '数学教材进度版本或数据段无效');
    }
    if (!data.containsKey('textbookLearning')) return;
    final learning = data['textbookLearning'];
    if (learning is! Map<String, dynamic>) {
      _invalidField('textbookLearning', '必须是 JSON 对象');
    }
    if (learning.length > 10000) {
      _invalidField('textbookLearning', '教材进度条目超过范围');
    }
    for (final entry in learning.entries) {
      _validateTextbookProgressEntry(entry.key, entry.value);
    }
  }

  void _validateTextbookProgressEntry(String key, Object? value) {
    final path = 'textbookLearning.$key';
    final maxBytes = key.startsWith(_textbookWritingPrefix)
        ? WritingProgress.maxEncodedBytes
        : 4 * 1024 * 1024;
    if (value is! String || utf8.encode(value).length > maxBytes) {
      _invalidField(path, '进度必须是有效的 JSON 字符串');
    }
    final parsed = jsonDecode(value);
    if (parsed is! Map<String, dynamic>) {
      _invalidField(path, '进度必须是 JSON 对象');
    }
    try {
      if (key.startsWith(_textbookReadingPrefix)) {
        final match = RegExp(r'^textbook_reading_v1:([^:]+):([a-f0-9]{64})$')
            .firstMatch(key);
        if (match == null || Uri.decodeComponent(match.group(1)!).isEmpty) {
          _invalidField(path, '阅读进度键无效');
        }
        final page = parsed['page'];
        final matchValue = parsed['match'];
        if (page is! int ||
            page < 1 ||
            matchValue is! String ||
            !TextbookMatch.values.any((item) => item.name == matchValue)) {
          _invalidField(path, '阅读进度内容无效');
        }
        TextbookReading.fromJson(parsed);
        return;
      }

      final prefix = <String>[
        _textbookRecognitionPrefix,
        _textbookWritingPrefix,
        _textbookExercisePrefix,
        _textbookMathPrefix,
        _textbookEnglishPrefix,
      ].where(key.startsWith).firstOrNull;
      if (prefix == null ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(key.substring(prefix.length))) {
        _invalidField(path, '教材学习进度键无效');
      }
      final profileId = parsed['profileId'];
      final bookId = parsed['bookId'];
      final editionId = parsed['editionId'];
      if (profileId is! String ||
          profileId.isEmpty ||
          bookId is! String ||
          !Textbook.isValidId(bookId) ||
          editionId is! String ||
          editionId.isEmpty ||
          key !=
              '$prefix${textbookTextDigest(jsonEncode([profileId, bookId, editionId]))}') {
        _invalidField(path, '进度与教材或档案标识不匹配');
      }
      switch (prefix) {
        case _textbookRecognitionPrefix:
          RecognitionProgress.fromJson(parsed);
        case _textbookWritingPrefix:
          WritingProgress.fromJson(parsed);
        case _textbookExercisePrefix:
          TextbookExerciseProgress.fromJson(parsed);
        case _textbookMathPrefix:
          MathTextbookProgress.fromJson(parsed);
        case _textbookEnglishPrefix:
          final english = EnglishProgress.fromJson(parsed);
          if (textbookContentDigest(parsed) !=
              textbookContentDigest(english.toJson(portable: true))) {
            _invalidField(path, '英语备份只允许文字进度，不得含录音文件或额外字段');
          }
      }
    } on Object {
      _invalidField(path, '教材学习进度内容无效');
    }
  }

  void _validatePictureStoryPractice(Map<String, dynamic> data) {
    if (!data.containsKey('pictureStoryPractice')) return;
    final ids = <String>{};
    _validateList(data, 'pictureStoryPractice', (item, path) {
      for (final key in ['id', 'profileId', 'promptId', 'status']) {
        _requiredString(item, key, path);
      }
      if (item['status'] != 'completed') {
        _invalidField('$path.status', '只允许已完成的表达记录');
      }
      final identity = '${item['profileId']}_${item['id']}';
      if (!ids.add(identity)) _invalidField(path, '表达记录 ID 重复');
      final promptVersion = _requiredInt(item, 'promptVersion', path);
      if (promptVersion < 1) _invalidField('$path.promptVersion', '题目版本无效');
      final startedAt = item['startedAt'];
      if (startedAt is! String || DateTime.tryParse(startedAt) == null) {
        _invalidField('$path.startedAt', '必须是有效的 ISO 日期字符串');
      }
      final completedAt = item['completedAt'];
      if (completedAt is! String || DateTime.tryParse(completedAt) == null) {
        _invalidField('$path.completedAt', '必须是有效的 ISO 日期字符串');
      }
      for (final key in [
        'segmentsJson',
        'answerText',
        'feedbackJson',
        'revisionsJson',
      ]) {
        if (item[key] is! String) _invalidField('$path.$key', '必须是字符串');
      }
      _requiredNonNegativeInt(item, 'totalDurationSeconds', path);
      _requiredNonNegativeInt(item, 'feedbackRevision', path);
      if (item['usedHints'] is! bool) {
        _invalidField('$path.usedHints', '必须是布尔值');
      }
      _optionalNullableString(item, 'revisionDraft', path);
      _optionalNullableString(item, 'petRewardIntentJson', path);
      if (item['petRewardIntentJson'] case final String intent
          when intent.isNotEmpty) {
        final frozen = PetRewardIntent.fromJson(jsonDecode(intent));
        if (frozen.profileId != item['profileId'] ||
            frozen.activityId != 'picture-story:${item['id']}' ||
            frozen.activityType !=
                LearningActivityType.pictureStoryExpression ||
            !frozen.completedAt.isAtSameMomentAs(
              DateTime.parse(item['completedAt'] as String),
            )) {
          _invalidField('$path.petRewardIntentJson', '奖励意图与表达记录不匹配');
        }
      }
      if (item['retellingState'] case final state?) {
        PictureStoryRetellingState.fromJson(state, portable: true);
      }

      final rawSegments = jsonDecode(item['segmentsJson'] as String);
      if (rawSegments is! List || rawSegments.length > 2000) {
        _invalidField('$path.segmentsJson', '分段必须是有限数组');
      }
      for (var index = 0; index < rawSegments.length; index++) {
        final segment = rawSegments[index];
        final segmentPath = '$path.segmentsJson[$index]';
        if (segment is! Map<String, dynamic>) {
          _invalidField(segmentPath, '分段必须是 JSON 对象');
        }
        _requiredString(segment, 'id', segmentPath);
        _optionalNonNegativeInt(segment, 'position', segmentPath);
        _optionalNonNegativeInt(segment, 'questionIndex', segmentPath);
        _optionalNonNegativeInt(segment, 'durationSeconds', segmentPath);
        for (final key in ['transcript', 'recognitionMode']) {
          if (segment[key] != null && segment[key] is! String) {
            _invalidField('$segmentPath.$key', '必须是字符串');
          }
        }
        _optionalNullableString(segment, 'editedText', segmentPath);
        if (segment.containsKey('audioPath') && segment['audioPath'] != '') {
          _invalidField('$segmentPath.audioPath', '备份不得包含录音路径');
        }
      }
      final feedbackJson = item['feedbackJson'] as String;
      if (feedbackJson.isNotEmpty && jsonDecode(feedbackJson) is! Map) {
        _invalidField('$path.feedbackJson', '反馈必须是 JSON 对象');
      }
      final revisions = jsonDecode(item['revisionsJson'] as String);
      if (revisions is! List || revisions.length > 2000) {
        _invalidField('$path.revisionsJson', '表达修改记录必须是有限数组');
      }
      for (var index = 0; index < revisions.length; index++) {
        final revision = revisions[index];
        final revisionPath = '$path.revisionsJson[$index]';
        if (revision is! Map<String, dynamic>) {
          _invalidField(revisionPath, '表达修改记录必须是 JSON 对象');
        }
        if (revision['answer'] is! String ||
            revision['feedbackJson'] is! String) {
          _invalidField(revisionPath, '表达修改记录内容无效');
        }
        final revisionFeedback = revision['feedbackJson'] as String;
        if (revisionFeedback.isNotEmpty &&
            jsonDecode(revisionFeedback) is! Map) {
          _invalidField('$revisionPath.feedbackJson', '反馈必须是 JSON 对象');
        }
        final createdAt = revision['createdAt'];
        if (createdAt is! String || DateTime.tryParse(createdAt) == null) {
          _invalidField('$revisionPath.createdAt', '必须是有效的 ISO 日期字符串');
        }
      }
    });
  }

  void _validateLlmProblem(Map<String, dynamic> item, String path) {
    _validateAppliedActivityIds(item, path);
    for (final key in <String>[
      'id',
      'profileId',
      'questionText',
      'unit',
      'batchId',
      'semester',
      'topic',
    ]) {
      _requiredString(item, key, path);
    }
    final answer = _requiredInt(item, 'answer', path);
    _requiredInt(item, 'grade', path);
    _requiredInt(item, 'difficulty', path);
    _optionalNonNegativeInt(item, 'attempts', path);
    _optionalNonNegativeInt(item, 'correctCount', path);
    _optionalBool(item, 'done', path);
    _validateOptionalDate(item, 'createdAt', path);
    _validateOptionalDate(item, 'lastDoneAt', path);

    // 运算符类型检查：非空字符串数组
    final operators = item['operators'];
    if (operators is! List<Object?> ||
        operators.any((op) => op is! String || op.isEmpty)) {
      _invalidField('$path.operators', '必须是非空字符串数组');
    }
    // 操作数类型检查：非负整数
    final operands = item['operands'];
    if (operands is! List<Object?> || operands.any((v) => v is! int || v < 0)) {
      _invalidField('$path.operands', '必须是非负整数数组');
    }

    // ---- 语义校验：与生成侧 WordProblemValidator 同一信任标准 ----
    // 校验失败抛 FormatException，发生在任何 Box clear 之前。
    // 运算符白名单：symbol → Operator 映射，白名单即 Operator.symbol
    //（+、-、×、÷），映射不到即拒。
    final bySymbol = <String, Operator>{
      for (final op in Operator.values) op.symbol: op,
    };
    final mappedOperators = <Operator>[];
    for (final symbol in operators.cast<String>()) {
      final mapped = bySymbol[symbol];
      if (mapped == null) {
        _invalidField('$path.operators', '包含未知运算符: $symbol');
      }
      mappedOperators.add(mapped);
    }
    // 结构约束：operands 非空且数量 = 运算符数 + 1
    //（消除 expressionText 直接取 operands.first/[i+1] 的越界数据面风险）。
    final operandValues = operands.cast<int>();
    if (operandValues.isEmpty ||
        operandValues.length != mappedOperators.length + 1) {
      _invalidField('$path.operands', '与运算符数量不匹配');
    }
    // answer 非负：骨架全为非负整数，负 answer 是脏数据
    //（如 [4,12] + '-' 求值恰为 -8，仅靠求值一致性拦不住显式负数）。
    if (answer < 0) {
      _invalidField('$path.answer', '不能为负数');
    }
    // 求值一致性：ExpressionEvaluator 复算必须等于 answer（整数结果）。
    final evaluated = ExpressionEvaluator.evaluate(
      operandValues.map(NumberValue.fromInt).toList(),
      mappedOperators,
    );
    if (evaluated == null ||
        !evaluated.isInteger ||
        evaluated.asInteger != answer) {
      _invalidField('$path.answer', '与算式求值不一致');
    }
    final rawMetadata = item['generationMetadataJson'];
    if (rawMetadata != null && rawMetadata is! String) {
      _invalidField('$path.generationMetadataJson', '必须是字符串');
    }
    if (rawMetadata is String && rawMetadata.isNotEmpty) {
      try {
        final metadata = WordProblemMetadata.decode(rawMetadata);
        if (metadata != null &&
                !metadata.matches(
                  text: item['questionText'] as String,
                  explanation: item['explanation'] as String? ?? '',
                  operands: operandValues,
                  operators: operators.cast<String>(),
                  answer: answer,
                  unit: item['unit'] as String,
                  difficulty: item['difficulty'] as int,
                ) ||
            metadata != null &&
                !metadata.matchesContext(
                  grade: item['grade'] as int,
                  semester: item['semester'] as String,
                  topic: item['topic'] as String,
                )) {
          _invalidField('$path.generationMetadataJson', '与题面、讲解、答案或单位不一致');
        }
      } on FormatException {
        _invalidField('$path.generationMetadataJson', '题意快照格式或数量关系无效');
      }
    }
  }

  void _validateUniqueLearningActivityIds(Map<String, dynamic> data) {
    final activities = data['learningActivities'];
    if (activities is! List<Object?>) return;

    final keys = <String>{};
    for (var index = 0; index < activities.length; index++) {
      final activity = activities[index] as Map<Object?, Object?>;
      final key = '${activity['profileId']}\u0000${activity['id']}';
      if (!keys.add(key)) {
        _invalidField('learningActivities[$index].id', '同一用户下活动 ID 重复');
      }
    }
  }

  void _validateJsonObject(Map<Object?, Object?> object, String path) {
    for (final entry in object.entries) {
      if (entry.key is! String) {
        _invalidField(path, '包含无效字段名');
      }
      _validateJsonValue(entry.value, '$path.${entry.key}');
    }
  }

  void _validateJsonValue(Object? value, String path) {
    if (value == null || value is String || value is num || value is bool) {
      return;
    }
    if (value is List<Object?>) {
      for (var index = 0; index < value.length; index++) {
        _validateJsonValue(value[index], '$path[$index]');
      }
      return;
    }
    if (value is Map<Object?, Object?>) {
      _validateJsonObject(value, path);
      return;
    }
    _invalidField(path, '不是有效的 JSON 值');
  }

  String _requiredString(Map<String, dynamic> item, String key, String path) {
    final value = item[key];
    if (value is! String || value.isEmpty) {
      _invalidField('$path.$key', '必须是非空字符串');
    }
    return value;
  }

  void _optionalNullableString(
    Map<String, dynamic> item,
    String key,
    String path,
  ) {
    final value = item[key];
    if (value != null && value is! String) {
      _invalidField('$path.$key', '必须是字符串或 null');
    }
  }

  int _requiredInt(Map<String, dynamic> item, String key, String path) {
    final value = item[key];
    if (value is! int) _invalidField('$path.$key', '必须是整数');
    return value;
  }

  void _requiredNonNegativeInt(
    Map<String, dynamic> item,
    String key,
    String path,
  ) {
    final value = _requiredInt(item, key, path);
    if (value < 0) _invalidField('$path.$key', '不能为负数');
  }

  void _optionalNonNegativeInt(
    Map<String, dynamic> item,
    String key,
    String path,
  ) {
    final value = item[key];
    if (value == null) return;
    if (value is! int || value < 0) {
      _invalidField('$path.$key', '必须是非负整数');
    }
  }

  void _optionalInt(
    Map<String, dynamic> item,
    String key,
    String path, {
    int? min,
    int? max,
  }) {
    final value = item[key];
    if (value == null) return;
    if (value is! int ||
        (min != null && value < min) ||
        (max != null && value > max)) {
      _invalidField('$path.$key', '整数超出允许范围');
    }
  }

  void _optionalBool(Map<String, dynamic> item, String key, String path) {
    final value = item[key];
    if (value != null && value is! bool) {
      _invalidField('$path.$key', '必须是布尔值');
    }
  }

  void _optionalScore(Map<String, dynamic> item, String key, String path) {
    final value = item[key];
    if (value == null) return;
    if (value is! num || value < 0 || value > 1) {
      _invalidField('$path.$key', '必须是 0.0–1.0 之间的得分或 null');
    }
  }

  void _optionalEnumString(
    Map<String, dynamic> item,
    String key,
    String path,
    Set<String> allowed,
  ) {
    final value = item[key];
    // 字段缺失/null 视为「该备份导出于本字段引入之前」，直接放行，
    // 由反序列化层回退到模型默认值。与 `_optionalDouble`、
    // `_validateOptionalDate` 的缺失语义保持一致。
    //
    // 漏掉这一守卫会拒绝所有旧备份：`null is! String` 为 true，
    // 缺失的字段会被报成「值无效」。历史缺陷见 1893 行 calculationMode。
    if (value == null) return;
    if (value is! String || !allowed.contains(value)) {
      _invalidField('$path.$key', '不是受支持的枚举值');
    }
  }

  void _validateOptionalDate(
    Map<String, dynamic> item,
    String key,
    String path,
  ) {
    final value = item[key];
    if (value == null) return;
    if (value is! String || DateTime.tryParse(value) == null) {
      _invalidField('$path.$key', '必须是有效的 ISO 日期字符串或 null');
    }
  }

  Never _invalidField(String path, String reason) {
    throw FormatException('备份字段 $path 无效：$reason');
  }

  DateTime? _parseDateTime(dynamic value) {
    if (value == null) return null;
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}

/// 恢复写入失败；[rollbackError] 非 null 表示回滚也失败。
class BackupPreview {
  const BackupPreview({
    required this.json,
    required this.exportedAt,
    required this.counts,
    required this.hasCredentials,
    required this.endpointChanges,
  });
  final String json;
  final DateTime? exportedAt;
  final Map<String, int> counts;
  final bool hasCredentials;
  final LlmEndpointChangeSet? endpointChanges;
}

class BackupRestoreException implements Exception {
  const BackupRestoreException(this.message, {this.cause, this.rollbackError});

  final String message;
  final Object? cause;
  final Object? rollbackError;

  bool get rollbackFailed => rollbackError != null;

  @override
  String toString() => 'BackupRestoreException: $message';
}

/// 单条 LLM 端点变更（同 id 配置的 host 变化）。
class LlmEndpointChange {
  const LlmEndpointChange({
    required this.label,
    required this.from,
    required this.to,
  });

  /// 配置显示名（name 为空时回落「配置 N」）。
  final String label;

  /// 本机 host。
  final String from;

  /// 备份 host。
  final String to;

  @override
  String toString() => 'LlmEndpointChange($label: $from → $to)';
}

/// 备份与本机的 LLM 端点差异摘要（恢复前确认框的数据源）。
///
/// 只含 host，不含完整 URL —— 降低无谓的信息暴露，也避免长串撑爆弹框。
class LlmEndpointChangeSet {
  const LlmEndpointChangeSet({
    required this.added,
    required this.changed,
    required this.removed,
  });

  /// 备份有、本机无的 host。
  final List<String> added;

  /// 同 id 但 host 变了的配置。
  final List<LlmEndpointChange> changed;

  /// 本机有、备份无的 host（信息性，不触发确认框）。
  final List<String> removed;

  /// 是否需要用户确认 —— 只有新增与变更构成外泄风险；移除不打扰用户。
  bool get isEmpty => added.isEmpty && changed.isEmpty;

  @override
  String toString() =>
      'LlmEndpointChangeSet(added: $added, changed: $changed, '
      'removed: $removed)';
}
