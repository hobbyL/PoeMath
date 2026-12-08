import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/constants/hive_keys.dart';
import 'package:poemath/core/services/llm/llm_scenario.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/settings/ai_prompt_settings.dart';
import 'package:poemath/data/repositories/settings/image_generation_settings.dart';
import 'package:poemath/data/repositories/settings/llm_settings.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();

  Future<void> wait() async {
    entered.complete();
    await release.future;
  }

  void complete() {
    if (!release.isCompleted) release.complete();
  }
}

class _Credentials extends SecureCredentialStore {
  final llm = <String, String>{};
  final image = <String, String>{};
  String? legacy;
  int legacyReads = 0;
  _Gate? legacyGate;
  _Gate? llmFailureGate;
  _Gate? imageFailureGate;

  @override
  Future<String?> readLlmApiKey() async {
    legacyReads++;
    await legacyGate?.wait();
    return legacy;
  }

  @override
  Future<void> deleteLlmApiKey() async => legacy = null;

  @override
  Future<String?> readLlmApiKeyFor(String id) async => llm[id];

  @override
  Future<void> saveLlmApiKeyFor(String id, String value) async {
    llm[id] = value;
    final gate = llmFailureGate;
    if (gate != null) {
      llmFailureGate = null;
      await gate.wait();
      throw StateError('synthetic credential write failure');
    }
  }

  @override
  Future<void> deleteLlmApiKeyFor(String id) async => llm.remove(id);

  @override
  Future<String?> readImageGenerationApiKeyFor(String id) async => image[id];

  @override
  Future<void> saveImageGenerationApiKeyFor(String id, String value) async {
    image[id] = value;
    final gate = imageFailureGate;
    if (gate != null) {
      imageFailureGate = null;
      await gate.wait();
      throw StateError('synthetic credential write failure');
    }
  }

  @override
  Future<void> deleteImageGenerationApiKeyFor(String id) async =>
      image.remove(id);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Credentials credentials;
  late SettingsRepository settings;
  late LlmSettings llm;
  late ImageGenerationSettings image;
  late AiPromptSettings prompts;

  setUp(() async {
    credentials = _Credentials();
    // 构造时没有已打开的 Box；模块只在实际操作时读取当前存储。
    settings = SettingsRepository(credentialStore: credentials);
    llm = LlmSettings(credentials);
    image = ImageGenerationSettings(credentials);
    prompts = AiPromptSettings();
    await setUpHiveForTesting();
    await unlockParentForTesting();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  Future<void> saveLlm({String key = 'fixture-llm-key'}) =>
      llm.saveLlmProviderConfig(
        id: 'language',
        name: '语言模型',
        baseUrl: 'https://llm.example.com/v1',
        model: 'model-a',
        models: ['model-a', 'model-b'],
        apiKey: key,
      );

  Future<void> saveImage({String key = 'fixture-image-key'}) =>
      image.saveImageGenerationProviderConfig(
        id: 'drawing',
        name: '生图模型',
        baseUrl: 'https://image.example.com/v1',
        model: 'image-a',
        models: ['image-a', 'image-b'],
        apiKey: key,
      );

  test('独立模块与兼容入口共享配置；重开存储后组合快照仍读取新值', () async {
    await saveLlm();
    await saveImage();
    await settings.setPictureStoryGenerationPrompt('旧共享教学偏好');
    await prompts.resetPictureStoryImageGenerationPrompt();
    expect(settings.pictureStoryImageGenerationPromptOverride, isNull);
    expect(prompts.pictureStoryQuestionGenerationPromptOverride, '旧共享教学偏好');

    // 快照读取不得触发 LLM active getter 的历史自愈写回。
    await HiveBoxes.settings.delete('llm_active_provider_id');
    final rawSignature = jsonDecode(
      settings.pictureStoryGenerationSignature,
    ) as Map<String, dynamic>;
    expect(rawSignature['active'], isNull);
    expect(HiveBoxes.settings.containsKey('llm_active_provider_id'), isFalse);
    await llm.setLlmActiveProvider('language');

    final before = settings.pictureStoryGenerationSignature;
    await HiveBoxes.settings.close();
    await HiveBoxes.meta.close();
    HiveBoxes.settings = await Hive.openBox<dynamic>(HiveKeys.settingsBox);
    HiveBoxes.meta = await Hive.openBox<dynamic>(HiveKeys.metaBox);
    await prompts.setPictureStoryQuestionGenerationPrompt('重开后的出题偏好');
    await llm.setScenarioSelection(
      LlmScenario.pictureStory,
      providerId: 'language',
      model: 'model-b',
    );

    final config = (await settings.readLlmConfigForScenario(
      LlmScenario.pictureStory,
    ))!;
    expect(config.model, 'model-b');
    expect(config.apiKey, 'fixture-llm-key');
    expect(
      (await image.readImageGenerationConfig())!.apiKey,
      'fixture-image-key',
    );
    expect((await settings.readImageGenerationConfig())!.providerId, 'drawing');
    expect(settings.pictureStoryGenerationSignature, isNot(before));
    expect(settings.pictureStoryQuestionGenerationPromptOverride, '重开后的出题偏好');
    expect(settings.pictureStoryImageGenerationPromptOverride, isNull);
    expect(HiveBoxes.settings.get('llm_picture_story_image_prompt'), '');
    expect(HiveBoxes.settings.values.toString(), isNot(contains('fixture-')));
  });

  test('LLM 模块保存期间所有入口共享 pending 和版本，失败回滚也使旧请求失效', () async {
    await saveLlm();
    final request = (await settings.readLlmConfigForScenario(
      LlmScenario.pictureStory,
    ))!;
    final original = settings.pictureStoryLlmSelectionSignature;
    final gate = credentials.llmFailureGate = _Gate();
    addTearDown(gate.complete);
    final rejected = expectLater(
      saveLlm(key: 'fixture-replacement-key'),
      throwsStateError,
    );
    await gate.entered.future;
    expect(settings.hasPendingLlmSave, isTrue);
    expect(LlmSettings(credentials).hasPendingLlmSave, isTrue);
    expect(settings.pictureStoryLlmSelectionSignature, isNot(original));
    gate.complete();
    await rejected;

    expect(llm.hasPendingLlmSave, isFalse);
    expect(settings.hasPendingLlmSave, isFalse);
    expect(await settings.readLlmApiKeyFor('language'), 'fixture-llm-key');
    expect(
      await settings.promoteSuccessfulLlmModel(
        request,
        'model-b',
        isActive: () => true,
      ),
      isFalse,
    );

    final fresh = (await settings.readLlmConfigForScenario(
      LlmScenario.pictureStory,
    ))!;
    String? accepted;
    expect(
      await settings.promoteSuccessfulLlmSelection(
        fresh,
        fresh.withModel('model-b'),
        isActive: () => true,
        onSelectionSaved: (value) => accepted = value,
      ),
      isTrue,
    );
    expect(accepted, settings.pictureStoryGenerationSignature);
    expect(llm.llmProviders.single.model, 'model-b');
  });

  test('生图模块写入版本跨入口共享，失败补偿后旧选择仍失效且新请求可成功', () async {
    await saveImage();
    final request = (await settings.readImageGenerationConfig())!;
    final revision = settings.imageGenerationRevision;
    final gate = credentials.imageFailureGate = _Gate();
    addTearDown(gate.complete);
    final rejected = expectLater(
      saveImage(key: 'fixture-replacement-key'),
      throwsStateError,
    );
    await gate.entered.future;
    expect(settings.imageGenerationRevision, revision + 1);
    expect(
      ImageGenerationSettings(credentials).imageGenerationRevision,
      revision + 1,
    );
    gate.complete();
    await rejected;

    expect(
      await settings.readImageGenerationApiKeyFor('drawing'),
      'fixture-image-key',
    );
    expect(
      await settings.promoteSuccessfulImageSelection(
        request,
        request.withModel('image-b'),
        isActive: () => true,
      ),
      isNull,
    );
    final fresh = (await settings.readImageGenerationConfig())!;
    var accepted = settings.pictureStoryGenerationSignature;
    final saved = await settings.promoteSuccessfulImageSelection(
      fresh,
      fresh.withModel('image-b'),
      isActive: () => accepted == settings.pictureStoryGenerationSignature,
      onSelectionSaved: (value) => accepted = value,
    );
    expect(saved, isNotNull);
    expect(accepted, settings.pictureStoryGenerationSignature);
    expect(image.imageGenerationProvider!.model, 'image-b');
  });

  test('旧 LLM 迁移通过兼容入口复用 Future，跨模块并发不产生重复配置或孤儿密钥', () async {
    await HiveBoxes.settings.putAll({
      'llm_base_url': 'https://legacy.example.com/v1',
      'llm_model': 'legacy-model',
      'llm_provider_name': '旧配置',
    });
    credentials.legacy = 'fixture-legacy-key';
    final gate = credentials.legacyGate = _Gate();
    addTearDown(gate.complete);
    final first = settings.migrateLegacyLlmConfigIfNeeded();
    final repeated = settings.migrateLegacyLlmConfigIfNeeded();
    expect(identical(first, repeated), isTrue);
    await gate.entered.future;
    final independent = llm.migrateLegacyLlmConfigIfNeeded();
    gate.complete();
    await Future.wait([first, repeated, independent]);

    expect(credentials.legacyReads, 1);
    expect(credentials.legacy, isNull);
    final provider = settings.llmProviders.single;
    expect(llm.llmProviders.single.id, provider.id);
    expect(credentials.llm, {provider.id: 'fixture-legacy-key'});
    final feedback = (await llm.readLlmConfigForScenario(
      LlmScenario.pictureStoryFeedback,
    ))!;
    expect(feedback.selection!.providerId, provider.id);
    expect(
      settings.providerIdForScenario(LlmScenario.pictureStoryFeedback),
      provider.id,
    );
    expect(feedback.apiKey, 'fixture-legacy-key');
    expect(HiveBoxes.settings.containsKey('llm_base_url'), isFalse);
  });
}
