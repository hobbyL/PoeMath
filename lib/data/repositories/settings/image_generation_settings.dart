import 'dart:convert';

import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/llm_provider_config.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';

/// 生图厂商、凭据、旧配置迁移与成功候选回写；沿用看图说话数据访问队列。
class ImageGenerationSettings {
  ImageGenerationSettings(this._credentialStore);

  final SecureCredentialStore _credentialStore;
  static int _imageGenerationRevision = 0;
  int get imageGenerationRevision => _imageGenerationRevision;

  /// 当前生图配置的快照字段；待写入值覆盖现值，不修改存储。
  Map<String, Object?> generationSignatureFields([
    Map<String, Object?> changes = const {},
  ]) {
    Object? setting(String key) =>
        changes.containsKey(key) ? changes[key] : HiveBoxes.settings.get(key);
    final imageProviders =
        changes.containsKey(ImageGenerationProviderConfig.providersSettingsKey)
        ? ImageGenerationProviderConfig.decodeProviders(
            changes[ImageGenerationProviderConfig.providersSettingsKey],
          )
        : imageGenerationProviders;
    final storedImageId = setting(
      ImageGenerationProviderConfig.activeProviderSettingsKey,
    );
    final imageId = imageProviders.any((p) => p.id == storedImageId)
        ? storedImageId as String
        : imageProviders.firstOrNull?.id;
    final imageProvider = imageProviders
        .where((p) => p.id == imageId)
        .firstOrNull;
    return {
      'imageRevision': _imageGenerationRevision,
      'image': imageProvider == null
          ? null
          : ImageGenerationProviderConfig.fromProvider(imageProvider).toJson(),
      'imageProviders': ImageGenerationProviderConfig.encodeProviders(
        imageProviders,
      ),
      'imageActive': imageId,
    };
  }

  List<LlmProviderConfig> get imageGenerationProviders {
    try {
      return imageProvidersFromSettings({
            for (final key in const [
              ImageGenerationProviderConfig.providersSettingsKey,
              ImageGenerationProviderConfig.settingsKey,
            ])
              if (HiveBoxes.settings.containsKey(key))
                key: HiveBoxes.settings.get(key),
          }) ??
          const [];
    } on FormatException {
      return const [];
    }
  }

  /// 本机读取、备份导出/恢复和恢复前地址检查共用的生图配置解释器。
  static List<LlmProviderConfig>? imageProvidersFromSettings(
    Map<String, Object?> values,
  ) {
    if (values.containsKey(
      ImageGenerationProviderConfig.providersSettingsKey,
    )) {
      return ImageGenerationProviderConfig.decodeProviders(
        values[ImageGenerationProviderConfig.providersSettingsKey],
      );
    }
    final legacy = values[ImageGenerationProviderConfig.settingsKey];
    if (legacy == null) return null;
    final config = ImageGenerationProviderConfig.fromJson(legacy);
    return [
      ImageGenerationProviderConfig.normalizeProvider(
        LlmProviderConfig(
          id: SecureCredentialStore.legacyImageGenerationProviderId,
          name: config.name,
          baseUrl: config.baseUrl,
          model: config.model,
        ),
      ),
    ];
  }

  String? get imageGenerationActiveProviderId {
    final providers = imageGenerationProviders;
    if (providers.isEmpty) return null;
    final raw = HiveBoxes.settings.get(
      ImageGenerationProviderConfig.activeProviderSettingsKey,
    );
    return providers.any((provider) => provider.id == raw)
        ? raw as String
        : providers.first.id;
  }

  ImageGenerationProviderConfig? get imageGenerationProvider {
    final id = imageGenerationActiveProviderId;
    final provider = imageGenerationProviders
        .where((provider) => provider.id == id)
        .firstOrNull;
    return provider == null
        ? null
        : ImageGenerationProviderConfig.fromProvider(provider);
  }

  Future<String?> readImageGenerationApiKeyFor(String id) =>
      _credentialStore.readImageGenerationApiKeyFor(id);

  String _imageSelectionSignature() => jsonEncode({
    'revision': _imageGenerationRevision,
    'providers': ImageGenerationProviderConfig.encodeProviders(
      imageGenerationProviders,
    ),
    'active': imageGenerationActiveProviderId,
  });

  Future<ImageGenerationConfig?> readImageGenerationConfig() =>
      PictureStoryRepository.exclusive(() async {
        final signature = _imageSelectionSignature();
        final id = imageGenerationActiveProviderId;
        if (id == null) return null;
        final providers = imageGenerationProviders;
        final candidates = <ImageGenerationConfig>[];
        for (final provider in [
          providers.firstWhere((p) => p.id == id),
          ...providers.where((p) => p.id != id),
        ]) {
          try {
            final key = await readImageGenerationApiKeyFor(provider.id) ?? '';
            candidates.add(
              ImageGenerationConfig(
                provider: ImageGenerationProviderConfig.fromProvider(provider),
                apiKey: key,
                providerId: provider.id,
                models: List.unmodifiable(provider.models),
                selectionSignature: signature,
              ),
            );
          } on Object {
            if (provider.id == id) rethrow;
            AppLogger.w('备用生图配置暂时无法读取', tag: 'PictureStory');
          }
        }
        if (signature != _imageSelectionSignature()) {
          throw const FormatException('生图配置已变化，请重新开始');
        }
        final primary = candidates.first;
        return ImageGenerationConfig(
          provider: primary.provider,
          apiKey: primary.apiKey,
          providerId: primary.providerId,
          models: primary.models,
          fallbacks: List.unmodifiable(candidates.skip(1)),
          selectionSignature: signature,
        );
      });

  /// 只回写本次捕获的候选，不修改凭据；手动改动、暂停或撤销授权后旧结果失效。
  /// [captureGenerationSignature] 同步组合待写入的完整快照，不能延迟到落盘后。
  Future<String?> promoteSuccessfulImageSelection(
    ImageGenerationConfig request,
    ImageGenerationConfig successful, {
    required bool Function() isActive,
    required String Function(Map<String, Object?> changes)
    captureGenerationSignature,
    String? expectedSignature,
    void Function(String signature)? onSelectionSaving,
    void Function(String signature)? onSelectionSaved,
    void Function()? onSelectionSaveFailed,
  }) => PictureStoryRepository.exclusive(() async {
    final expected = expectedSignature ?? request.selectionSignature;
    final approved = [
      request,
      ...request.fallbacks,
    ].where((p) => p.providerId == successful.providerId).firstOrNull;
    bool current() =>
        expected != null &&
        isActive() &&
        expected == _imageSelectionSignature();
    if (!current() ||
        approved?.providerId == null ||
        approved!.apiKey != successful.apiKey ||
        approved.provider.endpoint != successful.provider.endpoint ||
        !approved.candidateModels.contains(successful.provider.model)) {
      return null;
    }
    final key = await readImageGenerationApiKeyFor(approved.providerId!);
    if (!current() || (key ?? '') != successful.apiKey) return null;
    final providers = imageGenerationProviders.toList();
    final index = providers.indexWhere((p) => p.id == successful.providerId);
    if (index < 0) return null;
    final target = providers[index];
    if (imageGenerationActiveProviderId == target.id &&
        target.model == successful.provider.model) {
      return expected;
    }
    providers[index] = LlmProviderConfig(
      id: target.id,
      name: target.name,
      baseUrl: target.baseUrl,
      model: successful.provider.model,
      models: LlmProviderConfig.normalizeModels(
        target.models,
        successful.provider.model,
      ),
    );
    final changes = <String, Object?>{
      ImageGenerationProviderConfig.providersSettingsKey:
          ImageGenerationProviderConfig.encodeProviders(providers),
      ImageGenerationProviderConfig.activeProviderSettingsKey: target.id,
    };
    final previous = {
      for (final key in changes.keys)
        key: (
          exists: HiveBoxes.settings.containsKey(key),
          value: HiveBoxes.settings.get(key),
        ),
    };
    final signature = captureGenerationSignature(changes);
    onSelectionSaving?.call(signature);
    try {
      await HiveBoxes.settings.putAll(changes);
      onSelectionSaved?.call(signature);
      if (!isActive()) throw const FormatException('生图默认选择已过期');
    } on Object {
      for (final entry in previous.entries) {
        if (entry.value.exists) {
          await HiveBoxes.settings.put(entry.key, entry.value.value);
        } else {
          await HiveBoxes.settings.delete(entry.key);
        }
      }
      onSelectionSaveFailed?.call();
      rethrow;
    }
    return _imageSelectionSignature();
  });

  Future<void> saveImageGenerationConfig({
    required ImageGenerationProviderConfig provider,
    required String apiKey,
    bool clearApiKey = false,
  }) {
    final id =
        imageGenerationActiveProviderId ??
        SecureCredentialStore.legacyImageGenerationProviderId;
    final previous = imageGenerationProviders
        .where((config) => config.id == id)
        .firstOrNull;
    return _saveImageGenerationProvider(
      provider: LlmProviderConfig(
        id: id,
        name: provider.name,
        baseUrl: provider.baseUrl,
        model: provider.model,
        models: previous?.models ?? const [],
      ),
      apiKey: apiKey,
      clearApiKey: clearApiKey,
    );
  }

  Future<void> saveImageGenerationProviderConfig({
    required String id,
    required String name,
    required String baseUrl,
    required String model,
    required String apiKey,
    List<String> models = const [],
  }) => _saveImageGenerationProvider(
    provider: LlmProviderConfig(
      id: id,
      name: name,
      baseUrl: baseUrl,
      model: model,
      models: models,
    ),
    apiKey: apiKey,
  );

  Future<void> _saveImageGenerationProvider({
    required LlmProviderConfig provider,
    required String apiKey,
    bool clearApiKey = false,
  }) {
    ParentAccessService.instance.assertAllowed();
    final value = ImageGenerationProviderConfig.normalizeProvider(provider);
    if (apiKey.length > 8192) {
      throw const FormatException('密钥过长，请检查输入');
    }
    return _changeImageGenerationProviders((undo, authorize) async {
      final providers = imageGenerationProviders.toList();
      final activeId = imageGenerationActiveProviderId;
      final index = providers.indexWhere((config) => config.id == value.id);
      final key = apiKey.trim();
      if (clearApiKey || key.isNotEmpty) {
        await _changeImageGenerationKey(
          value.id,
          clearApiKey ? null : key,
          undo,
          authorize,
        );
      }
      if (index < 0) {
        providers.add(value);
      } else {
        providers[index] = value;
      }
      await _writeImageGenerationProviders(
        providers,
        activeId ?? value.id,
        authorize,
      );
    });
  }

  Future<void> setImageGenerationActiveProvider(String id) =>
      _changeImageGenerationProviders((_, authorize) async {
        final providers = imageGenerationProviders;
        if (!providers.any((config) => config.id == id)) {
          throw ArgumentError.value(id, 'id', '生图配置不存在');
        }
        await _writeImageGenerationProviders(providers, id, authorize);
      });

  Future<void> clearImageGenerationApiKey(String id) =>
      _changeImageGenerationProviders((undo, authorize) async {
        if (!imageGenerationProviders.any((config) => config.id == id)) {
          throw const FormatException('生图配置不存在');
        }
        await _changeImageGenerationKey(id, null, undo, authorize);
      });

  Future<void> deleteImageGenerationProviderConfig(String id) =>
      _changeImageGenerationProviders((undo, authorize) async {
        final providers = imageGenerationProviders;
        if (!providers.any((config) => config.id == id)) {
          throw const FormatException('生图配置不存在');
        }
        final remaining = providers.where((config) => config.id != id).toList();
        final activeId = imageGenerationActiveProviderId;
        await _changeImageGenerationKey(id, null, undo, authorize);
        await _writeImageGenerationProviders(
          remaining,
          activeId == id ? remaining.firstOrNull?.id : activeId,
          authorize,
        );
      });

  Future<void> migrateLegacyImageGenerationConfigIfNeeded() {
    if (HiveBoxes.settings.containsKey(
          ImageGenerationProviderConfig.providersSettingsKey,
        ) ||
        imageGenerationProviders.isEmpty) {
      return Future.value();
    }
    return _changeImageGenerationProviders((_, authorize) async {
      if (HiveBoxes.settings.containsKey(
        ImageGenerationProviderConfig.providersSettingsKey,
      )) {
        return;
      }
      final providers = imageGenerationProviders;
      await _writeImageGenerationProviders(
        providers,
        providers.firstOrNull?.id,
        authorize,
      );
    });
  }

  Future<void> _changeImageGenerationKey(
    String id,
    String? key,
    List<Future<void> Function()> undo,
    void Function() authorize,
  ) async {
    final previous = await readImageGenerationApiKeyFor(id);
    authorize();
    undo.add(
      () => previous == null
          ? _credentialStore.deleteImageGenerationApiKeyFor(id)
          : _credentialStore.saveImageGenerationApiKeyFor(id, previous),
    );
    if (key == null) {
      await _credentialStore.deleteImageGenerationApiKeyFor(id);
    } else {
      await _credentialStore.saveImageGenerationApiKeyFor(id, key);
    }
    authorize();
  }

  Future<void> _writeImageGenerationProviders(
    List<LlmProviderConfig> providers,
    String? activeId,
    void Function() authorize,
  ) async {
    authorize();
    await HiveBoxes.settings.putAll({
      ImageGenerationProviderConfig.providersSettingsKey:
          ImageGenerationProviderConfig.encodeProviders(providers),
      ImageGenerationProviderConfig.activeProviderSettingsKey: activeId ?? '',
    });
    authorize();
    await HiveBoxes.settings.delete(ImageGenerationProviderConfig.settingsKey);
    authorize();
  }

  Future<void> _changeImageGenerationProviders(
    Future<void> Function(
      List<Future<void> Function()> undo,
      void Function() authorize,
    )
    work,
  ) {
    final authorize = ParentAccessService.instance.captureAuthorization();
    _imageGenerationRevision++;
    return PictureStoryRepository.exclusive(() async {
      authorize();
      const keys = [
        ImageGenerationProviderConfig.settingsKey,
        ImageGenerationProviderConfig.providersSettingsKey,
        ImageGenerationProviderConfig.activeProviderSettingsKey,
      ];
      final previous = <String, ({bool exists, Object? value})>{
        for (final key in keys)
          key: (
            exists: HiveBoxes.settings.containsKey(key),
            value: HiveBoxes.settings.get(key),
          ),
      };
      final undo = <Future<void> Function()>[
        () async {
          var failed = false;
          for (final entry in previous.entries) {
            try {
              if (entry.value.exists) {
                await HiveBoxes.settings.put(entry.key, entry.value.value);
              } else {
                await HiveBoxes.settings.delete(entry.key);
              }
            } on Object {
              failed = true;
            }
          }
          if (failed) throw const FormatException('生图配置恢复失败');
        },
      ];
      try {
        await work(undo, authorize);
        authorize();
      } on Object {
        var rollbackFailed = false;
        for (final restore in undo.reversed) {
          try {
            await restore();
          } on Object {
            rollbackFailed = true;
          }
        }
        if (rollbackFailed) {
          throw const FormatException('生图配置保存失败，请重新检查配置与密钥');
        }
        rethrow;
      }
    });
  }
}
