// lib/core/routing/app_router.dart
//
// 层级：core/routing
// 职责：基于 go_router 构造 Navigator 2.0 语义的应用路由器；
//       通过 Provider 暴露以便 ConsumerWidget 消费。
// 依赖：go_router / AppRoutes / MainShell / 各页面。

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/widgets/floating_companion_scope.dart';
import 'package:poemath/features/pet/pet_pages.dart';
import 'package:poemath/features/english/english_tab_page.dart';
import 'package:poemath/features/english/initiation/initiation_course_page.dart';
import 'package:poemath/features/english/initiation/initiation_lesson_page.dart';
import 'package:poemath/features/english/initiation/initiation_practice_page.dart';
import 'package:poemath/features/english/initiation/initiation_history_page.dart';
import 'package:poemath/features/english/phonics/phonics_course_page.dart';
import 'package:poemath/features/english/phonics/phonics_lesson_page.dart';
import 'package:poemath/features/english/phonics/phonics_practice_page.dart';
import 'package:poemath/features/english/phonics/phonics_history_page.dart';
import 'package:poemath/features/english/english_course_page.dart';
import 'package:poemath/features/english/english_target_editor.dart';
import 'package:poemath/features/english/english_study_page.dart';
import 'package:poemath/features/english/english_practice_page.dart';
import 'package:poemath/features/english/english_history_page.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/widgets.dart';

import 'package:poemath/core/config/app_config.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/routing/page_transitions.dart';
import 'package:poemath/core/routing/route_fallback_page.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/llm_problem.dart';
import 'package:poemath/core/services/update/android_update_installer.dart';
import 'package:poemath/core/services/update/update_client.dart';
import 'package:poemath/features/assistant/assistant_page.dart';
import 'package:poemath/features/chinese/chinese_tab_page.dart';
import 'package:poemath/features/chinese/expression/picture_story_history_page.dart';
import 'package:poemath/features/chinese/expression/picture_story_record_detail_page.dart';
import 'package:poemath/features/chinese/expression/picture_story_practice_page.dart';
import 'package:poemath/features/formula/formula_detail_page.dart';
import 'package:poemath/features/formula/study_hub_page.dart';
import 'package:poemath/features/home/home_page.dart';
import 'package:poemath/features/home/learning_calendar_page.dart';
import 'package:poemath/features/math/math_challenge_page.dart';
import 'package:poemath/features/math/challenge_history_page.dart';
import 'package:poemath/features/math/math_history_page.dart';
import 'package:poemath/features/math/math_mistake_page.dart';
import 'package:poemath/features/math/math_practice_page.dart';
import 'package:poemath/features/math/math_mistake_detail_page.dart';
import 'package:poemath/features/math/math_session_detail_page.dart';
import 'package:poemath/features/math/math_home_page.dart';
import 'package:poemath/features/math/math_worksheet_page.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/adventure/math_adventure_page.dart';
import 'package:poemath/features/math/adventure/math_adventure_album_page.dart';
import 'package:poemath/features/math/adventure/math_adventure_practice_page.dart';
import 'package:poemath/features/math/word_problem/word_problem_generate_page.dart';
import 'package:poemath/features/math/word_problem/word_problem_library_page.dart';
import 'package:poemath/features/math/word_problem/word_problem_practice_page.dart';
import 'package:poemath/features/math/word_problem/word_problem_preview_page.dart';
import 'package:poemath/features/poem/poem_detail_page.dart';
import 'package:poemath/features/poem/poem_favorites_page.dart';
import 'package:poemath/features/poem/poem_learning_path_page.dart';
import 'package:poemath/features/poem/poem_quiz_page.dart';
import 'package:poemath/features/poem/poem_read_along_page.dart';
import 'package:poemath/features/poem/poem_dictation_page.dart';
import 'package:poemath/features/poem/poem_recite_mode_page.dart';
import 'package:poemath/features/poem/poem_recite_page.dart';
import 'package:poemath/features/poem/poem_review_page.dart';
import 'package:poemath/features/poem/quiz/quiz_models.dart';
import 'package:poemath/features/profile/about_page.dart';
import 'package:poemath/features/profile/achievement_page.dart';
import 'package:poemath/features/profile/learning_stats_page.dart';
import 'package:poemath/features/profile/parent_protection_page.dart';
import 'package:poemath/features/profile/llm_provider_settings_page.dart';
import 'package:poemath/features/profile/profile_page.dart';
import 'package:poemath/features/profile/picture_story_management_page.dart';
import 'package:poemath/features/profile/picture_story_generate_page.dart';
import 'package:poemath/features/profile/image_generation_settings_page.dart';
import 'package:poemath/features/profile/picture_story_detail_page.dart';
import 'package:poemath/features/profile/picture_story_editor_page.dart';
import 'package:poemath/features/profile/settings_page.dart';
import 'package:poemath/features/profile/speech_recognition_settings_page.dart';
import 'package:poemath/features/profile/update_page.dart';
import 'package:poemath/features/profile/weekly_report_page.dart';
import 'package:poemath/features/shell/main_shell.dart';
import 'package:poemath/features/shell/onboarding_page.dart';
import 'package:poemath/features/textbook/textbook_shelf_page.dart';
import 'package:poemath/features/textbook/textbook_management_page.dart';
import 'package:poemath/features/textbook/math_textbook_review_page.dart';
import 'package:poemath/features/textbook/math_textbook_lesson_page.dart';
import 'package:poemath/features/textbook/math_textbook_study_page.dart';
import 'package:poemath/features/textbook/math_textbook_practice_page.dart';
import 'package:poemath/features/textbook/math_textbook_history_page.dart';
import 'package:poemath/features/textbook/textbook_detail_page.dart';
import 'package:poemath/features/textbook/textbook_reader_page.dart';
import 'package:poemath/features/textbook/textbook_course_review_page.dart';
import 'package:poemath/features/textbook/textbook_lesson_content_page.dart';
import 'package:poemath/features/textbook/recognition/textbook_recognition_practice_page.dart';
import 'package:poemath/features/textbook/recognition/textbook_recognition_prepare_page.dart';
import 'package:poemath/features/textbook/recognition/textbook_recognition_check_page.dart';
import 'package:poemath/features/textbook/writing/writing_practice_page.dart';
import 'package:poemath/features/textbook/writing/textbook_writing_records_page.dart';
import 'package:poemath/features/textbook/writing/textbook_dictation_page.dart';
import 'package:poemath/domain/textbook_lesson_content.dart';

/// 启动准备完成后由 AppBootstrap 选择首页或首次引导页。
final appStartupLocationProvider = StateProvider<String>(
  (ref) => AppRoutes.home,
);

/// `Provider<GoRouter>`：整个应用共享一份 GoRouter 实例。
final appRouterProvider = Provider<GoRouter>((ref) {
  final router = createAppRouter(
    initialLocation: ref.watch(appStartupLocationProvider),
    companionCoordinator: ref.watch(floatingCompanionCoordinatorProvider),
  );
  ref.onDispose(router.dispose);
  return router;
});

/// 构建主 Tab 的拖动预览页；Chinese/Math 的栏目参数与实际滑入路由保持一致。
Widget _buildTabSwipePreview(int index, {required bool forward}) =>
    KeyedSubtree(
      key: ValueKey('swipe-tab-preview-$index'),
      child: switch (index) {
        0 => const HomePage(),
        1 => ChineseTabPage(
          section: forward ? ChineseSection.textbook : ChineseSection.poem,
          previewOnly: true,
        ),
        2 => MathHomePage(
          section: forward ? MathSection.practice : MathSection.textbook,
          previewOnly: true,
        ),
        3 => const EnglishTabPage(previewOnly: true),
        4 => const ProfilePage(),
        _ => const SizedBox.shrink(),
      },
    );

/// 构造应用路由器。
///
/// [initialLocation] 可用于首启分流或测试直达某条深层路由。
GoRouter createAppRouter({
  String initialLocation = AppRoutes.home,
  FloatingCompanionCoordinator? companionCoordinator,
}) {
  final textbookObserver = RouteObserver<ModalRoute<dynamic>>();
  return GoRouter(
    observers: [
      textbookObserver,
      if (companionCoordinator != null)
        FloatingCompanionObserver(companionCoordinator),
    ],
    initialLocation: initialLocation,
    // 未匹配到任何路由时（旧版本链接、外部跳错）渲染兜底页；
    // 缺省行为是 go_router 自带的英文错误页，对小学生用户不可读。
    errorBuilder: (context, state) =>
        RouteFallbackPage.notFound(path: state.uri.path),
    routes: <RouteBase>[
      GoRoute(
        path: AppRoutes.petHome,
        name: 'pet-home',
        builder: (_, _) => const PetHomePage(),
      ),
      GoRoute(
        path: AppRoutes.petSelection,
        name: 'pet-selection',
        builder: (_, _) => const PetSelectionPage(),
      ),
      GoRoute(
        path: AppRoutes.petWardrobe,
        name: 'pet-wardrobe',
        builder: (_, _) => const PetWardrobePage(),
      ),
      GoRoute(
        path: AppRoutes.onboarding,
        builder: (context, state) => const OnboardingPage(),
      ),
      ShellRoute(
        observers: [
          if (companionCoordinator != null)
            FloatingCompanionObserver(companionCoordinator),
        ],
        builder: (context, state, child) =>
            MainShell(swipePreviewBuilder: _buildTabSwipePreview, child: child),
        // 同级主栏目直接切换，避免每次点击叠加两张全屏页面的淡入淡出。
        // 推入详情页仍使用下面的 Material 页面转场。
        routes: <RouteBase>[
          GoRoute(
            path: AppRoutes.home,
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: const HomePage(),
            ),
          ),
          GoRoute(
            path: AppRoutes.poemTab,
            redirect: (context, state) => AppRoutes.chineseSectionOf('poem'),
          ),
          GoRoute(
            path: AppRoutes.chineseTab,
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: ChineseTabPage(
                section: ChineseSection.fromId(
                  state.uri.queryParameters['section'],
                ),
              ),
            ),
          ),
          GoRoute(
            path: AppRoutes.mathTab,
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: MathHomePage(
                section: MathSection.fromId(
                  state.uri.queryParameters['section'],
                ),
              ),
            ),
          ),
          GoRoute(
            path: AppRoutes.englishTab,
            redirect: (_, state) =>
                state.uri.queryParameters['section'] == 'phonics'
                ? AppRoutes.englishPhonics
                : null,
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: EnglishTabPage(
                section: EnglishSection.fromId(
                  state.uri.queryParameters['section'],
                ),
              ),
            ),
          ),
          GoRoute(
            path: AppRoutes.profile,
            pageBuilder: (context, state) => NoTransitionPage<void>(
              key: state.pageKey,
              child: const ProfilePage(),
            ),
          ),
        ],
      ),
      GoRoute(
        path: AppRoutes.englishInitiation,
        builder: (_, s) => const EnglishInitiationCoursePage(),
      ),
      GoRoute(
        path: AppRoutes.englishInitiationHistory,
        builder: (_, s) => const EnglishInitiationHistoryPage(),
      ),
      GoRoute(
        path: AppRoutes.englishInitiationUnit,
        builder: (_, s) =>
            EnglishInitiationUnitPage(unitId: s.pathParameters['unit']!),
      ),
      GoRoute(
        path: AppRoutes.englishInitiationReview,
        builder: (_, s) =>
            EnglishInitiationReviewPage(mode: s.pathParameters['mode']!),
      ),
      GoRoute(
        path: AppRoutes.englishInitiationPractice,
        builder: (_, s) => EnglishInitiationPracticePage(
          lessonId: s.pathParameters['lesson']!,
          mode: s.uri.queryParameters['mode'] ?? 'learn',
        ),
      ),
      GoRoute(
        path: AppRoutes.englishInitiationLesson,
        builder: (_, s) => EnglishInitiationLessonPage(
          lessonId: s.pathParameters['lesson']!,
          targetId: s.uri.queryParameters['target'],
        ),
      ),
      GoRoute(
        path: AppRoutes.englishPhonicsSample,
        redirect: (_, s) => AppRoutes.englishPhonicsLessonOf('u01-l01'),
      ),
      GoRoute(
        path: AppRoutes.englishPhonics,
        builder: (_, s) => EnglishPhonicsCoursePage(
          mode: s.uri.queryParameters['mode'] ?? 'learn',
        ),
      ),
      GoRoute(
        path: AppRoutes.englishPhonicsHistory,
        builder: (_, s) => const EnglishPhonicsHistoryPage(),
      ),
      GoRoute(
        path: AppRoutes.englishPhonicsPractice,
        builder: (_, s) => EnglishPhonicsPracticePage(
          lessonId: s.pathParameters['lesson']!,
          due: s.uri.queryParameters['due'] == '1',
          retry: s.uri.queryParameters['retry'] == '1',
        ),
      ),
      GoRoute(
        path: AppRoutes.englishPhonicsLesson,
        builder: (_, s) =>
            EnglishPhonicsLessonPage(lessonId: s.pathParameters['lesson']!),
      ),
      GoRoute(
        path: AppRoutes.englishCourse,
        builder: (_, s) => EnglishCoursePage(bookId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.englishLessonContent,
        builder: (_, s) => EnglishLessonPage(
          bookId: s.pathParameters['id']!,
          lessonId: s.pathParameters['lesson']!,
          sourceContent: true,
        ),
      ),
      GoRoute(
        path: AppRoutes.englishLesson,
        builder: (_, s) => EnglishLessonPage(
          bookId: s.pathParameters['id']!,
          lessonId: s.pathParameters['lesson']!,
        ),
      ),
      GoRoute(
        path: AppRoutes.englishStudy,
        builder: (_, s) => EnglishStudyPage(
          bookId: s.pathParameters['id']!,
          lessonId: s.pathParameters['lesson']!,
          kind: s.uri.queryParameters['kind'],
        ),
      ),
      GoRoute(
        path: AppRoutes.englishVocabulary,
        builder: (_, s) => EnglishStudyPage(
          key: ValueKey('${s.uri}:${ProfileScope.revision}'),
          bookId: s.pathParameters['id']!,
          lessonId: s.pathParameters['lesson']!,
          kind: 'vocabulary',
          targetId: s.pathParameters['target']!,
        ),
      ),
      GoRoute(
        path: AppRoutes.englishSpeaking,
        builder: (_, s) => FloatingCompanionHidden(
          child: EnglishSpeakingPage(
            key: ValueKey('${s.uri}:${ProfileScope.revision}'),
            bookId: s.pathParameters['id']!,
            lessonId: s.pathParameters['lesson']!,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.englishPracticeHub,
        builder: (_, s) => EnglishPracticeHubPage(
          bookId: s.pathParameters['id']!,
          lessonId: s.uri.queryParameters['lesson'],
          due: s.uri.queryParameters['due'] == '1',
          retry: s.uri.queryParameters['retry'] == '1',
          targetKey: s.uri.queryParameters['targetKey'],
        ),
      ),
      GoRoute(
        path: AppRoutes.englishPractice,
        builder: (_, s) => EnglishPracticePage(
          key: ValueKey('${s.uri}:${ProfileScope.revision}'),
          bookId: s.pathParameters['id']!,
          kind: s.pathParameters['kind']!,
          lessonId: s.uri.queryParameters['lesson'],
          due: s.uri.queryParameters['due'] == '1',
          retry: s.uri.queryParameters['retry'] == '1',
          targetKey: s.uri.queryParameters['targetKey'],
        ),
      ),
      GoRoute(
        path: AppRoutes.englishHistory,
        builder: (_, s) => EnglishHistoryPage(bookId: s.pathParameters['id']!),
      ),
      GoRoute(
        path: AppRoutes.englishRecord,
        builder: (_, s) => EnglishHistoryPage(
          bookId: s.pathParameters['id']!,
          attemptId: s.pathParameters['attempt']!,
        ),
      ),
      GoRoute(
        path: AppRoutes.englishSource,
        builder: (_, s) => EnglishSourcePage(
          bookId: s.pathParameters['id']!,
          page: int.tryParse(s.pathParameters['page'] ?? '') ?? 1,
        ),
      ),
      GoRoute(
        path: AppRoutes.englishReview,
        builder: (_, s) => ParentAccessBoundary(
          child: EnglishCoursePage(
            bookId: s.pathParameters['id']!,
            review: true,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.englishReviewLesson,
        builder: (_, s) => ParentAccessBoundary(
          child: EnglishLessonPage(
            bookId: s.pathParameters['id']!,
            lessonId: s.pathParameters['lesson']!,
            review: true,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.englishTargetEdit,
        builder: (_, s) => ParentAccessBoundary(
          child: EnglishTargetEditor(
            bookId: s.pathParameters['id']!,
            lessonId: s.pathParameters['lesson']!,
            targetId: s.pathParameters['target']!,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.englishVoice,
        builder: (_, s) =>
            const ParentAccessBoundary(child: EnglishVoicePage()),
      ),
      // ============ 语文教材（学习详情全屏，返回语文 Tab） ============
      GoRoute(
        path: AppRoutes.textbookManagement,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(child: TextbookManagementPage()),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookManageDetail,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: TextbookDetailPage(
              bookId: state.pathParameters['id']!,
              manage: true,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookShelf,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const TextbookShelfPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookReview,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: MathTextbookReviewPage(bookId: state.pathParameters['id']!),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookBook,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: MathTextbookBookPage(
            bookId: state.pathParameters['id']!,
            mode: state.uri.queryParameters['mode'],
            currentPages: _parsePageList(state.uri.queryParameters['pages']),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookStudy,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: MathTextbookStudyPage(
            bookId: state.pathParameters['id']!,
            lessonId: state.pathParameters['lesson']!,
            mode: state.uri.queryParameters['mode'],
            knowledgePointId: state.uri.queryParameters['point'],
            exampleId: state.uri.queryParameters['example'],
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookPractice,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: MathTextbookPracticePage(
            key: ValueKey(
              'math-textbook-practice:${state.uri}:${ProfileScope.revision}',
            ),
            bookId: state.pathParameters['id']!,
            lessonId: state.pathParameters['lesson']!,
            planId: state.uri.queryParameters['plan'],
            exerciseIds: _parseStringSet(
              state.uri.queryParameters['exercises'],
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookHistory,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: MathTextbookHistoryPage(bookId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookParentHistory,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: MathTextbookHistoryPage(
              bookId: state.pathParameters['id']!,
              parent: true,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathTextbookLesson,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: MathTextbookLessonPage(
              bookId: state.pathParameters['id']!,
              lessonId: state.pathParameters['lesson']!,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookDetail,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: TextbookDetailPage(bookId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookRead,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: TextbookReaderPage(
            bookId: state.pathParameters['id']!,
            firstPage: state.extra == true,
            initialPage: state.extra is int ? state.extra as int : null,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookContent,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: TextbookLessonContentPage(
            routeObserver: textbookObserver,
            bookId: state.pathParameters['id']!,
            section: TextbookContentSection.values
                .where(
                  (section) => section.name == state.pathParameters['section'],
                )
                .firstOrNull,
            pages: [
              for (final page
                  in (state.uri.queryParameters['pages'] ?? '').split(','))
                if (int.tryParse(page) case final int value) value,
            ],
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookReview,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: TextbookCourseReviewPage(
              bookId: state.pathParameters['id']!,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookRecognitionPractice,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: FloatingCompanionHidden(
            child: TextbookRecognitionPracticePage(
              recognitionFirst: true,
              targetId: state.uri.queryParameters['target'],
              bookId: state.pathParameters['id']!,
              lessonId: state.pathParameters['lesson']!,
              routeObserver: textbookObserver,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookRecognitionPrepare,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: TextbookRecognitionPreparePage(
            bookId: state.pathParameters['id']!,
            lessonId: state.pathParameters['lesson']!,
            routeObserver: textbookObserver,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookRecognitionCheck,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: TextbookRecognitionCheckPage(
            bookId: state.pathParameters['id']!,
            lessonId: state.pathParameters['lesson']!,
            routeObserver: textbookObserver,
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookWritingRecords,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: TextbookWritingRecordsPage(
            bookId: state.pathParameters['id']!,
            lessonId: state.pathParameters['lesson']!,
            targetId: state.uri.queryParameters['target'],
            attemptId: state.uri.queryParameters['attempt'],
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.textbookWriting,
        pageBuilder: (context, state) {
          final bookId = state.pathParameters['id']!;
          final targetId = state.uri.queryParameters['target'];
          return fadeSlideTransitionPage(
            state: state,
            child: targetId == null || targetId.trim().isEmpty
                ? RouteFallbackPage.dataMissing(
                    title: '写字练习',
                    fallbackLocation: AppRoutes.textbookDetailOf(bookId),
                    fallbackLabel: '返回教材',
                  )
                : FloatingCompanionHidden(
                    child: WritingPracticePage(
                      bookId: bookId,
                      lessonId: state.pathParameters['lesson']!,
                      targetId: targetId,
                      routeObserver: textbookObserver,
                    ),
                  ),
          );
        },
      ),
      GoRoute(
        path: AppRoutes.textbookDictation,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: FloatingCompanionHidden(
            child: TextbookDictationPage(
              bookId: state.pathParameters['id']!,
              lessonId: state.pathParameters['lesson']!,
              routeObserver: textbookObserver,
            ),
          ),
        ),
      ),
      // ============ 看图说话（子路由） ==========
      GoRoute(
        path: AppRoutes.pictureStoryPractice,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: FloatingCompanionHidden(
            child: PictureStoryPracticePage(
              promptId: state.pathParameters['id']!,
              recordId: state.uri.queryParameters['record'],
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryHistory,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const PictureStoryHistoryPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryPromptHistory,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: PictureStoryHistoryPage(promptId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryRecordDetail,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: PictureStoryRecordDetailPage(
            recordId: state.pathParameters['id']!,
          ),
        ),
      ),
      // ============ 公式知识库（全屏，从口算页或首页进入） ============
      GoRoute(
        path: AppRoutes.studyHub,
        pageBuilder: (context, state) =>
            fadeSlideTransitionPage(state: state, child: const StudyHubPage()),
      ),
      // ============ 诗词详情（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.poemDetail,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: PoemDetailPage(poemId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemRecite,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: FloatingCompanionHidden(
            child: PoemRecitePage(poemId: state.pathParameters['id']!),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemReciteMode,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: PoemReciteModePage(poemId: state.pathParameters['id']!),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemQuiz,
        pageBuilder: (context, state) {
          final id = state.pathParameters['id']!;
          final typeStr = state.uri.queryParameters['type'] ?? 'choice';
          final quizType = switch (typeStr) {
            'fill' => QuizType.fillBlank,
            'choice' => QuizType.multipleChoice,
            'author' => QuizType.chooseAuthor,
            'dynasty' => QuizType.chooseDynasty,
            _ => QuizType.multipleChoice,
          };
          return fadeSlideTransitionPage(
            state: state,
            child: PoemQuizPage(poemId: id, quizType: quizType),
          );
        },
      ),
      GoRoute(
        path: AppRoutes.poemReview,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const PoemReviewPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemFavorites,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const PoemFavoritesPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemLearningPath,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const PoemLearningPathPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemReadAlong,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: FloatingCompanionHidden(
            child: PoemReadAlongPage(poemId: state.pathParameters['id']!),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.poemDictation,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: PoemDictationPage(
            poemId: state.pathParameters['id']!,
            targetLineIndices: state.uri.queryParameters.containsKey('lines')
                ? state.uri.queryParameters['lines']!
                      .split(',')
                      .map(int.tryParse)
                      .whereType<int>()
                      .toList()
                : null,
          ),
        ),
      ),
      // ============ 口算练习（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.mathAdventure,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const MathAdventurePage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathAdventureAlbum,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const MathAdventureAlbumPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathAdventurePractice,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: MathAdventurePracticePage(
            node: MathAdventureNode(
              grade: int.tryParse(state.pathParameters['grade'] ?? '') ?? 0,
              semester: state.pathParameters['semester'] ?? '',
              skillId: state.pathParameters['skillId'] ?? '',
            ),
            resume: state.uri.queryParameters['resume'] == '1',
            fromMap: state.uri.queryParameters['fromMap'] == '1',
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathPractice,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: MathPracticePage(
            resume: state.uri.queryParameters['resume'] == '1',
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathChallenge,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const MathChallengePage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.challengeHistory,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ChallengeHistoryPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathMistake,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const MathMistakePage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathHistory,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const MathHistoryPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathSessionDetail,
        pageBuilder: (context, state) {
          // extra 不进 URL：深链/进程恢复时为 null，类型不符也当失效处理。
          final session = state.extra;
          if (session is! MathSession) {
            return fadeSlideTransitionPage(
              state: state,
              child: const RouteFallbackPage.dataMissing(
                title: '练习详情',
                fallbackLocation: AppRoutes.mathHistory,
                fallbackLabel: '前往练习历史',
              ),
            );
          }
          return fadeSlideTransitionPage(
            state: state,
            child: MathSessionDetailPage(
              session: session,
              initiallyMistakesOnly:
                  state.uri.queryParameters['mistakesOnly'] == '1',
            ),
          );
        },
      ),
      GoRoute(
        path: AppRoutes.mathMistakeDetail,
        pageBuilder: (context, state) {
          final mistakeId = state.extra;
          if (mistakeId is! String) {
            return fadeSlideTransitionPage(
              state: state,
              child: const RouteFallbackPage.dataMissing(
                title: '错题详情',
                fallbackLocation: AppRoutes.mathMistake,
                fallbackLabel: '前往错题本',
              ),
            );
          }
          return fadeSlideTransitionPage(
            state: state,
            child: MathMistakeDetailPage(mistakeId: mistakeId),
          );
        },
      ),
      GoRoute(
        path: AppRoutes.mathWorksheets,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const MathWorksheetListPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.mathWorksheetDetail,
        pageBuilder: (context, state) {
          final extra = state.extra;
          return fadeSlideTransitionPage(
            state: state,
            child: MathWorksheetDetailPage(
              worksheetId: state.pathParameters['id']!,
              initialRecognitionPageIds: extra is List<String>
                  ? extra
                  : const <String>[],
            ),
          );
        },
      ),
      GoRoute(
        path: AppRoutes.mathWorksheetQuestionReview,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: MathWorksheetQuestionReviewPage(
              worksheetId: state.pathParameters['id']!,
              questionId: state.pathParameters['questionId']!,
            ),
          ),
        ),
      ),
      // ============ 应用题 AI 出题（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.wordProblemGenerate,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const WordProblemGeneratePage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.wordProblemPreview,
        pageBuilder: (context, state) {
          final data = state.extra;
          if (data is! WordProblemPreviewData) {
            return fadeSlideTransitionPage(
              state: state,
              child: const RouteFallbackPage.dataMissing(
                title: '家长预览',
                fallbackLocation: AppRoutes.wordProblemGenerate,
                fallbackLabel: '重新生成题目',
              ),
            );
          }
          return fadeSlideTransitionPage(
            state: state,
            child: ParentAccessBoundary(
              child: WordProblemPreviewPage(data: data),
            ),
          );
        },
      ),
      GoRoute(
        path: AppRoutes.wordProblemLibrary,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const WordProblemLibraryPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.wordProblemPractice,
        pageBuilder: (context, state) {
          if (state.uri.queryParameters['resume'] == '1') {
            return fadeSlideTransitionPage(
              state: state,
              child: const WordProblemPracticePage(problems: [], resume: true),
            );
          }
          final problems = state.extra;
          if (problems is! List<LlmProblem> || problems.isEmpty) {
            return fadeSlideTransitionPage(
              state: state,
              child: const RouteFallbackPage.dataMissing(
                title: '应用题练习',
                fallbackLocation: AppRoutes.wordProblemLibrary,
                fallbackLabel: '前往题库',
              ),
            );
          }
          return fadeSlideTransitionPage(
            state: state,
            child: WordProblemPracticePage(problems: problems),
          );
        },
      ),
      // ============ 公式详情（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.formulaDetail,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: FormulaDetailPage(formulaId: state.pathParameters['id']!),
        ),
      ),
      // ============ AI 助手（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.assistant,
        pageBuilder: (context, state) =>
            fadeSlideTransitionPage(state: state, child: const AssistantPage()),
      ),
      // ============ 设置（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.parentProtection,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            allowSetup: true,
            child: ParentProtectionPage(returnAfterSetup: state.extra == true),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.settings,
        pageBuilder: (context, state) =>
            fadeSlideTransitionPage(state: state, child: const SettingsPage()),
      ),
      GoRoute(
        path: AppRoutes.speechRecognitionSettings,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(
            child: SpeechRecognitionSettingsPage(),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.llmSettings,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(child: LlmProviderSettingsPage()),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryManagement,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(
            child: PictureStoryManagementPage(),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryGenerate,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(child: PictureStoryGeneratePage()),
        ),
      ),
      GoRoute(
        path: AppRoutes.imageGenerationSettings,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(
            child: ImageGenerationSettingsPage(),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryCreate,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const ParentAccessBoundary(child: PictureStoryEditorPage()),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryDetail,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: PictureStoryDetailPage(
              promptId: state.pathParameters['id']!,
            ),
          ),
        ),
      ),
      GoRoute(
        path: AppRoutes.pictureStoryEdit,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: ParentAccessBoundary(
            child: PictureStoryEditorPage(
              promptId: state.pathParameters['id']!,
            ),
          ),
        ),
      ),
      // ============ 学习报告（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.learningStats,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const LearningStatsPage(),
        ),
      ),
      GoRoute(
        path: AppRoutes.learningCalendar,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const LearningCalendarPage(),
        ),
      ),
      // ============ 成就勋章（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.achievements,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const AchievementPage(),
        ),
      ),
      // ============ 关于页面（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.about,
        pageBuilder: (context, state) =>
            fadeSlideTransitionPage(state: state, child: const AboutPage()),
      ),
      // ============ 检查更新（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.update,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: UpdatePage(
            updateClient: UpdateClient(updateUrl: AppConfig.updateCheckUrl),
            updateInstaller: AndroidUpdateInstaller(),
          ),
        ),
      ),
      // ============ 学习周报（非 Shell 子路由，全屏） ============
      GoRoute(
        path: AppRoutes.weeklyReport,
        pageBuilder: (context, state) => fadeSlideTransitionPage(
          state: state,
          child: const WeeklyReportPage(),
        ),
      ),
    ],
  );
}

List<int>? _parsePageList(String? value) {
  if (value == null || value.isEmpty) return null;
  final pages =
      value
          .split(',')
          .map(int.tryParse)
          .whereType<int>()
          .where((page) => page > 0)
          .toSet()
          .toList()
        ..sort();
  return pages.isEmpty ? null : pages;
}

Set<String>? _parseStringSet(String? value) {
  if (value == null || value.isEmpty) return null;
  final items = value
      .split(',')
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toSet();
  return items.isEmpty ? null : items;
}
