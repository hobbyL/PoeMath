import 'dart:async';
import 'dart:math' as math;

import 'package:poemath/core/utils/profile_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/home/providers/home_providers.dart'
    show dayKeyProvider;
import 'package:poemath/features/textbook/providers/textbook_learning_providers.dart';
import 'package:poemath/features/textbook/textbook_learning_page.dart';

enum EnglishSection {
  textbook,
  practice,
  review;

  static EnglishSection? fromId(String? id) =>
      values.where((section) => section.name == id).firstOrNull;
}

final _englishPageStorage = Provider.family<PageStorageBucket, String>(
  (ref, id) => PageStorageBucket(),
);

class EnglishTabPage extends ConsumerStatefulWidget {
  const EnglishTabPage({super.key, this.section, this.previewOnly = false});

  final EnglishSection? section;
  final bool previewOnly;

  @override
  ConsumerState<EnglishTabPage> createState() => _EnglishTabPageState();
}

class _EnglishTabPageState extends ConsumerState<EnglishTabPage> {
  late String _profileId;
  late EnglishSection _section;
  double _transitionDirection = 1;
  late final StreamSubscription<String> _profileSubscription;
  final _visited = <EnglishSection>{};

  @override
  void initState() {
    super.initState();
    _profileId = ProfileScope.currentId;
    _section = widget.section ?? EnglishSection.textbook;
    _visited.add(_section);
    _profileSubscription = ProfileScope.changes.listen((id) {
      if (!mounted) return;
      setState(() {
        _profileId = id;
        _section = widget.section ?? EnglishSection.textbook;
        _visited
          ..clear()
          ..add(_section);
      });
    });
  }

  @override
  void didUpdateWidget(EnglishTabPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSection = widget.section ?? EnglishSection.textbook;
    if (widget.section != oldWidget.section && nextSection != _section) {
      _transitionDirection = nextSection.index > _section.index ? 1 : -1;
      _section = nextSection;
      _visited.add(_section);
    }
  }

  void _select(EnglishSection section) {
    if (widget.previewOnly || _section == section) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _transitionDirection = section.index > _section.index ? 1 : -1;
      _section = section;
      _visited.add(section);
    });
    context.go(AppRoutes.englishSectionOf(section.name));
  }

  @override
  void dispose() {
    unawaited(_profileSubscription.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelLarge!;
    final labelHeight =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) *
        (style.height ?? 1);
    final count = ref
        .watch(subjectTextbooksProvider(TextbookSubject.english))
        .length;
    final toolbarHeight = math.max(
      kToolbarHeight,
      labelHeight + SpacingTokens.sm * 4,
    );
    Widget switcherFor(EnglishSection selected) =>
        SwipeNavigationSegmentedButton<EnglishSection>(
          style: SegmentedButton.styleFrom(
            minimumSize: const Size(0, SpacingTokens.xxl),
            padding: const EdgeInsets.all(SpacingTokens.sm),
          ),
          segments: [
            ButtonSegment(
              value: EnglishSection.textbook,
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('课本($count)', maxLines: 1),
              ),
            ),
            const ButtonSegment(
              value: EnglishSection.practice,
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('练习', maxLines: 1),
              ),
            ),
            const ButtonSegment(
              value: EnglishSection.review,
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text('复习', maxLines: 1),
              ),
            ),
          ],
          selected: selected,
          onSelectionChanged: (values) => _select(values.single),
        );

    Widget sectionPage(EnglishSection section, {bool preview = false}) {
      final Widget Function(Widget)? bodySwipeWrapper = preview
          ? null
          : (child) =>
                SwipeNavigationBody(enabled: section == _section, child: child);
      final navigationTitle = preview ? null : switcherFor(section);
      return switch (section) {
        EnglishSection.textbook => TextbookLearningPage(
          subject: TextbookSubject.english,
          navigationTitle: navigationTitle,
          navigationToolbarHeight: toolbarHeight,
          showAppBar: !preview,
          bodySwipeWrapper: bodySwipeWrapper,
          headerBuilder: (context) {
            final theme = Theme.of(context);
            return ColoredCard(
              color: theme.colorScheme.primary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('独立拼读主线 · 试学样章', style: theme.textTheme.titleMedium),
                  const SizedBox(height: SpacingTokens.xs),
                  Text(
                    '主课程不依赖学校课本。先体验短元音、合音拼读和短句阅读。',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton.icon(
                      key: const ValueKey('english-phonics-sample-entry'),
                      onPressed: () => unawaited(
                        context.push<void>(AppRoutes.englishPhonicsSample),
                      ),
                      icon: const Icon(Icons.record_voice_over_outlined),
                      label: const Text('试学：短元音 a'),
                    ),
                  ),
                ],
              ),
            );
          },
          emptyStateBuilder: (context) => AppEmptyState(
            icon: Icons.menu_book_outlined,
            title: '先从拼读起步',
            description: '不用先导入课本。先体验字母发音、合音拼读和短句阅读；校内课本之后可以随时添加。',
            actions: [
              FilledButton.icon(
                key: const ValueKey('english-phonics-sample-entry'),
                onPressed: () => unawaited(
                  context.push<void>(AppRoutes.englishPhonicsSample),
                ),
                icon: const Icon(Icons.record_voice_over_outlined),
                label: const Text('开始样章：短元音 a'),
              ),
              OutlinedButton.icon(
                onPressed: () =>
                    unawaited(context.push<void>(AppRoutes.textbookManagement)),
                icon: const Icon(Icons.library_add_outlined),
                label: const Text('家长添加校内课本'),
              ),
            ],
          ),
        ),
        EnglishSection.practice ||
        EnglishSection.review => _EnglishActivityPage(
          section: section,
          navigationTitle: navigationTitle,
          navigationToolbarHeight: toolbarHeight,
          showAppBar: !preview,
          bodySwipeWrapper: bodySwipeWrapper,
        ),
      };
    }

    final pageStorage = ref.watch(_englishPageStorage(_profileId));
    WidgetBuilder sectionPreview(EnglishSection section) =>
        (_) => KeyedSubtree(
          key: ValueKey('english-section-preview-${section.name}'),
          child: PageStorage(
            bucket: pageStorage,
            child: sectionPage(section, preview: true),
          ),
        );

    return SwipeNavigationRegion(
      animateBodyOnly: true,
      transitionKey: _section,
      transitionDirection: _transitionDirection,
      onNext: _section.index < EnglishSection.values.length - 1
          ? () => _select(EnglishSection.values[_section.index + 1])
          : null,
      nextPageBuilder: _section.index < EnglishSection.values.length - 1
          ? sectionPreview(EnglishSection.values[_section.index + 1])
          : null,
      onPrevious: _section.index > 0
          ? () => _select(EnglishSection.values[_section.index - 1])
          : null,
      previousPageBuilder: _section.index > 0
          ? sectionPreview(EnglishSection.values[_section.index - 1])
          : null,
      child: PageStorage(
        bucket: pageStorage,
        child: IndexedStack(
          key: ValueKey(_profileId),
          index: _section.index,
          children: [
            for (final section in EnglishSection.values)
              TickerMode(
                enabled: widget.previewOnly || section == _section,
                child: widget.previewOnly || _visited.contains(section)
                    ? sectionPage(section, preview: widget.previewOnly)
                    : const SizedBox.shrink(),
              ),
          ],
        ),
      ),
    );
  }
}

class _EnglishActivityPage extends ConsumerWidget {
  const _EnglishActivityPage({
    required this.section,
    required this.navigationTitle,
    required this.navigationToolbarHeight,
    required this.showAppBar,
    required this.bodySwipeWrapper,
  });

  final EnglishSection section;
  final Widget? navigationTitle;
  final double navigationToolbarHeight;
  final bool showAppBar;
  final Widget Function(Widget child)? bodySwipeWrapper;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final books = ref.watch(subjectTextbooksProvider(TextbookSubject.english));
    final body = SafeArea(
      top: false,
      bottom: false,
      child: books.isEmpty
          ? const Center(
              child: AppEmptyState(
                icon: Icons.menu_book_outlined,
                title: '暂无英语课本',
                description: '请家长先添加英语课本。',
              ),
            )
          : ListView(
              key: PageStorageKey('english-${section.name}'),
              padding: const EdgeInsets.all(SpacingTokens.md),
              children: [
                for (final (index, book) in books.indexed)
                  _EnglishBookActivity(
                    book: book,
                    section: section,
                    addTopSpacing: index > 0,
                  ),
              ],
            ),
    );
    return Scaffold(
      appBar: showAppBar
          ? AppBar(
              automaticallyImplyLeading: false,
              centerTitle: true,
              titleSpacing: SpacingTokens.sm,
              leadingWidth: SpacingTokens.xxl,
              leading: const SizedBox.shrink(),
              actions: const [SizedBox(width: SpacingTokens.xxl * 2)],
              title: navigationTitle,
              toolbarHeight: navigationToolbarHeight,
            )
          : null,
      body: bodySwipeWrapper?.call(body) ?? body,
    );
  }
}

class _EnglishBookActivity extends ConsumerWidget {
  const _EnglishBookActivity({
    required this.book,
    required this.section,
    required this.addTopSpacing,
  });

  final Textbook book;
  final EnglishSection section;
  final bool addTopSpacing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final content = ref.watch(englishCourseProvider(book.pdfSha256));
    final group = content.when(
      loading: () => const Padding(
        padding: EdgeInsets.all(SpacingTokens.lg),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (_, _) => AppTileGroup(
        children: [
          AppTile(
            icon: Icons.refresh,
            iconColor: theme.colorScheme.primary,
            title: '课程暂时无法读取',
            subtitle: '${book.volumeLabel} · 点击重试',
            onTap: () => ref.invalidate(englishCourseProvider(book.pdfSha256)),
          ),
        ],
      ),
      data: (course) {
        if (course == null) {
          return AppTileGroup(
            children: [
              AppTile(
                icon: Icons.edit_note_outlined,
                iconColor: theme.colorScheme.primary,
                title: '课程尚未整理',
                subtitle: '${book.volumeLabel} · 请家长整理并核对课程',
                onTap: () => context.push(
                  AppRoutes.englishBookOf(book.pdfSha256, review: true),
                ),
              ),
            ],
          );
        }
        final repository = ref.watch(
          englishProgressRepositoryProvider(book.pdfSha256),
        );
        if (repository == null) {
          return AppTileGroup(
            children: [
              AppTile(
                icon: Icons.refresh,
                iconColor: theme.colorScheme.primary,
                title: '课程暂时无法读取',
                subtitle: '${book.volumeLabel} · 点击重试',
                onTap: () =>
                    ref.invalidate(englishCourseProvider(book.pdfSha256)),
              ),
            ],
          );
        }
        final voice = ref.watch(englishVoiceProvider);
        if (section == EnglishSection.practice) {
          final voiceKey = voice == null ? null : englishVoiceKey(voice);
          final questionsByKind = {
            for (final kind in EnglishPracticeKind.values)
              kind: buildEnglishQuestions(course, kind, voiceKey: voiceKey),
          };
          final availableKindCount = questionsByKind.values
              .where((questions) => questions.isNotEmpty)
              .length;
          final itemCount = questionsByKind.values.fold<int>(
            0,
            (count, questions) => count + questions.length,
          );
          if (availableKindCount == 0) {
            return AppEmptyState(
              icon: Icons.extension_outlined,
              title: '暂无可用练习',
              description: '${book.volumeLabel} · 暂无已核对的可练题目',
            );
          }
          return AppTileGroup(
            children: [
              AppTile(
                icon: Icons.extension_outlined,
                iconColor: theme.colorScheme.primary,
                title: '开始练习',
                subtitle: '${book.volumeLabel} · $itemCount 项可练',
                onTap: () => context.push(
                  AppRoutes.englishBookOf(book.pdfSha256, action: 'practice'),
                ),
              ),
            ],
          );
        }

        final dueKeys = repository.dueKeys(course, DateTime.now());
        final retryKeys = repository.retryKeys(course);
        final dueCount = _englishQuestionsForKeys(
          course,
          dueKeys,
          voice == null ? null : englishVoiceKey(voice),
        ).length;
        final retryCount = _englishQuestionsForKeys(
          course,
          retryKeys,
          voice == null ? null : englishVoiceKey(voice),
        ).length;
        final children = <AppTile>[
          if (dueCount > 0)
            AppTile(
              icon: Icons.event_repeat,
              iconColor: theme.colorScheme.primary,
              title: '到期复习 · $dueCount 项',
              subtitle: book.volumeLabel,
              onTap: () => context.push(
                AppRoutes.englishBookOf(
                  book.pdfSha256,
                  action: 'practice',
                  due: true,
                ),
              ),
            ),
          if (retryCount > 0)
            AppTile(
              icon: Icons.replay,
              iconColor: theme.colorScheme.primary,
              title: '再练一遍 · $retryCount 项',
              subtitle: book.volumeLabel,
              onTap: () => context.push(
                AppRoutes.englishBookOf(
                  book.pdfSha256,
                  action: 'practice',
                  retry: true,
                ),
              ),
            ),
        ];
        if (children.isEmpty) {
          return AppEmptyState(
            icon: Icons.event_available_outlined,
            title: '暂无到期或需再练内容',
            description: book.volumeLabel,
          );
        }
        return AppTileGroup(children: children);
      },
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (addTopSpacing) const SizedBox(height: SpacingTokens.md),
        group,
      ],
    );
  }
}

List<EnglishQuestion> _englishQuestionsForKeys(
  EnglishCourse course,
  Set<String> keys,
  String? voiceKey,
) => [
  for (final kind in EnglishPracticeKind.values)
    ...buildEnglishQuestions(
      course,
      kind,
      targetKeys: keys,
      voiceKey: voiceKey,
    ),
];

class EnglishPracticeHubPage extends ConsumerWidget {
  const EnglishPracticeHubPage({
    super.key,
    required this.bookId,
    this.lessonId,
    this.due = false,
    this.retry = false,
    this.targetKey,
  });
  final String bookId;
  final String? lessonId;
  final bool due, retry;
  final String? targetKey;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(dayKeyProvider);
    final voice = ref.watch(englishVoiceProvider), theme = Theme.of(context);
    ref.watch(englishProgressProvider(bookId));
    return AppScaffold(
      appBar: AppBar(
        title: Text(
          due
              ? '到期复习'
              : retry
              ? '再练一遍'
              : '英语练习',
        ),
      ),
      body: SafeArea(
        top: false,
        child: EnglishCourseBody(
          bookId: bookId,
          builder: (_, course) {
            final repository = ref.watch(
              englishProgressRepositoryProvider(bookId),
            )!;
            final keys = targetKey != null
                ? {targetKey!}
                : due
                ? repository.dueKeys(course, DateTime.now())
                : retry
                ? repository.retryKeys(course)
                : null;
            final questionsByKind = {
              for (final kind in EnglishPracticeKind.values)
                kind: buildEnglishQuestions(
                  course,
                  kind,
                  lessonId: lessonId,
                  targetKeys: keys,
                  voiceKey: voice == null ? null : englishVoiceKey(voice),
                ),
            };
            return ListView(
              padding: const EdgeInsets.all(SpacingTokens.md),
              children: [
                if (lessonId != null) ...[
                  Text(
                    '${course.lesson(lessonId!)?.unitTitle ?? ''} · ${course.lesson(lessonId!)?.title ?? ''}',
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: SpacingTokens.md),
                ],
                AppTileGroup(
                  children: [
                    for (final kind in EnglishPracticeKind.values)
                      AppTile(
                        icon: Icons.extension_outlined,
                        iconColor: theme.colorScheme.primary,
                        title: kind.label,
                        subtitle: questionsByKind[kind]!.isEmpty
                            ? (kind == EnglishPracticeKind.listening
                                  ? '需核对词语和英语示范'
                                  : '暂无可练题目')
                            : '${questionsByKind[kind]!.length} 项可练',
                        trailing: questionsByKind[kind]!.isEmpty
                            ? const SizedBox.shrink()
                            : null,
                        onTap: questionsByKind[kind]!.isEmpty
                            ? null
                            : () => context.push(
                                AppRoutes.englishBookOf(
                                  bookId,
                                  action: 'practice',
                                  kind: kind.name,
                                  lesson: lessonId,
                                  due: due,
                                  retry: retry,
                                  targetKey: targetKey,
                                ),
                              ),
                      ),
                  ],
                ),
                if (keys != null) ...[
                  englishHeading(context, '本次复习内容'),
                  AppTileGroup(
                    children: [
                      for (final kind in EnglishPracticeKind.values)
                        for (final q in questionsByKind[kind]!)
                          AppTile(
                            icon: Icons.replay,
                            iconColor: theme.colorScheme.primary,
                            title: q.target.text,
                            titleMaxLines: 3,
                            subtitle:
                                '${course.lesson(q.lessonId)?.title} · ${kind.label}',
                            onTap: () => context.push(
                              AppRoutes.englishBookOf(
                                bookId,
                                action: 'practice',
                                kind: kind.name,
                                lesson: q.lessonId,
                                due: due,
                                retry: retry,
                                targetKey: q.recordKey,
                              ),
                            ),
                          ),
                    ],
                  ),
                ],
                TextButton(
                  onPressed: () => context.push(
                    AppRoutes.englishBookOf(bookId, review: true),
                  ),
                  child: const Text('家长整理课程'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
