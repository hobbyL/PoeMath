import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/domain/textbook_lesson_content.dart';
import 'package:poemath/domain/textbook_narration.dart';
import 'package:poemath/core/services/tts/narration_session.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';
import 'package:poemath/features/textbook/widgets/textbook_course_content.dart';
import 'package:poemath/features/textbook/recognition/textbook_recognition_overview.dart';
import 'package:poemath/features/textbook/exercise/textbook_exercise_overview.dart';
import 'package:poemath/features/textbook/writing/textbook_writing_overview.dart';

/// 当前原书页对应的课文内容；认一认可进入本课生字练习。
class TextbookLessonContentPage extends ConsumerStatefulWidget {
  const TextbookLessonContentPage({
    super.key,
    required this.bookId,
    required this.section,
    required this.pages,
    this.routeObserver,
  });

  final String bookId;
  final TextbookContentSection? section;
  final List<int> pages;
  final RouteObserver<ModalRoute<dynamic>>? routeObserver;

  @override
  ConsumerState<TextbookLessonContentPage> createState() =>
      _TextbookLessonContentPageState();
}

class _TextbookLessonContentPageState
    extends ConsumerState<TextbookLessonContentPage>
    with WidgetsBindingObserver, RouteAware {
  String get bookId => widget.bookId;
  TextbookContentSection? get section => widget.section;
  List<int> get pages => widget.pages;
  late final TtsService _tts;
  NarrationSession? _session;
  NarrationState? _state;
  int _activeSessionId = -1;
  TextbookNarrationSegment? _segment;
  List<TextbookCourseLesson> _lessons = [];
  final _scroll = ScrollController();
  final _lessonKeys = <String, GlobalKey>{};
  final _wordKey = GlobalKey();
  ModalRoute<dynamic>? _route;
  bool _leaving = false;
  bool _changingControl = false;
  bool _openingRecognition = false;
  bool _openingWriting = false;
  bool _choosingWritingLesson = false;
  bool _showPinyin = false;
  int _recognitionNavigationGeneration = 0;

  @override
  void initState() {
    super.initState();
    _tts = ref.read(ttsServiceProvider);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      widget.routeObserver?.unsubscribe(this);
      _route = route;
      if (route != null) widget.routeObserver?.subscribe(this, route);
    }
  }

  @override
  void didUpdateWidget(covariant TextbookLessonContentPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId != bookId ||
        oldWidget.section != section ||
        !listEquals(oldWidget.pages, pages)) {
      _recognitionNavigationGeneration++;
      unawaited(_stop());
      _lessonKeys.clear();
      _showPinyin = false;
    }
  }

  @override
  void didPushNext() {
    _recognitionNavigationGeneration++;
    unawaited(_stop());
  }

  @override
  void didPop() {
    _recognitionNavigationGeneration++;
    unawaited(_stop());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      unawaited(_stop());
    }
  }

  @override
  void dispose() {
    _leaving = true;
    widget.routeObserver?.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stop());
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _stop() async {
    final session = _session;
    final ownsService =
        session != null && _activeSessionId == _tts.currentSessionId;
    _session = null;
    _activeSessionId = -1;
    if (mounted && !_leaving) {
      setState(() {
        _state = null;
        _segment = null;
      });
    }
    try {
      if (ownsService) {
        await _tts.stop();
      } else {
        await session?.cancel();
      }
    } on Object {
      /* 导航退出仍完成，播放器 dispose 与会话身份负责兜底。 */
    }
  }

  void _start(List<TextbookCourseLesson> lessons) {
    final plan = buildTextbookNarration(lessons);
    if (plan.isEmpty) return;
    try {
      final cache = ref.read(textbookFileServiceProvider).narrationCache;
      final session = _tts.startNarration(
        plan.map((segment) => segment.text).toList(),
        bookId: bookId,
        cache: cache,
        onState: (state, id) {
          if (!mounted || _leaving || id != _activeSessionId) return;
          setState(() {
            _state = state;
            if (state.status == NarrationStatus.completed ||
                state.status == NarrationStatus.stopped) {
              _segment = null;
              _session = null;
              _activeSessionId = -1;
            }
          });
        },
        onSegmentStart: (index, id) {
          if (!mounted || _leaving || id != _activeSessionId) return;
          setState(() => _segment = plan[index]);
          unawaited(_reveal(plan[index], id));
        },
      );
      _session = session;
      _activeSessionId = session.sessionId;
      setState(() {
        _segment = null;
        _state = const NarrationState(NarrationStatus.preparing, 0);
      });
    } on Object {
      if (!mounted || _leaving) return;
      setState(() => _state = null);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('朗读暂时不可用，请稍后重试。')));
    }
  }

  Future<void> _control() async {
    if (_changingControl) return;
    _changingControl = true;
    try {
      final session = _session;
      if (session == null) {
        _start(_lessons);
      } else if (_state?.status == NarrationStatus.failed) {
        session.retry();
      } else if (_state?.status == NarrationStatus.paused) {
        await session.resume();
      } else {
        await session.pause();
      }
    } on Object {
      if (mounted && !_leaving) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('语音操作失败，可停止后重试。')));
      }
    } finally {
      _changingControl = false;
    }
  }

  Future<void> _reveal(TextbookNarrationSegment segment, int sessionId) async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    bool current() =>
        mounted &&
        !_leaving &&
        sessionId == _activeSessionId &&
        identical(segment, _segment);
    await WidgetsBinding.instance.endOfFrame;
    for (var step = 0; step < 200 && current(); step++) {
      final word = _wordKey.currentContext;
      if (word != null) {
        if (!word.mounted) return;
        await Scrollable.ensureVisible(
          word,
          alignment: 0.25,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 200),
        );
        return;
      }
      if (!_scroll.hasClients) return;
      final target = _lessons.indexWhere(
        (lesson) => lesson.id == segment.lessonId,
      );
      final mountedIndices = [
        for (final (index, lesson) in _lessons.indexed)
          if (_lessonKeys[lesson.id]?.currentContext != null) index,
      ];
      final direction =
          mountedIndices.isNotEmpty && target < mountedIndices.first ? -1 : 1;
      final position = _scroll.position;
      final next = (position.pixels + direction * position.viewportDimension)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if (next == position.pixels) return;
      _scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  String _rangeText(
    TextbookCourseLesson lesson,
    TextbookRecitationRange range,
  ) {
    final paragraph = lesson.paragraphs.firstWhere(
      (paragraph) => paragraph.id == range.paragraphId,
    );
    return String.fromCharCodes(
      paragraph.text.runes.toList().sublist(range.start, range.end),
    );
  }

  String _emptyLabel(
    TextbookCourseLesson lesson,
    TextbookContentSection section,
  ) {
    if (lesson.coverage[section.category] == TextbookCoverage.notApplicable) {
      return switch (section) {
        TextbookContentSection.reading => '原书未要求本课阅读课文。',
        TextbookContentSection.recognition => '原书未要求本课会认字。',
        TextbookContentSection.recitation => '原书未要求本课背诵。',
        TextbookContentSection.writing => '原书未要求本课会写字。',
        TextbookContentSection.exercise => '原书未要求本课练习。',
      };
    }
    if (section == TextbookContentSection.exercise) return '本课尚未整理练习。';
    return '本课尚未整理${textbookCourseCategoryLabels[section.category]}。';
  }

  Widget _recitations(BuildContext context, TextbookCourseLesson lesson) {
    final style = Theme.of(context).textTheme.titleSmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, recitation) in lesson.recitations.indexed) ...[
          if (index > 0) const SizedBox(height: SpacingTokens.lg),
          Text(recitation.instruction, style: style),
          for (final range in recitation.ranges) ...[
            const SizedBox(height: SpacingTokens.md),
            SelectableText(
              '　　${_rangeText(lesson, range).trimLeft()}',
              style: style,
            ),
          ],
        ],
      ],
    );
  }

  Widget _lesson(
    BuildContext context,
    TextbookCourseLesson lesson,
    TextbookContentSection section, {
    required bool showTitle,
    bool readingLoading = false,
  }) {
    final theme = Theme.of(context);
    final coursePack = ref.read(textbookCourseProvider(bookId)).valueOrNull;
    final targets = coursePack == null
        ? const <TextbookCourseNode>[]
        : textbookVisibleTargets(coursePack, lesson, section);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTitle) ...[
          Text(
            lesson.title,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: SpacingTokens.md),
        ],
        if (readingLoading)
          const Center(child: CircularProgressIndicator())
        else if (targets.isEmpty)
          AppEmptyState(
            icon: Icons.menu_book_outlined,
            title: _emptyLabel(lesson, section),
          )
        else
          switch (section) {
            TextbookContentSection.reading => TextbookCourseParagraphsContent(
              paragraphs: lesson.paragraphs,
              showPinyin: _showPinyin,
              preserveLineBreaks: lesson.kind == 'poetry',
              readingLayouts:
                  ref
                      .watch(
                        textbookReadingLayoutProvider((
                          bookId: bookId,
                          lessonId: lesson.id,
                        )),
                      )
                      .valueOrNull ??
                  const {},
              activeRanges: _segment?.lessonId == lesson.id
                  ? _segment!.spans
                  : const [],
              activeStartKey: _segment?.lessonId == lesson.id ? _wordKey : null,
            ),
            TextbookContentSection.recognition => TextbookRecognitionOverview(
              bookId: bookId,
              lesson: lesson,
              routeObserver: widget.routeObserver,
              onRecognize: (targetId) =>
                  unawaited(_openRecognition(lesson.id, targetId)),
            ),
            TextbookContentSection.recitation => _recitations(context, lesson),
            TextbookContentSection.writing => TextbookWritingOverview(
              bookId: bookId,
              lesson: lesson,
              onPractice: (targetId) =>
                  unawaited(_openWriting(lesson.id, targetId)),
            ),
            TextbookContentSection.exercise => TextbookExerciseOverview(
              bookId: bookId,
              lesson: lesson,
              exercises: targets.cast<TextbookCourseExercise>(),
            ),
          },
      ],
    );
    return KeyedSubtree(
      key: _lessonKeys.putIfAbsent(lesson.id, GlobalKey.new),
      // 字卡与练习题自带卡片，不再增加整课的背景和内边距。
      child:
          section == TextbookContentSection.recognition ||
              section == TextbookContentSection.writing ||
              section == TextbookContentSection.exercise
          ? KeyedSubtree(
              key: ValueKey('textbook-content-${lesson.id}'),
              child: content,
            )
          : ColoredCard(
              key: ValueKey('textbook-content-${lesson.id}'),
              color: theme.colorScheme.primary,
              child: content,
            ),
    );
  }

  Future<void> _openRecognition(String lessonId, String targetId) async {
    if (_openingRecognition) return;
    _openingRecognition = true;
    final generation = _recognitionNavigationGeneration;
    bool canNavigate() =>
        mounted &&
        !_leaving &&
        _route?.isCurrent != false &&
        generation == _recognitionNavigationGeneration;
    try {
      await _stop();
      if (!canNavigate()) return;
      bool configured;
      try {
        final repository = ref.read(settingsRepositoryProvider);
        configured = switch (repository.speechRecognitionMode) {
          SpeechRecognitionMode.tencent =>
            (await repository.loadSpeechRecognitionSettings()).hasCredentials,
          SpeechRecognitionMode.doubao || SpeechRecognitionMode.wetype => true,
          SpeechRecognitionMode.offline =>
            await ref.read(offlineAsrModelManagerProvider).isReady(),
        };
      } on Object {
        if (mounted && canNavigate()) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('无法读取语音识别配置，请重试')));
        }
        return;
      }
      if (!mounted || !canNavigate()) return;
      await context.push(
        configured
            ? AppRoutes.textbookRecognitionOf(
                bookId,
                lessonId,
                'practice',
                targetId: targetId,
              )
            : AppRoutes.speechRecognitionSettings,
      );
    } finally {
      _openingRecognition = false;
    }
  }

  /// 进入单字书写练习。与 [_openRecognition] 同款防抖 + 路由守卫 +
  /// 先停朗读再导航；写一写无需读取语音识别配置，因此无配置分支。
  Future<void> _openWriting(String lessonId, String targetId) async {
    await _openWritingRoute(
      AppRoutes.textbookWritingOf(bookId, lessonId, targetId),
    );
  }

  Future<void> _openDictation(List<TextbookCourseLesson> lessons) =>
      _openWritingLesson(
        lessons,
        selectionTitle: '选择听写课文',
        selectionIcon: Icons.hearing_outlined,
        routeForLesson: (lessonId) =>
            AppRoutes.textbookDictationOf(bookId, lessonId),
      );

  Future<void> _openWritingRecords(List<TextbookCourseLesson> lessons) =>
      _openWritingLesson(
        lessons,
        selectionTitle: '选择练习记录课文',
        selectionIcon: Icons.history_outlined,
        routeForLesson: (lessonId) =>
            AppRoutes.textbookWritingRecordsOf(bookId, lessonId),
      );

  Future<void> _openWritingLesson(
    List<TextbookCourseLesson> lessons, {
    required String selectionTitle,
    required IconData selectionIcon,
    required String Function(String lessonId) routeForLesson,
  }) async {
    if (_openingWriting || _choosingWritingLesson || lessons.isEmpty) return;
    _choosingWritingLesson = true;
    try {
      final selection = lessons.length == 1
          ? Future<String?>.value(lessons.single.id)
          : showModalBottomSheet<String>(
              context: context,
              isScrollControlled: true,
              useSafeArea: true,
              builder: (sheetContext) => SafeArea(
                top: false,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(SpacingTokens.md),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        selectionTitle,
                        style: Theme.of(sheetContext).textTheme.titleMedium,
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      for (final lesson in lessons)
                        AppTile(
                          icon: selectionIcon,
                          iconColor: Theme.of(sheetContext).colorScheme.primary,
                          title: lesson.title,
                          subtitle: '${lesson.writingCharacters.length} 个会写字',
                          flat: true,
                          onTap: () => Navigator.pop(sheetContext, lesson.id),
                        ),
                    ],
                  ),
                ),
              ),
            );
      // 弹出课文选择本身也会触发 didPushNext；从弹层已打开的代次开始守卫。
      final generation = _recognitionNavigationGeneration;
      final lessonId = await selection;
      if (!mounted ||
          _leaving ||
          _route?.isCurrent == false ||
          generation != _recognitionNavigationGeneration ||
          lessonId == null ||
          !_lessons.any(
            (lesson) =>
                lesson.id == lessonId && lesson.writingCharacters.isNotEmpty,
          )) {
        return;
      }
      await _openWritingRoute(routeForLesson(lessonId));
    } finally {
      _choosingWritingLesson = false;
    }
  }

  Future<void> _openWritingRoute(String path) async {
    if (_openingWriting) return;
    _openingWriting = true;
    final generation = _recognitionNavigationGeneration;
    bool canNavigate() =>
        mounted &&
        !_leaving &&
        _route?.isCurrent != false &&
        generation == _recognitionNavigationGeneration;
    try {
      await _stop();
      if (!mounted || !canNavigate()) return;
      await context.push(path);
    } finally {
      _openingWriting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = section;
    final course = ref.watch(textbookCourseProvider(bookId));
    final pack = course.valueOrNull;
    final matchingLessons = pack == null
        ? const <TextbookCourseLesson>[]
        : textbookLessonsForPages(pack, pages);
    final readingLessons = selected == TextbookContentSection.reading
        ? matchingLessons
              .where((lesson) => lesson.paragraphs.isNotEmpty)
              .toList()
        : const <TextbookCourseLesson>[];
    // 有课文可读时聚焦正文；全部无正文时仍保留真实的未整理/无要求提示。
    final selectedLessons = readingLessons.isNotEmpty
        ? readingLessons
        : matchingLessons;
    final reading = {
      if (selected == TextbookContentSection.reading)
        for (final lesson in selectedLessons)
          if (lesson.paragraphs.isNotEmpty)
            lesson.id: ref.watch(
              textbookReadingContentProvider((
                bookId: bookId,
                lessonId: lesson.id,
              )),
            ),
    };
    final readingReady = reading.values.every((value) => !value.isLoading);
    final lessons = [
      for (final lesson in selectedLessons)
        reading[lesson.id]?.valueOrNull?.lesson ?? lesson,
    ];
    _lessons = lessons;
    final writingLessons = [
      for (final lesson in lessons)
        if (lesson.writingCharacters.isNotEmpty) lesson,
    ];
    final isWide = MediaQuery.sizeOf(context).width >= 420;
    final title = selected == null
        ? '课文内容'
        : lessons.length == 1
        ? '${selected.label}·${lessons.single.title}'
        : selected.label;
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      bottomNavigationBar: _session == null
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(SpacingTokens.md),
                child: Row(
                  children: [
                    if (_state?.status == NarrationStatus.preparing ||
                        _state?.status == NarrationStatus.buffering) ...[
                      const SizedBox(
                        width: SpacingTokens.md,
                        height: SpacingTokens.md,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: SpacingTokens.sm),
                    ],
                    Expanded(
                      child: Text(switch (_state?.status) {
                        NarrationStatus.preparing => '正在准备朗读…',
                        NarrationStatus.buffering => '正在准备下一段…',
                        NarrationStatus.paused => '已暂停',
                        NarrationStatus.failed =>
                          _state?.message ?? '朗读遇到问题，请重试',
                        _ => '正在朗读',
                      }, style: Theme.of(context).textTheme.bodySmall),
                    ),
                  ],
                ),
              ),
            ),
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (selected == TextbookContentSection.writing &&
              writingLessons.isNotEmpty) ...[
            if (isWide)
              TextButton.icon(
                key: const ValueKey('writing-dictation-entry'),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.onSurface,
                ),
                onPressed: () => unawaited(_openDictation(writingLessons)),
                icon: const Icon(Icons.hearing_outlined),
                label: const Text('听写'),
              )
            else
              IconButton(
                key: const ValueKey('writing-dictation-entry'),
                tooltip: '听写',
                onPressed: () => unawaited(_openDictation(writingLessons)),
                icon: const Icon(Icons.hearing_outlined),
              ),
            IconButton(
              key: const ValueKey('writing-records-entry'),
              tooltip: '练习记录',
              onPressed: () => unawaited(_openWritingRecords(writingLessons)),
              icon: const Icon(Icons.history_outlined),
            ),
          ],
          if (selected == TextbookContentSection.reading &&
              lessons.any((lesson) => lesson.paragraphs.isNotEmpty)) ...[
            IconButton(
              tooltip: _showPinyin ? '隐藏拼音' : '显示拼音',
              isSelected: _showPinyin,
              onPressed: () => setState(() => _showPinyin = !_showPinyin),
              icon: const Icon(Icons.abc_rounded),
            ),
            IconButton(
              tooltip: _session == null
                  ? '朗读课文'
                  : _state?.status == NarrationStatus.paused
                  ? '继续朗读'
                  : _state?.status == NarrationStatus.failed
                  ? '重试朗读'
                  : '暂停朗读',
              onPressed: readingReady ? _control : null,
              icon: Icon(
                _session == null
                    ? Icons.volume_up_outlined
                    : _state?.status == NarrationStatus.paused
                    ? Icons.play_arrow_rounded
                    : _state?.status == NarrationStatus.failed
                    ? Icons.refresh_rounded
                    : Icons.pause_rounded,
              ),
            ),
          ],
        ],
      ),
      body: SafeArea(
        child: selected == null
            ? const AppEmptyState(
                icon: Icons.menu_book_outlined,
                title: '找不到这类课文内容。',
                description: '请返回课本重新选择。',
              )
            : course.when(
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, __) => AppEmptyState(
                  icon: Icons.error_outline,
                  title: '课文内容加载失败',
                  actions: [
                    TextButton(
                      onPressed: () =>
                          ref.invalidate(textbookCourseProvider(bookId)),
                      child: const Text('重试'),
                    ),
                  ],
                ),
                data: (pack) {
                  if (lessons.isEmpty) {
                    return const AppEmptyState(
                      icon: Icons.menu_book_outlined,
                      title: '当前页暂无对应课目',
                      description: '请翻到课文页后再查看。',
                    );
                  }
                  return ListView.separated(
                    controller: _scroll,
                    padding: const EdgeInsets.all(SpacingTokens.md),
                    itemCount: lessons.length,
                    separatorBuilder: (_, __) =>
                        const SizedBox(height: SpacingTokens.md),
                    itemBuilder: (context, index) => _lesson(
                      context,
                      lessons[index],
                      selected,
                      showTitle: lessons.length > 1,
                      readingLoading:
                          reading[lessons[index].id]?.isLoading ?? false,
                    ),
                  );
                },
              ),
      ),
    );
  }
}
