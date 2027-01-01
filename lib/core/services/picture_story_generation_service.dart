import 'dart:convert';
import 'dart:math';

import 'package:hive/hive.dart';
import 'package:poemath/core/prompts/generation_prompt_defaults.dart';
import 'package:poemath/core/services/cache_activity.dart';
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/image_generation_client.dart';
import 'package:poemath/core/services/llm/chat_completion.dart';
import 'package:poemath/core/services/llm/chat_message.dart';
import 'package:poemath/core/services/llm/llm_client.dart';
import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_models.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/picture_story_image_service.dart';
import 'package:poemath/core/services/picture_story_scene_directions.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/picture_story_editor_draft.dart';
import 'package:poemath/data/models/picture_story_generation_draft.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';

class PictureStoryPublicationCleanupException implements Exception {
  const PictureStoryPublicationCleanupException(this.count);
  final int count;
  @override
  String toString() => '已入库 $count 道题，草稿暂未清理；再次确认不会重复添加';
}

/// 只有在家长授权时才能取得编辑会话；后续原始输入可保存在原草稿中。
class PictureStoryGenerationEditSession {
  const PictureStoryGenerationEditSession._(this.batchId, this.candidate);
  final String batchId;
  final PictureStoryGenerationCandidate candidate;
}

class _GenerationRun {
  _GenerationRun(this.llm);
  final LlmClient llm;
  ImageGenerationClient? images;
  bool cancelled = false;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    llm.close();
    images?.close();
  }
}

/// 每个孩子独立暂存。单题直接按要求生图；多题先规划不同场景。
/// 图片保存后再基于实际画面出题。
/// 候选与单次请求双重归属校验，迟到结果只能更新原草稿，不能自动发布。
class PictureStoryGenerationService {
  PictureStoryGenerationService({
    Box<dynamic>? settings,
    PictureStoryImageService? images,
    PictureStoryRepository? repository,
    LlmClient Function(bool Function() isActive)? llmFactory,
    ImageGenerationClient Function(bool Function() isActive)? imageFactory,
    void Function()? authorize,
  }) : _settingsOverride = settings,
       _images = images ?? PictureStoryImageService.instance,
       _repositoryOverride = repository,
       _llmFactory =
           llmFactory ??
           ((active) =>
               LlmClient(isActive: active, chatTimeout: requestTimeout)),
       _imageFactory =
           imageFactory ??
           ((active) => ImageGenerationClient(isActive: active)),
       _authorize = authorize ?? ParentAccessService.instance.assertAllowed;

  static const draftSuffix = PictureStoryGenerationDraft.storageSuffix;
  // 实测场景规划常需 80 秒以上，普通对话的 90 秒预算容易提前截断。
  // 仅用于出题，保持整次请求有上限，暂停仍通过 client.close 立即取消。
  static const requestTimeout = Duration(seconds: 180);
  static Future<void> _operations = Future<void>.value();
  static final Map<String, _GenerationRun> _runs = {};
  final Box<dynamic>? _settingsOverride;
  final PictureStoryImageService _images;
  final PictureStoryRepository? _repositoryOverride;
  final LlmClient Function(bool Function()) _llmFactory;
  final ImageGenerationClient Function(bool Function()) _imageFactory;
  final void Function() _authorize;
  Box<dynamic> get _settings => _settingsOverride ?? HiveBoxes.settings;
  late final AiGenerationRotationRepository _rotation =
      AiGenerationRotationRepository(settings: _settings);
  PictureStoryRepository get _repository =>
      _repositoryOverride ?? PictureStoryRepository(images: _images);
  static String keyFor(String profileId) => '$profileId$draftSuffix';
  static String _id(String prefix) =>
      '$prefix-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32).toRadixString(16)}';

  static Future<T> _serial<T>(Future<T> Function() operation) {
    final result = _operations.then((_) => operation());
    _operations = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  PictureStoryGenerationDraft? readDraft(String profileId) {
    final key = keyFor(profileId);
    if (!_settings.containsKey(key)) return null;
    final draft = PictureStoryGenerationDraft.fromJson(_settings.get(key));
    if (draft.profileId != profileId) {
      throw const FormatException('生成草稿的孩子档案不匹配');
    }
    return draft;
  }

  bool isRunning(String profileId) => _runs.containsKey(profileId);
  void pause(String profileId) => _runs[profileId]?.cancel();

  Future<PictureStoryGenerationDraft> createDraft(
    PictureStoryGenerationOptions options,
  ) {
    _authorize();
    options.validate();
    final profile = ProfileScope.currentId;
    final revision = ProfileScope.revision;
    return _serial(() async {
      _checkScope(profile, revision);
      if (readDraft(profile) != null || isRunning(profile)) {
        throw const FormatException('请先处理或放弃当前生成草稿');
      }
      final draft = PictureStoryGenerationDraft(
        id: _id('batch'),
        profileId: profile,
        options: options,
        candidates: [],
      );
      await _settings.put(keyFor(profile), draft.encode());
      return draft;
    });
  }

  Future<void> discardDraft(PictureStoryGenerationDraft draft) {
    _authorize();
    final revision = ProfileScope.revision;
    pause(draft.profileId);
    return _serial(() async {
      _checkScope(draft.profileId, revision);
      if (readDraft(draft.profileId)?.id == draft.id) {
        await _settings.delete(keyFor(draft.profileId));
      }
    });
  }

  void _checkScope(String profile, int revision) {
    _authorize();
    if (profile != ProfileScope.currentId ||
        revision != ProfileScope.revision) {
      throw const FormatException('孩子档案已切换，请重新打开题库');
    }
  }

  Future<bool> _update(
    PictureStoryGenerationDraft owner,
    PictureStoryGenerationCandidate candidate, {
    required String expectedRequest,
    void Function()? check,
  }) => _serial(() async {
    check?.call();
    final saved = readDraft(owner.profileId);
    if (saved == null || saved.id != owner.id) return false;
    final index = saved.candidates.indexWhere((c) => c.id == candidate.id);
    if (index < 0 ||
        saved.candidates[index].requestId != expectedRequest ||
        saved.candidates[index].stage ==
            PictureStoryGenerationStage.published) {
      return false;
    }
    final items = [...saved.candidates];
    // 保留独立的家长勾选，异步结果不把选择恢复成请求开始时的值。
    items[index] = candidate.copyWith(selected: items[index].selected);
    await _settings.put(
      keyFor(owner.profileId),
      saved.copyWith(items).encode(),
    );
    return true;
  });

  Future<void> run({
    required PictureStoryGenerationDraft draft,
    required LlmConfig config,
    required ImageGenerationConfig imageConfig,
    required bool Function() isActive,
    void Function()? onChanged,
    void Function(int attempt)? onPlanningAttempt,
    void Function(String signature)? onLlmSelectionSaving,
    void Function(String signature)? onLlmSelectionSaved,
    void Function()? onLlmSelectionSaveFailed,
    void Function(int index, int attempt)? onImageAttempt,
    void Function(int index, int attempt)? onCaptionAttempt,
    Future<void> Function(
      ImageGenerationConfig successful, {
      void Function(String signature)? onSelectionSaving,
      void Function()? onSelectionSaveFailed,
    })?
    onImageSuccess,
    String? candidateId,
    String? reuseImageId,
    bool regenerateImage = false,
    String? imagePromptOverride,
    String? questionPromptOverride,
  }) async {
    final profile = draft.profileId;
    final revision = ProfileScope.revision;
    _checkScope(profile, revision);
    if (!isActive()) throw const ImageGenerationCancelled();
    if (isRunning(profile)) throw const FormatException('上一轮生成正在停止，请稍后重试');
    if (reuseImageId != null && (candidateId == null || regenerateImage)) {
      throw const FormatException('重试出题必须指定已有题图');
    }
    if (![config, ...config.fallbacks].any((c) => c.supportsVision)) {
      throw const FormatException('请为看图说话出题配置支持看图的大模型');
    }
    if (reuseImageId == null &&
        (imagePromptOverride?.trim().runes.length ?? 0) >
            kPictureStoryImagePromptMaxLength) {
      throw const ImageGenerationException('生图提示词过长，请缩短后重试');
    }
    if ((questionPromptOverride?.trim().runes.length ?? 0) >
        kPictureStoryQuestionPromptMaxLength) {
      throw const FormatException('看图出题提示词过长，请缩短后重试');
    }
    final planningPrompt = buildPictureStoryPlanningPrompt(imagePromptOverride);
    final questionPrompt = buildPictureStoryQuestionPrompt(
      questionPromptOverride,
    );
    late final _GenerationRun run;
    bool active() {
      if (run.cancelled ||
          !isActive() ||
          ProfileScope.currentId != profile ||
          ProfileScope.revision != revision) {
        return false;
      }
      try {
        _authorize();
      } on Object {
        return false;
      }
      final saved = readDraft(profile);
      return saved?.id == draft.id;
    }

    run = _GenerationRun(_llmFactory(active));
    _runs[profile] = run;
    void check() {
      if (!active()) throw const ImageGenerationCancelled();
    }

    void changed() {
      if (isActive()) onChanged?.call();
    }

    // 并行请求共享同一批的模型回退状态，只有默认模型的回写需要串行。
    var selectionWrites = Future<void>.value();
    Future<void> saveSelection(Future<void> Function() save) {
      final write = selectionWrites.then((_) async {
        check();
        await save();
      });
      selectionWrites = write.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      return write;
    }

    Future<void> acceptCompletion(ChatCompletion completion) => saveSelection(
      () => run.llm.acceptCompletion(
        completion,
        onSelectionSaving: onLlmSelectionSaving,
        onSelectionSaved: (signature) {
          onLlmSelectionSaved?.call(signature);
        },
        onSelectionSaveFailed: onLlmSelectionSaveFailed,
      ),
    );

    try {
      check();
      var saved = readDraft(profile)!;
      if (reuseImageId != null) {
        final target = saved.candidates
            .where((candidate) => candidate.id == candidateId)
            .firstOrNull;
        if (target?.edit.image?.value != reuseImageId) {
          throw const FormatException('题图已变化，请重新打开草稿后重试出题');
        }
      }
      if (saved.candidates.isEmpty) {
        check();
        final rotationStart = await _rotation.reservePictureStoryPositions(
          profileId: profile,
          count: saved.options.count,
        );
        check();
        final sceneDirections = PictureStorySceneDirections.reserve(
          themes: saved.options.themes,
          cursor: rotationStart,
          count: saved.options.count,
        );
        final items = await _plan(
          saved,
          config,
          run.llm,
          planningPrompt,
          sceneDirections: sceneDirections,
          acceptCompletion: acceptCompletion,
          onAttempt: onPlanningAttempt,
        );
        final directedItems = [
          for (var index = 0; index < items.length; index++)
            if (saved.options.count == 1 &&
                items[index].sceneDirectionId == null)
              items[index].copyWith(sceneDirectionId: sceneDirections[index].id)
            else
              items[index],
        ];
        check();
        await _serial(() async {
          final current = readDraft(profile);
          check();
          if (current?.id == saved.id && current!.candidates.isEmpty) {
            await _settings.put(
              keyFor(profile),
              current.copyWith(directedItems).encode(),
            );
          }
        });
        saved = readDraft(profile)!;
        changed();
      }
      final pending = [
        for (final original in saved.candidates)
          if ((candidateId == null || original.id == candidateId) &&
              original.stage != PictureStoryGenerationStage.published &&
              (regenerateImage ||
                  (original.stage != PictureStoryGenerationStage.needsEditing &&
                      !original.isReady)))
            original,
      ];

      Future<void> processCandidate(
        PictureStoryGenerationCandidate original,
      ) async {
        check();
        var item = original.copyWith(
          requestId: _id('request'),
          clearError: true,
        );
        if (regenerateImage) {
          item = item.copyWith(
            edit: PictureStoryEditorDraft.create(
              id: item.id,
              profileId: profile,
            ).copyWith(level: saved.options.level),
            stage: PictureStoryGenerationStage.planned,
          );
        }
        if (!await _update(
          saved,
          item,
          expectedRequest: original.requestId,
          check: check,
        )) {
          throw const ImageGenerationCancelled();
        }
        final requestId = item.requestId;
        bool candidateActive() {
          if (!active()) return false;
          final current = readDraft(profile);
          return current?.id == saved.id &&
              current?.candidates.any(
                    (candidate) =>
                        candidate.id == item.id &&
                        candidate.requestId == requestId,
                  ) ==
                  true;
        }

        void candidateCheck() {
          if (!candidateActive()) throw const ImageGenerationCancelled();
        }

        final workerImages = item.edit.image == null
            ? (run.images ??= _imageFactory(active))
            : null;
        try {
          if (item.edit.image == null) {
            item = item.copyWith(
              stage: PictureStoryGenerationStage.generatingImage,
            );
            await _update(
              saved,
              item,
              expectedRequest: item.requestId,
              check: candidateCheck,
            );
            changed();
            candidateCheck();
            final bytes = await workerImages!.generate(
              config: imageConfig,
              validate: (bytes) async {
                await PictureStoryImageService.normalizePreview(bytes);
              },
              onAttempt: (attempt) => onImageAttempt?.call(
                saved.candidates.indexWhere((c) => c.id == item.id),
                attempt,
              ),
              onSuccess: onImageSuccess == null
                  ? null
                  : (successful) => saveSelection(
                      () => onImageSuccess(
                        successful,
                        onSelectionSaving: onLlmSelectionSaving,
                        onSelectionSaveFailed: onLlmSelectionSaveFailed,
                      ),
                    ),
              prompt: _buildImagePrompt(
                item,
                imagePromptOverride,
                themes: saved.options.themes,
              ),
            );
            await CacheActivity.use(
              TemporaryCacheKind.pictureStoryImages,
              () async {
                final image = await _images.importBytes(bytes);
                item = item.copyWith(
                  edit: item.edit.copyWith(image: image),
                  stage: PictureStoryGenerationStage.imageReady,
                );
                // 租约持续到引用落盘，清理不能插入图片发布与草稿保存之间。
                // 家长锁定或档案切换后，已经返回的图片仍要留在原草稿，避免重试重画。
                if (!await _update(
                  saved,
                  item,
                  expectedRequest: item.requestId,
                )) {
                  throw const ImageGenerationCancelled();
                }
              },
            );
            changed();
          }
          candidateCheck();
          item = item.copyWith(
            stage: PictureStoryGenerationStage.generatingText,
          );
          await _update(
            saved,
            item,
            expectedRequest: item.requestId,
            check: candidateCheck,
          );
          changed();
          final edit = await _describe(
            item,
            saved.options.level,
            config,
            run.llm,
            questionPrompt,
            check: candidateCheck,
            acceptCompletion: acceptCompletion,
            onAttempt: (attempt) => onCaptionAttempt?.call(
              saved.candidates.indexWhere((c) => c.id == item.id),
              attempt,
            ),
          );
          candidateCheck();
          item = item.copyWith(
            edit: edit,
            stage: PictureStoryGenerationStage.ready,
            clearError: true,
          );
          if (!await _update(
            saved,
            item,
            expectedRequest: item.requestId,
            check: candidateCheck,
          )) {
            throw const ImageGenerationCancelled();
          }
          changed();
        } on Object catch (error) {
          final stopped = !candidateActive();
          if (!stopped) {
            AppLogger.w(
              '生成未完成：${item.stage.name}，${error.runtimeType}',
              tag: 'PictureStory',
            );
            // 先中止其他请求，再等待失败检查点落盘。
            if (error is CloudQuotaExceededException ||
                error is ImageGenerationException ||
                error is LlmHostLookupError ||
                error is LlmRateLimitError ||
                error is LlmAuthError) {
              run.cancel();
            }
          }
          item = item.copyWith(
            stage: stopped
                ? (item.edit.image == null
                      ? PictureStoryGenerationStage.planned
                      : PictureStoryGenerationStage.imageReady)
                : PictureStoryGenerationStage.failed,
            error: stopped ? '生成已暂停，可继续未完成的步骤' : _message(error),
          );
          await _update(saved, item, expectedRequest: item.requestId);
          changed();
        }
      }

      await Future.wait([
        for (final original in pending) processCandidate(original),
      ]);
    } finally {
      run.cancel();
      if (identical(_runs[profile], run)) _runs.remove(profile);
      changed();
    }
  }

  static Object? _json(String? content) {
    var text = content?.trim() ?? '';
    if (text.startsWith('```') && text.endsWith('```')) {
      final firstLine = text.indexOf('\n');
      if (firstLine >= 0) {
        text = text.substring(firstLine + 1, text.length - 3).trim();
      }
    }
    return jsonDecode(text);
  }

  static String _buildImagePrompt(
    PictureStoryGenerationCandidate candidate,
    String? promptOverride, {
    required List<String> themes,
  }) {
    final base = buildPictureStoryImagePrompt(
      candidate.imagePrompt,
      promptOverride: promptOverride,
    );
    final id = candidate.sceneDirectionId;
    if (id == null) return base;
    final direction = PictureStorySceneDirections.find(id);
    if (direction == null || !themes.contains(direction.theme)) {
      throw const FormatException('生成草稿中的场景方向无效，请重新规划');
    }
    return appendPictureStorySceneDirection(base, direction.imageInstruction);
  }

  Future<List<PictureStoryGenerationCandidate>> _plan(
    PictureStoryGenerationDraft draft,
    LlmConfig config,
    LlmClient client,
    String systemPrompt, {
    required List<PictureStorySceneDirection> sceneDirections,
    required Future<void> Function(ChatCompletion completion) acceptCompletion,
    void Function(int attempt)? onAttempt,
  }) async {
    // 单题无需跨题去重，生图模型可以直接理解主题和补充要求。
    // 保存同样的候选检查点，后续暂停、重试、看图和家长确认保持一致。
    if (draft.options.count == 1) {
      return [
        _candidateFor(
          draft,
          '主题：${draft.options.themes.join('、')}\n'
          '难度：${draft.options.level.label}\n'
          '补充要求：${draft.options.requirements}',
        ),
      ];
    }
    return client.trackSuccessfulOperation(
      () => _planMultiple(
        draft,
        config,
        client,
        systemPrompt,
        sceneDirections: sceneDirections,
        acceptCompletion: acceptCompletion,
        onAttempt: onAttempt,
      ),
    );
  }

  Future<List<PictureStoryGenerationCandidate>> _planMultiple(
    PictureStoryGenerationDraft draft,
    LlmConfig config,
    LlmClient client,
    String systemPrompt, {
    required List<PictureStorySceneDirection> sceneDirections,
    required Future<void> Function(ChatCompletion completion) acceptCompletion,
    void Function(int attempt)? onAttempt,
  }) async {
    final timer = Stopwatch()..start();
    final items = <PictureStoryGenerationCandidate>[];
    var attempt = 0;
    // 多题回复可能缺项或包裹在 scenes 中；仅允许一次有界补全，不重复生图。
    for (var round = 0; round < 2; round++) {
      String? problem;
      Never invalidPlan(String message) {
        problem = message;
        throw FormatException(message);
      }

      final remaining = draft.options.count - items.length;
      final usedDirectionIds = {
        for (final item in items)
          if (item.sceneDirectionId != null) item.sceneDirectionId!,
      };
      final remainingDirections = [
        for (final direction in sceneDirections)
          if (!usedDirectionIds.contains(direction.id)) direction,
      ];
      late List<PictureStoryGenerationCandidate> planned;
      try {
        final response = await client.chatComplete(
          config: config,
          systemPrompt: systemPrompt,
          stream: true,
          retryWithoutStreaming: true,
          messages: [
            ChatMessage(
              role: ChatRole.user,
              content: jsonEncode({
                'instruction': '严格生成 $remaining 个不同的单图场景，每个方向各使用一次。',
                'difficulty': draft.options.level.label,
                'themes': draft.options.themes,
                'requirements': draft.options.requirements,
                'directionCandidates': [
                  for (final direction in remainingDirections)
                    {
                      'directionId': direction.id,
                      'setting': direction.setting,
                      'event': direction.event,
                      'action': direction.action,
                      'composition': direction.composition,
                    },
                ],
                'alreadyPlannedSceneDescriptions': [
                  for (final item in items) item.imagePrompt,
                ],
                if (round > 0)
                  'repairInstruction': '请补全上一次规划，确保数量、JSON 格式与字段符合要求。',
              }),
            ),
          ],
          maxTokens: min(8192, 512 + remaining * 2200),
          onAttempt: (_) => onAttempt?.call(++attempt),
          validate: (response) {
            final Object? decoded;
            try {
              decoded = _json(response.content);
            } on FormatException {
              invalidPlan('场景规划未返回完整 JSON');
            }
            final data = decoded is Map ? decoded['scenes'] : decoded;
            if (data is! List || data.isEmpty || data.length > remaining) {
              invalidPlan('场景规划数量不完整，需要 $remaining 个场景');
            }
            try {
              planned = [
                for (final value in data)
                  _plannedCandidate(value, draft, remainingDirections),
              ];
            } on FormatException {
              invalidPlan('场景描述缺失或过长');
            }
            final descriptions = <String>{
              for (final item in items)
                _normalizedSceneDescription(item.imagePrompt),
            };
            final sceneIds = {...usedDirectionIds};
            for (final item in planned) {
              if (!sceneIds.add(item.sceneDirectionId!) ||
                  !descriptions.add(
                    _normalizedSceneDescription(item.imagePrompt),
                  )) {
                invalidPlan('场景规划存在重复，请生成不同场景');
              }
            }
            planned.sort(
              (a, b) => remainingDirections
                  .indexWhere((direction) => direction.id == a.sceneDirectionId)
                  .compareTo(
                    remainingDirections.indexWhere(
                      (direction) => direction.id == b.sceneDirectionId,
                    ),
                  ),
            );
          },
        );
        items.addAll(planned);
        if (items.length != draft.options.count) continue;
        await acceptCompletion(response);
        break;
      } on LlmResponseFormatError catch (error) {
        // 传输层已完成模型回退；保留截断或请求限制的明确错误。
        if (problem == null || !error.retryable) rethrow;
        if (round == 1) {
          throw LlmResponseFormatError('$problem，请重试或切换模型');
        }
      }
    }
    if (items.length != draft.options.count) {
      throw LlmResponseFormatError(
        '场景规划只完成 ${items.length}/${draft.options.count} 题，请重试',
      );
    }
    AppLogger.d(
      '场景规划完成：${timer.elapsedMilliseconds}ms，${items.length} 道',
      tag: 'PictureStory',
    );
    return items;
  }

  static PictureStoryGenerationCandidate _plannedCandidate(
    Object? value,
    PictureStoryGenerationDraft draft,
    List<PictureStorySceneDirection> directions,
  ) {
    if (value is! Map ||
        value.length != 2 ||
        value['directionId'] is! String ||
        !directions.any((direction) => direction.id == value['directionId']) ||
        value['imagePrompt'] is! String ||
        (value['imagePrompt'] as String).trim().isEmpty ||
        (value['imagePrompt'] as String).runes.length >
            kPictureStorySceneDescriptionMaxLength) {
      throw const FormatException('场景规划内容无效，请重新生成');
    }
    return _candidateFor(
      draft,
      (value['imagePrompt'] as String).trim(),
      sceneDirectionId: value['directionId'] as String,
    );
  }

  static String _normalizedSceneDescription(String value) =>
      value.toLowerCase().replaceAll(RegExp(r'[\s，。！？、；：,.!?;:]'), '');

  static PictureStoryGenerationCandidate _candidateFor(
    PictureStoryGenerationDraft draft,
    String imagePrompt, {
    String? sceneDirectionId,
  }) => PictureStoryGenerationCandidate(
    edit: PictureStoryEditorDraft.create(
      id: _id('local'),
      profileId: draft.profileId,
    ).copyWith(level: draft.options.level),
    imagePrompt: imagePrompt,
    requestId: _id('request'),
    sceneDirectionId: sceneDirectionId,
  );

  Future<PictureStoryEditorDraft> _describe(
    PictureStoryGenerationCandidate item,
    PictureStoryLevel level,
    LlmConfig config,
    LlmClient client,
    String systemPrompt, {
    required void Function() check,
    required Future<void> Function(ChatCompletion completion) acceptCompletion,
    void Function(int attempt)? onAttempt,
  }) async {
    return client.trackSuccessfulOperation(() async {
      final timer = Stopwatch()..start();
      final bytes = await _images.readForVision(item.edit.image!.value);
      check();
      AppLogger.d(
        '看图上传准备：${timer.elapsedMilliseconds}ms，${bytes.length} bytes',
        tag: 'PictureStory',
      );
      timer.reset();
      final text =
          '观察这张实际图片，为${level.label}难度编写看图说话练习。'
          '不要以原始生图描述作为画面事实。';
      late PictureStoryEditorDraft edit;
      final response = await client.chatComplete(
        config: config,
        requiresVision: true,
        systemPrompt: systemPrompt,
        stream: true,
        retryWithoutStreaming: true,
        messages: [
          ChatMessage(
            role: ChatRole.user,
            content: text,
            contentParts: [
              {'type': 'text', 'text': text},
              {
                'type': 'image_url',
                'image_url': {
                  'url': 'data:image/png;base64,${base64Encode(bytes)}',
                },
              },
            ],
          ),
        ],
        maxTokens: 3000,
        onAttempt: onAttempt,
        validate: (response) {
          edit = _parseDescription(item, level, response.content);
        },
      );
      AppLogger.d('看图出题响应：${timer.elapsedMilliseconds}ms', tag: 'PictureStory');
      check();
      await acceptCompletion(response);
      return edit;
    });
  }

  static PictureStoryEditorDraft _parseDescription(
    PictureStoryGenerationCandidate item,
    PictureStoryLevel level,
    String? content,
  ) {
    final value = _json(content);
    if (value is! Map) throw const FormatException('看图出题内容无效');
    String string(String key, {bool optional = false}) {
      final raw = value[key];
      if (optional && raw == null) return '';
      if (raw is! String) throw const FormatException('看图出题字段无效');
      return raw;
    }

    List<String> lines(String key, {bool optional = false}) {
      final raw = value[key];
      if (optional && raw == null) return [];
      if (raw is! List || raw.any((v) => v is! String)) {
        throw const FormatException('看图出题字段无效');
      }
      return raw.cast<String>();
    }

    List<PictureStoryLocalEvaluationFact> localFacts() {
      final raw = value['localEvaluationFacts'];
      if (raw is! List || raw.isEmpty || raw.length > 8) {
        throw const FormatException('看图出题缺少本地验收事实');
      }
      return raw
          .map(PictureStoryLocalEvaluationFact.fromJson)
          .toList(growable: false);
    }

    final prompt = PictureStoryPrompt(
      id: item.id,
      title: string('title'),
      level: level,
      theme: string('theme', optional: true),
      sceneFacts: lines('sceneFacts'),
      questions: lines('questions'),
      goals: lines('goals', optional: true),
      reference: string('reference', optional: true),
      localEvaluationFacts: localFacts(),
      illustration: '',
      imageId: item.edit.image!.value,
    ).normalized();
    if (prompt.sceneFacts.length < 3 ||
        prompt.localEvaluationFacts.length != prompt.sceneFacts.length ||
        prompt.localEvaluationFacts.isEmpty) {
      throw const FormatException('看图出题未提供足够的本地验收依据');
    }
    final populated = PictureStoryEditorDraft.create(
      id: item.id,
      profileId: item.edit.profileId,
      original: prompt,
    );
    final edit = PictureStoryEditorDraft(
      id: item.id,
      profileId: item.edit.profileId,
      level: prompt.level,
      image: prompt.image,
      fields: populated.fields,
      localEvaluationSceneFacts: prompt.sceneFacts,
      localEvaluationFacts: prompt.localEvaluationFacts,
    );
    // 编辑器按换行保存列表，连同最终落盘结构一起校验后才接受模型。
    edit.toPrompt();
    return edit;
  }

  Future<void> setSelected(
    PictureStoryGenerationDraft draft,
    String id,
    bool selected,
  ) {
    _authorize();
    final revision = ProfileScope.revision;
    return _serial(() async {
      _checkScope(draft.profileId, revision);
      final saved = readDraft(draft.profileId);
      if (saved?.id != draft.id) throw const FormatException('生成草稿已变化');
      final items = [
        for (final c in saved!.candidates)
          c.id == id ? c.copyWith(selected: selected) : c,
      ];
      await _settings.put(
        keyFor(draft.profileId),
        saved.copyWith(items).encode(),
      );
    });
  }

  Future<PictureStoryGenerationEditSession> beginEdit(
    PictureStoryGenerationDraft draft,
    String id,
  ) async {
    _authorize();
    final revision = ProfileScope.revision;
    _checkScope(draft.profileId, revision);
    if (isRunning(draft.profileId)) throw const FormatException('请先暂停生成再编辑');
    final item = readDraft(draft.profileId)?.candidates
        .where((c) => c.id == id)
        .firstOrNull;
    if (item == null ||
        item.edit.image == null ||
        item.stage == PictureStoryGenerationStage.published) {
      throw const FormatException('请先生成图片');
    }
    final next = item.copyWith(requestId: _id('edit'));
    if (!await _update(
      draft,
      next,
      expectedRequest: item.requestId,
      check: () => _checkScope(draft.profileId, revision),
    )) {
      throw const FormatException('草稿已变化，请重新打开');
    }
    return PictureStoryGenerationEditSession._(draft.id, next);
  }

  PictureStoryEditorDraft? readEdit(PictureStoryGenerationEditSession session) {
    final saved = readDraft(session.candidate.edit.profileId);
    if (saved?.id != session.batchId) return null;
    return saved!.candidates
        .where(
          (c) =>
              c.id == session.candidate.id &&
              c.requestId == session.candidate.requestId &&
              c.stage != PictureStoryGenerationStage.published,
        )
        .firstOrNull
        ?.edit;
  }

  Future<void> saveEdit(
    PictureStoryGenerationEditSession session,
    PictureStoryEditorDraft edit,
  ) async {
    final owner = session.candidate;
    if (edit.id != owner.id ||
        edit.profileId != owner.edit.profileId ||
        edit.image != owner.edit.image ||
        edit.original != null) {
      throw const FormatException('编辑内容归属不匹配');
    }
    var stage = PictureStoryGenerationStage.ready;
    try {
      edit.toPrompt();
    } on FormatException {
      stage = PictureStoryGenerationStage.needsEditing;
    }
    final draft = readDraft(edit.profileId);
    if (draft == null ||
        draft.id != session.batchId ||
        !await _update(
          draft,
          owner.copyWith(edit: edit, stage: stage, clearError: true),
          expectedRequest: owner.requestId,
        )) {
      throw const FormatException('生成草稿已变化，修改未保存');
    }
  }

  Future<int> publish(
    PictureStoryGenerationDraft draft, {
    required void Function() check,
  }) async {
    _authorize();
    if (isRunning(draft.profileId)) throw const FormatException('请先暂停生成再确认入库');
    final saved = readDraft(draft.profileId);
    if (saved == null || saved.id != draft.id) {
      throw const FormatException('生成草稿已变化');
    }
    final prompts = saved.selectedPrompts;
    final snapshot = saved.encode();
    void verify() {
      check();
      if (readDraft(draft.profileId)?.encode() != snapshot ||
          isRunning(draft.profileId)) {
        throw const FormatException('生成草稿已变化，请重新确认入库内容');
      }
    }

    final result = await _repository.saveGeneratedPrompts(
      prompts: prompts,
      profileId: draft.profileId,
      check: verify,
    );
    try {
      await _serial(() async {
        final current = readDraft(draft.profileId);
        if (current?.id != draft.id) return;
        final ids = result.map((p) => p.id).toSet();
        final items = [
          for (final c in current!.candidates)
            ids.contains(c.id)
                ? c.copyWith(
                    stage: PictureStoryGenerationStage.published,
                    selected: false,
                  )
                : c,
        ];
        if (items.every(
          (c) => c.stage == PictureStoryGenerationStage.published,
        )) {
          await _settings.delete(keyFor(draft.profileId));
        } else {
          await _settings.put(
            keyFor(draft.profileId),
            current.copyWith(items).encode(),
          );
        }
      });
    } on Object {
      throw PictureStoryPublicationCleanupException(result.length);
    }
    return result.length;
  }

  static String _message(Object error) => switch (error) {
    ImageGenerationException() => error.message,
    CloudQuotaExceededException() => error.message,
    PictureStoryImageException() => error.message,
    LlmAuthError() => '大模型访问失败，请检查密钥和模型权限',
    LlmHostLookupError() => '无法解析看图服务地址，请检查网络或 DNS；图片已保留，可稍后重试',
    LlmNetworkError() => '看图出题请求超时或网络不可用，可保留图片重试',
    LlmRateLimitError() => '看图模型额度已用尽或请求受限，请切换模型或稍后保留图片重试',
    LlmServerError() => '看图模型服务请求失败，请检查服务或稍后重试',
    LlmResponseFormatError(retryable: false) => '看图出题内容超出上传限制，请调整图片或补充要求后重试',
    LlmResponseFormatError() || FormatException() => '看图出题内容不完整或格式不正确，可保留图片重试',
    _ => '看图出题未完成，可重试或编辑已生成的图片',
  };
}
