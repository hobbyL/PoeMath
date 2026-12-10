// lib/data/providers/provider_invalidation.dart
//
// 层级：data/providers
// 职责：备份恢复 / 云端下载后，统一刷新所有从 Hive 读取的缓存 Provider。

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/theme/theme_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/daily_practice_providers.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/math/adventure/math_adventure_providers.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';
import 'package:poemath/features/chinese/expression/providers/picture_story_providers.dart';
import 'package:poemath/features/pet/pet_providers.dart';

void invalidateLearningBackground(void Function(ProviderOrFamily) invalidate) {
  // 学习背景的年级/学期与练习类型都由 `settingsRepositoryProvider` 派生
  // （见 math_providers 的 `mathGradeProvider` 等），先失效它再失效派生者，
  // 否则保存后口算页仍读旧值。
  invalidate(settingsRepositoryProvider);
  invalidate(mathGradeProvider);
  invalidate(mathSemesterProvider);
  invalidate(mathEntryKindsProvider);
  invalidate(selectedGradeProvider);
  invalidate(selectedSemesterProvider);
  invalidate(dailyRecommendedPoemProvider);
}

/// 刷新所有从 Hive 读取的缓存 Provider，确保 UI 立即反映最新数据。
void invalidateAllHiveProviders(void Function(ProviderOrFamily) invalidate) {
  // These repositories own a restore-generation guard. New work must use a
  // new instance; old pages keep their stale instance and remain invalid.
  invalidate(checkInRepositoryProvider);
  invalidate(petRepositoryProvider);
  invalidate(learningActivityHistoryProvider);
  invalidate(poemDailyPracticeSummaryProvider);
  invalidate(poemDailyPracticeSpacingProvider);
  invalidate(pictureStoryDailyPracticeSpacingProvider);
  invalidate(mathAdventureRepositoryProvider);
  invalidate(mathAdventureSettingsProvider);
  invalidate(mathAdventureProgressProvider);
  invalidate(mathAdventureReconcileProvider);
  // ---- 首页 / 个人中心 ----
  invalidate(todayCheckInProvider);
  invalidate(isCheckedInProvider);
  invalidate(streakProvider);
  invalidate(userStatsProvider);
  invalidate(todayPoemCountProvider);
  invalidate(todayPoemModeProgressProvider);
  invalidate(todayLearningActivityCountsProvider);
  invalidate(todayMathCountProvider);
  invalidate(todayMathPracticeGroupsProvider);
  invalidate(dailyPoemGoalProvider);
  invalidate(dailyMathGroupGoalProvider);
  invalidate(unlockedAchievementsCountProvider);

  // ---- 口算模块 ----
  invalidate(mistakeCountProvider);
  invalidate(mathMistakesProvider);
  invalidate(unresolvedMistakesProvider);
  invalidate(recentSessionsProvider);
  invalidate(totalProblemsCountProvider);
  invalidate(overallAccuracyProvider);

  // ---- 诗词模块 ----
  invalidate(poemProgressProvider);
  invalidate(isFavoriteProvider);
  invalidate(dueReviewCountProvider);
  invalidate(learnedCountProvider);
  invalidate(filteredPoemsProvider);
  invalidate(availablePoemsProvider);

  // ---- 看图说话 ----
  invalidate(pictureStoryCatalogProvider);
  invalidate(pictureStoryPromptByIdProvider);
  invalidate(pictureStoryPromptVersionProvider);
  invalidate(pictureStoryPromptProvider);
  invalidate(availablePictureStoryPromptsProvider);
  invalidate(pictureStoryPromptCountProvider);
  invalidate(pictureStoryHistoryProvider);
  invalidate(pictureStoryImageBytesProvider);

  // 助手由 whileRestoring 排空队列后重载，不能再次失效而清空当前会话。

  // ---- 设置 ----
  invalidate(settingsRepositoryProvider);
  invalidateLearningBackground(invalidate);
  invalidate(activeSubjectProvider);
  invalidate(themeModeProvider);
}
