// lib/data/repositories/settings_repository.dart
//
// 层级：data/repositories
// 职责：应用设置兼容入口、通用偏好与跨模块快照组合；专用设置委托给独立模块。

import 'dart:convert';

import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/models/webdav_config.dart';
import 'package:poemath/data/repositories/settings/ai_prompt_settings.dart';
import 'package:poemath/data/repositories/settings/cloud_tts_settings.dart';
import 'package:poemath/data/repositories/settings/image_generation_settings.dart';
import 'package:poemath/data/repositories/settings/llm_settings.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';
import 'package:poemath/data/repositories/settings/speech_recognition_settings.dart';
import 'package:poemath/data/repositories/settings/webdav_settings.dart';
import 'package:poemath/data/settings_constraints.dart';
import 'package:poemath/domain/answer_feedback_sound.dart';
import 'package:poemath/domain/completion_sound.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/math_check_in_eligibility.dart';
import 'package:poemath/domain/math_entry_kind.dart';
import 'package:poemath/domain/math_practice_goal.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

class SettingsRepository {
  final SecureCredentialStore _credentialStore;
  late final _cloudTtsSettings = CloudTtsSettings(_credentialStore);
  late final _speechRecognitionSettings = SpeechRecognitionSettings(
    _credentialStore,
  );
  late final _paddleOcrSettings = PaddleOcrSettings(_credentialStore);
  late final _webDavSettings = WebDavSettings(_credentialStore);

  late final _llmSettings = LlmSettings(_credentialStore);
  late final _imageGenerationSettings = ImageGenerationSettings(
    _credentialStore,
  );
  final _aiPromptSettings = AiPromptSettings();

  bool get hasPendingLlmSave => _llmSettings.hasPendingLlmSave;
  int get imageGenerationRevision =>
      _imageGenerationSettings.imageGenerationRevision;
  String get pictureStoryGenerationSignature =>
      _pictureStoryGenerationSignature();

  /// 模型自动切换的快照不包含独立的生图选择；生命周期仍由调用方校验。
  String get pictureStoryLlmSelectionSignature =>
      llmSelectionSignatureFrom(pictureStoryGenerationSignature);

  /// 从写入前捕获的完整快照提取，不能在 await 落盘后重新读取当前设置。
  static String llmSelectionSignatureFrom(String generationSignature) {
    final snapshot = jsonDecode(generationSignature) as Map<String, dynamic>;
    return jsonEncode({
      for (final key in ['llmVersions', 'llm', 'active', 'provider', 'model'])
        key: snapshot[key],
    });
  }

  // 组合各模块的快照。回写前同步叠加待写值，不能在 await 后重读。
  String _pictureStoryGenerationSignature([
    Map<String, Object?> changes = const {},
  ]) => jsonEncode({
    ..._imageGenerationSettings.generationSignatureFields(changes),
    'imagePrompt': pictureStoryImageGenerationPromptOverride,
    'questionPrompt': pictureStoryQuestionGenerationPromptOverride,
    ..._llmSettings.pictureStorySelectionSignatureFields(changes),
  });

  List<LlmProviderConfig> get imageGenerationProviders =>
      _imageGenerationSettings.imageGenerationProviders;

  /// 本机读取、备份导出/恢复和恢复前地址检查共用的生图配置解释器。
  static List<LlmProviderConfig>? imageProvidersFromSettings(
    Map<String, Object?> values,
  ) => ImageGenerationSettings.imageProvidersFromSettings(values);

  String? get imageGenerationActiveProviderId =>
      _imageGenerationSettings.imageGenerationActiveProviderId;

  ImageGenerationProviderConfig? get imageGenerationProvider =>
      _imageGenerationSettings.imageGenerationProvider;

  Future<String?> readImageGenerationApiKeyFor(String id) =>
      _imageGenerationSettings.readImageGenerationApiKeyFor(id);

  Future<ImageGenerationConfig?> readImageGenerationConfig() =>
      _imageGenerationSettings.readImageGenerationConfig();

  Future<String?> promoteSuccessfulImageSelection(
    ImageGenerationConfig request,
    ImageGenerationConfig successful, {
    required bool Function() isActive,
    String? expectedSignature,
    void Function(String signature)? onSelectionSaving,
    void Function(String signature)? onSelectionSaved,
    void Function()? onSelectionSaveFailed,
  }) => _imageGenerationSettings.promoteSuccessfulImageSelection(
    request,
    successful,
    isActive: isActive,
    expectedSignature: expectedSignature,
    onSelectionSaving: onSelectionSaving,
    onSelectionSaved: onSelectionSaved,
    onSelectionSaveFailed: onSelectionSaveFailed,
    captureGenerationSignature: _pictureStoryGenerationSignature,
  );

  Future<void> saveImageGenerationConfig({
    required ImageGenerationProviderConfig provider,
    required String apiKey,
    bool clearApiKey = false,
  }) => _imageGenerationSettings.saveImageGenerationConfig(
    provider: provider,
    apiKey: apiKey,
    clearApiKey: clearApiKey,
  );

  Future<void> saveImageGenerationProviderConfig({
    required String id,
    required String name,
    required String baseUrl,
    required String model,
    required String apiKey,
    List<String> models = const [],
  }) => _imageGenerationSettings.saveImageGenerationProviderConfig(
    id: id,
    name: name,
    baseUrl: baseUrl,
    model: model,
    apiKey: apiKey,
    models: models,
  );

  Future<void> setImageGenerationActiveProvider(String id) =>
      _imageGenerationSettings.setImageGenerationActiveProvider(id);

  Future<void> clearImageGenerationApiKey(String id) =>
      _imageGenerationSettings.clearImageGenerationApiKey(id);

  Future<void> deleteImageGenerationProviderConfig(String id) =>
      _imageGenerationSettings.deleteImageGenerationProviderConfig(id);

  Future<void> migrateLegacyImageGenerationConfigIfNeeded() =>
      _imageGenerationSettings.migrateLegacyImageGenerationConfigIfNeeded();

  int _boundedInt(String key, int fallback) {
    final value = HiveBoxes.settings.get(key);
    return value is int && SettingsConstraints.accepts(key, value)
        ? value
        : fallback;
  }

  SettingsRepository({SecureCredentialStore? credentialStore})
    : _credentialStore = credentialStore ?? SecureCredentialStore();

  // ============ KV 键名 ============
  // 注意：新增需要随备份迁移的 settings key 时，必须同步登记到
  // backup/backup_settings_policy.dart 的 valueTypes 白名单（并注明类型），
  // 否则该 key 不会随备份导出/恢复；外部地址遵守恢复前确认策略，
  // 凭据仅通过安全存储与专用加密备份节处理。
  static const String _keyThemeMode =
      'theme_mode'; // 'system' | 'light' | 'dark'
  static const String _keyActiveSubject = 'active_subject'; // AppSubject.name
  static const String _keySoundEnabled = 'sound_enabled';
  static const String _keyHapticEnabled = 'haptic_enabled';
  static const String pageAnimationsEnabledKey = 'page_animations_enabled';
  static const String pictureStoryAiReviewEnabledKey =
      'picture_story_ai_review_enabled';
  static const String speechRecognitionModeKey =
      SpeechRecognitionSettings.speechRecognitionModeKey;
  static const String speechRecognitionConsentPrefix =
      SpeechRecognitionSettings.speechRecognitionConsentPrefix;
  static const int speechRecognitionConsentVersion =
      SpeechRecognitionSettings.speechRecognitionConsentVersion;
  static const String _keySelectedGrade = 'selected_grade';
  static const String _keySelectedSemester = 'selected_semester';
  static const String _keyTtsSpeed = 'tts_speed';
  static const String _keyTtsVoice =
      'tts_voice'; // JSON: {"name":"...", "locale":"..."}
  static const String _keyDailyPoemGoal = 'daily_poem_goal';
  static const String _keyDailyMathGoal = 'daily_math_goal';
  static const String _keyDailyWordProblemGoal = 'daily_word_problem_goal';
  static const String _keyDailyPictureStoryGoal = 'daily_picture_story_goal';
  static const String _keyDailyGoalTypes = 'daily_goal_types';
  static const String _keyMathBatchSize = 'math_batch_size';
  static const String _keyMathCheckInAccuracyPercent =
      'math_check_in_accuracy_percent';
  static const String _keyMathDifficulty = 'math_difficulty';
  static const String _keyMathPracticeMode = 'math_practice_mode';
  static const String _keyMathOperationCounts = 'math_operation_counts';
  static const String _keyMathEntryKinds = 'math_entry_kinds';
  static const String _keyHasOnboarded = 'has_onboarded';
  // AI 助手悬浮球位置（设备绑定，不入备份白名单）：坐标随屏幕尺寸
  // 变化而失效，换机/旋转后由 _clampToBounds 越界回落兜底，跨设备
  // 迁移无意义（对照：assistant_enabled 是用户偏好，在白名单内）。
  static const String _keyAssistantBubbleDx = 'assistant_bubble_dx';
  static const String _keyAssistantBubbleDy = 'assistant_bubble_dy';
  // 本机与云端的同步时间线（设备绑定，不入备份白名单）：见 lastSyncedAt。
  static const String _keyLastSyncedAt = 'last_synced_at';

  Future<void> _putValidated(String key, Object value) async {
    if (!SettingsConstraints.accepts(key, value)) {
      throw ArgumentError.value(value, key, '设置值超出允许范围');
    }
    await HiveBoxes.settings.put(key, value);
  }

  String _boundedString(String key, String fallback) {
    final value = HiveBoxes.settings.get(key);
    return value is String && SettingsConstraints.accepts(key, value)
        ? value
        : fallback;
  }

  // ============ 主题 ============

  /// 语文页上次浏览的栏目，仅作本机 UI 偏好，不随学习数据备份迁移。
  String get chineseSection {
    final value = HiveBoxes.meta.get(ProfileScope.key('chinese_section'));
    return switch (value) {
      'poem' => 'poem',
      'expression' => 'expression',
      _ => 'textbook',
    };
  }

  Future<void> setChineseSection(String section) async {
    if (!{'textbook', 'poem', 'expression'}.contains(section)) {
      throw ArgumentError.value(section, 'section', '语文栏目无效');
    }
    // 在异步写入前捕获当前档案，避免写入过程中切换档案后串数据。
    final key = ProfileScope.key('chinese_section');
    await HiveBoxes.meta.put(key, section);
  }

  /// 当前活跃学科主题（'poem' 或 'math'），默认 'poem'。
  String get activeSubject => _boundedString(_keyActiveSubject, 'poem');

  Future<void> setActiveSubject(String subject) async {
    await _putValidated(_keyActiveSubject, subject);
  }

  String get themeMode => _boundedString(_keyThemeMode, 'system');

  Future<void> setThemeMode(String mode) async {
    await _putValidated(_keyThemeMode, mode);
  }

  /// 默认保留现有页面动画；缺失或损坏的历史值只读回落，不改写存储。
  bool get pageAnimationsEnabled {
    final value = HiveBoxes.settings.get(pageAnimationsEnabledKey);
    return value is bool ? value : true;
  }

  Future<void> setPageAnimationsEnabled(bool enabled) async {
    await HiveBoxes.settings.put(pageAnimationsEnabledKey, enabled);
  }

  // ============ 音效 ============

  bool get soundEnabled =>
      HiveBoxes.settings.get(_keySoundEnabled, defaultValue: true) as bool;

  Future<void> setSoundEnabled(bool enabled) async {
    await HiveBoxes.settings.put(_keySoundEnabled, enabled);
  }

  /// 用户偏好，随备份迁移；缺失或未知值回落默认，不在读取时写盘。
  CompletionSound get completionSound =>
      CompletionSound.fromId(
        HiveBoxes.settings.get(CompletionSound.settingsKey),
      ) ??
      CompletionSound.defaultSound;

  Future<void> setCompletionSound(CompletionSound sound) async {
    await _putValidated(CompletionSound.settingsKey, sound.id);
  }

  /// 旧安装保留经典音效；损坏值只读回落，不改写历史数据。
  AnswerFeedbackSound get answerFeedbackSound =>
      AnswerFeedbackSound.fromId(
        HiveBoxes.settings.get(AnswerFeedbackSound.settingsKey),
      ) ??
      AnswerFeedbackSound.defaultSound;

  Future<void> setAnswerFeedbackSound(AnswerFeedbackSound sound) async {
    await _putValidated(AnswerFeedbackSound.settingsKey, sound.id);
  }

  // ============ 触觉反馈 ============

  bool get hapticEnabled =>
      HiveBoxes.settings.get(_keyHapticEnabled, defaultValue: true) as bool;

  Future<void> setHapticEnabled(bool enabled) async {
    await HiveBoxes.settings.put(_keyHapticEnabled, enabled);
  }

  // ============ 选择的年级 ============

  int get selectedGrade => _boundedInt(_keySelectedGrade, 1);

  Future<void> setSelectedGrade(int grade) async {
    await _putValidated(_keySelectedGrade, grade);
  }

  String get selectedSemester => _boundedString(_keySelectedSemester, '上');

  Future<void> setLearningBackground(int grade, String semester) async {
    if (!SettingsConstraints.accepts(_keySelectedGrade, grade) ||
        !SettingsConstraints.accepts(_keySelectedSemester, semester)) {
      throw ArgumentError('请选择一至六年级及上、下学期');
    }
    await HiveBoxes.settings.putAll({
      _keySelectedGrade: grade,
      _keySelectedSemester: semester,
    });
  }

  // ============ 口算页一级入口 ============

  /// 口算页显示哪些一级练习入口。
  ///
  /// 缺省（无 key / 解析为空 / 校验不过）回落到 [kDefaultMathEntryKinds]
  /// 即四类全开 —— 与改造前"三个按钮恒定显示"的旧行为等价，旧数据升级
  /// 后无感知。校验不过的情况包括空串与连续逗号等脏数据。
  Set<MathEntryKind> get mathEntryKinds {
    final raw = HiveBoxes.settings.get(_keyMathEntryKinds);
    if (raw is! String ||
        !SettingsConstraints.accepts(_keyMathEntryKinds, raw)) {
      return kDefaultMathEntryKinds;
    }
    final parsed = parseMathEntryKinds(raw);
    return parsed.isEmpty ? kDefaultMathEntryKinds : parsed;
  }

  /// 保存口算页一级入口集合；空集合视为非法。
  ///
  /// 空集合会让口算页无任何入口，故与 [setLearningBackground] 同法在此
  /// 拒绝（UI 层已拦一道，此处是备份导入等旁路的兜底）。
  Future<void> setMathEntryKinds(Set<MathEntryKind> kinds) async {
    if (kinds.isEmpty) {
      throw ArgumentError.value(kinds, _keyMathEntryKinds, '至少保留一类练习');
    }
    await _putValidated(_keyMathEntryKinds, encodeMathEntryKinds(kinds));
  }

  // ============ TTS 语速 ============

  double get ttsSpeed {
    final value = HiveBoxes.settings.get(_keyTtsSpeed);
    return value is num && SettingsConstraints.accepts(_keyTtsSpeed, value)
        ? value.toDouble()
        : 0.5;
  }

  Future<void> setTtsSpeed(double speed) async {
    await _putValidated(_keyTtsSpeed, speed);
  }

  // ============ TTS 音色 ============

  /// 用户选择的 TTS 音色，返回 {"name": "...", "locale": "..."} 或 null（使用系统默认）。
  Map<String, String>? get ttsVoice {
    final json = HiveBoxes.settings.get(_keyTtsVoice) as String?;
    if (json == null || json.isEmpty) return null;
    try {
      final map = jsonDecode(json) as Map<String, dynamic>;
      return map.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return null;
    }
  }

  /// 保存用户选择的 TTS 音色。传 null 恢复系统默认。
  Future<void> setTtsVoice(Map<String, String>? voice) async {
    if (voice == null) {
      await HiveBoxes.settings.delete(_keyTtsVoice);
    } else {
      await HiveBoxes.settings.put(_keyTtsVoice, jsonEncode(voice));
    }
  }

  // ============ 云端朗读设置 ============
  // 现有调用入口保留；配置、验证和补偿由独立模块负责。

  bool get ttsCloudEnabled => _cloudTtsSettings.ttsCloudEnabled;
  Future<void> setTtsCloudEnabled(bool enabled) =>
      _cloudTtsSettings.setTtsCloudEnabled(enabled);
  TtsBackend get ttsBackend => _cloudTtsSettings.ttsBackend;
  Future<void> setTtsBackend(TtsBackend backend) =>
      _cloudTtsSettings.setTtsBackend(backend);
  String get ttsCloudBaseUrl => _cloudTtsSettings.ttsCloudBaseUrl;
  Future<void> setTtsCloudBaseUrl(String baseUrl) =>
      _cloudTtsSettings.setTtsCloudBaseUrl(baseUrl);
  String get ttsCloudVoice => _cloudTtsSettings.ttsCloudVoice;
  Future<void> setTtsCloudVoice(String voice) =>
      _cloudTtsSettings.setTtsCloudVoice(voice);
  String get ttsCloudStyle => _cloudTtsSettings.ttsCloudStyle;
  Future<void> setTtsCloudStyle(String style) =>
      _cloudTtsSettings.setTtsCloudStyle(style);

  String get fishTtsBaseUrl => _cloudTtsSettings.fishTtsBaseUrl;
  String get fishTtsModel => _cloudTtsSettings.fishTtsModel;
  String get fishTtsChineseVoice => _cloudTtsSettings.fishTtsChineseVoice;
  String get fishTtsEnglishVoice => _cloudTtsSettings.fishTtsEnglishVoice;
  String? get fishTtsChineseVoiceName =>
      _cloudTtsSettings.fishTtsChineseVoiceName;
  String? get fishTtsEnglishVoiceName =>
      _cloudTtsSettings.fishTtsEnglishVoiceName;
  Future<void> setFishTtsVoice(
    String referenceId, {
    bool english = false,
    String? name,
  }) => _cloudTtsSettings.setFishTtsVoice(
    referenceId,
    english: english,
    name: name,
  );
  Future<FishTtsConfig?> readFishTtsConfig() =>
      _cloudTtsSettings.readFishTtsConfig();
  Future<void> saveFishTtsConfig({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) => _cloudTtsSettings.saveFishTtsConfig(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
  );
  Future<bool> isFishTtsVerified() => _cloudTtsSettings.isFishTtsVerified();
  Future<void> markFishTtsVerified({required FishTtsConfig expectedConfig}) =>
      _cloudTtsSettings.markFishTtsVerified(expectedConfig: expectedConfig);
  Future<void> deleteFishTtsConfig() => _cloudTtsSettings.deleteFishTtsConfig();

  String get mimoTtsBaseUrl => _cloudTtsSettings.mimoTtsBaseUrl;
  String get mimoTtsModel => _cloudTtsSettings.mimoTtsModel;
  String get mimoTtsChineseVoice => _cloudTtsSettings.mimoTtsChineseVoice;
  String get mimoTtsEnglishVoice => _cloudTtsSettings.mimoTtsEnglishVoice;
  Future<void> setMimoTtsChineseVoice(String voice) =>
      _cloudTtsSettings.setMimoTtsChineseVoice(voice);
  Future<void> setMimoTtsEnglishVoice(String voice) =>
      _cloudTtsSettings.setMimoTtsEnglishVoice(voice);
  Future<MimoTtsConfig?> readMimoTtsConfig() =>
      _cloudTtsSettings.readMimoTtsConfig();
  Future<void> saveMimoTtsConfig({
    required String baseUrl,
    required String apiKey,
    String model = kDefaultMimoTtsModel,
  }) => _cloudTtsSettings.saveMimoTtsConfig(
    baseUrl: baseUrl,
    apiKey: apiKey,
    model: model,
  );
  Future<bool> isMimoTtsVerified() => _cloudTtsSettings.isMimoTtsVerified();
  Future<void> markMimoTtsVerified({MimoTtsConfig? expectedConfig}) =>
      _cloudTtsSettings.markMimoTtsVerified(expectedConfig: expectedConfig);
  Future<void> deleteMimoTtsConfig() => _cloudTtsSettings.deleteMimoTtsConfig();

  Future<WorkerTtsConfig?> readWorkerTtsConfig() =>
      _cloudTtsSettings.readWorkerTtsConfig();
  Future<void> saveWorkerTtsConfig({
    required String baseUrl,
    required String apiKey,
  }) => _cloudTtsSettings.saveWorkerTtsConfig(baseUrl: baseUrl, apiKey: apiKey);
  Future<bool> isWorkerTtsVerified() => _cloudTtsSettings.isWorkerTtsVerified();
  Future<void> markWorkerTtsVerified({WorkerTtsConfig? expectedConfig}) =>
      _cloudTtsSettings.markWorkerTtsVerified(expectedConfig: expectedConfig);
  Future<void> deleteWorkerTtsConfig() =>
      _cloudTtsSettings.deleteWorkerTtsConfig();

  // ============ LLM 厂商与场景设置 ============

  List<LlmProviderConfig> get llmProviders => _llmSettings.llmProviders;

  String? get llmActiveProviderId => _llmSettings.llmActiveProviderId;

  Future<void> setLlmActiveProvider(String id) =>
      _llmSettings.setLlmActiveProvider(id);

  Future<LlmConfig?> readLlmConfig() =>
      readLlmConfigForScenario(LlmScenario.wordProblem);

  Future<LlmConfig?> readLlmConfigForScenario(LlmScenario scenario) =>
      _llmSettings.readLlmConfigForScenario(scenario);

  String? providerIdForScenario(LlmScenario scenario) =>
      _llmSettings.providerIdForScenario(scenario);

  Future<void> setProviderIdForScenario(LlmScenario scenario, String? id) =>
      _llmSettings.setProviderIdForScenario(scenario, id);

  String? modelForScenario(LlmScenario scenario) =>
      _llmSettings.modelForScenario(scenario);

  Future<void> setModelForScenario(LlmScenario scenario, String? model) =>
      _llmSettings.setModelForScenario(scenario, model);

  Future<void> setScenarioSelection(
    LlmScenario scenario, {
    required String? providerId,
    required String? model,
  }) => _llmSettings.setScenarioSelection(
    scenario,
    providerId: providerId,
    model: model,
  );

  /// 兼容同供应商的候选模型恢复。
  /// 手动编辑 API 仍需家长解锁；这个受限恢复操作可以在锁定时执行。
  Future<bool> promoteSuccessfulLlmModel(
    LlmConfig request,
    String model, {
    required bool Function() isActive,
  }) => promoteSuccessfulLlmSelection(
    request,
    request.withModel(model),
    isActive: isActive,
  );

  Future<bool> promoteSuccessfulLlmSelection(
    LlmConfig request,
    LlmConfig successful, {
    required bool Function() isActive,
    void Function(String signature)? onSelectionSaving,
    void Function(String signature)? onSelectionSaved,
    void Function()? onSelectionSaveFailed,
  }) => _llmSettings.promoteSuccessfulLlmSelection(
    request,
    successful,
    isActive: isActive,
    onSelectionSaving: onSelectionSaving,
    onSelectionSaved: onSelectionSaved,
    onSelectionSaveFailed: onSelectionSaveFailed,
    captureGenerationSignature: _pictureStoryGenerationSignature,
  );

  Future<void> saveLlmProviderConfig({
    required String id,
    required String name,
    required String baseUrl,
    required String model,
    required String apiKey,
    List<String> models = const <String>[],
  }) => _llmSettings.saveLlmProviderConfig(
    id: id,
    name: name,
    baseUrl: baseUrl,
    model: model,
    apiKey: apiKey,
    models: models,
  );

  Future<void> deleteLlmProviderConfig(String id) =>
      _llmSettings.deleteLlmProviderConfig(id);

  Future<String?> readLlmApiKeyFor(String id) =>
      _llmSettings.readLlmApiKeyFor(id);

  Future<void> clearLlmApiKey(String id) => _llmSettings.clearLlmApiKey(id);

  Future<void> migrateLegacyLlmConfigIfNeeded() =>
      _llmSettings.migrateLegacyLlmConfigIfNeeded();

  Future<void> migratePictureStoryFeedbackSelection() =>
      _llmSettings.migratePictureStoryFeedbackSelection();

  // ============ AI 提示词 ============

  static const englishPhraseGenerationPromptKey =
      AiPromptSettings.englishPhraseGenerationPromptKey;
  static const pictureStoryFeedbackPromptKey =
      AiPromptSettings.pictureStoryFeedbackPromptKey;

  String? get wordProblemGenerationPromptOverride =>
      _aiPromptSettings.wordProblemGenerationPromptOverride;

  String? get englishPhraseGenerationPromptOverride =>
      _aiPromptSettings.englishPhraseGenerationPromptOverride;

  Future<void> setEnglishPhraseGenerationPrompt(String value) =>
      _aiPromptSettings.setEnglishPhraseGenerationPrompt(value);

  Future<void> resetEnglishPhraseGenerationPrompt() =>
      _aiPromptSettings.resetEnglishPhraseGenerationPrompt();

  String? get pictureStoryGenerationPromptOverride =>
      _aiPromptSettings.pictureStoryGenerationPromptOverride;

  String? get pictureStoryFeedbackPromptOverride =>
      _aiPromptSettings.pictureStoryFeedbackPromptOverride;

  Future<void> setPictureStoryFeedbackPrompt(String value) =>
      _aiPromptSettings.setPictureStoryFeedbackPrompt(value);

  Future<void> resetPictureStoryFeedbackPrompt() =>
      _aiPromptSettings.resetPictureStoryFeedbackPrompt();

  String? get pictureStoryImageGenerationPromptOverride =>
      _aiPromptSettings.pictureStoryImageGenerationPromptOverride;

  String? get pictureStoryQuestionGenerationPromptOverride =>
      _aiPromptSettings.pictureStoryQuestionGenerationPromptOverride;

  Future<void> setWordProblemGenerationPrompt(String value) =>
      _aiPromptSettings.setWordProblemGenerationPrompt(value);

  Future<void> resetWordProblemGenerationPrompt() =>
      _aiPromptSettings.resetWordProblemGenerationPrompt();

  Future<void> setPictureStoryGenerationPrompt(String value) =>
      _aiPromptSettings.setPictureStoryGenerationPrompt(value);

  Future<void> resetPictureStoryGenerationPrompt() =>
      _aiPromptSettings.resetPictureStoryGenerationPrompt();

  Future<void> setPictureStoryImageGenerationPrompt(String value) =>
      _aiPromptSettings.setPictureStoryImageGenerationPrompt(value);

  Future<void> resetPictureStoryImageGenerationPrompt() =>
      _aiPromptSettings.resetPictureStoryImageGenerationPrompt();

  Future<void> setPictureStoryQuestionGenerationPrompt(String value) =>
      _aiPromptSettings.setPictureStoryQuestionGenerationPrompt(value);

  Future<void> resetPictureStoryQuestionGenerationPrompt() =>
      _aiPromptSettings.resetPictureStoryQuestionGenerationPrompt();

  String? get poemExplainPromptOverride =>
      _aiPromptSettings.poemExplainPromptOverride;

  Future<void> setPoemExplainPrompt(String value) =>
      _aiPromptSettings.setPoemExplainPrompt(value);

  Future<void> resetPoemExplainPrompt() =>
      _aiPromptSettings.resetPoemExplainPrompt();

  String? get mathExplainPromptOverride =>
      _aiPromptSettings.mathExplainPromptOverride;

  Future<void> setMathExplainPrompt(String value) =>
      _aiPromptSettings.setMathExplainPrompt(value);

  Future<void> resetMathExplainPrompt() =>
      _aiPromptSettings.resetMathExplainPrompt();

  String? get assistantPromptOverride =>
      _aiPromptSettings.assistantPromptOverride;

  Future<void> setAssistantPrompt(String value) =>
      _aiPromptSettings.setAssistantPrompt(value);

  Future<void> resetAssistantPrompt() =>
      _aiPromptSettings.resetAssistantPrompt();

  // ============ 每日目标 ============

  /// 看图说话完成时是否使用 AI 评审；旧设置默认关闭评审。
  bool get pictureStoryAiReviewEnabled {
    final value = HiveBoxes.settings.get(pictureStoryAiReviewEnabledKey);
    return value is bool ? value : false;
  }

  Future<void> setPictureStoryAiReviewEnabled(bool enabled) async {
    await HiveBoxes.settings.put(pictureStoryAiReviewEnabledKey, enabled);
  }

  /// 每日诗词背诵目标（默认 1 首）
  int get dailyPoemGoal => _boundedInt(_keyDailyPoemGoal, 1);

  Future<void> setDailyPoemGoal(int count) async {
    await _putValidated(_keyDailyPoemGoal, count);
  }

  /// 每日应用题完整练习轮数目标（默认 1 次）。
  int get dailyWordProblemGoal => _boundedInt(_keyDailyWordProblemGoal, 1);

  Future<void> setDailyWordProblemGoal(int count) async {
    await _putValidated(_keyDailyWordProblemGoal, count);
  }

  /// 每日看图表达目标（默认 1 次）。
  int get dailyPictureStoryGoal => _boundedInt(_keyDailyPictureStoryGoal, 1);

  Future<void> setDailyPictureStoryGoal(int count) async {
    await _putValidated(_keyDailyPictureStoryGoal, count);
  }

  /// 旧版每日题数目标，仅用于历史设置和备份兼容。
  int get dailyMathGoal => _boundedInt(_keyDailyMathGoal, 10);

  Future<void> setDailyMathGoal(int count) async {
    await _putValidated(_keyDailyMathGoal, count);
  }

  /// 每日完整口算练习组数，首次安装默认 1 组。
  int get dailyMathGroupGoal {
    final box = HiveBoxes.settings;
    if (box.containsKey(MathPracticeGoal.settingsKey)) {
      return _boundedInt(
        MathPracticeGoal.settingsKey,
        MathPracticeGoal.defaultGroups,
      );
    }
    if (!box.containsKey(_keyDailyMathGoal)) {
      return MathPracticeGoal.defaultGroups;
    }
    return MathPracticeGoal.fromLegacyQuestions(
      questionGoal: dailyMathGoal,
      batchSize: mathBatchSize,
    );
  }

  Future<void> setDailyMathGroupGoal(int groups) async {
    await _putValidated(MathPracticeGoal.settingsKey, groups);
  }

  /// 固定旧目标的折算结果，之后调整每组题数不再改变每日组数。
  Future<void> migrateDailyMathGroupGoal() async {
    if (!HiveBoxes.settings.containsKey(MathPracticeGoal.settingsKey)) {
      await setDailyMathGroupGoal(dailyMathGroupGoal);
    }
  }

  Set<DailyGoalActivity> get dailyGoalTypes {
    final raw = _boundedString(
      _keyDailyGoalTypes,
      DailyGoalActivity.encode(DailyGoalActivity.defaults),
    );
    try {
      return DailyGoalActivity.decode(raw);
    } on FormatException {
      return DailyGoalActivity.defaults;
    }
  }

  Future<void> setDailyGoalTypes(Iterable<DailyGoalActivity> activities) async {
    await _putValidated(
      _keyDailyGoalTypes,
      DailyGoalActivity.encode(activities),
    );
  }

  // ============ 口算练习设置 ============

  /// 每组题目数量（默认 10 题）
  int get mathBatchSize => _boundedInt(_keyMathBatchSize, 10);

  Future<void> setMathBatchSize(int count) async {
    if (!SettingsConstraints.accepts(_keyMathBatchSize, count)) {
      throw ArgumentError.value(count, _keyMathBatchSize, '设置值超出允许范围');
    }
    await migrateDailyMathGroupGoal();
    await _putValidated(_keyMathBatchSize, count);
  }

  /// 口算打卡正确率门槛（默认 95%，可调范围 0%–100%）
  int get mathCheckInAccuracyPercent => _boundedInt(
    _keyMathCheckInAccuracyPercent,
    MathCheckInEligibility.defaultMinimumAccuracyPercent,
  );

  Future<void> setMathCheckInAccuracyPercent(int percent) async {
    await _putValidated(_keyMathCheckInAccuracyPercent, percent);
  }

  /// 口算难度（默认 'medium'）
  String get mathDifficulty => _boundedString(_keyMathDifficulty, 'medium');

  Future<void> setMathDifficulty(String difficulty) async {
    await _putValidated(_keyMathDifficulty, difficulty);
  }

  /// 口算题型原始偏好（null = 综合；多项以逗号分隔，兼容旧单项）。
  String? get mathPracticeMode {
    final value = HiveBoxes.settings.get(_keyMathPracticeMode);
    return value is String &&
            SettingsConstraints.accepts(_keyMathPracticeMode, value)
        ? value
        : null;
  }

  Future<void> setMathPracticeMode(String? mode) async {
    if (mode == null) {
      await HiveBoxes.settings.delete(_keyMathPracticeMode);
    } else {
      await _putValidated(_keyMathPracticeMode, mode);
    }
  }

  PracticeModes? get mathPracticeModes {
    final raw = mathPracticeMode;
    if (raw == null || raw == ProblemMode.vertical.name) return null;
    return PracticeModes.decode(raw);
  }

  Future<void> setMathPracticeModes(PracticeModes? modes) =>
      setMathPracticeMode(modes?.encode());

  /// 缺省或无效数据沿用自动出题，不对旧设置进行强制迁移。
  OperationCounts? get mathOperationCounts {
    final raw = HiveBoxes.settings.get(_keyMathOperationCounts);
    if (raw is! String) return null;
    try {
      return OperationCounts.decode(raw);
    } on FormatException {
      return null;
    }
  }

  Future<void> setMathOperationCounts(OperationCounts? counts) async {
    if (counts == null) {
      await HiveBoxes.settings.delete(_keyMathOperationCounts);
    } else {
      await _putValidated(_keyMathOperationCounts, counts.encode());
    }
  }

  // ============ 云端同步时间线（设备绑定，不入备份白名单） ============

  /// 本机最后一次成功上传/下载云端备份的时刻；null = 从未同步过。
  ///
  /// 用途：跨设备冲突检测。云端备份顶层带 `exportedAt`（导出时刻），若它
  /// **晚于**本机上次同步时刻，说明另一台设备在本机之后又写过云端，直接
  /// 覆盖会让对方的数据消失 —— 此时先提醒用户。
  ///
  /// 刻意**不**进备份设置白名单：它是「本机与云端的相对时间线」，
  /// 随备份迁到另一台设备会继承一台机器的时点，反而制造误报（对照：
  /// assistant_bubble_dx 同属设备绑定）。用测试锁定导出 JSON 不含该 key。
  DateTime? get lastSyncedAt {
    final raw = HiveBoxes.settings.get(_keyLastSyncedAt) as String?;
    if (raw == null) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> setLastSyncedAt(DateTime value) async {
    await HiveBoxes.settings.put(_keyLastSyncedAt, value.toIso8601String());
  }

  // ============ AI 助手悬浮球位置（设备绑定，不入备份白名单） ============

  /// 悬浮球上次停留位置 x（body 坐标系逻辑像素）；null = 未存过（默认角）。
  double? get assistantBubbleDx =>
      (HiveBoxes.settings.get(_keyAssistantBubbleDx) as num?)?.toDouble();

  Future<void> setAssistantBubbleDx(double dx) async {
    await HiveBoxes.settings.put(_keyAssistantBubbleDx, dx);
  }

  /// 悬浮球上次停留位置 y（body 坐标系逻辑像素）；null = 未存过（默认角）。
  double? get assistantBubbleDy =>
      (HiveBoxes.settings.get(_keyAssistantBubbleDy) as num?)?.toDouble();

  Future<void> setAssistantBubbleDy(double dy) async {
    await HiveBoxes.settings.put(_keyAssistantBubbleDy, dy);
  }

  // ============ 新手引导 ============

  /// 用户是否已完成新手引导。
  bool get hasOnboarded =>
      HiveBoxes.settings.get(_keyHasOnboarded, defaultValue: false) as bool;

  Future<void> setHasOnboarded(bool value) async {
    await HiveBoxes.settings.put(_keyHasOnboarded, value);
  }

  // ============ 语音识别设置 ============

  SpeechRecognitionMode get speechRecognitionMode =>
      _speechRecognitionSettings.speechRecognitionMode;
  Future<void> setSpeechRecognitionMode(SpeechRecognitionMode mode) =>
      _speechRecognitionSettings.setSpeechRecognitionMode(mode);
  bool hasSpeechRecognitionConsent(SpeechRecognitionMode mode) =>
      _speechRecognitionSettings.hasSpeechRecognitionConsent(mode);
  Future<void> approveSpeechRecognition(SpeechRecognitionMode mode) =>
      _speechRecognitionSettings.approveSpeechRecognition(mode);
  DateTime? get tencentAsrVerifiedAt =>
      _speechRecognitionSettings.tencentAsrVerifiedAt;
  Future<TencentAsrCredentials?> readTencentAsrCredentials() =>
      _speechRecognitionSettings.readTencentAsrCredentials();
  Future<SpeechRecognitionSettingsSnapshot>
  loadSpeechRecognitionSettingsSnapshot() =>
      _speechRecognitionSettings.loadSpeechRecognitionSettingsSnapshot();
  Future<SpeechRecognitionSettingsState>
  loadSpeechRecognitionSettings() async =>
      (await loadSpeechRecognitionSettingsSnapshot()).settings;
  Future<void> setTencentAsrPreferRealtime(bool value) =>
      _speechRecognitionSettings.setTencentAsrPreferRealtime(value);
  Future<void> saveTencentAsrCredentials({
    required String secretId,
    required String secretKey,
  }) => _speechRecognitionSettings.saveTencentAsrCredentials(
    secretId: secretId,
    secretKey: secretKey,
  );
  Future<void> saveTencentAsrAppId(String appId) =>
      _speechRecognitionSettings.saveTencentAsrAppId(appId);
  Future<void> markTencentAsrCredentialsVerified({
    required TencentAsrCredentials testedCredentials,
    DateTime? verifiedAt,
  }) => _speechRecognitionSettings.markTencentAsrCredentialsVerified(
    testedCredentials: testedCredentials,
    verifiedAt: verifiedAt,
  );
  Future<void> invalidateTencentAsrVerification() =>
      _speechRecognitionSettings.invalidateTencentAsrVerification();
  Future<void> deleteTencentAsrCredentials() =>
      _speechRecognitionSettings.deleteTencentAsrCredentials();

  // ============ PaddleOCR 设置 ============

  bool get paddleOcrEnabledPreference => _paddleOcrSettings.enabledPreference;
  Future<PaddleOcrSettingsSnapshot> loadPaddleOcrSettings() =>
      _paddleOcrSettings.loadSnapshot();
  Future<void> savePaddleOcrToken(String token, {PaddleOcrModel? model}) =>
      _paddleOcrSettings.saveToken(token, model: model);
  Future<void> confirmPaddleOcrExpandedConsent() =>
      _paddleOcrSettings.confirmExpandedConsent();
  Future<void> setPaddleOcrEnabled(bool enabled) =>
      _paddleOcrSettings.setEnabled(enabled);
  Future<void> deletePaddleOcrToken() => _paddleOcrSettings.deleteToken();

  // ============ WebDAV 配置 ============

  List<WebDavConfig> get webDavConfigs => webDavConfigsDetailed.configs;
  ({List<WebDavConfig> configs, int skipped}) get webDavConfigsDetailed =>
      _webDavSettings.webDavConfigsDetailed;
  Future<void> migratePlaintextWebDavCredentials() =>
      _webDavSettings.migratePlaintextWebDavCredentials();
  Future<WebDavConfig> loadWebDavConfigWithCredentials(WebDavConfig config) =>
      _webDavSettings.loadWebDavConfigWithCredentials(config);
  Future<void> saveWebDavConfig(WebDavConfig config) =>
      _webDavSettings.saveWebDavConfig(config);
  Future<void> deleteWebDavConfig(String id) =>
      _webDavSettings.deleteWebDavConfig(id);
}
