import 'dart:convert';

import 'package:poemath/core/prompts/generation_prompt_defaults.dart';
import 'package:poemath/core/services/llm/llm_client.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/models/profile_avatar.dart';
import 'package:poemath/data/models/profile_nickname.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';
import 'package:poemath/data/settings_constraints.dart';
import 'package:poemath/domain/answer_feedback_sound.dart';
import 'package:poemath/domain/completion_sound.dart';
import 'package:poemath/domain/math_practice_goal.dart';

/// 备份设置的可迁移范围、值校验和旧版本兼容规则，不持有或写入存储。
class BackupSettingsPolicy {
  BackupSettingsPolicy._();

  /// 允许随备份迁移的 settings key 及其类型契约（key → 期望类型标签）。
  ///
  /// 导出只写白名单内的 key；恢复只删/写白名单内的 key，白名单外一律跳过、
  /// 类型不符跳过该 key（不毁整个恢复）。恢复不再 `box.clear()`：本机的
  /// 排除 key（如 webdav_configs）原值保留，防止攻击者借恶意备份清空设备配置。
  ///
  /// **LLM 端点类 key 的纳入前提（P1 补偿控制）**：
  /// llm_providers（含 baseUrl/model）、llm_active_provider_id、llm_base_url /
  /// llm_model、场景绑定（LlmScenario.settingsKey / modelKey）**已纳入**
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
  static const Map<String, String> valueTypes = <String, String>{
    AiGenerationRotationRepository.settingsKey: 'string',
    ProfileAvatar.settingsKey: 'string', // 按档案保存的压缩 PNG 头像，包含图片内容
    ProfileNickname.settingsKey: 'string', // 按档案保存的昵称
    ImageGenerationProviderConfig.settingsKey: 'string', // 生图地址/模型，无密钥；恢复前确认
    ImageGenerationProviderConfig.providersSettingsKey: 'string', // 生图供应商列表
    ImageGenerationProviderConfig.activeProviderSettingsKey:
        'string', // 生效生图供应商
    'theme_mode': 'string', // 外观模式 system/light/dark
    'active_subject': 'string', // AppSubject.name，由 SettingsConstraints 校验
    SettingsRepository.pageAnimationsEnabledKey: 'bool', // 页面动画开关，跨设备用户偏好
    SettingsRepository.pictureStoryAiReviewEnabledKey: 'bool', // 看图说话完成 AI 评审开关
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
    'daily_word_problem_goal': 'int', // 每日应用题完整练习轮数
    'daily_picture_story_goal': 'int', // 每日看图表达次数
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
    // 旧版本云服务每日上限字段。为兼容旧备份保留迁移，当前版本不读取或执行。
    // `meta` 中的 `cloud_usage:*` 仍是本机按日期保存的用量计数，不随备份迁移。
    'cloud_daily_limit_llm': 'int',
    'cloud_daily_limit_tts': 'int',
    'cloud_daily_limit_asr': 'int',
    'cloud_daily_limit_image': 'int',
    // 备份策略偏好（用户设定，换机该带走）。
    'daily_snapshot_enabled': 'bool',
    'external_backup_reminder': 'bool',
  };

  /// 计算本次可恢复的设置；只在旧口算目标缺少有效每组题数时读取本机值。
  /// 回调按需执行，不缓存结果；原始输入不修改，真实写入和回滚由调用方负责。
  static Map<String, Object> acceptedSettings(
    Map<String, dynamic> items, {
    required int Function() readLocalMathBatchSize,
  }) {
    // 先规范化全部白名单内的值（类型不符跳过该 key，不毁整个恢复）。
    final normalized = <String, Object>{};
    for (final entry in items.entries) {
      final expected = valueTypes[entry.key];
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
      normalized[MathPracticeGoal
          .settingsKey] = MathPracticeGoal.fromLegacyQuestions(
        questionGoal: legacyMathGoal,
        batchSize:
            normalized['math_batch_size'] as int? ?? readLocalMathBatchSize(),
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

  /// LLM 相关 settings 的一致性过滤（加固，非安全边界 —— 安全边界是恢复前的
  /// 端点确认框）。返回可落盘的子集；不合规的单个 key 跳过，不影响其余数据。
  /// 非 LLM key 原样透传（本方法同时充当「写入集」的构造入口）。
  ///
  /// 运行时消费端已能容忍悬空（`providerIdForScenario` 返回 null、
  /// `llmActiveProviderId` 自动回落、`_assembleLlmConfig` 对悬空 model 回落
  /// 默认），此处过滤的目的是**不把垃圾落盘**，不是防崩溃。
  static Map<String, Object> _filterLlmSettings(Map<String, Object> values) {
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
      final parsed = tryParseProviderList(rawProviders);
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
  static List<LlmProviderConfig>? tryParseProviderList(String raw) {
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
  static Object? _normalizeSettingValue(Object? value, String expected) {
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
}
