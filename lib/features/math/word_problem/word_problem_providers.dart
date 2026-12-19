// lib/features/math/word_problem/word_problem_providers.dart
//
// 层级：features/math/word_problem
// 职责：应用题 AI 出题的 Riverpod Provider —— 题库 repository、
//       LLM 配置读取、题库列表与统计（入库/删除/做题后刷新）。

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/llm_runtime_providers.dart';
import 'package:poemath/data/repositories/llm_problem_repository.dart';
import 'package:poemath/data/repositories/ai_generation_rotation_repository.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/core/services/llm/llm_client.dart';

import 'word_problem_generation_service.dart';

/// 骨架生成函数签名（与 [WordProblemSkeletonGenerator.generate] 一致，
/// 省略可选 random）。
typedef WordProblemSkeletonGeneratorFn = WordProblemSkeletonFactory;

/// 应用题骨架生成器（生成页经此调用；测试可注入失败场景）。
final wordProblemSkeletonProvider = Provider<WordProblemSkeletonGeneratorFn>((
  ref,
) {
  return WordProblemSkeletonGenerator.generate;
});

final wordProblemGenerationServiceProvider =
    Provider<WordProblemGenerationService Function(LlmClient)>((ref) {
      final skeletonFactory = ref.watch(wordProblemSkeletonProvider);
      final rotationStore = AiGenerationRotationRepository();
      return (client) => WordProblemGenerationService(
        client: client,
        skeletonFactory: skeletonFactory,
        rotationStore: rotationStore,
      );
    });

/// 应用题题库 repository。
///
/// 纯别名，指向数据层唯一实例（与其余 features 层仓储 Provider 同法）。
/// 显式标注类型：顶层 `final` 靠赋值推断，该文件与数据层互相 import 时
/// 推断会成环，跨文件读到的类型可能退化为 `dynamic`。
final Provider<LlmProblemRepository> llmProblemRepositoryProvider =
    llmProblemRepoDataProvider;

/// 应用题练习只允许使用当前学习背景年级的题目。
///
/// 题库仍可展示跨年级题目供管理，所有进入练习的入口统一使用此判断，
/// 避免页面各自实现不同的年级规则。
bool wordProblemMatchesGrade(LlmProblem problem, int grade) =>
    problem.grade == grade;

/// 已有题目带有本地题意元数据时，只有元数据与题面、步骤、答案和课程一致
/// 才能进入学生练习。空元数据是兼容旧题，未知未来版本继续按现有行为保留。
bool wordProblemCanEnterPractice(LlmProblem problem) {
  if (problem.generationMetadataJson.isEmpty) return true;
  try {
    final metadata = WordProblemMetadata.decode(problem.generationMetadataJson);
    if (metadata == null) return true;
    return metadata.matches(
          text: problem.questionText,
          explanation: problem.explanation,
          operands: problem.operands,
          operators: problem.operators,
          answer: problem.answer,
          unit: problem.unit,
          difficulty: problem.difficulty,
        ) &&
        metadata.matchesContext(
          grade: problem.grade,
          semester: problem.semester,
          topic: problem.topic,
        );
  } on FormatException {
    return false;
  }
}

List<LlmProblem> wordProblemPracticeCandidates(
  Iterable<LlmProblem> problems,
  int grade,
) =>
    problems
        .where(
          (problem) =>
              wordProblemMatchesGrade(problem, grade) &&
              wordProblemCanEnterPractice(problem),
        )
        .toList();

/// LLM 配置（null = 未配置，生成页显示引导态）。
final llmConfigProvider = FutureProvider.autoDispose((ref) async {
  ref.watch(llmSelectionVersionProvider);
  final settingsRepo = ref.watch(settingsRepositoryProvider);
  return settingsRepo.readLlmConfig();
});

/// 题库变更信号：入库/删除/做题后递增以刷新列表与统计。
final llmLibraryVersionProvider = StateProvider<int>((ref) => 0);

/// 当前 profile 的全部应用题（按创建时间倒序）。
final llmProblemListProvider = Provider<List<LlmProblem>>((ref) {
  ref.watch(llmLibraryVersionProvider);
  return ref.watch(llmProblemRepositoryProvider).getAll();
});

/// 题库统计。
final llmLibraryStatsProvider = Provider<LlmProblemStats>((ref) {
  ref.watch(llmLibraryVersionProvider);
  return ref.watch(llmProblemRepositoryProvider).stats();
});
