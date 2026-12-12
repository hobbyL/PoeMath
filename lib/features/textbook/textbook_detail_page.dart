import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/services/textbook_page_number_service.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_page_text.dart';
import 'package:poemath/domain/english_course_parser.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/textbook/widgets/textbook_subject_dialog.dart';
import 'package:poemath/data/models/textbook_toc.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/data/repositories/textbook_repository.dart';
import 'package:poemath/domain/textbook_lesson_content.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';
import 'package:poemath/features/textbook/widgets/textbook_page_dialog.dart';
import 'package:poemath/features/textbook/widgets/textbook_page_layout.dart';
import 'package:poemath/features/textbook/widgets/textbook_page_number_label.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_cover.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_preview.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_view.dart';
import 'package:poemath/features/textbook/widgets/textbook_search_dialog.dart';
import 'package:poemath/features/textbook/widgets/textbook_text_search.dart';
import 'package:poemath/features/textbook/widgets/textbook_toc_dialog.dart';

class TextbookDetailPage extends ConsumerStatefulWidget {
  const TextbookDetailPage({
    super.key,
    required this.bookId,
    this.manage = false,
    this.previewBuilder,
  });
  final String bookId;
  final bool manage;
  final TextbookViewerBuilder? previewBuilder;
  @override
  ConsumerState<TextbookDetailPage> createState() => _TextbookDetailPageState();
}

class _TextbookDetailPageState extends ConsumerState<TextbookDetailPage>
    with WidgetsBindingObserver {
  late final TextbookRepository _repo;
  late final String _profileId;
  int _saveRevision = 0;
  bool _saveFailed = false;
  bool _recentSaved = false;
  bool _recentSaving = false;
  bool _recentSaveFailed = false;
  bool _previewVisible = true;
  bool _turning = false;
  int _previewPage = 1;
  int _previewRevision = 0;
  int _englishTapRevision = 0;
  String? _englishTapFeedback;
  bool _englishTapPreparing = false;
  Timer? _englishTapFeedbackTimer;
  TextbookGoToPage? _goToPage;
  TextbookSearch? _search;
  TextbookTocLoader? _toc;
  TextbookPageNumberService? _pageNumbers;
  EnglishAudio? _englishAudio;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repo = ref.read(textbookRepositoryProvider);
    _profileId = ProfileScope.currentId;
    _previewPage = _repo.reading(_profileId, widget.bookId).page;
  }

  @override
  void didUpdateWidget(covariant TextbookDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookId == widget.bookId) return;
    unawaited(_englishAudio?.stop());
    _englishAudio = null;
    _previewPage = _repo.reading(_profileId, widget.bookId).page;
    _previewRevision++;
    _saveRevision++;
    _englishTapFeedbackTimer?.cancel();
    _englishTapFeedback = null;
    _englishTapPreparing = false;
    _saveFailed = false;
    _recentSaved = false;
    _recentSaving = false;
    _recentSaveFailed = false;
    _previewVisible = true;
    _turning = false;
    _goToPage = null;
    _search = null;
    _toc = null;
    _pageNumbers = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _englishTapRevision++;
      _clearEnglishTapFeedback();
      unawaited(_englishAudio?.stop());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _englishTapRevision++;
    _englishTapFeedbackTimer?.cancel();
    unawaited(_englishAudio?.stop());
    super.dispose();
  }

  Future<void> _savePreviewPage(Textbook book, int page) async {
    final revision = ++_saveRevision;
    try {
      // 入队即捕获书籍、页码与档案；离页后继续完成持久化。
      await _repo.savePage(_profileId, book, page);
      if (mounted && revision == _saveRevision && _saveFailed) {
        setState(() => _saveFailed = false);
      }
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '阅读位置保存失败',
        tag: 'Textbook',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted && revision == _saveRevision) {
        setState(() => _saveFailed = true);
      }
    }
  }

  Future<void> _markOpened(Textbook book) async {
    if (widget.manage || _recentSaved || _recentSaving) return;
    _recentSaving = true;
    final id = book.pdfSha256;
    try {
      await _repo.markOpened(_profileId, id);
      if (mounted && widget.bookId == id) {
        setState(() {
          _recentSaved = true;
          _recentSaveFailed = false;
        });
      }
    } on Object catch (error) {
      AppLogger.e('最近阅读保存失败', tag: 'Textbook', error: error);
      if (mounted && widget.bookId == id) {
        setState(() => _recentSaveFailed = true);
      }
    } finally {
      if (mounted && widget.bookId == id) _recentSaving = false;
    }
  }

  Future<void> _read() =>
      _openRoute(AppRoutes.textbookReadOf(widget.bookId), extra: _previewPage);

  Future<void> _review() async {
    final book = ref
        .read(textbookListProvider)
        .where((b) => b.pdfSha256 == widget.bookId)
        .firstOrNull;
    if (book == null) return;
    var subject = book.subject;
    if (subject == TextbookSubject.unknown) {
      final selected = await confirmTextbookSubject(context, ref, book);
      if (!mounted || selected == null) return;
      subject = selected;
    }
    await _openRoute(
      subject == TextbookSubject.english
          ? AppRoutes.englishBookOf(widget.bookId, review: true)
          : subject == TextbookSubject.math
          ? AppRoutes.mathTextbookReviewOf(widget.bookId)
          : AppRoutes.textbookReviewOf(widget.bookId),
      suspendPreview: subject != TextbookSubject.chinese,
    );
  }

  Future<void> _showContent(TextbookContentSection section, List<int> pages) =>
      _openRoute(
        AppRoutes.textbookContentOf(widget.bookId, section.name, pages),
        suspendPreview: false,
      );

  Future<void> _openRoute(
    String route, {
    Object? extra,
    bool suspendPreview = true,
  }) async {
    if (suspendPreview) {
      setState(() {
        _previewVisible = false;
        _goToPage = null;
        _search = null;
        _toc = null;
        _pageNumbers = null;
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    try {
      await context.push(route, extra: extra);
    } finally {
      if (suspendPreview && mounted) {
        setState(() {
          _previewVisible = true;
          _previewRevision++;
        });
      }
    }
  }

  Future<void> _turnPage(int page, int pageCount) async {
    final goToPage = _goToPage;
    if (_turning || goToPage == null || page < 1 || page > pageCount) return;
    setState(() => _turning = true);
    try {
      await goToPage(page);
    } on Object catch (error) {
      AppLogger.e('预览翻页失败', tag: 'Textbook', error: error);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('翻页失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _turning = false);
    }
  }

  Future<void> _jumpToPage(Textbook book) async {
    final page = await showDialog<int>(
      context: context,
      builder: (_) => TextbookPageDialog(
        page: _previewPage,
        pageCount: book.pageCount,
        pageNumbers: _pageNumbers,
      ),
    );
    if (page != null && mounted) await _turnPage(page, book.pageCount);
  }

  Future<void> _searchBook(Textbook book) async {
    final search = _search;
    if (search == null) return;
    final page = await showDialog<int>(
      context: context,
      builder: (_) => TextbookSearchDialog(
        pageCount: book.pageCount,
        search: search,
        pageNumbers: _pageNumbers,
      ),
    );
    if (page != null && mounted) await _turnPage(page, book.pageCount);
  }

  void _retryPreview() => setState(() {
    _goToPage = null;
    _search = null;
    _toc = null;
    _pageNumbers = null;
    _previewRevision++;
  });

  Future<void> _showToc(Textbook book) async {
    final toc = _toc;
    if (toc == null) return;
    final page = await showTextbookToc(
      context: context,
      load: toc,
      currentPage: _previewPage,
      pageNumbers: _pageNumbers,
    );
    if (page != null && mounted) await _turnPage(page, book.pageCount);
  }

  Widget _detailScaffold({
    required Widget body,
    Widget? bottomNavigationBar,
    bool showToc = false,
    VoidCallback? onToc,
    VoidCallback? onReview,
    VoidCallback? onSubject,
  }) {
    final colors = Theme.of(context).colorScheme;
    final buttonStyle = IconButton.styleFrom(
      backgroundColor: colors.surface,
      foregroundColor: colors.onSurface,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final layout = TextbookPageLayout.forWidth(
          constraints.maxWidth - MediaQuery.paddingOf(context).horizontal,
        );
        Widget tocButton({ButtonStyle? style}) => IconButton(
          tooltip: '目录',
          style: style,
          onPressed: onToc,
          icon: const Icon(Icons.toc_rounded),
        );
        Widget reviewButton({ButtonStyle? style}) => IconButton(
          tooltip: '内容审核',
          style: style,
          onPressed: onReview,
          icon: const Icon(Icons.fact_check_outlined),
        );
        Widget subjectButton({ButtonStyle? style}) => IconButton(
          tooltip: '教材学科',
          style: style,
          onPressed: onSubject,
          icon: const Icon(Icons.category_outlined),
        );
        return AppScaffold(
          backgroundScene: PineInkScene.study,
          bottomNavigationBar: bottomNavigationBar,
          appBar: layout.doublePage
              ? null
              : AppBar(
                  leadingWidth: showToc ? SpacingTokens.minTapTarget * 2 : null,
                  leading: showToc
                      ? Row(
                          children: [
                            const SizedBox(
                              width: SpacingTokens.minTapTarget,
                              child: Center(child: BackButton()),
                            ),
                            SizedBox(
                              width: SpacingTokens.minTapTarget,
                              child: Center(child: tocButton()),
                            ),
                          ],
                        )
                      : const BackButton(),
                  title: const Text('教材详情'),
                  actions: [
                    if (onSubject != null) subjectButton(),
                    if (onReview != null) reviewButton(),
                  ],
                ),
          body: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                body,
                if (layout.doublePage)
                  PositionedDirectional(
                    top: 0,
                    start: 0,
                    end: 0,
                    height: kToolbarHeight,
                    child: Row(
                      children: [
                        SizedBox(
                          width: SpacingTokens.minTapTarget,
                          child: Center(child: BackButton(style: buttonStyle)),
                        ),
                        if (showToc)
                          SizedBox(
                            width: SpacingTokens.minTapTarget,
                            child: Center(child: tocButton(style: buttonStyle)),
                          ),
                        const Spacer(),
                        if (onSubject != null)
                          subjectButton(style: buttonStyle),
                        if (onReview != null) reviewButton(style: buttonStyle),
                      ],
                    ),
                  ),
                if (_englishTapFeedback != null)
                  _englishTapFeedbackOverlay(layout),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _preview(String path, Textbook book, TextbookPageLayout layout) {
    final revision = _previewRevision;
    final canSpeakEnglish =
        book.subject == TextbookSubject.english && !widget.manage;
    final englishCourse = canSpeakEnglish
        ? ref.watch(englishCourseProvider(book.pdfSha256)).valueOrNull
        : null;
    final audio = canSpeakEnglish
        ? ref.watch(englishAudioProvider(englishAudioKey(book.pdfSha256)))
        : null;
    final voice = canSpeakEnglish ? ref.watch(englishVoiceProvider) : null;
    _englishAudio = audio;
    final previous = layout.previous(_previewPage, book.pageCount);
    final next = layout.next(_previewPage, book.pageCount);
    final canTurn = !_turning && _previewVisible && _goToPage != null;
    final options = TextbookViewerOptions(
      path: path,
      contentCache: ref.read(textbookFileServiceProvider).contentCache(book),
      initialPage: _previewPage.clamp(1, book.pageCount),
      onPageChanged: (page) {
        if (mounted && _previewVisible && revision == _previewRevision) {
          final nextPage = page.clamp(1, book.pageCount);
          if (nextPage == _previewPage) return;
          _englishTapRevision++;
          _clearEnglishTapFeedback();
          unawaited(audio?.stop());
          setState(() => _previewPage = nextPage);
          unawaited(_savePreviewPage(book, nextPage));
        }
      },
      onPageTap: audio == null
          ? null
          : (page, position, pageText) {
              final tapRevision = ++_englishTapRevision;
              _clearEnglishTapFeedback();
              unawaited(
                _speakEnglishAt(
                  context,
                  englishCourse,
                  page,
                  position,
                  pageText,
                  audio,
                  voice,
                  tapRevision,
                ),
              );
            },
      onReady: (goToPage) {
        if (mounted && _previewVisible && revision == _previewRevision) {
          setState(() => _goToPage = goToPage);
          unawaited(_markOpened(book));
        }
      },
      onSearchReady: (search) {
        if (mounted && _previewVisible && revision == _previewRevision) {
          setState(() => _search = search);
        }
      },
      onTocReady: (toc) {
        if (mounted && _previewVisible && revision == _previewRevision) {
          setState(() => _toc = toc);
        }
      },
      onPageNumbersReady: (numbers) {
        if (mounted && _previewVisible && revision == _previewRevision) {
          setState(() => _pageNumbers = numbers);
        }
      },
      onRetry: _retryPreview,
      doublePage: layout.doublePage,
      onPreviousPage: canTurn && previous != null
          ? () => _turnPage(previous, book.pageCount)
          : null,
      onNextPage: canTurn && next != null
          ? () => _turnPage(next, book.pageCount)
          : null,
    );
    return KeyedSubtree(
      key: ValueKey('$path:$revision'),
      child:
          widget.previewBuilder?.call(context, options) ??
          ref.watch(textbookPreviewBuilderProvider)(context, options),
    );
  }

  Future<void> _speakEnglishAt(
    BuildContext context,
    EnglishCourse? course,
    int page,
    Offset position,
    Future<TextbookPageText> pageText,
    EnglishAudio audio,
    WorkerTtsVoice? voice,
    int tapRevision,
  ) async {
    try {
      final layout = await pageText;
      if (!mounted || !context.mounted || tapRevision != _englishTapRevision) {
        return;
      }
      final text = _englishTapSentenceAt(course, page, position, layout);
      if (text == null) {
        _showEnglishTapFeedback(
          '这里没有识别到可朗读的英文句子',
          duration: const Duration(seconds: 3),
        );
        return;
      }
      var lastAudioMessage = '';
      void showAudioStatus() {
        if (!mounted ||
            !context.mounted ||
            tapRevision != _englishTapRevision ||
            !audio.busy ||
            audio.message == lastAudioMessage) {
          return;
        }
        lastAudioMessage = audio.message;
        if (audio.message == '准备英语示范') {
          _showEnglishTapFeedback('正在准备朗读…', preparing: true);
        } else if (['正在播放英语示范', '示范播放完成', '已停止'].contains(audio.message)) {
          _dismissEnglishTapFeedback(tapRevision);
        } else if (audio.message.isNotEmpty) {
          _showEnglishTapFeedback(
            audio.message,
            duration: const Duration(seconds: 4),
          );
        }
      }

      audio.addListener(showAudioStatus);
      late final bool played;
      try {
        played = await audio.speak(text, voice);
      } finally {
        audio.removeListener(showAudioStatus);
      }
      if (!mounted || !context.mounted || tapRevision != _englishTapRevision) {
        return;
      }
      if (played) {
        _dismissEnglishTapFeedback(tapRevision);
      } else {
        _showEnglishTapFeedback(
          audio.message.isNotEmpty ? audio.message : '英语音频暂时无法播放，请重试',
          duration: const Duration(seconds: 4),
        );
      }
    } on Object catch (error) {
      if (mounted && context.mounted && tapRevision == _englishTapRevision) {
        _showEnglishTapFeedback(
          _englishTapErrorMessage(error),
          duration: const Duration(seconds: 4),
        );
      }
    }
  }

  void _showEnglishTapFeedback(
    String message, {
    Duration? duration,
    bool preparing = false,
  }) {
    if (!mounted) return;
    _englishTapFeedbackTimer?.cancel();
    setState(() {
      _englishTapFeedback = message;
      _englishTapPreparing = preparing;
    });
    if (duration != null) {
      final tapRevision = _englishTapRevision;
      _englishTapFeedbackTimer = Timer(
        duration,
        () => _dismissEnglishTapFeedback(tapRevision),
      );
    }
  }

  void _dismissEnglishTapFeedback(int tapRevision) {
    if (!mounted || tapRevision != _englishTapRevision) return;
    _englishTapFeedbackTimer?.cancel();
    if (_englishTapFeedback == null && !_englishTapPreparing) return;
    setState(() {
      _englishTapFeedback = null;
      _englishTapPreparing = false;
    });
  }

  void _clearEnglishTapFeedback() {
    _englishTapFeedbackTimer?.cancel();
    if (!mounted || (_englishTapFeedback == null && !_englishTapPreparing)) {
      return;
    }
    setState(() {
      _englishTapFeedback = null;
      _englishTapPreparing = false;
    });
  }

  Widget _englishTapFeedbackOverlay(TextbookPageLayout layout) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return PositionedDirectional(
      top: layout.doublePage
          ? kToolbarHeight + SpacingTokens.sm
          : SpacingTokens.sm,
      start: 0,
      end: 0,
      child: IgnorePointer(
        child: Center(
          child: Semantics(
            liveRegion: true,
            child: ColoredCard(
              key: const ValueKey('english-tap-feedback'),
              color: scheme.surface,
              backgroundOpacity: 1,
              paperSurface: false,
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: .7),
              ),
              borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
              padding: const EdgeInsets.symmetric(
                horizontal: SpacingTokens.md,
                vertical: SpacingTokens.xs,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_englishTapPreparing) ...[
                    const SizedBox(
                      width: SpacingTokens.md,
                      height: SpacingTokens.md,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: SpacingTokens.sm),
                  ],
                  Text(_englishTapFeedback!, style: theme.textTheme.bodySmall),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _pageControls(Textbook book, {required bool available}) => SafeArea(
    top: false,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final layout = TextbookPageLayout.forWidth(constraints.maxWidth);
        final previous = layout.previous(_previewPage, book.pageCount);
        final next = layout.next(_previewPage, book.pageCount);
        final pages = layout.pages(
          layout.spreadIndex(_previewPage),
          book.pageCount,
        );
        final canNavigate =
            available && !_turning && _previewVisible && _goToPage != null;
        final padding = const EdgeInsets.symmetric(
          horizontal: SpacingTokens.xs,
          vertical: SpacingTokens.sm,
        );
        final previousButton = TextButton.icon(
          onPressed: canNavigate && previous != null
              ? () => _turnPage(previous, book.pageCount)
              : null,
          style: TextButton.styleFrom(padding: padding),
          icon: const Icon(Icons.chevron_left),
          label: const Text('上一页', textAlign: TextAlign.center),
        );
        final pageButton = Tooltip(
          message: '输入页码跳转',
          child: TextButton(
            key: const ValueKey('textbook-detail-page-number'),
            onPressed: canNavigate ? () => _jumpToPage(book) : null,
            style: TextButton.styleFrom(padding: padding),
            child: TextbookPageNumberLabel(
              service: _pageNumbers,
              pages: pages,
              builder: (context, label) =>
                  Text(label, textAlign: TextAlign.center),
            ),
          ),
        );
        final searchButton = SizedBox(
          width: SpacingTokens.minTapTarget,
          child: IconButton(
            tooltip: '搜索本书',
            onPressed: canNavigate && _search != null
                ? () => _searchBook(book)
                : null,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(
              minWidth: SpacingTokens.minTapTarget,
              minHeight: SpacingTokens.minTapTarget,
            ),
            icon: const Icon(Icons.search),
          ),
        );
        final nextButton = TextButton.icon(
          onPressed: canNavigate && next != null
              ? () => _turnPage(next, book.pageCount)
              : null,
          style: TextButton.styleFrom(padding: padding),
          iconAlignment: IconAlignment.end,
          icon: const Icon(Icons.chevron_right),
          label: const Text('下一页', textAlign: TextAlign.center),
        );
        final onRead = available && !_turning && _previewVisible ? _read : null;
        final readButton = layout.doublePage
            ? FilledButton.icon(
                key: const ValueKey('textbook-detail-read'),
                onPressed: onRead,
                style: FilledButton.styleFrom(padding: padding),
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text('原书阅读', textAlign: TextAlign.center),
              )
            : SizedBox(
                width: SpacingTokens.minTapTarget,
                child: IconButton(
                  key: const ValueKey('textbook-detail-read'),
                  tooltip: '原书阅读',
                  onPressed: onRead,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: SpacingTokens.minTapTarget,
                    minHeight: SpacingTokens.minTapTarget,
                  ),
                  icon: const Icon(Icons.menu_book_outlined),
                ),
              );
        final glyph = TextPainter(
          text: TextSpan(
            text: '页',
            style: Theme.of(context).textTheme.labelLarge,
          ),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final minCell =
            glyph.width +
            (IconTheme.of(context).size ?? SpacingTokens.lg) +
            SpacingTokens.sm +
            SpacingTokens.xs * 2;
        glyph.dispose();
        final controlsWidth = constraints.maxWidth - SpacingTokens.md * 2;
        final wrapRead =
            controlsWidth <
            minCell * (layout.doublePage ? 4 : 3) +
                SpacingTokens.minTapTarget * (layout.doublePage ? 1 : 2) +
                SpacingTokens.xs * 4;
        final controls = IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: previousButton),
              const SizedBox(width: SpacingTokens.xs),
              Expanded(child: pageButton),
              const SizedBox(width: SpacingTokens.xs),
              searchButton,
              const SizedBox(width: SpacingTokens.xs),
              Expanded(child: nextButton),
              if (!wrapRead) ...[
                const SizedBox(width: SpacingTokens.xs),
                if (layout.doublePage)
                  Expanded(child: readButton)
                else
                  readButton,
              ],
            ],
          ),
        );
        return Padding(
          padding: const EdgeInsets.only(
            left: SpacingTokens.md,
            top: SpacingTokens.md,
            right: SpacingTokens.md,
          ),
          child: Column(
            key: const ValueKey('textbook-detail-controls'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_recentSaveFailed)
                TextButton(
                  onPressed: () => _markOpened(book),
                  child: const Text('续读入口保存失败，点击重试'),
                ),
              if (_saveFailed)
                Row(
                  children: [
                    const Expanded(child: Text('阅读位置保存失败')),
                    TextButton(
                      onPressed: () => _savePreviewPage(book, _previewPage),
                      child: const Text('重试保存'),
                    ),
                  ],
                ),
              controls,
              if (wrapRead) ...[
                const SizedBox(height: SpacingTokens.xs),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: readButton,
                ),
              ],
            ],
          ),
        );
      },
    ),
  );

  Widget _contentActions(
    List<int> pages,
    AsyncValue<TextbookCoursePack?> course,
    Textbook book,
  ) {
    if (book.subject != TextbookSubject.chinese) {
      if (book.subject == TextbookSubject.english) {
        final course = ref
            .watch(englishCourseProvider(widget.bookId))
            .valueOrNull;
        final lessons =
            course?.lessons.where((l) => pages.any(l.containsPage)).toList() ??
            [];
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: SpacingTokens.xs,
          runSpacing: SpacingTokens.xs,
          children: [
            if (widget.manage)
              TextButton.icon(
                onPressed: !_turning && _previewVisible ? _review : null,
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('整理与审核英语课时'),
              )
            else ...[
              for (final lesson in lessons) ...[
                TextButton(
                  key: ValueKey('english-lesson-study-${lesson.id}'),
                  onPressed: !_turning && _previewVisible
                      ? () => _openRoute(
                          AppRoutes.englishBookOf(
                            widget.bookId,
                            lesson: lesson.id,
                            action: 'content',
                          ),
                        )
                      : null,
                  child: Text(
                    '${lessons.length > 1 ? '${lesson.title} · ' : ''}学一学',
                  ),
                ),
                if (lesson.targets.any(
                  (target) => target.isLearnableVocabulary,
                ))
                  TextButton(
                    key: ValueKey('english-lesson-vocabulary-${lesson.id}'),
                    onPressed: !_turning && _previewVisible
                        ? () => _openRoute(
                            AppRoutes.englishBookOf(
                              widget.bookId,
                              lesson: lesson.id,
                              action: 'study',
                              kind: EnglishTargetKind.vocabulary.name,
                            ),
                          )
                        : null,
                    child: Text(
                      '${lessons.length > 1 ? '${lesson.title} · ' : ''}单词与短语',
                    ),
                  ),
              ],
            ],
          ],
        );
      }
      if (book.subject == TextbookSubject.math && !widget.manage) {
        const entries = <({String mode, String label})>[
          (mode: AppRoutes.mathTextbookLearnMode, label: '学一学'),
          (mode: AppRoutes.mathTextbookPracticeMode, label: '做一做'),
        ];
        return Wrap(
          key: const ValueKey('math-textbook-content-actions'),
          alignment: WrapAlignment.center,
          spacing: SpacingTokens.xs,
          runSpacing: SpacingTokens.xs,
          children: [
            for (final entry in entries)
              TextButton(
                onPressed: !_turning && _previewVisible
                    ? () => _openRoute(
                        AppRoutes.mathTextbookBookOf(
                          widget.bookId,
                          mode: entry.mode,
                          pages: pages,
                        ),
                      )
                    : null,
                style: TextButton.styleFrom(
                  minimumSize: const Size(
                    SpacingTokens.minTapTarget,
                    SpacingTokens.minTapTarget,
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.sm,
                    vertical: SpacingTokens.sm,
                  ),
                ),
                child: Text(entry.label, textAlign: TextAlign.center),
              ),
          ],
        );
      }
      if (!widget.manage) {
        return const SizedBox.shrink();
      }
      return TextButton.icon(
        onPressed: !_turning && _previewVisible ? _review : null,
        icon: const Icon(Icons.fact_check_outlined),
        label: Text(
          book.subject == TextbookSubject.math ? '整理与审核数学课时' : '确认教材学科',
        ),
      );
    }
    final pack = course.valueOrNull;
    final lessons = pack == null
        ? const <TextbookCourseLesson>[]
        : textbookLessonsForPages(pack, pages);
    final sections = [
      for (final section in TextbookContentSection.values)
        if (pack != null &&
            lessons.any(
              (lesson) =>
                  textbookVisibleTargets(pack, lesson, section).isNotEmpty,
            ))
          section,
    ];
    final enabled = !_turning && _previewVisible;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (course.hasError)
          TextButton(
            onPressed: () =>
                ref.invalidate(textbookCourseProvider(widget.bookId)),
            child: const Text('课文内容加载失败，点击重试'),
          )
        else if (lessons.isEmpty && (course.isLoading || pack == null))
          Text(
            course.isLoading ? '正在加载课文内容…' : '本书尚未整理课文内容',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelMedium,
          ),
        if (sections.isNotEmpty)
          Wrap(
            key: const ValueKey('textbook-content-actions'),
            alignment: WrapAlignment.center,
            spacing: SpacingTokens.xs,
            runSpacing: SpacingTokens.xs,
            children: [
              for (final section in sections)
                TextButton(
                  onPressed: enabled
                      ? () => _showContent(section, pages)
                      : null,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(
                      SpacingTokens.minTapTarget,
                      SpacingTokens.minTapTarget,
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: SpacingTokens.sm,
                      vertical: SpacingTokens.sm,
                    ),
                  ),
                  child: Text(section.label, textAlign: TextAlign.center),
                ),
            ],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final book = ref
        .watch(textbookListProvider)
        .where((b) => b.pdfSha256 == widget.bookId)
        .firstOrNull;
    final catalog = ref.watch(textbookCatalogProvider);
    final entry = catalog.valueOrNull
        ?.where((value) => value.book.pdfSha256 == widget.bookId)
        .firstOrNull;
    final downloadableEntry = ref
        .watch(textbookDownloadCatalogProvider)
        .valueOrNull
        ?.where((value) => value.book.pdfSha256 == widget.bookId)
        .firstOrNull;
    if (book == null) {
      return _detailScaffold(
        body: catalog.isLoading
            ? const Center(child: CircularProgressIndicator())
            : const AppEmptyState(
                icon: Icons.menu_book_outlined,
                title: '找不到这本教材',
                description: '请返回书架重新选择。',
              ),
      );
    }
    _previewPage = _previewPage.clamp(1, book.pageCount);
    final path = ref.watch(textbookPathProvider(book.pdfSha256));
    final available = path.valueOrNull != null;
    final course = ref.watch(textbookCourseProvider(book.pdfSha256));
    final download = ref.watch(textbookDownloadsProvider)[book.pdfSha256];
    final downloading = download?.active == true;
    return _detailScaffold(
      bottomNavigationBar: _pageControls(book, available: available),
      showToc: available,
      onSubject: widget.manage && !_turning && _previewVisible
          ? () => confirmTextbookSubject(context, ref, book)
          : null,
      onReview: widget.manage && !_turning && _previewVisible ? _review : null,
      onToc:
          available &&
              !_turning &&
              _previewVisible &&
              _goToPage != null &&
              _toc != null
          ? () => _showToc(book)
          : null,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final layout = TextbookPageLayout.forWidth(constraints.maxWidth);
          final pages = layout.pages(
            layout.spreadIndex(_previewPage),
            book.pageCount,
          );
          return Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: LayoutBuilder(
                  key: const ValueKey('textbook-detail-preview-area'),
                  builder: (context, constraints) {
                    final maxWidth = layout.doublePage
                        ? ResponsiveLayout.wideBreakpoint
                        : ResponsiveLayout.mediumBreakpoint;
                    final innerHeight = math.max(
                      0.0,
                      constraints.maxHeight - SpacingTokens.md * 2,
                    );
                    final cardWidth = math.min(
                      constraints.maxWidth - SpacingTokens.md * 2,
                      math.min(
                        maxWidth,
                        // 缺文件时卡片随正文滚动，保留占位图和提示的可用高度。
                        (available
                                ? innerHeight
                                : math.max(
                                    innerHeight,
                                    SpacingTokens.minTapTarget * 3,
                                  )) *
                            layout.aspectRatio,
                      ),
                    );
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(SpacingTokens.md),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Center(
                            child: SizedBox(
                              width: cardWidth,
                              child: AspectRatio(
                                aspectRatio: layout.aspectRatio,
                                child: ColoredCard(
                                  key: const ValueKey(
                                    'textbook-detail-preview-card',
                                  ),
                                  color: theme.colorScheme.primary,
                                  padding: EdgeInsets.zero,
                                  clipBehavior: Clip.antiAlias,
                                  child: available
                                      ? _previewVisible
                                            ? _preview(
                                                path.requireValue!,
                                                book,
                                                layout,
                                              )
                                            : const SizedBox.shrink()
                                      : entry?.coverUrl != null
                                      ? Image.network(
                                          entry!.coverUrl.toString(),
                                          fit: BoxFit.contain,
                                          errorBuilder: (_, __, ___) =>
                                              TextbookCoverPlaceholder(
                                                title: book.title,
                                                status: '下载后可翻页查看',
                                              ),
                                        )
                                      : entry?.coverAsset != null
                                      ? Image.asset(
                                          entry!.coverAsset!,
                                          fit: BoxFit.contain,
                                          errorBuilder: (_, __, ___) =>
                                              TextbookCoverPlaceholder(
                                                title: book.title,
                                                status: '下载后可翻页查看',
                                              ),
                                        )
                                      : TextbookCoverPlaceholder(
                                          title: book.title,
                                          status: path.isLoading
                                              ? '正在检查本地文件'
                                              : '本地 PDF 暂不可用',
                                        ),
                                ),
                              ),
                            ),
                          ),
                          if (!available)
                            const SizedBox(height: SpacingTokens.md),
                          if (!available && download != null) ...[
                            Text(download.label),
                            if (downloading) ...[
                              const SizedBox(height: SpacingTokens.sm),
                              LinearProgressIndicator(value: download.progress),
                              TextButton(
                                onPressed: () => ref
                                    .read(textbookDownloadsProvider.notifier)
                                    .cancel(book.pdfSha256),
                                child: const Text('取消下载'),
                              ),
                            ],
                            const SizedBox(height: SpacingTokens.md),
                          ],
                          if (!available &&
                              downloadableEntry != null &&
                              !path.isLoading)
                            FilledButton.icon(
                              onPressed: downloading
                                  ? null
                                  : () => ref
                                        .read(
                                          textbookDownloadsProvider.notifier,
                                        )
                                        .download(downloadableEntry),
                              icon: const Icon(Icons.download_outlined),
                              label: Text(download != null ? '重新下载教材' : '下载教材'),
                            ),
                          if (!available)
                            path.when(
                              data: (_) => downloadableEntry != null
                                  ? const Text('下载完成后可离线阅读，同版重新下载会恢复阅读位置。')
                                  : Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          '本地 PDF 已移除或丢失。请到书籍管理重新导入同一文件，恢复阅读。',
                                        ),
                                        TextButton(
                                          onPressed: () => context.push(
                                            AppRoutes.textbookManagement,
                                          ),
                                          child: const Text('打开书籍管理'),
                                        ),
                                      ],
                                    ),
                              loading: () => const LinearProgressIndicator(),
                              error: (_, __) => Column(
                                children: [
                                  const Text('无法检查本地文件'),
                                  TextButton(
                                    onPressed: () => ref.invalidate(
                                      textbookPathProvider(book.pdfSha256),
                                    ),
                                    child: const Text('重新检查'),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SpacingTokens.md,
                ),
                child: _contentActions(pages, course, book),
              ),
            ],
          );
        },
      ),
    );
  }
}

const _englishTapTolerance = .04;

String? _englishTapSentenceAt(
  EnglishCourse? course,
  int page,
  Offset position,
  TextbookPageText layout,
) {
  final courseText = _englishSentenceAt(course, page, position);
  final pageText = _englishLineAt(layout, position);
  if (courseText == null) return pageText;
  if (pageText == null || _hasEnglishSentenceEnding(courseText)) {
    return courseText;
  }
  final normalizedCourseText = courseText.toLowerCase().trim();
  final normalizedPageText = pageText.toLowerCase().trim();
  if (normalizedPageText.length > normalizedCourseText.length &&
      normalizedPageText.contains(normalizedCourseText)) {
    return pageText;
  }
  return courseText;
}

String? _englishSentenceAt(EnglishCourse? course, int page, Offset position) {
  if (course == null) return null;
  final matches = <({String text, double area, double distance})>[];
  for (final lesson in course.lessons) {
    if (!lesson.containsPage(page)) continue;
    for (final target in lesson.targets) {
      if (target.kind != EnglishTargetKind.sentence || !target.hasSpeech) {
        continue;
      }
      for (final source in target.sources) {
        final area =
            (source.right - source.left) * (source.bottom - source.top);
        final distance = _englishSourceHitDistance(source, position);
        if (source.page == page && area < .5 && distance != null) {
          matches.add((text: target.text, area: area, distance: distance));
        }
      }
    }
  }
  matches.sort((a, b) {
    final distance = a.distance.compareTo(b.distance);
    return distance == 0 ? a.area.compareTo(b.area) : distance;
  });
  return matches.firstOrNull?.text;
}

String? _englishLineAt(TextbookPageText page, Offset position) {
  if (page.glyphs.isEmpty) return null;
  final lines = englishPageLines(page)
      .where((line) => RegExp('[A-Za-z]').hasMatch(line.text))
      .toList();
  final matches = <({int index, double area, double distance})>[];
  for (final (index, line) in lines.indexed) {
    final distance = _englishSourceHitDistance(line.source, position);
    if (distance == null) continue;
    final area =
        (line.source.right - line.source.left) *
        (line.source.bottom - line.source.top);
    matches.add((index: index, area: area, distance: distance));
  }
  matches.sort((a, b) {
    final distance = a.distance.compareTo(b.distance);
    return distance == 0 ? a.area.compareTo(b.area) : distance;
  });
  if (matches.isEmpty) return null;

  final used = <int>{matches.first.index};
  var first = matches.first.index;
  while (true) {
    final current = lines[first];
    final previous = [
      for (final (index, line) in lines.indexed)
        if (!used.contains(index) &&
            line.source.top < current.source.top &&
            _englishLinesContinue(line, current))
          index,
    ];
    if (previous.isEmpty) break;
    previous.sort((a, b) {
      final aLine = lines[a], bLine = lines[b];
      final left = (aLine.source.left - current.source.left).abs().compareTo(
        (bLine.source.left - current.source.left).abs(),
      );
      if (left != 0) return left;
      return (current.source.top - aLine.source.bottom).compareTo(
        current.source.top - bLine.source.bottom,
      );
    });
    first = previous.first;
    used.add(first);
  }

  var currentIndex = first;
  var text = lines[currentIndex].text;
  while (!_hasEnglishSentenceEnding(text)) {
    final next = [
      for (final (index, line) in lines.indexed)
        if (line.source.top > lines[currentIndex].source.top &&
            _englishLinesContinue(lines[currentIndex], line))
          index,
    ];
    if (next.isEmpty) break;
    next.sort((a, b) {
      final aLine = lines[a], bLine = lines[b];
      final left = (aLine.source.left - lines[currentIndex].source.left)
          .abs()
          .compareTo(
            (bLine.source.left - lines[currentIndex].source.left).abs(),
          );
      if (left != 0) return left;
      return (aLine.source.top - lines[currentIndex].source.bottom).compareTo(
        bLine.source.top - lines[currentIndex].source.bottom,
      );
    });
    currentIndex = next.first;
    text = '$text ${lines[currentIndex].text}';
  }
  return text;
}

bool _englishLinesContinue(EnglishTextLine previous, EnglishTextLine next) {
  final verticalGap = next.source.top - previous.source.bottom;
  return !_hasEnglishSentenceEnding(previous.text) &&
      next.source.top >= previous.source.top &&
      verticalGap >= -.005 &&
      verticalGap < .025 &&
      (next.source.left - previous.source.left).abs() < .09;
}

bool _hasEnglishSentenceEnding(String text) =>
    RegExp(r'[.!?…][”’\x27]?$').hasMatch(text.trim());

String _englishTapErrorMessage(Object error) => error is FormatException
    ? error.message.toString()
    : error is StateError
    ? error.message.toString()
    : '暂时没有完成，请重试';

double? _englishSourceHitDistance(EnglishSource source, Offset position) {
  final dx = position.dx < source.left
      ? source.left - position.dx
      : position.dx > source.right
      ? position.dx - source.right
      : 0.0;
  final dy = position.dy < source.top
      ? source.top - position.dy
      : position.dy > source.bottom
      ? position.dy - source.bottom
      : 0.0;
  if (dx > _englishTapTolerance || dy > _englishTapTolerance) return null;
  return dx * dx + dy * dy;
}
