import 'package:poemath/core/services/llm/llm_client.dart';
import 'package:poemath/core/services/llm/llm_config.dart';
import 'package:poemath/core/services/llm/llm_models.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

class GeneratedWordProblem {
  GeneratedWordProblem({
    required this.plan,
    required this.topic,
    required this.source,
    required this.text,
    required this.explanation,
    required this.validation,
    this.generationNotice,
  });

  final WordProblemPlan plan;
  final WordProblemTopic topic;
  final WordProblemSource source;
  final String text;
  final String explanation;
  final WordProblemValidationResult validation;
  final String? generationNotice;
  String get metadataJson =>
      WordProblemMetadata(plan: plan, source: source).encode();
}

/// 共用生成流程，不导航、不入库。
class WordProblemGenerationService {
  WordProblemGenerationService({
    required this.client,
    required this.skeletonFactory,
    required this.rotationStore,
  });
  final LlmClient client;
  final WordProblemSkeletonFactory skeletonFactory;
  final AiGenerationRotationStore rotationStore;

  Future<List<GeneratedWordProblem>> generate({
    required LlmConfig config,
    required int grade,
    required String semester,
    required List<WordProblemTopic> topics,
    required int count,
    DifficultyLevel difficulty = DifficultyLevel.medium,
    required bool Function() isActive,
    String? promptOverride,
    OperationCounts? operationCounts,
  }) async {
    if (!isActive()) throw const LlmGenerationCancelled();
    final selectedTopics = topics.toSet().toList(growable: false);
    if (selectedTopics.isEmpty) throw ArgumentError('请至少选择一个知识点');
    if (count < selectedTopics.length || count > 20) {
      throw ArgumentError('生成数量不能少于知识点数量，且不能超过 20 题');
    }
    final incompatibility = WordProblemOperationPolicy.incompatibilityMessage(
      topics: selectedTopics,
      operationCounts: operationCounts,
    );
    if (incompatibility != null) throw ArgumentError(incompatibility);
    final generationNotice = WordProblemOperationPolicy.adjustmentNotice(
      topics: selectedTopics,
      operationCounts: operationCounts,
    );
    final plansByTopic = <WordProblemTopic, List<WordProblemPlan>>{
      for (var i = 0; i < selectedTopics.length; i++)
        selectedTopics[i]: WordProblemPlanGenerator.generate(
          grade: grade,
          semester: semester,
          topic: selectedTopics[i].name,
          count:
              count ~/ selectedTopics.length +
              (i < count % selectedTopics.length ? 1 : 0),
          difficulty: difficulty,
          skeletonFactory: skeletonFactory,
          operationCounts: operationCounts,
        ),
    };
    final plans = [
      for (var i = 0; i < count; i++)
        plansByTopic[selectedTopics[i % selectedTopics.length]]![i ~/
            selectedTopics.length],
    ];
    final profileId = ProfileScope.currentId;
    final profileRevision = ProfileScope.revision;
    if (!isActive() ||
        profileId != ProfileScope.currentId ||
        profileRevision != ProfileScope.revision) {
      throw const LlmGenerationCancelled();
    }
    final rotationStart = await rotationStore.reserveWordProblemPositions(
      profileId: profileId,
      count: plans.length,
    );
    if (!isActive() ||
        profileId != ProfileScope.currentId ||
        profileRevision != ProfileScope.revision) {
      throw const LlmGenerationCancelled();
    }
    final candidateSet = _rotatedCandidateOptions(plans, rotationStart);
    final result = await client.chooseWordProblemScenes(
      config: config,
      plans: plans,
      candidateOptions: candidateSet.options,
      grade: grade,
      semester: semester,
      topic: selectedTopics.map((topic) => topic.label).join('、'),
      isActive: isActive,
      promptOverride: promptOverride,
    );
    if (!isActive() ||
        profileId != ProfileScope.currentId ||
        profileRevision != ProfileScope.revision) {
      throw const LlmGenerationCancelled();
    }
    final choices = {for (final choice in result.choices) choice.index: choice};
    final generated = <GeneratedWordProblem>[];
    for (var i = 0; i < plans.length; i++) {
      final choice = choices[i + 1];
      final fallback = candidateSet.preferred[i];
      generated.add(
        _render(
          plans[i],
          selectedTopics[i % selectedTopics.length],
          sceneId: choice?.sceneId ?? fallback.sceneId,
          variantId: choice?.variantId ?? fallback.variantId,
          fromAi: choice != null,
          generationNotice: generationNotice,
        ),
      );
    }
    return List.unmodifiable(generated);
  }

  static _WordProblemCandidateSet _rotatedCandidateOptions(
    List<WordProblemPlan> plans,
    int cursor,
  ) {
    final reserved = <String>{};
    final allOptions = <List<LlmWordProblemSceneOption>>[];
    final preferred = <LlmWordProblemSceneOption>[];
    for (var index = 0; index < plans.length; index++) {
      final pool = [
        for (final variantId in WordProblemCatalog.variantIds)
          for (final scene in WordProblemCatalog.forRelation(
            plans[index].relation,
          ))
            LlmWordProblemSceneOption(sceneId: scene.id, variantId: variantId),
      ];
      final offset = ((cursor % pool.length) + index) % pool.length;
      final ordered = [
        for (var step = 0; step < pool.length; step++)
          pool[(offset + step) % pool.length],
      ];
      final primary = ordered.firstWhere(
        (option) => !reserved.contains(_optionKey(option)),
        orElse: () => ordered.first,
      );
      final options = [
        primary,
        for (final option in ordered)
          if (_optionKey(option) != _optionKey(primary) &&
              !reserved.contains(_optionKey(option)))
            option,
      ];
      reserved.add(_optionKey(primary));
      preferred.add(primary);
      allOptions.add(List.unmodifiable(options));
    }
    return _WordProblemCandidateSet(
      options: List.unmodifiable(allOptions),
      preferred: List.unmodifiable(preferred),
    );
  }

  static String _optionKey(LlmWordProblemSceneOption option) =>
      '${option.sceneId}\u0000${option.variantId}';

  GeneratedWordProblem _render(
    WordProblemPlan initial,
    WordProblemTopic topic, {
    required String sceneId,
    required String variantId,
    required bool fromAi,
    required String? generationNotice,
  }) {
    final plan = WordProblemPlanGenerator.withScene(
      initial.skeleton,
      initial.relation,
      sceneId,
      variantId: variantId,
      promotionTerms: initial.promotionTerms,
      version: initial.version,
    );
    final validation = WordProblemPlanRules.validate(plan);
    final rendered = WordProblemRenderer.render(plan);
    return GeneratedWordProblem(
      plan: plan,
      topic: topic,
      source: fromAi
          ? WordProblemSource.aiScene
          : WordProblemSource.localTemplate,
      text: rendered.text,
      explanation: rendered.explanation,
      validation: validation,
      generationNotice: generationNotice,
    );
  }
}

class _WordProblemCandidateSet {
  const _WordProblemCandidateSet({
    required this.options,
    required this.preferred,
  });

  final List<List<LlmWordProblemSceneOption>> options;
  final List<LlmWordProblemSceneOption> preferred;
}
