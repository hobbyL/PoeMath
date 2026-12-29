import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/services/textbook_file_service.dart';
import 'package:poemath/core/services/english_recording_store.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_catalog.dart';
import 'package:poemath/data/models/textbook_toc.dart';
import 'package:poemath/data/models/textbook_page_text.dart';
import 'package:poemath/data/models/math_textbook_course.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/domain/english_course_parser.dart';
import 'package:poemath/domain/math_textbook_course_plan.dart';
import 'package:poemath/domain/math_textbook_progress.dart';
import 'package:poemath/features/english/english_course_page.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/textbook/widgets/textbook_toc_dialog.dart';
import 'package:poemath/data/repositories/textbook_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/repositories/textbook_download_repository.dart';
import 'package:poemath/data/repositories/textbook_catalog_repository.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';
import 'package:poemath/features/textbook/textbook_detail_page.dart';
import 'package:poemath/features/math/math_home_page.dart';
import 'package:poemath/features/textbook/math_textbook_review_page.dart';
import 'package:poemath/features/textbook/math_textbook_study_page.dart';
import 'package:poemath/features/textbook/providers/math_textbook_providers.dart';
import 'package:poemath/features/textbook/textbook_reader_page.dart';
import 'package:poemath/features/textbook/textbook_management_page.dart';
import 'package:poemath/features/textbook/textbook_shelf_page.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_view.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_preview.dart';
import 'package:poemath/features/textbook/widgets/textbook_pdf_cover.dart';
import 'package:poemath/features/textbook/widgets/textbook_search_dialog.dart';
import 'package:poemath/features/textbook/widgets/textbook_text_search.dart';

import '../../helpers/textbook_fixture.dart';
import '../../helpers/math_textbook_fixture.dart';
import '../../helpers/english_fixture.dart';
import '../../helpers/narration_fakes.dart';
import '../../helpers/textbook_page_number_fixture.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/parent_access_test_helper.dart';

class _DownloadIntents extends TextbookDownloadRepository {
  final ids = <String>{};
  @override
  Set<String> pendingIds() => {...ids};
  @override
  Future<void> markPending(String id) async => ids.add(id);
  @override
  Future<void> remove(String id) async => ids.remove(id);
}

class _MemoryRepository implements TextbookRepository {
  final selected = <String, String>{};
  final subjectSaves = <TextbookSubject>[];
  @override
  Textbook? currentBook(String profileId, TextbookSubject subject) =>
      find(selected['$profileId:${subject.name}'] ?? '');
  @override
  Future<void> selectBook(String profileId, Textbook book) async {
    selected['$profileId:${book.subject.name}'] = book.pdfSha256;
  }

  @override
  Future<void> setSubject(
    String id,
    TextbookSubject subject, {
    required void Function() authorize,
  }) async {
    authorize();
    books[id] = books[id]!.withSubject(subject);
    subjectSaves.add(subject);
  }

  final recent = <String, String>{};
  @override
  Textbook? recentBook(String profileId) => find(recent[profileId] ?? '');
  @override
  Future<void> markOpened(String profileId, String id) async {
    recent[profileId] = id;
  }

  @override
  Stream<BoxEvent> watchReading(String profileId) => const Stream.empty();

  final books = <String, Textbook>{};
  final readings = <String, TextbookReading>{};
  final saved = <({String profile, int page})>[];
  bool failSave = false;
  bool failMatch = false;
  @override
  List<Textbook> list() => books.values.toList();
  @override
  Textbook? find(String id) => books[id];
  @override
  Future<void> addIfAbsent(Textbook book, {void Function()? authorize}) async {
    authorize?.call();
    books.putIfAbsent(book.pdfSha256, () => book);
  }

  @override
  TextbookReading reading(String profileId, String id) =>
      readings['$profileId:$id'] ?? const TextbookReading();
  @override
  Future<void> savePage(String profileId, Textbook book, int page) async {
    if (failSave) throw StateError('storage unavailable');
    saved.add((profile: profileId, page: page));
    readings['$profileId:${book.pdfSha256}'] = TextbookReading(
      page: page.clamp(1, book.pageCount),
      match: reading(profileId, book.pdfSha256).match,
    );
  }

  @override
  Future<void> setMatch(
    String profileId,
    String id,
    TextbookMatch match,
  ) async {
    if (failMatch) throw StateError('storage unavailable');
    readings['$profileId:$id'] = TextbookReading(
      page: reading(profileId, id).page,
      match: match,
    );
  }

  @override
  Future<void> delete(String id) async {
    books.remove(id);
    readings.removeWhere((key, _) => key.endsWith(':$id'));
  }
}

class _Files extends TextbookFileService {
  bool installed = true;
  bool failImport = false;
  int imports = 0;
  int removes = 0;
  int downloads = 0;
  final paths = <String, String>{};
  Future<void> Function(TextbookImportToken token)? downloadAction;
  @override
  Future<void> discardPickerCopy(String sourcePath) async {}
  @override
  Future<String?> installedPath(Textbook book) async =>
      installed ? paths[book.pdfSha256] ?? '/sample.pdf' : null;
  @override
  Future<void> removePdf(String id) async {
    installed = false;
    removes++;
  }

  @override
  Future<ImportedTextbookFile> importPdf({
    required String sourcePath,
    required TextbookImportToken token,
    TextbookImportProgress? onProgress,
  }) async {
    imports++;
    if (failImport) throw const TextbookFileException('PDF 无法导入');
    onProgress?.call(25, 25);
    return ImportedTextbookFile(
      sha256: textbookFixture().pdfSha256,
      pageCount: 3,
      size: 25,
    );
  }

  @override
  int get maxFileSize => 250 * 1024 * 1024;
  @override
  Future<ImportedTextbookFile> downloadPdf({
    required TextbookCatalogEntry entry,
    required TextbookImportToken token,
    TextbookImportProgress? onProgress,
  }) async {
    downloads++;
    onProgress?.call(1, 2);
    await downloadAction?.call(token);
    installed = true;
    onProgress?.call(2, 2);
    return ImportedTextbookFile(
      sha256: entry.book.pdfSha256,
      pageCount: entry.book.pageCount,
      size: entry.book.fileSize,
    );
  }
}

void _readyNumbers(TextbookViewerOptions options) {
  options.onPageNumbersReady?.call(
    pageNumberFixture(pageCount: options.contentCache?.book.pageCount ?? 3),
  );
}

class _Viewer extends StatefulWidget {
  const _Viewer(this.options);
  final TextbookViewerOptions options;
  @override
  State<_Viewer> createState() => _ViewerState();
}

class _ViewerState extends State<_Viewer> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readyNumbers(widget.options);
      widget.options.onReady(
        (page) async => widget.options.onPageChanged(page),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Center(child: Text('合成 PDF 渲染器'));
}

class _LifecycleViewer extends StatefulWidget {
  const _LifecycleViewer({
    required this.options,
    required this.onCreate,
    required this.onDispose,
  });

  final TextbookViewerOptions options;
  final VoidCallback onCreate;
  final VoidCallback onDispose;

  @override
  State<_LifecycleViewer> createState() => _LifecycleViewerState();
}

class _LifecycleViewerState extends State<_LifecycleViewer> {
  @override
  void initState() {
    super.initState();
    widget.onCreate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readyNumbers(widget.options);
      widget.options.onReady(
        (page) async => widget.options.onPageChanged(page),
      );
    });
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

void main() {
  late _MemoryRepository repo;
  late _Files files;
  late List<TextbookCatalogEntry> bundledCatalog;
  final book = textbookFixture();
  setUpAll(() async {
    // Prime asset futures in the real async zone before any widget test caches them.
    bundledCatalog = await const TextbookCatalogRepository().load();
  });
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    repo = _MemoryRepository();
    files = _Files();
    ProfileScope.reset();
  });
  tearDown(ProfileScope.reset);
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });
  Future<void> pump(
    WidgetTester tester,
    Widget page, {
    bool large = false,
    Size? size,
    List<TextbookCatalogEntry> catalog = const [],
    TextbookCoverRenderer? coverRenderer,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = size ?? const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookDownloadRepositoryProvider.overrideWithValue(
            _DownloadIntents(),
          ),
          textbookFileServiceProvider.overrideWithValue(files),
          textbookPrintedPageProvider.overrideWith(
            (ref, key) async => key.page,
          ),
          textbookCatalogProvider.overrideWith((ref) async => catalog),
          textbookPreviewBuilderProvider.overrideWithValue(
            (_, options) => _Viewer(options),
          ),
          textbookCoverRendererProvider.overrideWithValue(
            coverRenderer ?? (_, __) async => null,
          ),
        ],
        child: MaterialApp(
          theme: theme,
          builder: (context, child) => appFeedbackTestHost(
            large
                ? MediaQuery(
                    data: MediaQuery.of(context)
                        .copyWith(textScaler: const TextScaler.linear(2)),
                    child: child!,
                  )
                : child!,
          ),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final catalogEntry = TextbookCatalogEntry(
    book: book,
    downloadUrl: Uri.parse(
      'https://raw.githubusercontent.com/test/books/sample.pdf',
    ),
    sourceRepository: 'test/books',
    sourceCommit: List.filled(40, 'a').join(),
    sourcePath: 'sample.pdf',
    editionLabel: '2022课标修订',
    evidencePdfPages: const [1],
  );
  final englishBook = textbookFixture(
    id: List.filled(64, 'e').join(),
    title: '英语测试教材',
    subject: TextbookSubject.english,
  );
  final englishCatalogEntry = TextbookCatalogEntry(
    book: englishBook,
    downloadUrl: Uri.parse(
      'https://raw.githubusercontent.com/test/books/english-sample.pdf',
    ),
    sourceRepository: 'test/books',
    sourceCommit: List.filled(40, 'b').join(),
    sourcePath: 'english-sample.pdf',
    editionLabel: '英语测试版',
    evidencePdfPages: const [1],
  );

  testWidgets('英语课本详情移除全书课程入口，学一学直达当前课时图文', (tester) async {
    final english = textbookFixture(
      title: '自有英语测试教材',
      subject: TextbookSubject.english,
    );
    final lesson = englishLesson(
      targets: [
        EnglishTarget(
          id: 'card-one',
          kind: EnglishTargetKind.sentence,
          text: 'Who is he?',
          sources: const [
            EnglishSource(2, left: .12, top: .2, right: .5, bottom: .28),
          ],
        ).approve(),
        EnglishTarget(
          id: 'card-two',
          kind: EnglishTargetKind.sentence,
          text: 'Where is it?',
          sources: const [
            EnglishSource(3, left: .55, top: .2, right: .72, bottom: .28),
          ],
        ).approve(),
        EnglishTarget(
          id: 'unreviewed',
          kind: EnglishTargetKind.sentence,
          text: 'Draft sentence',
          sources: const [
            EnglishSource(2, left: .12, top: .5, right: .6, bottom: .58),
          ],
        ),
        EnglishTarget(
          id: 'mary-partial',
          kind: EnglishTargetKind.sentence,
          text: 'Mary, this is',
          sources: const [
            EnglishSource(2, left: .2, top: .3, right: .5, bottom: .33),
          ],
        ).approve(),
      ],
    ).change({'endPage': 3});
    final course = englishCourse(book: english, lessons: [lesson]);
    final narrationSynth = NarrationCloud();
    final narrationPlayers = <RecordingNarrationPlayer>[];
    final tts = TtsService(
      NarrationSettings()..enabled = true,
      flutterTts: NarrationEngine(),
      cloudClient: narrationSynth.client,
      narrationPlayerFactory: () {
        final player = RecordingNarrationPlayer()..automatic = true;
        narrationPlayers.add(player);
        return player;
      },
    );
    final narrationCache = MemoryNarrationCache();
    EnglishAudio createAudio() => EnglishAudio(
      bookId: english.pdfSha256,
      tts: tts,
      cache: narrationCache,
      store: EnglishRecordingStore(),
    );
    TextbookViewerOptions? viewerOptions;
    addTearDown(tts.dispose);
    repo.books[english.pdfSha256] = english;
    repo.readings['default:${english.pdfSha256}'] = const TextbookReading(
      page: 2,
    );
    files.paths[english.pdfSha256] = '/english-detail.pdf';
    final router = createAppRouter(
      initialLocation: AppRoutes.textbookDetailOf(english.pdfSha256),
    );
    addTearDown(router.dispose);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookFileServiceProvider.overrideWithValue(files),
          textbookPrintedPageProvider.overrideWith(
            (ref, key) async => key.page,
          ),
          textbookCourseProvider(english.pdfSha256)
              .overrideWith((ref) async => null),
          englishCourseProvider(english.pdfSha256)
              .overrideWith((ref) async => course),
          englishAudioProvider(englishAudioKey(english.pdfSha256))
              .overrideWith((ref) => createAudio()),
          englishVoiceProvider.overrideWithValue(englishTestVoice),
          englishTargetCardNumberProvider.overrideWith(
            (ref, key) async => {
              'card-one': 1,
              'unreviewed': 2,
              'card-two': 3,
              'mary-partial': 4,
            },
          ),
          englishReviewPageImageBuilderProvider.overrideWithValue(
            (book, page) => SizedBox(
              key: ValueKey('english-source-page-$page'),
              height: 120,
            ),
          ),
          textbookPreviewBuilderProvider.overrideWithValue((_, options) {
            viewerOptions = options;
            return _Viewer(options);
          }),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: appFeedbackTestBuilder,
          theme: AppTheme.resolve(
            subject: AppSubject.poem,
            brightness: Brightness.light,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('全书课程'), findsNothing);
    expect(find.text('单词与短语'), findsNothing);
    expect(find.text('学一学'), findsOneWidget);
    const pageImageSize = Size(100, 100);
    expect(
      textbookPageTapPosition(const Offset(25, 25), pageImageSize),
      const Offset(.25, .25),
    );
    expect(
      textbookPageTapPosition(const Offset(75, 25), pageImageSize),
      const Offset(.75, .25),
    );
    Future<void> tapEnglishPage(int page, double x, String text) async {
      viewerOptions!.onPageTap!(
        page,
        textbookPageTapPosition(
          Offset(x * pageImageSize.width, 24),
          pageImageSize,
        ),
        Future.value(
          TextbookPageText(page: page, text: text, width: 100, height: 100),
        ),
      );
      await tester.pumpAndSettle();
    }

    TextbookPageText pageWithEnglishLines(int page, String text) {
      final glyphs = <TextbookPageGlyph>[];
      final lines = text.split('\n');
      var index = 0;
      var top = .3;
      for (var lineIndex = 0; lineIndex < lines.length; lineIndex++) {
        var left = .2;
        for (final rune in lines[lineIndex].runes) {
          final character = String.fromCharCode(rune);
          if (character.trim().isNotEmpty) {
            glyphs.add(
              TextbookPageGlyph(
                text: character,
                index: index,
                left: left,
                top: top,
                right: left + .015,
                bottom: top + .03,
              ),
            );
          }
          left += character == ' ' ? .015 : .02;
          index++;
        }
        if (lineIndex < lines.length - 1) index++;
        top += .05;
      }
      return TextbookPageText(
        page: page,
        text: text,
        width: 100,
        height: 100,
        glyphs: glyphs,
      );
    }

    // Left, center and right taps in the left physical page's sentence box.
    await tapEnglishPage(2, .14, 'Who is he?');
    await tapEnglishPage(2, .3, 'Who is he?');
    await tapEnglishPage(2, .47, 'Who is he?');
    expect(narrationPlayers.expand((player) => player.audio), hasLength(3));
    expect(narrationSynth.texts, ['Who is he?']);
    // Page 3 occupies the right half of a spread, but its local .65 x stays .65.
    await tapEnglishPage(3, .65, 'Where is it?');
    expect(narrationPlayers.expand((player) => player.audio), hasLength(4));
    expect(
      narrationPlayers.expand((player) => player.audio).last.format,
      'mp3',
    );
    expect(narrationSynth.texts, ['Who is he?', 'Where is it?']);
    viewerOptions!.onPageTap!(
      2,
      textbookPageTapPosition(const Offset(75, 72), pageImageSize),
      Future.value(
        const TextbookPageText(
          page: 2,
          text: 'Hello.',
          width: 100,
          height: 100,
          glyphs: [
            TextbookPageGlyph(
              text: 'H',
              index: 0,
              left: .65,
              top: .7,
              right: .68,
              bottom: .74,
            ),
            TextbookPageGlyph(
              text: 'e',
              index: 1,
              left: .68,
              top: .7,
              right: .71,
              bottom: .74,
            ),
            TextbookPageGlyph(
              text: 'l',
              index: 2,
              left: .71,
              top: .7,
              right: .74,
              bottom: .74,
            ),
            TextbookPageGlyph(
              text: 'l',
              index: 3,
              left: .74,
              top: .7,
              right: .77,
              bottom: .74,
            ),
            TextbookPageGlyph(
              text: 'o',
              index: 4,
              left: .77,
              top: .7,
              right: .8,
              bottom: .74,
            ),
            TextbookPageGlyph(
              text: '.',
              index: 5,
              left: .8,
              top: .7,
              right: .83,
              bottom: .74,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(narrationPlayers.expand((player) => player.audio), hasLength(5));
    expect(narrationSynth.texts, ['Who is he?', 'Where is it?', 'Hello.']);

    // Either visual row, including the row below a partial reviewed source,
    // resolves to the full sentence.
    const wrappedSentence = 'Mary, this is\nmy grandmother.';
    final wrappedPage = pageWithEnglishLines(2, wrappedSentence);
    expect(englishPageLines(wrappedPage).map((line) => line.text), [
      'Mary, this is',
      'my grandmother.',
    ]);
    for (final y in [.315, .365]) {
      viewerOptions!.onPageTap!(
        2,
        textbookPageTapPosition(
          Offset(30, y * pageImageSize.height),
          pageImageSize,
        ),
        Future.value(wrappedPage),
      );
      await tester.pumpAndSettle();
    }
    expect(narrationPlayers.expand((player) => player.audio), hasLength(7));
    expect(narrationSynth.texts, [
      'Who is he?',
      'Where is it?',
      'Hello.',
      'Mary, this is my grandmother.',
    ]);
    expect(find.textContaining('已命中'), findsNothing);
    expect(find.textContaining('已读完'), findsNothing);

    // With no course source on page 4, the OCR fallback still joins both rows.
    final fallbackPage = pageWithEnglishLines(4, wrappedSentence);
    for (final y in [.315, .365]) {
      viewerOptions!.onPageTap!(
        4,
        textbookPageTapPosition(
          Offset(30, y * pageImageSize.height),
          pageImageSize,
        ),
        Future.value(fallbackPage),
      );
      await tester.pumpAndSettle();
    }
    expect(narrationPlayers.expand((player) => player.audio), hasLength(9));

    // A complete prior sentence must not absorb the next OCR row.
    final separateSentences = pageWithEnglishLines(
      5,
      'This is Mary.\nMy grandmother.',
    );
    for (final y in [.315, .365]) {
      viewerOptions!.onPageTap!(
        5,
        textbookPageTapPosition(
          Offset(30, y * pageImageSize.height),
          pageImageSize,
        ),
        Future.value(separateSentences),
      );
      await tester.pumpAndSettle();
    }
    expect(narrationPlayers.expand((player) => player.audio), hasLength(11));
    expect(narrationSynth.texts, [
      'Who is he?',
      'Where is it?',
      'Hello.',
      'Mary, this is my grandmother.',
      'This is Mary.',
      'My grandmother.',
    ]);

    final stalePageText = Completer<TextbookPageText>();
    viewerOptions!.onPageTap!(2, const Offset(.3, .315), stalePageText.future);
    await tester.pump();
    expect(find.text('正在识别点读内容…'), findsNothing);
    viewerOptions!.onPageTap!(
      2,
      const Offset(.1, .1),
      Future.value(
        const TextbookPageText(page: 2, text: '', width: 100, height: 100),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('这里没有识别到可朗读的英文句子'), findsOneWidget);
    stalePageText.complete(wrappedPage);
    await tester.pumpAndSettle();
    expect(find.text('这里没有识别到可朗读的英文句子'), findsOneWidget);
    expect(narrationPlayers.expand((player) => player.audio), hasLength(11));

    final generatedAudio = Completer<Uint8List>();
    narrationSynth.generate = (_) => generatedAudio.future;
    final delayedMatch = Completer<TextbookPageText>();
    viewerOptions!.onPageTap!(6, const Offset(.3, .315), delayedMatch.future);
    await tester.pump();
    expect(find.text('正在识别点读内容…'), findsNothing);
    expect(find.text('这里没有识别到可朗读的英文句子'), findsNothing);
    delayedMatch.complete(pageWithEnglishLines(6, 'Good morning.'));
    await tester.pump();
    expect(find.text('正在准备朗读…'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('english-tap-feedback')),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    final feedbackBounds = tester.getRect(
      find.byKey(const ValueKey('english-tap-feedback')),
    );
    final controlsBounds = tester.getRect(
      find.byKey(const ValueKey('textbook-detail-controls')),
    );
    expect(feedbackBounds.center.dx, closeTo(195, 1));
    expect(feedbackBounds.top, lessThan(controlsBounds.top));
    expect(find.byKey(const ValueKey('app-feedback-toast')), findsNothing);
    generatedAudio.complete(Uint8List(16));
    await tester.pumpAndSettle();
    expect(find.text('正在准备朗读…'), findsNothing);
    expect(find.textContaining('已命中'), findsNothing);
    expect(find.textContaining('已读完'), findsNothing);
    expect(narrationPlayers.expand((player) => player.audio), hasLength(12));

    await tester.tap(find.text('学一学'));
    await tester.pumpAndSettle();

    expect(find.byType(EnglishLessonPage), findsOneWidget);
    expect(find.text('Unit 1 Garden · Lesson 1'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('english-study-source-2')),
      findsOneWidget,
    );
    expect(find.text('1. Who is he?'), findsOneWidget);
    expect(find.text('2. Draft sentence'), findsOneWidget);
    expect(find.textContaining('待核对'), findsNothing);
    await tester.tap(find.text('1. Who is he?'));
    await tester.pumpAndSettle();
    expect(narrationPlayers.expand((player) => player.audio), hasLength(13));
    expect(narrationSynth.texts, [
      'Who is he?',
      'Where is it?',
      'Hello.',
      'Mary, this is my grandmother.',
      'This is Mary.',
      'My grandmother.',
      'Good morning.',
    ]);
    expect(
      course
          .lesson(lesson.id)!
          .targets
          .singleWhere((target) => target.id == 'unreviewed')
          .approved,
      isFalse,
    );
    expect(find.byTooltip('补充内容'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('英语课本详情按章节显示单词入口并打开对应课时', (tester) async {
    final english = textbookFixture(
      title: '英语词汇直达测试教材',
      subject: TextbookSubject.english,
    );
    final lesson = englishLesson(
      id: 'unit-one-p2',
      unit: 'Unit 1 Garden',
      targets: [
        englishWord(
          id: 'garden-word',
          text: 'garden',
          meaning: '花园',
          approved: false,
        ),
      ],
    ).change({'title': 'Lesson 1', 'endPage': 2});
    final unavailableLesson = englishLesson(
      id: 'unit-two-p2',
      unit: 'Unit 2 Park',
      targets: [
        englishWord(
          id: 'draft-word',
          text: 'draft word',
          approved: false,
          origin: 'parent',
        ),
        englishWord(id: 'empty-meaning', meaning: '', approved: false),
      ],
    ).change({'title': 'Lesson 2', 'endPage': 2});
    final course = englishCourse(
      book: english,
      lessons: [lesson, unavailableLesson],
    );
    final tts = TtsService(NarrationSettings(), flutterTts: NarrationEngine());
    final audio = EnglishAudio(
      bookId: english.pdfSha256,
      tts: tts,
      cache: MemoryNarrationCache(),
      store: EnglishRecordingStore(),
    );
    repo.books[english.pdfSha256] = english;
    repo.readings['default:${english.pdfSha256}'] = const TextbookReading(
      page: 2,
    );
    files.paths[english.pdfSha256] = '/english-vocabulary.pdf';

    final router = GoRouter(
      initialLocation: AppRoutes.textbookDetailOf(english.pdfSha256),
      routes: [
        GoRoute(
          path: AppRoutes.textbookDetail,
          builder: (_, state) =>
              TextbookDetailPage(bookId: state.pathParameters['id']!),
        ),
        GoRoute(
          path: AppRoutes.englishStudy,
          builder: (_, state) {
            final route =
                '${state.pathParameters['id']}|'
                '${state.pathParameters['lesson']}|'
                '${state.uri.queryParameters['kind']}';
            return Scaffold(body: Center(child: Text(route)));
          },
        ),
      ],
    );
    final pageTheme = ValueNotifier(
      AppTheme.resolve(subject: AppSubject.poem, brightness: Brightness.light),
    );
    addTearDown(pageTheme.dispose);
    addTearDown(tts.dispose);
    addTearDown(router.dispose);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await audio.stop();
      await drainHiveWritesForTesting(tester);
    });
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookFileServiceProvider.overrideWithValue(files),
          textbookPrintedPageProvider.overrideWith(
            (ref, key) async => key.page,
          ),
          textbookCourseProvider(english.pdfSha256)
              .overrideWith((ref) async => null),
          englishCourseProvider(english.pdfSha256)
              .overrideWith((ref) async => course),
          englishAudioProvider(englishAudioKey(english.pdfSha256))
              .overrideWith((ref) => audio),
          englishVoiceProvider.overrideWithValue(englishTestVoice),
          textbookPreviewBuilderProvider.overrideWithValue(
            (_, options) => _Viewer(options),
          ),
        ],
        child: ValueListenableBuilder<ThemeData>(
          valueListenable: pageTheme,
          builder: (context, theme, _) => MaterialApp.router(
            routerConfig: router,
            theme: theme,
            builder: (context, child) => appFeedbackTestHost(
              MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final vocabularyEntry = find.byKey(
      const ValueKey('english-lesson-vocabulary-unit-one-p2'),
    );
    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        for (final size in [const Size(320, 740), const Size(844, 390)]) {
          tester.view.physicalSize = size;
          pageTheme.value = AppTheme.resolve(
            subject: subject,
            brightness: brightness,
          );
          await tester.pumpAndSettle();
          expect(
            vocabularyEntry,
            findsOneWidget,
            reason: '$subject/$brightness $size',
          );
          expect(
            find.byKey(const ValueKey('english-lesson-study-unit-one-p2')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('english-lesson-vocabulary-unit-two-p2')),
            findsNothing,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: '$subject/$brightness $size',
          );
        }
      }
    }

    await tester.tap(vocabularyEntry);
    await tester.pumpAndSettle();
    expect(
      find.text('${english.pdfSha256}|${lesson.id}|vocabulary'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  Future<GoRouter> pumpMathShelf(
    WidgetTester tester,
    Textbook mathBook, {
    bool large = false,
    List<TextbookViewerOptions>? previewOptions,
    MathTextbookCourse? mathCourse,
    Size? size,
  }) async {
    await tester.runAsync(
      () => SettingsRepository().setLearningBackground(
        mathBook.grade,
        mathBook.semester,
      ),
    );
    files.paths[mathBook.pdfSha256] = '/math-navigation.pdf';
    tester.view.physicalSize =
        size ?? (large ? const Size(320, 820) : const Size(360, 800));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = createAppRouter(
      initialLocation: AppRoutes.mathSectionOf(MathSection.textbook.name),
    );
    addTearDown(router.dispose);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await drainHiveWritesForTesting(tester);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookDownloadRepositoryProvider.overrideWithValue(
            _DownloadIntents(),
          ),
          textbookFileServiceProvider.overrideWithValue(files),
          textbookPrintedPageProvider.overrideWith(
            (ref, key) async => key.page,
          ),
          textbookCatalogProvider.overrideWith((ref) async => []),
          textbookCourseProvider(mathBook.pdfSha256)
              .overrideWith((ref) async => null),
          mathTextbookCourseProvider(mathBook.pdfSha256)
              .overrideWith((ref) async => mathCourse),
          mathTextbookBookLearningProvider(mathBook.pdfSha256).overrideWith(
            (ref) async => (
              course: mathCourse,
              lessons: <String, MathTextbookLessonProgress>{
                for (final lesson
                    in mathCourse?.currentLessons ?? <MathTextbookLesson>[])
                  lesson.id: const MathTextbookLessonProgress(
                    ready: false,
                    read: false,
                    originalTotal: 0,
                    originalPassed: 0,
                    pendingParent: 0,
                    plansTotal: 0,
                    plansPassed: 0,
                  ),
              },
            ),
          ),
          textbookPreviewBuilderProvider.overrideWithValue((_, options) {
            previewOptions?.add(options);
            return _Viewer(options);
          }),
          textbookCoverRendererProvider.overrideWithValue(
            (_, __) async => null,
          ),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: (context, child) => appFeedbackTestHost(
            MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
              child: child!,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  for (final large in [false, true]) {
    testWidgets('数学书架先打开原书内容，学习与练习入口分开${large ? '，320dp双倍字号' : ''}', (
      tester,
    ) async {
      final mathBook = textbookFixture(
        title: '数学样本课本',
        pageCount: 12,
        subject: TextbookSubject.math,
      );
      const firstLessonTitle = '真实第一课';
      final outline = planMathTextbookCourse(
        const TextbookTocResult(
          source: TextbookTocSource.bookmarks,
          entries: [TextbookTocEntry(title: firstLessonTitle, page: 7)],
        ),
        mathBook.pageCount,
      );
      final placeholderRange = outline.ranges.first;
      final placeholder = mathLessonFixture(
        start: placeholderRange.startPage,
        end: placeholderRange.endPage,
        title: placeholderRange.title,
      );
      final lesson =
          mathLessonFixture(start: 7, end: 8, title: firstLessonTitle).edit(
            learning: MathTextbookLearning(
              unitTitle: firstLessonTitle,
              knowledgePoints: const [],
              exercises: const [],
              practicePlans: const [],
            ),
          );
      final mathCourse = MathTextbookCourse.forBook(mathBook)
          .replace(lessons: [placeholder, lesson], outline: outline);
      expect(
        mathCourse.currentLessons.map((value) => value.id),
        contains(placeholder.id),
      );
      repo.books[mathBook.pdfSha256] = mathBook;
      repo.readings['default:${mathBook.pdfSha256}'] = const TextbookReading(
        page: 2,
      );
      lockParentForTesting();
      final options = <TextbookViewerOptions>[];
      final router = await pumpMathShelf(
        tester,
        mathBook,
        large: large,
        previewOptions: options,
        mathCourse: mathCourse,
      );
      expect(find.byType(MathHomePage), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('textbook-${mathBook.pdfSha256}')));
      await tester.pumpAndSettle();

      final detail = tester.widget<TextbookDetailPage>(
        find.byType(TextbookDetailPage),
      );
      expect(detail.bookId, mathBook.pdfSha256);
      expect(detail.manage, isFalse);
      expect(
        find.byKey(const ValueKey('textbook-detail-preview-card')),
        findsOneWidget,
      );
      expect(find.byType(_Viewer), findsOneWidget);
      expect(options.last.path, '/math-navigation.pdf');
      expect(options.last.initialPage, 2);
      expect(find.byType(MathTextbookBookPage), findsNothing);
      expect(find.byType(MathTextbookReviewPage), findsNothing);
      expect(find.byTooltip('内容审核'), findsNothing);
      expect(repo.selected, isEmpty);
      expect(find.text('课时学习'), findsNothing);
      expect(find.text('看一看'), findsNothing);
      expect(find.text('学一学'), findsOneWidget);
      expect(find.text('做一做'), findsOneWidget);
      final modeActions = find.byKey(
        const ValueKey('math-textbook-content-actions'),
      );
      expect(modeActions, findsOneWidget);
      expect(tester.widget<Wrap>(modeActions).alignment, WrapAlignment.center);
      expect(
        find.descendant(of: modeActions, matching: find.byType(TextButton)),
        findsNWidgets(2),
      );
      expect(
        find.descendant(of: modeActions, matching: find.byType(Icon)),
        findsNothing,
      );

      await tester.tap(find.text('下一页'));
      await tester.pumpAndSettle();
      expect(repo.reading('default', mathBook.pdfSha256).page, 3);
      await tester.tap(find.text('学一学'));
      await tester.pumpAndSettle();
      expect(find.byType(MathTextbookBookPage), findsOneWidget);
      expect(
        tester
            .widget<MathTextbookBookPage>(find.byType(MathTextbookBookPage))
            .mode,
        AppRoutes.mathTextbookLearnMode,
      );
      expect(
        tester
            .widget<MathTextbookBookPage>(find.byType(MathTextbookBookPage))
            .currentPages,
        [3],
      );
      expect(find.byType(MathTextbookReviewPage), findsNothing);
      expect(
        find.text('${mathBook.title} · ${mathBook.volumeLabel}'),
        findsNothing,
      );
      expect(find.text(mathBook.editionNote), findsNothing);
      expect(find.text('打开原书'), findsNothing);
      expect(find.text('这是当前使用的数学课本'), findsNothing);
      expect(find.text('设为当前数学课本'), findsNothing);
      expect(find.text(placeholder.title), findsNothing);
      expect(find.text(lesson.title), findsNothing);
      expect(find.text('当前页暂无对应课时'), findsOneWidget);
      expect(find.byType(AppEmptyState), findsOneWidget);
      expect(find.textContaining('PDF 第'), findsNothing);
      expect(repo.selected, isEmpty);

      router.pop();
      await tester.pumpAndSettle();
      expect(find.byType(TextbookDetailPage), findsOneWidget);
      expect(find.byType(_Viewer), findsOneWidget);
      expect(options.last.initialPage, 3);
      router.pop();
      await tester.pumpAndSettle();
      expect(find.byType(MathHomePage), findsOneWidget);
      expect(repo.reading('default', mathBook.pdfSha256).page, 3);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('数学课时列表宽屏按三列展示', (tester) async {
    final mathBook = textbookFixture(
      title: '宽屏数学样本课本',
      pageCount: 12,
      subject: TextbookSubject.math,
    );
    const unitTitle = '真实单元';
    final outline = planMathTextbookCourse(
      const TextbookTocResult(
        source: TextbookTocSource.bookmarks,
        entries: [TextbookTocEntry(title: unitTitle, page: 7)],
      ),
      mathBook.pageCount,
    );
    final placeholderRange = outline.ranges.first;
    final placeholder = mathLessonFixture(
      start: placeholderRange.startPage,
      end: placeholderRange.endPage,
      title: placeholderRange.title,
    );
    MathTextbookLesson lesson(String title, int start) =>
        mathLessonFixture(start: start, end: start + 1, title: title).edit(
          learning: MathTextbookLearning(
            unitTitle: title,
            knowledgePoints: const [],
            exercises: const [],
            practicePlans: const [],
          ),
        );
    final course = MathTextbookCourse.forBook(mathBook).replace(
      lessons: [
        placeholder,
        lesson(unitTitle, 7),
        lesson('第二课', 9),
        lesson('第三课', 11),
      ],
      outline: outline,
    );
    repo.books[mathBook.pdfSha256] = mathBook;
    lockParentForTesting();
    final router = await pumpMathShelf(
      tester,
      mathBook,
      mathCourse: course,
      size: const Size(1000, 800),
    );
    await tester.tap(find.byKey(ValueKey('textbook-${mathBook.pdfSha256}')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    router.push(AppRoutes.mathTextbookBookOf(mathBook.pdfSha256));
    await tester.pumpAndSettle();

    final titles = [unitTitle, '第二课', '第三课'];
    final cards = [
      for (final title in titles)
        find.ancestor(of: find.text(title), matching: find.byType(AppTile)),
    ];
    expect(find.byType(AppTile), findsNWidgets(3));
    final rects = [for (final card in cards) tester.getRect(card.first)];
    expect(rects[0].center.dy, closeTo(rects[1].center.dy, .1));
    expect(rects[1].center.dy, closeTo(rects[2].center.dy, .1));
    expect(rects[0].center.dx, lessThan(rects[1].center.dx));
    expect(rects[1].center.dx, lessThan(rects[2].center.dx));
    expect(tester.takeException(), isNull);
    router.pop();
  });

  testWidgets('数学书架缺失PDF时仍打开内容详情并保留续读页，不跳整理审核', (tester) async {
    final mathBook = textbookFixture(
      title: '数学样本课本',
      subject: TextbookSubject.math,
    );
    repo.books[mathBook.pdfSha256] = mathBook;
    repo.readings['default:${mathBook.pdfSha256}'] = const TextbookReading(
      page: 2,
    );
    files.installed = false;
    lockParentForTesting();
    await pumpMathShelf(tester, mathBook);
    await tester.tap(find.byKey(ValueKey('textbook-${mathBook.pdfSha256}')));
    await tester.pumpAndSettle();

    final detail = tester.widget<TextbookDetailPage>(
      find.byType(TextbookDetailPage),
    );
    expect(detail.bookId, mathBook.pdfSha256);
    expect(detail.manage, isFalse);
    expect(find.text('本地 PDF 暂不可用'), findsOneWidget);
    expect(find.byType(_Viewer), findsNothing);
    expect(find.byType(MathTextbookBookPage), findsNothing);
    expect(find.byType(MathTextbookReviewPage), findsNothing);
    expect(repo.reading('default', mathBook.pdfSha256).page, 2);
    expect(repo.selected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载页学科切换位于导航栏，窄屏大字封面卡片仍可下载', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
      tester,
      const TextbookShelfPage(),
      large: true,
      catalog: [catalogEntry],
    );
    expect(find.text('教材下载'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(SegmentedButton<TextbookSubject>),
      ),
      findsOneWidget,
    );
    expect(find.text('导入本地 PDF'), findsNothing);
    expect(find.text('选一本教材，下载后离线阅读'), findsNothing);
    expect(find.text('按原书版本标注，下载前请与手中教材核对。'), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    await tester.scrollUntilVisible(find.text(book.title), 200);
    expect(find.text('2022课标修订'), findsOneWidget);
    expect(find.textContaining('未下载 ·'), findsOneWidget);
    expect(repo.list(), isEmpty);
    expect(files.downloads, 0);
    await tester.ensureVisible(find.byTooltip('下载${book.volumeLabel}'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下载${book.volumeLabel}'));
    await tester.pumpAndSettle();
    expect(repo.find(book.pdfSha256)?.pdfSha256, book.pdfSha256);
    expect(files.downloads, 1);
    expect(find.textContaining('已下载 · 第 1 页'), findsOneWidget);
    final edition = tester.getRect(find.text('2022课标修订'));
    final status = tester.getRect(find.textContaining('已下载 · 第 1 页'));
    final action = tester.getRect(find.byTooltip('阅读${book.volumeLabel}'));
    final actionIcon = tester.getRect(
      find.descendant(
        of: find.byTooltip('阅读${book.volumeLabel}'),
        matching: find.byIcon(Icons.auto_stories_outlined),
      ),
    );
    final cover = tester.getRect(find.byType(AspectRatio));
    expect(edition.top - cover.bottom, 8);
    expect(status.left, edition.left);
    expect(status.top - edition.bottom, inInclusiveRange(4, 17));
    expect(action.size, const Size.square(44));
    expect(actionIcon.top, greaterThanOrEqualTo(edition.bottom + 4));
    final card = tester.getRect(
      find.byKey(ValueKey('textbook-download-card-${book.pdfSha256}')),
    );
    expect(card.bottom - action.bottom, closeTo(8, 0.01));
    expect(card.bottom - actionIcon.bottom, closeTo(8, 0.01));
    expect(card.bottom - status.bottom, closeTo(8, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载页导航分段按钮适配四主题明暗模式及窄屏大字', (tester) async {
    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        await pump(
          tester,
          const TextbookShelfPage(),
          large: true,
          size: const Size(320, 800),
          catalog: [catalogEntry, englishCatalogEntry],
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
        );

        final appBar = find.byType(AppBar);
        final selector = find.descendant(
          of: appBar,
          matching: find.byType(SegmentedButton<TextbookSubject>),
        );
        expect(selector, findsOneWidget);
        expect(find.text('教材下载'), findsNothing);
        final appBarBounds = tester.getRect(appBar);
        final selectorBounds = tester.getRect(selector);
        expect(selectorBounds.top, greaterThanOrEqualTo(appBarBounds.top));
        expect(selectorBounds.bottom, lessThanOrEqualTo(appBarBounds.bottom));

        await tester.tap(
          find.descendant(of: selector, matching: find.text('数学')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<SegmentedButton<TextbookSubject>>(selector).selected,
          {TextbookSubject.math},
        );
        await tester.tap(
          find.descendant(of: selector, matching: find.text('英语')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<SegmentedButton<TextbookSubject>>(selector).selected,
          {TextbookSubject.english},
        );
        expect(find.text('英语测试教材'), findsOneWidget);
        expect(find.text(book.title), findsNothing);
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('未下载书籍不依赖内置封面，网格先横向再换行且可滚动到最后一册', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    files.installed = false;
    final entries = bundledCatalog
        .where((entry) => entry.book.subject == TextbookSubject.chinese)
        .toList();
    await pump(
      tester,
      const TextbookShelfPage(),
      large: true,
      catalog: entries,
    );
    Finder card(int index) => find.byKey(
      ValueKey('textbook-download-card-${entries[index].book.pdfSha256}'),
    );
    final first = tester.getRect(card(0));
    final second = tester.getRect(card(1));
    final third = tester.getRect(card(2));
    expect(first.top, second.top);
    expect(second.left, greaterThan(first.right));
    expect(third.left, first.left);
    expect(third.top, greaterThan(first.bottom));
    expect(
      find.descendant(
        of: card(0),
        matching: find.byType(TextbookCoverPlaceholder),
      ),
      findsOneWidget,
    );
    final edition = tester.getRect(
      find.descendant(of: card(0), matching: find.text('2022课标修订')),
    );
    final status = tester.getRect(
      find.descendant(of: card(0), matching: find.textContaining('未下载 ·')),
    );
    final download = tester.getRect(find.byTooltip('下载一年级上册'));
    expect(first.bottom - download.bottom, closeTo(8, 0.01));
    expect(first.bottom - status.bottom, closeTo(8, 0.01));
    expect(status.top - edition.bottom, inInclusiveRange(4, 17));
    expect(repo.list(), isEmpty);
    expect(files.downloads, 0);
    await tester.scrollUntilVisible(find.byTooltip('下载六年级下册'), 300);
    expect(find.byTooltip('下载六年级下册'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已下载教材书架封面从本地PDF生成', (tester) async {
    final entry = bundledCatalog.firstWhere(
      (item) => item.book.subject == TextbookSubject.chinese,
    );
    repo.books[entry.book.pdfSha256] = entry.book;
    files.paths[entry.book.pdfSha256] = '/local-shelf-cover.pdf';
    ui.Image? localCover;
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawRect(
        const ui.Rect.fromLTWH(0, 0, 12, 16),
        ui.Paint()..color = Colors.blue,
      );
      final picture = recorder.endRecording();
      localCover = await picture.toImage(12, 16);
      picture.dispose();
    });
    String? renderedPath;
    await pump(
      tester,
      const TextbookShelfPage(),
      catalog: [entry],
      coverRenderer: (path, _) async {
        renderedPath = path;
        return localCover;
      },
    );
    await tester.pumpAndSettle();
    final card = find.byKey(
      ValueKey('textbook-download-card-${entry.book.pdfSha256}'),
    );
    final cover = tester.widget<RawImage>(
      find.descendant(of: card, matching: find.byType(RawImage)),
    );
    expect(renderedPath, '/local-shelf-cover.pdf');
    expect(cover.image, same(localCover));
    expect(cover.fit, BoxFit.cover);
    expect(tester.takeException(), isNull);
  });

  testWidgets('下载卡片显示进度，取消与失败后可重试，完成后切换为阅读', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.physicalSize = const Size(720, 800);
    tester.view.devicePixelRatio = 1;
    files.installed = false;
    final pending = Completer<void>();
    files.downloadAction = (token) async {
      await pending.future;
      try {
        token.check();
      } on TextbookImportCancelled {
        throw const TextbookDownloadCancelled();
      }
    };
    await pump(
      tester,
      const TextbookShelfPage(),
      catalog: [catalogEntry],
      size: const Size(720, 800),
    );
    final card = tester.getRect(
      find.byKey(ValueKey('textbook-download-card-${book.pdfSha256}')),
    );
    final button = tester.getRect(find.byTooltip('下载${book.volumeLabel}'));
    final cover = tester.getRect(find.byType(AspectRatio));
    final edition = tester.getRect(find.text('2022课标修订'));
    final status = tester.getRect(find.textContaining('未下载 ·'));
    final icon = tester.getRect(find.byIcon(Icons.download_outlined));
    expect(card.bottom - cover.bottom, closeTo(62, 0.01));
    expect(status.top - edition.bottom, closeTo(10, 0.01));
    expect(card.bottom - status.bottom, closeTo(8, 0.01));
    expect(card.bottom - icon.bottom, closeTo(8, 0.01));
    expect(button.size, const Size.square(44));
    expect(card.bottom - button.bottom, closeTo(8, 0.01));
    await tester.tap(find.byTooltip('下载${book.volumeLabel}'));
    await tester.pump();
    expect(find.text('下载中 50%'), findsOneWidget);
    expect(repo.list(), isEmpty);
    await tester.tap(find.byTooltip('取消下载${book.volumeLabel}'));
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('已取消下载'), findsOneWidget);
    expect(repo.list(), isEmpty);
    files.downloadAction = (_) async =>
        throw const TextbookFileException('网络中断');
    await tester.tap(find.byTooltip('下载${book.volumeLabel}'));
    await tester.pumpAndSettle();
    expect(find.text('网络中断'), findsOneWidget);
    files.downloadAction = null;
    await tester.tap(find.byTooltip('重试下载${book.volumeLabel}'));
    await tester.pumpAndSettle();
    expect(files.downloads, 3);
    expect(find.byTooltip('阅读${book.volumeLabel}'), findsOneWidget);
    expect(repo.find(book.pdfSha256), isNotNull);
  });

  testWidgets('下载不提前登记，防重入；取消、错误后可重试且保留同版位置', (tester) async {
    final pending = Completer<void>();
    files.downloadAction = (token) async {
      await pending.future;
      try {
        token.check();
      } on TextbookImportCancelled {
        throw const TextbookDownloadCancelled();
      }
    };
    await pump(
      tester,
      TextbookDetailPage(bookId: book.pdfSha256),
      catalog: [catalogEntry],
    );
    await tester.tap(find.text('下载教材'));
    await tester.pump();
    expect(find.text('下载中 50%'), findsOneWidget);
    expect(repo.list(), isEmpty);
    await tester.scrollUntilVisible(find.text('重新下载教材'), 100);
    await tester.tap(find.text('重新下载教材'));
    await tester.pump();
    expect(files.downloads, 1);
    await tester.tap(find.text('取消下载'));
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('已取消下载'), findsOneWidget);
    expect(repo.list(), isEmpty);
    files.downloadAction = (_) async =>
        throw const TextbookFileException('网络中断');
    await tester.tap(find.text('重新下载教材'));
    await tester.pumpAndSettle();
    expect(find.text('网络中断'), findsOneWidget);
    expect(repo.list(), isEmpty);
    files.downloadAction = null;
    await repo.savePage('default', book, 2);
    await tester.tap(find.text('重新下载教材'));
    await tester.pumpAndSettle();
    expect(repo.find(book.pdfSha256)?.title, book.title);
    expect(find.byTooltip('原书阅读'), findsOneWidget);
    expect(
      find.byTooltip('移除本地 PDF'),
      findsNothing,
      reason: '移除入口已移至缓存管理 sheet 的「删除本书」',
    );
    expect(repo.reading('default', book.pdfSha256).page, 2);
    expect(repo.reading('other', book.pdfSha256).page, 1);
  });

  testWidgets('空书架引导右上角导入下载，取消文件选择后可继续使用', (tester) async {
    var picks = 0;
    await pump(
      tester,
      TextbookManagementPage(
        pickPdf: () async {
          picks++;
          return null;
        },
      ),
    );
    expect(find.text('暂无书籍'), findsOneWidget);
    await tester.tap(find.byTooltip('导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('导入'));
    await tester.pumpAndSettle();
    expect(picks, 2);
    expect(files.imports, 0);
  });

  testWidgets('导入要求填写学科年级学期，取消登记不写书目，失败后可重试', (tester) async {
    await pump(
      tester,
      TextbookManagementPage(
        pickPdf: () async =>
            PlatformFile(name: 'sample.pdf', size: 25, path: '/sample.pdf'),
      ),
    );
    await tester.tap(find.byTooltip('导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入教材'));
    await tester.pumpAndSettle();
    expect(find.text('请选择年级'), findsOneWidget);
    expect(find.text('请选择学科'), findsOneWidget);
    expect(find.text('请选择学期'), findsOneWidget);
    expect(files.imports, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(repo.list(), isEmpty);
    await tester.tap(find.byTooltip('导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<TextbookSubject>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('语文').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('三年级').last);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(DropdownButtonFormField<String>));
    await tester.tap(find.byType(DropdownButtonFormField<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上册').last);
    await tester.pumpAndSettle();
    files.failImport = true;
    await tester.tap(find.text('导入教材'));
    await tester.pumpAndSettle();
    expect(find.text('PDF 无法导入'), findsOneWidget);
    expect(repo.list(), isEmpty);
    await tester.tap(find.byTooltip('导入'));
    await tester.pumpAndSettle();
    expect(find.text('登记教材'), findsOneWidget);
  });

  testWidgets('导入选择期间防重入，窄屏大字不溢出', (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pick = Completer<PlatformFile?>();
    var count = 0;
    await pump(
      tester,
      TextbookManagementPage(
        pickPdf: () {
          count++;
          return pick.future;
        },
      ),
      large: true,
    );
    await tester.tap(find.byTooltip('导入'));
    await tester.pump();
    await tester.tap(find.byTooltip('导入'));
    await tester.pump();
    expect(count, 1);
    pick.complete(null);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('管理封面网格先横向再换行，卡片打开管理详情，下载按钮进入书架', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final books = [
      book,
      textbookFixture(id: List.filled(64, 'b').join(), title: '第二本'),
      textbookFixture(id: List.filled(64, 'c').join(), title: '第三本'),
    ];
    final covers = <String, ui.Image>{};
    await tester.runAsync(() async {
      for (var index = 0; index < books.length; index++) {
        final item = books[index];
        repo.books[item.pdfSha256] = item;
        final path = '/book-$index.pdf';
        files.paths[item.pdfSha256] = path;
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawRect(
          const ui.Rect.fromLTWH(0, 0, 12, 16),
          ui.Paint()..color = Colors.blue,
        );
        final picture = recorder.endRecording();
        covers[path] = await picture.toImage(12, 16);
        picture.dispose();
      }
    });
    final router = createAppRouter(
      initialLocation: AppRoutes.textbookManagement,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookFileServiceProvider.overrideWithValue(files),
          textbookCatalogProvider.overrideWith((ref) async => []),
          textbookPreviewBuilderProvider.overrideWithValue(
            (_, options) => _Viewer(options),
          ),
          textbookCoverRendererProvider.overrideWithValue(
            (path, _) async => covers[path],
          ),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: appFeedbackTestBuilder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    Finder card(Textbook item) =>
        find.byKey(ValueKey('textbook-card-${item.pdfSha256}'));
    final first = tester.getRect(card(books[0]));
    final second = tester.getRect(card(books[1]));
    final third = tester.getRect(card(books[2]));
    expect(first.top, second.top);
    expect(first.left, lessThan(second.left));
    expect(third.top, greaterThan(first.bottom));
    expect(third.left, first.left);
    expect(third.width, first.width);
    for (final item in books) {
      final image = tester.widget<RawImage>(
        find.descendant(of: card(item), matching: find.byType(RawImage)),
      );
      expect(image.image, same(covers[files.paths[item.pdfSha256]]));
      expect(image.fit, BoxFit.cover);
    }
    expect(find.text('本机教材'), findsNothing);
    expect(find.textContaining('已下载教材占用'), findsNothing);
    expect(find.textContaining('教材文件与阅读位置保存在本机'), findsNothing);
    for (final item in books) {
      expect(
        find.byKey(ValueKey('textbook-cache-${item.pdfSha256}')),
        findsOneWidget,
        reason: '每本书都有独立的缓存管理入口',
      );
    }
    await tester.tap(card(books[1]));
    await tester.pumpAndSettle();
    final detail = tester.widget<TextbookDetailPage>(
      find.byType(TextbookDetailPage),
    );
    expect(detail.bookId, books[1].pdfSha256);
    expect(detail.manage, isTrue);
    expect(find.byTooltip('内容审核'), findsOneWidget);
    router.pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下载'));
    await tester.pumpAndSettle();
    expect(find.byType(TextbookShelfPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('宽屏增加封面列数，缺文件仍有书名和恢复提示', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final local = textbookFixture(
      id: List.filled(64, 'b').join(),
      title: '自有PDF',
    );
    repo.books.addAll({book.pdfSha256: book, local.pdfSha256: local});
    files.installed = false;
    await pump(
      tester,
      const TextbookManagementPage(),
      catalog: [catalogEntry],
      size: const Size(1000, 800),
    );
    expect(
      tester.widget<SliverGrid>(find.byType(SliverGrid)).gridDelegate,
      isA<SliverGridDelegateWithFixedCrossAxisCount>().having(
        (value) => value.crossAxisCount,
        'columns',
        5,
      ),
    );
    expect(find.text('${book.title}\n${book.volumeLabel}'), findsOneWidget);
    expect(find.text('可重新下载'), findsOneWidget);
    expect(find.text('需重新导入'), findsOneWidget);
    expect(find.byType(TextbookPdfCover), findsNothing);
    await pump(
      tester,
      const TextbookManagementPage(),
      large: true,
      catalog: [catalogEntry],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页不再提供移除本地 PDF 入口', (tester) async {
    repo.books[book.pdfSha256] = book;
    await repo.savePage('default', book, 2);
    await repo.setMatch('default', book.pdfSha256, TextbookMatch.matches);
    await pump(
      tester,
      TextbookDetailPage(bookId: book.pdfSha256, manage: true),
    );
    expect(find.byTooltip('移除本地 PDF'), findsNothing);
    expect(files.removes, 0);
    // 书目、核对状态与阅读位置不受影响。
    expect(repo.find(book.pdfSha256), book);
    expect(repo.reading('default', book.pdfSha256).toJson(), {
      'page': 2,
      'match': 'matches',
    });
  });

  Finder subjectTile(TextbookSubject subject) => find.descendant(
    of: find.byType(BottomSheet),
    matching: find.byWidgetPredicate(
      (widget) => widget is AppTile && widget.title == subject.label,
    ),
  );

  void expectSubjectSelection(WidgetTester tester, TextbookSubject expected) {
    for (final subject in TextbookSubject.values.where(
      (value) => value != TextbookSubject.unknown,
    )) {
      final tile = tester.widget<AppTile>(subjectTile(subject));
      expect(tile.selected, subject == expected);
      expect(
        find.descendant(
          of: subjectTile(subject),
          matching: find.byIcon(Icons.radio_button_checked),
        ),
        subject == expected ? findsOneWidget : findsNothing,
      );
    }
  }

  Future<void> openSubjectSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip('教材学科'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('确认教材学科'),
      ),
      findsOneWidget,
    );
  }

  for (final large in [false, true]) {
    testWidgets('学科确认后重新打开选中保存结果，取消保留结果（大字体：$large）', (tester) async {
      final unknown = book.withSubject(TextbookSubject.unknown);
      repo.books[book.pdfSha256] = unknown;
      await pump(
        tester,
        TextbookDetailPage(bookId: book.pdfSha256, manage: true),
        large: large,
        size: large ? const Size(320, 820) : null,
      );
      await openSubjectSheet(tester);
      expectSubjectSelection(tester, TextbookSubject.unknown);
      expect(repo.subjectSaves, isEmpty);

      await tester.tap(subjectTile(TextbookSubject.math));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(repo.find(book.pdfSha256)!.subject, TextbookSubject.math);
      expect(repo.subjectSaves, [TextbookSubject.math]);

      await openSubjectSheet(tester);
      expectSubjectSelection(tester, TextbookSubject.math);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(repo.subjectSaves, [TextbookSubject.math]);

      await openSubjectSheet(tester);
      expectSubjectSelection(tester, TextbookSubject.math);
      await tester.tap(subjectTile(TextbookSubject.english));
      await tester.pumpAndSettle();
      expect(repo.find(book.pdfSha256)!.subject, TextbookSubject.english);

      await openSubjectSheet(tester);
      expectSubjectSelection(tester, TextbookSubject.english);
      expect(repo.subjectSaves, [
        TextbookSubject.math,
        TextbookSubject.english,
      ]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('学科 sheet 读取最新登记值，不沿用详情页旧数据', (tester) async {
    repo.books[book.pdfSha256] = book;
    await pump(
      tester,
      TextbookDetailPage(bookId: book.pdfSha256, manage: true),
    );
    await openSubjectSheet(tester);
    expectSubjectSelection(tester, TextbookSubject.chinese);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // 不刷新页面的书目 provider，模拟调用方仍持有之前的教材对象。
    repo.books[book.pdfSha256] = book.withSubject(TextbookSubject.math);
    await openSubjectSheet(tester);
    expectSubjectSelection(tester, TextbookSubject.math);
    expect(repo.subjectSaves, isEmpty);
  });

  for (final manage in [false, true]) {
    testWidgets('PDF 就绪才记录最近阅读，管理预览不记录（管理：$manage）', (tester) async {
      repo.books[book.pdfSha256] = book;
      TextbookViewerOptions? options;
      await pump(
        tester,
        TextbookDetailPage(
          bookId: book.pdfSha256,
          manage: manage,
          previewBuilder: (_, value) {
            options = value;
            return const SizedBox.expand();
          },
        ),
      );
      expect(repo.recentBook('default'), isNull);
      _readyNumbers(options!);
      options!.onReady((_) async {});
      await tester.pumpAndSettle();
      expect(
        repo.recentBook('default')?.pdfSha256,
        manage ? null : book.pdfSha256,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('详情卡片纵向居中，底部固定带箭头按钮；翻页保存续读位置', (tester) async {
    repo.books[book.pdfSha256] = book;
    final jumps = <int>[];
    var previewTaps = 0;
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookDetailPage(
        bookId: book.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => previewTaps++,
            child: const Center(child: Text('预览页面')),
          );
        },
      ),
      large: true,
    );
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPadding);
    await tester.pumpAndSettle();
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final card = find.byKey(const ValueKey('textbook-detail-preview-card'));
    expect(tester.widget(card), isA<ColoredCard>());
    expect(tester.getRect(card).center.dx, 180);
    final controls = find.byKey(const ValueKey('textbook-detail-controls'));
    final cardRect = tester.getRect(card);
    final controlsRect = tester.getRect(controls);
    final previewArea = tester.getRect(
      find.byKey(const ValueKey('textbook-detail-preview-area')),
    );
    final navigation = find.byType(AppBar);
    expect(navigation, findsOneWidget);
    expect(find.text('教材详情'), findsOneWidget);
    expect(cardRect.center.dy, closeTo(previewArea.center.dy, 0.01));
    expect(cardRect.top, greaterThan(tester.getRect(navigation).bottom));
    expect(
      find.descendant(of: navigation, matching: find.byType(BackButton)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: navigation,
        matching: find.widgetWithIcon(IconButton, Icons.fact_check_outlined),
      ),
      findsNothing,
      reason: '孩子学习详情不显示家长的内容审核入口',
    );
    expect(
      tester.getRect(find.byType(BackButton)).center,
      const Offset(SpacingTokens.minTapTarget / 2, kToolbarHeight / 2),
    );
    final reviewRect = tester.getRect(find.byType(BackButton));
    expect(reviewRect.right, lessThan(360));
    expect(reviewRect.center.dy, kToolbarHeight / 2);
    for (final buttonRect in [reviewRect]) {
      expect(buttonRect.overlaps(cardRect), isFalse);
      expect(
        cardRect.top - buttonRect.bottom,
        greaterThanOrEqualTo(SpacingTokens.sm),
      );
    }
    await tester.tapAt(Offset(180, cardRect.top + SpacingTokens.xs));
    await tester.pumpAndSettle();
    expect(previewTaps, 1);
    expect(controlsRect.top, greaterThanOrEqualTo(cardRect.bottom));
    expect(controlsRect.bottom, 800 - 24);
    expect(controlsRect.center.dx, cardRect.center.dx);
    final footer = tester
        .widget<Scaffold>(find.byType(Scaffold))
        .bottomNavigationBar!;
    const footerLabels = ['上一页', '正在读取页码', '下一页'];
    for (final label in footerLabels) {
      expect(
        find.descendant(of: find.byWidget(footer), matching: find.text(label)),
        findsOneWidget,
      );
    }
    for (var index = 1; index < footerLabels.length; index++) {
      expect(
        tester.getCenter(find.text(footerLabels[index - 1])).dx,
        lessThan(tester.getCenter(find.text(footerLabels[index])).dx),
      );
    }
    final readButton = find.byKey(const ValueKey('textbook-detail-read'));
    expect(tester.widget(readButton), isA<IconButton>());
    expect(find.byTooltip('原书阅读'), findsOneWidget);
    expect(find.text('原书'), findsNothing);
    expect(find.text('原书阅读'), findsNothing);
    expect(
      find.descendant(
        of: readButton,
        matching: find.byIcon(Icons.menu_book_outlined),
      ),
      findsOneWidget,
    );
    final readRect = tester.getRect(readButton);
    expect(readRect.width, SpacingTokens.minTapTarget);
    expect(readRect.height, greaterThanOrEqualTo(SpacingTokens.minTapTarget));
    expect(readRect.center.dy, tester.getCenter(find.text('下一页')).dy);
    expect(readRect.left, greaterThan(tester.getRect(find.text('下一页')).right));
    final pageNumber = find.byKey(
      const ValueKey('textbook-detail-page-number'),
    );
    expect(tester.widget<TextButton>(pageNumber).onPressed, isNull);
    expect(
      tester.getRect(find.byIcon(Icons.chevron_left)).right,
      lessThan(tester.getRect(find.text('上一页')).left),
    );
    expect(
      tester.getRect(find.byIcon(Icons.chevron_right)).left,
      greaterThan(tester.getRect(find.text('下一页')).right),
    );
    expect(find.text('与手中教材核对'), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text('版本信息'), findsNothing);
    expect(find.textContaining('MB'), findsNothing);
    expect(find.textContaining('${book.pageCount} 页'), findsNothing);
    expect(find.text(book.volumeLabel), findsNothing);
    expect(find.byTooltip('移除本地 PDF'), findsNothing);
    expect(options!.initialPage, 1);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '上一页'))
          .onPressed,
      isNull,
    );
    _readyNumbers(options!);
    options!.onReady((page) async {
      jumps.add(page);
      options!.onPageChanged(page);
    });
    await tester.pumpAndSettle();
    expect(find.text('第 1 页'), findsOneWidget);
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(jumps, [2]);
    expect(find.text('第 2 页'), findsOneWidget);
    expect(tester.getRect(controls), controlsRect);
    options!.onPageChanged(3);
    await tester.pumpAndSettle();
    expect(find.text('第 3 页'), findsOneWidget);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '下一页'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();
    expect(jumps, [2, 2]);
    expect(repo.reading('default', book.pdfSha256).page, 2);
    final old = options!;
    old.onRetry();
    await tester.pumpAndSettle();
    old.onPageChanged(3);
    old.onReady((_) async {});
    await tester.pumpAndSettle();
    expect(options!.initialPage, 2);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '下一页'))
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    old.onPageChanged(1);
    expect(repo.reading('default', book.pdfSha256).page, 2);
  });

  for (final wide in [false, true]) {
    testWidgets('详情书角使用相同翻页与续读流程，就绪、忙碌及首末页受保护（双页=$wide）', (tester) async {
      final longBook = Textbook.fromJson({...book.toJson(), 'pageCount': 5});
      repo.books[book.pdfSha256] = longBook;
      TextbookViewerOptions? options;
      final jumps = <int>[];
      final turning = Completer<void>();
      await pump(
        tester,
        TextbookDetailPage(
          bookId: book.pdfSha256,
          previewBuilder: (_, value) {
            options = value;
            return const SizedBox.expand();
          },
        ),
        size: wide ? const Size(1000, 700) : const Size(360, 800),
      );
      expect(options!.onPreviousPage, isNull);
      expect(options!.onNextPage, isNull);
      _readyNumbers(options!);
      options!.onReady((page) async {
        jumps.add(page);
        if (jumps.length == 1) await turning.future;
        options!.onPageChanged(page);
      });
      await tester.pumpAndSettle();
      expect(options!.onPreviousPage, isNull);
      final next = options!.onNextPage!;
      next();
      next();
      await tester.pumpAndSettle();
      expect(jumps, [2]);
      expect(options!.onPreviousPage, isNull);
      expect(options!.onNextPage, isNull);
      turning.complete();
      await tester.pumpAndSettle();
      expect(repo.reading('default', book.pdfSha256).page, 2);
      options!.onNextPage!();
      await tester.pumpAndSettle();
      expect(jumps, wide ? [2, 4] : [2, 3]);
      if (!wide) {
        options!.onNextPage!();
        await tester.pumpAndSettle();
        options!.onNextPage!();
        await tester.pumpAndSettle();
      }
      expect(options!.onNextPage, isNull);
      options!.onPreviousPage!();
      await tester.pumpAndSettle();
      expect(repo.reading('default', book.pdfSha256).page, wide ? 2 : 4);
      expect(jumps, wide ? [2, 4, 2] : [2, 3, 4, 5, 4]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('原书书角按单页或展开页导航并保存入页档案（双页=$wide）', (tester) async {
      repo.books[book.pdfSha256] = book;
      ProfileScope.switchTo('corner-profile');
      TextbookViewerOptions? options;
      await pump(
        tester,
        TextbookReaderPage(
          bookId: book.pdfSha256,
          viewerBuilder: (_, value) {
            options = value;
            return _Viewer(value);
          },
        ),
        size: wide ? const Size(1000, 700) : const Size(360, 800),
      );
      expect(options!.onPreviousPage, isNull);
      options!.onNextPage!();
      await tester.pumpAndSettle();
      if (!wide) {
        options!.onNextPage!();
        await tester.pumpAndSettle();
      }
      expect(options!.onNextPage, isNull);
      options!.onPreviousPage!();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 400));
      expect(repo.reading('corner-profile', book.pdfSha256).page, wide ? 1 : 2);
      expect(repo.reading('default', book.pdfSha256).page, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('详情退出重进恢复阅读位置，书籍和入页档案隔离，旧书回调失效', (tester) async {
    final bookA = Textbook.fromJson({...book.toJson(), 'pageCount': 30});
    final bookB = Textbook.fromJson({
      ...bookA.toJson(),
      'pdfSha256': List.filled(64, 'b').join(),
      'title': '另一本合成教材',
    });
    repo.books[bookA.pdfSha256] = bookA;
    repo.books[bookB.pdfSha256] = bookB;
    await repo.setMatch('default', bookA.pdfSha256, TextbookMatch.matches);
    TextbookViewerOptions? options;
    TextbookDetailPage detail(Textbook selected) => TextbookDetailPage(
      bookId: selected.pdfSha256,
      previewBuilder: (_, value) {
        options = value;
        return _Viewer(value);
      },
    );
    await pump(tester, detail(bookA));
    expect(options!.initialPage, 1);
    options!.onPageChanged(10);
    await tester.pumpAndSettle();
    expect(repo.reading('default', bookA.pdfSha256).toJson(), {
      'page': 10,
      'match': 'matches',
    });
    final oldA = options!;
    await pump(tester, detail(bookB));
    expect(options!.initialPage, 1);
    oldA.onPageChanged(20);
    options!.onPageChanged(7);
    await tester.pumpAndSettle();
    expect(repo.reading('default', bookA.pdfSha256).page, 10);
    expect(repo.reading('default', bookB.pdfSha256).page, 7);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, detail(bookA));
    expect(options!.initialPage, 10);
    expect(find.text('第 10 页'), findsOneWidget);
    ProfileScope.switchTo('other');
    options!.onPageChanged(11);
    await tester.pumpAndSettle();
    expect(repo.reading('default', bookA.pdfSha256).page, 11);
    expect(repo.reading('other', bookA.pdfSha256).page, 1);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, detail(bookA));
    expect(options!.initialPage, 1);
    options!.onPageChanged(4);
    await tester.pumpAndSettle();
    expect(repo.reading('other', bookA.pdfSha256).page, 4);
    await tester.pumpWidget(const SizedBox());
    ProfileScope.reset();
    await pump(tester, detail(bookB));
    expect(options!.initialPage, 7);
    await tester.pumpWidget(const SizedBox());
    await pump(tester, detail(bookA));
    expect(options!.initialPage, 11);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情保存失败可重试，不同档案及离页旧回调不改写阅读记录', (tester) async {
    final longBook = Textbook.fromJson({...book.toJson(), 'pageCount': 30});
    repo.books[longBook.pdfSha256] = longBook;
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookDetailPage(
        bookId: longBook.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
    );
    repo.failSave = true;
    options!.onPageChanged(10);
    await tester.pumpAndSettle();
    expect(find.text('阅读位置保存失败'), findsOneWidget);
    expect(repo.reading('default', longBook.pdfSha256).page, 1);
    ProfileScope.switchTo('other');
    repo.failSave = false;
    await tester.tap(find.text('重试保存'));
    await tester.pumpAndSettle();
    expect(find.text('阅读位置保存失败'), findsNothing);
    expect(repo.reading('default', longBook.pdfSha256).page, 10);
    expect(repo.reading('other', longBook.pdfSha256).page, 1);
    final old = options!;
    await tester.pumpWidget(const SizedBox());
    old.onPageChanged(20);
    await tester.pumpAndSettle();
    expect(repo.saved, [(profile: 'default', page: 10)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原书阅读支持从预览页进入并保存于当前档案', (tester) async {
    repo.books[book.pdfSha256] = book;
    await repo.savePage('default', book, 2);
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookReaderPage(
        bookId: book.pdfSha256,
        initialPage: 3,
        viewerBuilder: (_, value) {
          options = value;
          return _Viewer(value);
        },
      ),
    );
    expect(options!.initialPage, 3);
    expect(find.text('第 3 页'), findsOneWidget);
    options!.onPageChanged(3);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(repo.reading('default', book.pdfSha256).page, 3);
  });

  testWidgets('从内容审核返回时复用教材详情的 PDF 预览实例', (tester) async {
    repo.books[book.pdfSha256] = book;
    var creates = 0;
    var disposes = 0;
    final router = GoRouter(
      initialLocation: AppRoutes.textbookManageDetailOf(book.pdfSha256),
      routes: [
        GoRoute(
          path: AppRoutes.textbookManageDetail,
          builder: (_, state) => TextbookDetailPage(
            bookId: state.pathParameters['id']!,
            manage: true,
            previewBuilder: (_, options) => _LifecycleViewer(
              options: options,
              onCreate: () => creates++,
              onDispose: () => disposes++,
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.textbookReview,
          builder: (_, __) =>
              Scaffold(appBar: AppBar(title: const Text('合成内容审核'))),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookFileServiceProvider.overrideWithValue(files),
          textbookCatalogProvider.overrideWith((ref) async => const []),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: appFeedbackTestBuilder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(creates, 1);
    expect(disposes, 0);

    await tester.tap(find.byTooltip('内容审核'));
    await tester.pumpAndSettle();
    expect(find.text('合成内容审核'), findsOneWidget);
    expect(creates, 1);
    expect(disposes, 0);

    router.pop();
    await tester.pumpAndSettle();
    expect(find.byType(TextbookDetailPage), findsOneWidget);
    expect(creates, 1);
    expect(disposes, 0);
  });

  testWidgets('详情横屏大字卡片居中，底栏与悬浮操作固定，缺文件内容仍可滚动', (tester) async {
    repo.books[book.pdfSha256] = book;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(
      tester,
      TextbookDetailPage(bookId: book.pdfSha256, manage: true),
      large: true,
    );
    tester.view.physicalSize = const Size(800, 280);
    tester.view.padding = const FakeViewPadding(
      top: 24,
      bottom: 20,
      left: 24,
      right: 36,
    );
    addTearDown(tester.view.resetPadding);
    await tester.pumpAndSettle();
    final back = find.byType(BackButton);
    final review = find.widgetWithIcon(IconButton, Icons.fact_check_outlined);
    final backRect = tester.getRect(back);
    final reviewRect = tester.getRect(review);
    expect(
      backRect.center,
      const Offset(24 + SpacingTokens.minTapTarget / 2, 52),
    );
    expect(reviewRect.center.dy, backRect.center.dy);
    final card = find.byKey(const ValueKey('textbook-detail-preview-card'));
    final area = tester.getRect(
      find.byKey(const ValueKey('textbook-detail-preview-area')),
    );
    expect(tester.getCenter(card).dy, closeTo(area.center.dy, 0.01));
    final controls = find.byKey(const ValueKey('textbook-detail-controls'));
    final controlsRect = tester.getRect(controls);
    expect(controlsRect.bottom, 280 - 20);
    expect(controlsRect.left, 24 + SpacingTokens.md);
    expect(controlsRect.right, 800 - 36 - SpacingTokens.md);
    expect(tester.getRect(card).bottom, lessThan(controlsRect.top));
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(controls), controlsRect);
    expect(tester.getRect(back), backRect);
    expect(tester.getRect(review), reviewRect);
    expect(back.hitTestable(), findsOneWidget);
    expect(review.hitTestable(), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('textbook-detail-read')),
        matching: find.byIcon(Icons.menu_book_outlined),
      ),
      findsOneWidget,
    );
    for (final label in ['上一页', '第 1 页', '下一页', '原书阅读']) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      );
      final buttonRect = tester.getRect(button);
      final labelRect = tester.getRect(find.text(label));
      expect(labelRect.left, greaterThanOrEqualTo(buttonRect.left));
      expect(labelRect.right, lessThanOrEqualTo(buttonRect.right));
      expect(labelRect.top, greaterThanOrEqualTo(buttonRect.top));
      expect(labelRect.bottom, lessThanOrEqualTo(buttonRect.bottom));
      expect(buttonRect.bottom, lessThanOrEqualTo(280));
    }
    files.installed = false;
    ProviderScope.containerOf(tester.element(find.byType(TextbookDetailPage)))
        .invalidate(textbookPathProvider(book.pdfSha256));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(
            find.byKey(const ValueKey('textbook-detail-page-number')),
          )
          .onPressed,
      isNull,
    );
    final originalCardTop = tester.getTopLeft(card).dy;
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('打开书籍管理'));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(card).dy, lessThan(originalCardTop));
    expect(tester.getRect(controls), controlsRect);
    expect(tester.getRect(back), backRect);
    expect(find.text('打开书籍管理').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('宽屏底栏铺满并按展开页翻页，切回窄屏保留当前预览页', (tester) async {
    repo.books[book.pdfSha256] = book;
    TextbookViewerOptions? options;
    var previewTaps = 0;
    await pump(
      tester,
      TextbookDetailPage(
        bookId: book.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => previewTaps++,
            child: _Viewer(value),
          );
        },
      ),
    );
    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpAndSettle();
    final controls = find.byKey(const ValueKey('textbook-detail-controls'));
    expect(tester.getRect(controls).left, SpacingTokens.md);
    expect(tester.getRect(controls).right, 1000 - SpacingTokens.md);
    expect(options!.doublePage, isTrue);
    expect(find.byType(AppBar), findsNothing);
    final card = tester.getRect(
      find.byKey(const ValueKey('textbook-detail-preview-card')),
    );
    expect(
      card.center.dy,
      closeTo(
        tester
            .getCenter(
              find.byKey(const ValueKey('textbook-detail-preview-area')),
            )
            .dy,
        0.01,
      ),
    );
    expect(card.width / card.height, closeTo(1.5, 0.01));
    await tester.tapAt(Offset(500, card.top + SpacingTokens.sm));
    await tester.pumpAndSettle();
    expect(previewTaps, 1);
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(options!.initialPage, 2);
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '下一页'))
          .onPressed,
      isNull,
    );
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    expect(tester.getRect(controls).left, SpacingTokens.md);
    expect(tester.getRect(controls).right, 360 - SpacingTokens.md);
    expect(options!.doublePage, isFalse);
    expect(options!.initialPage, 2);
    expect(find.byType(AppBar), findsOneWidget);
    expect(
      tester
          .getCenter(find.byKey(const ValueKey('textbook-detail-preview-card')))
          .dy,
      closeTo(
        tester
            .getCenter(
              find.byKey(const ValueKey('textbook-detail-preview-area')),
            )
            .dy,
        0.01,
      ),
    );
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();
    expect(options!.initialPage, 3);
    expect(repo.reading('default', book.pdfSha256).page, 3);
  });

  testWidgets('详情 PDF 备用页码支持输入与键盘跳转、校验、取消，成功跳转保存续读', (tester) async {
    final longBook = Textbook.fromJson({...book.toJson(), 'pageCount': 127});
    repo.books[longBook.pdfSha256] = longBook;
    await repo.savePage('default', longBook, 2);
    repo.saved.clear();
    TextbookViewerOptions? options;
    final jumps = <int>[];
    final turning = Completer<void>();
    await pump(
      tester,
      TextbookDetailPage(
        bookId: longBook.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
      large: true,
      size: const Size(320, 800),
    );
    _readyNumbers(options!);
    options!.onReady((page) async {
      jumps.add(page);
      await turning.future;
      options!.onPageChanged(page);
    });
    await tester.pumpAndSettle();
    final pageNumber = find.byKey(
      const ValueKey('textbook-detail-page-number'),
    );
    expect(find.text('第 2 页'), findsOneWidget);
    for (final label in ['上一页', '第 2 页', '下一页']) {
      final button = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (widget) => widget is ButtonStyleButton,
        ),
      );
      final buttonRect = tester.getRect(button);
      final textRect = tester.getRect(find.text(label));
      expect(textRect.left, greaterThanOrEqualTo(buttonRect.left));
      expect(textRect.right, lessThanOrEqualTo(buttonRect.right));
      expect(textRect.top, greaterThanOrEqualTo(buttonRect.top));
      expect(textRect.bottom, lessThanOrEqualTo(buttonRect.bottom));
    }
    await tester.tap(pageNumber);
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF 页'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).controller!.text,
      '2',
    );
    for (final invalid in ['', '0', '128', '-1', 'abc', '1.5']) {
      await tester.enterText(find.byType(TextFormField), invalid);
      await tester.tap(find.text('跳转'));
      await tester.pumpAndSettle();
      expect(find.text('请填写有效页码'), findsOneWidget);
      expect(jumps, isEmpty);
    }
    await tester.enterText(find.byType(TextFormField), '127');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 页'), findsOneWidget);
    expect(jumps, isEmpty);
    await tester.tap(pageNumber);
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF 页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '127');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(jumps, [127]);
    expect(tester.widget<TextButton>(pageNumber).onPressed, isNull);
    expect(
      tester
          .widget<IconButton>(
            find.byKey(const ValueKey('textbook-detail-read')),
          )
          .onPressed,
      isNull,
    );
    turning.complete();
    await tester.pumpAndSettle();
    expect(options!.initialPage, 127);
    expect(find.text('第 127 页'), findsOneWidget);
    expect(tester.widget<TextButton>(pageNumber).onPressed, isNotNull);
    await tester.tap(pageNumber);
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF 页'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).controller!.text,
      '127',
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(repo.saved, [(profile: 'default', page: 127)]);
    expect(repo.reading('default', longBook.pdfSha256).page, 127);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情按实际书页跳转，保存物理页并由原书阅读恢复', (tester) async {
    final printedBook = Textbook.fromJson({...book.toJson(), 'pageCount': 8});
    repo.books[printedBook.pdfSha256] = printedBook;
    final numbers = pageNumberFixture(pageCount: 8, pages: {6: 1, 7: 2, 8: 3});
    final jumps = <int>[];
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookDetailPage(
        bookId: printedBook.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
    );
    options!.onPageNumbersReady!(numbers);
    options!.onReady((page) async {
      jumps.add(page);
      options!.onPageChanged(page);
    });
    await tester.pumpAndSettle();
    expect(find.text('未标页码'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('textbook-detail-page-number')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '书页')).selected,
      isTrue,
    );
    await tester.enterText(find.byType(TextFormField), '2');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();
    expect(jumps, [7]);
    expect(find.text('第 2 页'), findsOneWidget);
    expect(repo.reading('default', printedBook.pdfSha256).page, 7);
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(
      tester,
      TextbookReaderPage(
        bookId: printedBook.pdfSha256,
        viewerBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
    );
    expect(options!.initialPage, 7);
    options!.onPageNumbersReady!(numbers);
    options!.onReady((_) async {});
    await tester.pumpAndSettle();
    expect(find.text('第 2 页'), findsOneWidget);
    expect(repo.reading('default', printedBook.pdfSha256).page, 7);
  });

  testWidgets('详情双页输入右页、同展开页跳转，切单页保留准确页码', (tester) async {
    repo.books[book.pdfSha256] = book;
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookDetailPage(
        bookId: book.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return _Viewer(value);
        },
      ),
      size: const Size(1000, 700),
    );
    final pageNumber = find.byKey(
      const ValueKey('textbook-detail-page-number'),
    );
    await tester.tap(pageNumber);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '3');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();
    expect(find.text('第 2–3 页'), findsOneWidget);
    expect(options!.initialPage, 3);
    await tester.tap(pageNumber);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).controller!.text,
      '3',
    );
    await tester.enterText(find.byType(TextFormField), '2');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();
    expect(find.text('第 2–3 页'), findsOneWidget);
    expect(options!.initialPage, 2);
    await tester.tap(pageNumber);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '3');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    expect(find.text('第 3 页'), findsOneWidget);
    expect(options!.initialPage, 3);
    expect(repo.saved, [
      (profile: 'default', page: 3),
      (profile: 'default', page: 2),
      (profile: 'default', page: 3),
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('页码右侧搜索本书，选择双页右页结果保存续读且重试屏蔽旧搜索', (tester) async {
    repo.books[book.pdfSha256] = book;
    await repo.savePage('default', book, 2);
    repo.saved.clear();
    final queries = <String>[];
    final jumps = <int>[];
    final turning = Completer<void>();
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookDetailPage(
        bookId: book.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
      size: const Size(411, 850),
    );
    final searchButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '搜索本书',
    );
    expect(tester.widget<IconButton>(searchButton).onPressed, isNull);
    _readyNumbers(options!);
    options!.onReady((page) async {
      jumps.add(page);
      await turning.future;
      options!.onPageChanged(page);
    });
    options!.onSearchReady!((query) {
      queries.add(query);
      return searchTextbookPages(
        query: query,
        pageCount: 3,
        loadPageText: (page) async => page == 3 ? '春 chOn 晓 xiAo' : '小鸭子',
      );
    });
    await tester.pumpAndSettle();
    final pageNumber = find.byKey(
      const ValueKey('textbook-detail-page-number'),
    );
    final searchRect = tester.getRect(searchButton);
    expect(searchRect.left, greaterThan(tester.getRect(pageNumber).right));
    expect(searchRect.right, lessThan(tester.getRect(find.text('下一页')).left));
    expect(searchRect.width, greaterThanOrEqualTo(SpacingTokens.minTapTarget));
    expect(searchRect.height, greaterThanOrEqualTo(SpacingTokens.minTapTarget));
    expect(
      tester.getCenter(find.text('下一页')).dx,
      lessThan(
        tester.getCenter(find.byKey(const ValueKey('textbook-detail-read'))).dx,
      ),
    );
    await tester.tap(searchButton);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('开始搜索'));
    await tester.pumpAndSettle();
    expect(queries, isEmpty);
    await tester.enterText(find.byType(TextField), '春晓');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.text('找到 1 页相关内容'), findsNothing);
    expect(find.text('第 3 页 · 1 处'), findsOneWidget);
    expect(find.text('春晓'), findsWidgets);
    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpAndSettle();
    expect(find.text('原书阅读'), findsOneWidget);
    expect(find.text('原书'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('textbook-search-result-3')));
    await tester.pumpAndSettle();
    expect(find.byType(TextbookSearchDialog), findsNothing);
    expect(jumps, [3]);
    expect(tester.widget<IconButton>(searchButton).onPressed, isNull);
    turning.complete();
    await tester.pumpAndSettle();
    expect(find.text('第 2–3 页'), findsOneWidget);
    expect(options!.initialPage, 3);
    expect(repo.saved, [(profile: 'default', page: 3)]);
    expect(repo.reading('default', book.pdfSha256).page, 3);
    await tester.tap(searchButton);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(queries, ['春晓']);
    await tester.tapAt(const Offset(1, 1));
    await tester.pumpAndSettle();
    final old = options!;
    old.onRetry();
    await tester.pumpAndSettle();
    old.onSearchReady!((_) => const Stream.empty());
    old.onReady((_) async {});
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(searchButton).onPressed, isNull);
    expect(repo.saved, [(profile: 'default', page: 3)]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情目录跟随双页右页选中，旋转保留位置，跳转保存续读且重试屏蔽旧回调', (tester) async {
    repo.books[book.pdfSha256] = book;
    TextbookViewerOptions? options;
    final jumps = <int>[];
    await pump(
      tester,
      TextbookDetailPage(
        bookId: book.pdfSha256,
        previewBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
    );
    final toc = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '目录',
    );
    expect(tester.widget<IconButton>(toc).onPressed, isNull);
    Stream<TextbookTocProgress> load(bool refresh) => Stream.value(
      const TextbookTocProgress(
        phase: TextbookTocPhase.ready,
        scanned: 3,
        total: 3,
        result: TextbookTocResult(
          source: TextbookTocSource.bookmarks,
          entries: [
            TextbookTocEntry(title: '第二页章节', page: 2),
            TextbookTocEntry(title: '第三页章节', page: 3),
          ],
        ),
      ),
    );
    _readyNumbers(options!);
    options!.onReady((page) async {
      jumps.add(page);
      options!.onPageChanged(page);
    });
    options!.onTocReady!(load);
    await tester.pumpAndSettle();
    expect(
      find.ancestor(of: toc, matching: find.byType(AppBar)),
      findsOneWidget,
    );
    expect(
      tester.getRect(toc).right,
      lessThanOrEqualTo(tester.getTopRight(find.byType(AppBar)).dx),
    );
    final back = tester.getRect(find.byType(BackButton));
    expect(tester.getRect(toc).left, greaterThanOrEqualTo(back.right));
    expect(
      tester.getRect(toc).center.dx - back.center.dx,
      SpacingTokens.minTapTarget,
    );
    expect(
      tester.getSize(toc).width,
      greaterThanOrEqualTo(SpacingTokens.minTapTarget),
    );
    await tester.tap(toc);
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate((widget) => widget is AppTile && widget.selected),
      findsNothing,
    );
    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpAndSettle();
    await tester.tap(find.text('第三页章节'));
    await tester.pumpAndSettle();
    expect(find.byType(TextbookTocDrawer), findsNothing);
    expect(jumps, [3]);
    expect(find.text('第 2–3 页'), findsOneWidget);
    expect(find.byType(AppBar), findsNothing);
    expect(
      tester.getRect(toc).center.dx -
          tester.getRect(find.byType(BackButton)).center.dx,
      SpacingTokens.minTapTarget,
    );
    expect(repo.saved, [(profile: 'default', page: 3)]);
    await tester.tap(toc);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AppTile>(find.byKey(const ValueKey('textbook-toc-entry-1')))
          .selected,
      isTrue,
    );
    expect(jumps, [3]);
    expect(repo.saved, [(profile: 'default', page: 3)]);
    await tester.tapAt(const Offset(999, 1));
    await tester.pumpAndSettle();
    final old = options!;
    old.onRetry();
    await tester.pumpAndSettle();
    old.onReady((_) async {});
    old.onTocReady!(load);
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(toc).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原书目录重开时选中双页右页并保留当前档案进度，重建后旧回调无效', (tester) async {
    repo.books[book.pdfSha256] = book;
    ProfileScope.switchTo('toc-profile');
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookReaderPage(
        bookId: book.pdfSha256,
        viewerBuilder: (_, value) {
          options = value;
          return const SizedBox.expand();
        },
      ),
    );
    _readyNumbers(options!);
    options!.onReady((page) async => options!.onPageChanged(page));
    Stream<TextbookTocProgress> load(bool refresh) => Stream.value(
      const TextbookTocProgress(
        phase: TextbookTocPhase.ready,
        scanned: 3,
        total: 3,
        result: TextbookTocResult(
          source: TextbookTocSource.bookmarks,
          entries: [
            TextbookTocEntry(title: '第二页章节', page: 2),
            TextbookTocEntry(title: '第三页章节', page: 3),
          ],
        ),
      ),
    );
    options!.onTocReady!(load);
    await tester.pumpAndSettle();
    final toc = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == '目录',
    );
    expect(
      tester.getRect(toc).center.dx -
          tester.getRect(find.byType(BackButton)).center.dx,
      SpacingTokens.minTapTarget,
    );
    await tester.tap(find.byTooltip('目录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第三页章节'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.reading('toc-profile', book.pdfSha256).page, 3);
    final savedBeforeOpen = List.of(repo.saved);
    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpAndSettle();
    await tester.tap(toc);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AppTile>(find.byKey(const ValueKey('textbook-toc-entry-1')))
          .selected,
      isTrue,
    );
    expect(repo.saved, savedBeforeOpen);
    await tester.tapAt(const Offset(999, 1));
    await tester.pumpAndSettle();
    final old = options!;
    old.onRetry();
    await tester.pumpAndSettle();
    old.onReady((_) async {});
    old.onTocReady!(load);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '目录',
            ),
          )
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('原书宽屏显示对开页码，跳到右页后切窄屏保留指定页', (tester) async {
    repo.books[book.pdfSha256] = book;
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookReaderPage(
        bookId: book.pdfSha256,
        initialPage: 3,
        viewerBuilder: (_, value) {
          options = value;
          return _Viewer(value);
        },
      ),
    );
    tester.view.physicalSize = const Size(1000, 700);
    await tester.pumpAndSettle();
    expect(options!.doublePage, isTrue);
    expect(find.text('第 2–3 页'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.widgetWithIcon(IconButton, Icons.chevron_right),
          )
          .onPressed,
      isNull,
    );
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpAndSettle();
    expect(options!.doublePage, isFalse);
    expect(find.text('第 3 页'), findsOneWidget);
  });

  testWidgets('阅读从保存页开始，跳页校验，晚到回调仍写进入时档案', (tester) async {
    repo.books[book.pdfSha256] = book;
    await repo.savePage('default', book, 2);
    repo.saved.clear();
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookReaderPage(
        bookId: book.pdfSha256,
        viewerBuilder: (_, value) {
          options = value;
          return _Viewer(value);
        },
      ),
    );
    expect(options!.initialPage, 2);
    expect(find.text('第 2 页'), findsOneWidget);
    await tester.tap(find.text('第 2 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('PDF 页'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '99');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();
    expect(find.text('请填写有效页码'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '3');
    ProfileScope.switchTo('other');
    await tester.tap(find.text('跳转'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(repo.reading('default', book.pdfSha256).page, 3);
    expect(repo.reading('other', book.pdfSha256).page, 1);
    expect(find.text('第 3 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('阅读保存失败显示重试，成功后恢复；退出立即刷新位置', (tester) async {
    repo.books[book.pdfSha256] = book;
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookReaderPage(
        bookId: book.pdfSha256,
        viewerBuilder: (_, value) {
          options = value;
          return _Viewer(value);
        },
      ),
    );
    repo.failSave = true;
    options!.onPageChanged(2);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('阅读位置保存失败'), findsOneWidget);
    repo.failSave = false;
    await tester.tap(find.text('重试保存'));
    await tester.pumpAndSettle();
    expect(repo.reading('default', book.pdfSha256).page, 2);
    expect(find.text('阅读位置保存失败'), findsNothing);
    options!.onPageChanged(3);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(repo.reading('default', book.pdfSha256).page, 3);
  });

  testWidgets('核对原书从首页开始，缺失 PDF 或身份显示可恢复提示', (tester) async {
    repo.books[book.pdfSha256] = book;
    await repo.savePage('default', book, 3);
    TextbookViewerOptions? options;
    await pump(
      tester,
      TextbookReaderPage(
        bookId: book.pdfSha256,
        firstPage: true,
        viewerBuilder: (_, value) {
          options = value;
          return _Viewer(value);
        },
      ),
    );
    expect(options!.initialPage, 1);
    await tester.pumpWidget(const SizedBox());
    files.installed = false;
    await pump(tester, TextbookReaderPage(bookId: book.pdfSha256));
    expect(find.text('本地 PDF 已移除或丢失'), findsOneWidget);
    expect(find.text('请重新下载或导入。'), findsOneWidget);
    expect(find.byType(_Viewer), findsNothing);
  });

  testWidgets('教材路由可直接打开，无效深链不崩溃', (tester) async {
    final router = createAppRouter(
      initialLocation: AppRoutes.textbookDetailOf('missing'),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          textbookRepositoryProvider.overrideWithValue(repo),
          textbookCatalogProvider.overrideWith((ref) async => []),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          builder: appFeedbackTestBuilder,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('找不到这本教材'), findsOneWidget);
    expect(find.text('请返回书架重新选择。'), findsOneWidget);
    router.go(AppRoutes.textbookReadOf('missing'));
    await tester.pumpAndSettle();
    expect(find.text('找不到这本教材'), findsOneWidget);
    expect(find.text('请回书架重新选择。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
