import 'package:poemath/core/prompts/generation_prompt_defaults.dart';
import 'package:poemath/core/prompts/picture_story_feedback_prompt.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';

/// AI 提示词覆盖与恢复默认；分阶段空串标记隔离旧版共享提示词。
class AiPromptSettings {
  // 不写入默认文本副本，升级后继续使用当前内置默认值。
  static const String _keyPoemExplainPrompt = 'llm_poem_explain_prompt';
  static const String _keyMathExplainPrompt = 'llm_math_explain_prompt';
  static const String _keyAssistantPrompt = 'llm_assistant_prompt';
  static const String _keyWordProblemGenerationPrompt =
      'llm_word_problem_prompt';
  static const String _keyPictureStoryGenerationPrompt =
      'llm_picture_story_prompt';
  static const String _keyPictureStoryImageGenerationPrompt =
      'llm_picture_story_image_prompt';
  static const String _keyPictureStoryQuestionGenerationPrompt =
      'llm_picture_story_question_prompt';

  // ============ AI 提示词（可编辑，覆盖 ?? 内置默认） ============

  /// 应用题素材选择提示词；缺失、空白或坏类型时沿用内置默认。
  String? get wordProblemGenerationPromptOverride =>
      _generationPromptOverride(_keyWordProblemGenerationPrompt);

  static const englishPhraseGenerationPromptKey = 'llm_english_phrase_prompt';

  String? get englishPhraseGenerationPromptOverride =>
      _generationPromptOverride(englishPhraseGenerationPromptKey);

  Future<void> setEnglishPhraseGenerationPrompt(String value) =>
      _setGenerationPrompt(
        englishPhraseGenerationPromptKey,
        value,
        maxLength: kEnglishPhrasePromptMaxLength,
      );

  Future<void> resetEnglishPhraseGenerationPrompt() =>
      setEnglishPhraseGenerationPrompt('');

  /// 旧版共享教学偏好，作为尚未分别设置的两阶段提示词的兼容来源。
  String? get pictureStoryGenerationPromptOverride =>
      _generationPromptOverride(_keyPictureStoryGenerationPrompt);

  static const pictureStoryFeedbackPromptKey =
      'llm_picture_story_feedback_prompt';

  String? get pictureStoryFeedbackPromptOverride =>
      _generationPromptOverride(pictureStoryFeedbackPromptKey);

  Future<void> setPictureStoryFeedbackPrompt(String value) =>
      _setGenerationPrompt(
        pictureStoryFeedbackPromptKey,
        value,
        maxLength: kPictureStoryFeedbackPromptMaxLength,
      );

  Future<void> resetPictureStoryFeedbackPrompt() =>
      setPictureStoryFeedbackPrompt('');

  /// 生图与场景规划共用图片要求；显式默认标记阻止回退到旧教学偏好。
  String? get pictureStoryImageGenerationPromptOverride {
    if (HiveBoxes.settings.containsKey(_keyPictureStoryImageGenerationPrompt)) {
      return _generationPromptOverride(_keyPictureStoryImageGenerationPrompt);
    }
    final legacy = pictureStoryGenerationPromptOverride;
    return legacy == null ? null : legacyPictureStoryImagePrompt(legacy);
  }

  /// 根据实际图片出题，独立于生图设置。
  String? get pictureStoryQuestionGenerationPromptOverride =>
      HiveBoxes.settings.containsKey(_keyPictureStoryQuestionGenerationPrompt)
      ? _generationPromptOverride(_keyPictureStoryQuestionGenerationPrompt)
      : pictureStoryGenerationPromptOverride;

  String? _generationPromptOverride(String key) {
    final raw = HiveBoxes.settings.get(key);
    return raw is String && raw.trim().isNotEmpty ? raw : null;
  }

  Future<void> setWordProblemGenerationPrompt(String value) =>
      _setGenerationPrompt(_keyWordProblemGenerationPrompt, value);

  Future<void> resetWordProblemGenerationPrompt() =>
      setWordProblemGenerationPrompt('');

  Future<void> setPictureStoryGenerationPrompt(String value) =>
      _setGenerationPrompt(_keyPictureStoryGenerationPrompt, value);

  Future<void> resetPictureStoryGenerationPrompt() =>
      setPictureStoryGenerationPrompt('');

  Future<void> setPictureStoryImageGenerationPrompt(String value) =>
      _setGenerationPrompt(
        _keyPictureStoryImageGenerationPrompt,
        value,
        keepDefaultMarker: true,
        maxLength: kPictureStoryImagePromptMaxLength,
      );

  Future<void> resetPictureStoryImageGenerationPrompt() =>
      setPictureStoryImageGenerationPrompt('');

  Future<void> setPictureStoryQuestionGenerationPrompt(String value) =>
      _setGenerationPrompt(
        _keyPictureStoryQuestionGenerationPrompt,
        value,
        keepDefaultMarker: true,
        maxLength: kPictureStoryQuestionPromptMaxLength,
      );

  Future<void> resetPictureStoryQuestionGenerationPrompt() =>
      setPictureStoryQuestionGenerationPrompt('');

  Future<void> _setGenerationPrompt(
    String key,
    String value, {
    bool keepDefaultMarker = false,
    int? maxLength,
  }) async {
    ParentAccessService.instance.assertAllowed();
    final trimmed = value.trim();
    if (maxLength != null && trimmed.runes.length > maxLength) {
      throw FormatException('提示词不能超过 $maxLength 字');
    }
    if (trimmed.isEmpty && !keepDefaultMarker) {
      await HiveBoxes.settings.delete(key);
    } else {
      await HiveBoxes.settings.put(key, trimmed);
    }
  }

  /// 诗词讲解 system prompt 用户覆盖值；null = 未自定义（用内置默认）。
  /// 空串/空白串防御性读作 null（历史脏数据不留隐患）。
  String? get poemExplainPromptOverride {
    final raw = HiveBoxes.settings.get(_keyPoemExplainPrompt) as String?;
    if (raw == null || raw.trim().isEmpty) return null;
    return raw;
  }

  /// 保存诗词讲解覆盖值；[value] trim 后为空 → 删除 key（恢复默认）。
  Future<void> setPoemExplainPrompt(String value) async {
    ParentAccessService.instance.assertAllowed();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await HiveBoxes.settings.delete(_keyPoemExplainPrompt);
      return;
    }
    await HiveBoxes.settings.put(_keyPoemExplainPrompt, trimmed);
  }

  /// 一键恢复内置默认：删除覆盖 key，运行时回落编译期常量。
  Future<void> resetPoemExplainPrompt() async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.delete(_keyPoemExplainPrompt);
  }

  /// 口算解析 system prompt 用户覆盖值；null = 未自定义（用内置默认）。
  String? get mathExplainPromptOverride {
    final raw = HiveBoxes.settings.get(_keyMathExplainPrompt) as String?;
    if (raw == null || raw.trim().isEmpty) return null;
    return raw;
  }

  /// 保存口算解析覆盖值；[value] trim 后为空 → 删除 key（恢复默认）。
  Future<void> setMathExplainPrompt(String value) async {
    ParentAccessService.instance.assertAllowed();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await HiveBoxes.settings.delete(_keyMathExplainPrompt);
      return;
    }
    await HiveBoxes.settings.put(_keyMathExplainPrompt, trimmed);
  }

  /// 一键恢复内置默认：删除覆盖 key，运行时回落编译期常量。
  Future<void> resetMathExplainPrompt() async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.delete(_keyMathExplainPrompt);
  }

  /// AI 助手 system prompt 用户覆盖值；null = 未自定义（用内置默认）。
  String? get assistantPromptOverride {
    final raw = HiveBoxes.settings.get(_keyAssistantPrompt) as String?;
    if (raw == null || raw.trim().isEmpty) return null;
    return raw;
  }

  /// 保存 AI 助手覆盖值；[value] trim 后为空 → 删除 key（恢复默认）。
  Future<void> setAssistantPrompt(String value) async {
    ParentAccessService.instance.assertAllowed();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await HiveBoxes.settings.delete(_keyAssistantPrompt);
      return;
    }
    await HiveBoxes.settings.put(_keyAssistantPrompt, trimmed);
  }

  /// 一键恢复内置默认：删除覆盖 key，运行时回落编译期常量。
  Future<void> resetAssistantPrompt() async {
    ParentAccessService.instance.assertAllowed();
    await HiveBoxes.settings.delete(_keyAssistantPrompt);
  }
}
