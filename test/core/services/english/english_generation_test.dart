import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/english_course_generation_service.dart';
import 'package:poemath/core/services/textbook_file_service.dart';
import 'package:poemath/core/services/textbook_toc_service.dart';
import 'package:poemath/core/services/textbook_content_cache.dart';
import 'package:poemath/data/models/textbook_toc.dart';
import 'package:poemath/data/models/textbook_page_text.dart';
import 'package:poemath/core/services/textbook_pdf_source.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/repositories/english_course_repository.dart';
import 'package:poemath/domain/english_course_parser.dart';

import '../../../helpers/english_fixture.dart';
import '../../../helpers/textbook_draft_fixture.dart';

class _Installed extends TextbookFileService {
  @override
  Future<String?> installedPath(Textbook book) async => '/owned.pdf';
}

TextbookPageText twoColumnEnglishPage(
  int number,
  List<({String text, double left, double top})> lines,
) {
  final text = lines.map((line) => line.text).join('\n'),
      glyphs = <TextbookPageGlyph>[];
  var index = 0;
  for (final line in lines) {
    var left = line.left;
    for (final rune in line.text.runes) {
      glyphs.add(
        TextbookPageGlyph(
          text: String.fromCharCode(rune),
          index: index++,
          left: left,
          top: line.top,
          right: left + .008,
          bottom: line.top + .02,
        ),
      );
      left += .009;
    }
    index++;
  }
  return TextbookPageText(
    page: number,
    text: text,
    width: 600,
    height: 800,
    glyphs: glyphs,
  );
}

void main() {
  test('附录词汇解析保留完整词组、教材释义和原书来源并映射课时', () {
    final book = englishBook(pages: 9), parser = EnglishCourseParser();
    final lessonPage = layoutFixturePage(2, [
      'Lesson 1',
      'red kite',
      '1',
    ], step: .4);
    final appendixPage = twoColumnEnglishPage(9, [
      (text: '附录二 单元词汇表', left: .1, top: .1),
      (text: 'Unit 1', left: .1, top: .22),
      (text: 'look at 看一看 (1)', left: .6, top: .38),
      (text: 'red kite 红风筝 (1)', left: .1, top: .38),
      (text: 'untranslated (1)', left: .6, top: .58),
      (text: 'blue bird 蓝鸟 (1)', left: .1, top: .58),
    ]);
    final pages = [
      layoutFixturePage(1, ['Unit 1 Garden']),
      lessonPage,
      for (var page = 3; page < 9; page++)
        twoColumnEnglishPage(page, [(text: '附录三 词汇表结束', left: .1, top: .1)]),
      appendixPage,
    ];
    final course = parser.outline(book, pages);
    final vocabulary = parser.vocabulary([appendixPage]);
    expect(vocabulary.map((entry) => (entry.word, entry.meaning)), [
      ('red kite', '红风筝'),
      ('blue bird', '蓝鸟'),
      ('look at', '看一看'),
    ]);
    final prepared = parser.prepare(
      course.lessons.singleWhere((lesson) => lesson.title == 'Lesson 1'),
      [lessonPage],
      vocabulary,
    );
    final targets = prepared.targets
        .where((target) => target.kind.name == 'vocabulary')
        .toList();
    expect(targets.map((target) => (target.text, target.meaning)), [
      ('red kite', '红风筝'),
      ('blue bird', '蓝鸟'),
      ('look at', '看一看'),
    ]);
    expect(targets.first.sources.map((source) => source.page), [2, 9]);
    expect(targets[1].sources.single.page, 9);
    expect(targets.last.sources.single.page, 9);
    expect(targets.every((target) => !target.approved), isTrue);
    expect(targets.every((target) => target.isLearnableVocabulary), isTrue);
  });
  test('英语原书目录复用完整字形布局，Unit 编号不是书内页码', () async {
    final root = await Directory.systemTemp.createTemp('english-toc-');
    addTearDown(() => root.delete(recursive: true));
    final book = englishBook(pages: 4);
    final cache = TextbookContentCache(
      book: book,
      directoryProvider: () async => root,
    );
    final texts = ['Unit 1 Garden', 'Lesson 1', 'Unit 2 River', 'Lesson 1'];
    final toc = TextbookTocService(
      pageCount: 4,
      cache: cache,
      loadOutline: () async => [],
      loadPage: (p) async =>
          TextbookTocPage.fromPageText(layoutFixturePage(p, [texts[p - 1]])),
    );
    final result = (await toc.scan().last).result!;
    expect(result.entries.where((e) => e.isGroup).map((e) => e.title), [
      'Unit 1 Garden',
      'Unit 2 River',
    ]);
    expect(
      result.entries.where((e) => e.title == 'Lesson 1').map((e) => e.page),
      [2, 4],
    );
    expect(result.entries.every((e) => e.printedPage == null), isTrue);
  });
  test('逐课落盘后暂停，冷启动续跑保留首课，刷新产生独立候选且关闭 PDF', () async {
    final root = await Directory.systemTemp.createTemp('english-generation-');
    addTearDown(() => root.delete(recursive: true));
    final book = englishBook(pages: 4), sources = <DraftFixtureSource>[];
    final repository = EnglishCourseRepository(
      directoryProvider: () async => root,
    );
    final service = EnglishCourseGenerationService(
      repository,
      _Installed(),
      open:
          ({
            required path,
            required book,
            required cache,
            required token,
          }) async {
            final source = DraftFixtureSource(
              token,
              pages: {
                1: layoutFixturePage(1, ['Unit 1 Garden']),
                2: layoutFixturePage(2, ['Lesson 1', 'I see a kite.']),
                3: layoutFixturePage(3, ['Lesson 2', 'A blue bird.']),
                4: layoutFixturePage(4, ['Story Time', 'Hello, bird!']),
              },
            );
            sources.add(source);
            return source;
          },
    );
    final token = TextbookDraftToken();
    var changes = 0;
    await expectLater(
      service.run(book, token, (m, d, t) {}, () {
        if (++changes == 2) token.cancel();
      }),
      throwsA(isA<TextbookDraftCancelled>()),
    );
    final paused = (await repository.load(book))!;
    expect(paused.lessons.where((l) => l.prepared), hasLength(1));
    final first = paused.lessons.first.toJson();
    await service.run(book, TextbookDraftToken(), (m, d, t) {}, () {});
    final resumed = (await EnglishCourseRepository(
      directoryProvider: () async => root,
    ).load(book))!;
    expect(resumed.lessons.every((l) => l.prepared), isTrue);
    expect(resumed.lessons.first.toJson(), first);
    expect(resumed.coverage.length, 4);
    final edited = resumed.lessons[1].change({
      'targets': [
        ...resumed.lessons[1].targets.map((t) => t.approve().toJson()),
      ],
    });
    await repository.saveLesson(
      book,
      edited,
      expectedRevision: resumed.revision,
      check: () {},
    );
    await service.run(
      book,
      TextbookDraftToken(),
      (m, d, t) {},
      () {},
      refresh: true,
    );
    final refreshed = (await repository.load(book))!;
    expect(refreshed.lesson(edited.id)!.approvedCount, edited.approvedCount);
    expect(refreshed.pending.single.id, edited.id);
    expect(refreshed.pending.single.approvedCount, 0);
    expect(sources.every((s) => s.closed), isTrue);
  });

  test('无文字 PDF 不创建空课程，并提示扫描件暂不支持 OCR', () async {
    final root = await Directory.systemTemp.createTemp('english-scan-only-');
    addTearDown(() => root.delete(recursive: true));
    final book = englishBook(pages: 2);
    final repository = EnglishCourseRepository(
      directoryProvider: () async => root,
    );
    DraftFixtureSource? source;
    final service = EnglishCourseGenerationService(
      repository,
      _Installed(),
      open:
          ({
            required path,
            required book,
            required cache,
            required token,
          }) async {
            source = DraftFixtureSource(
              token,
              pages: {
                for (var page = 1; page <= 2; page++)
                  page: TextbookPageText(
                    page: page,
                    text: '',
                    width: 600,
                    height: 800,
                    status: 'no_text',
                  ),
              },
            );
            return source!;
          },
    );

    await expectLater(
      service.run(book, TextbookDraftToken(), (m, d, t) {}, () {}),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('纯扫描件暂不支持 OCR'),
        ),
      ),
    );

    expect(await repository.load(book), isNull);
    expect(source?.closed, isTrue);
  });

  test('异常文字页不参与课程结构、词表和学习目标生成', () {
    final parser = EnglishCourseParser();
    final book = englishBook(pages: 4);
    const invalid = TextbookPageText(
      page: 3,
      text: 'Unit 99 Secret\nLesson 5\nA phantom kite.',
      width: 600,
      height: 800,
      status: 'cid_placeholders',
    );
    final course = parser.outline(book, [
      layoutFixturePage(1, ['Unit 1 Garden']),
      layoutFixturePage(2, ['Lesson 1', 'I see a kite.']),
      invalid,
      layoutFixturePage(4, ['Lesson 2', 'A blue bird.']),
    ]);

    expect(course.lessons.map((lesson) => lesson.title), [
      '单元导入',
      'Lesson 1',
      'Lesson 2',
    ]);
    expect(course.coverage[3], '文字提取异常，未使用该页内容');
    expect(parser.vocabulary([invalid]), isEmpty);
    final prepared = parser.prepare(course.lessons[1], [invalid], const []);
    expect(prepared.targets, isEmpty);
    expect(prepared.issues, contains('PDF 第 3 页文字提取异常，未使用该页内容。'));
  });

  test('解析版本升级重建目录并清除异常页旧自动内容，保留家长修改', () async {
    final root = await Directory.systemTemp.createTemp(
      'english-parser-upgrade-',
    );
    addTearDown(() => root.delete(recursive: true));
    final book = englishBook(pages: 4);
    final repository = EnglishCourseRepository(
      directoryProvider: () async => root,
    );
    DraftFixtureSource makeSource(
      TextbookDraftToken token, {
      required bool old,
    }) => DraftFixtureSource(
      token,
      pages: {
        1: layoutFixturePage(1, ['Unit 1 Garden']),
        2: old
            ? layoutFixturePage(2, ['Lesson 1', 'A phantom kite.'])
            : const TextbookPageText(
                page: 2,
                text: '',
                width: 600,
                height: 800,
                status: 'no_text',
              ),
        3: layoutFixturePage(3, ['Lesson 2', 'A blue bird.']),
        4: layoutFixturePage(4, ['Story Time', 'Hello, bird!']),
      },
    );

    final initialService = EnglishCourseGenerationService(
      repository,
      _Installed(),
      open: ({
        required path,
        required book,
        required cache,
        required token,
      }) async => makeSource(token, old: true),
    );
    await initialService.run(book, TextbookDraftToken(), (m, d, t) {}, () {});

    var previous = (await repository.load(book))!;
    final pageTwo = previous.lessons.firstWhere(
      (lesson) => lesson.startPage == 2,
    );
    expect(pageTwo.targets, isNotEmpty);
    final pageThree = previous.lessons.firstWhere(
      (lesson) => lesson.startPage == 3,
    );
    final editedPageThree = pageThree.change({
      'edited': true,
      'targets': pageThree.targets
          .map((target) => target.approve().toJson())
          .toList(),
    });
    await repository.saveLesson(
      book,
      editedPageThree,
      expectedRevision: previous.revision,
      check: () {},
    );
    previous = (await repository.load(book))!;

    final raw =
        jsonDecode(jsonEncode(previous.toJson())) as Map<String, dynamic>;
    raw['parserVersion'] = EnglishCourseParser.version - 1;
    final lessons = (raw['lessons'] as List).cast<Map<String, dynamic>>();
    final stale = lessons.firstWhere((lesson) => lesson['id'] == pageTwo.id);
    stale['targets'] = [
      pageTwo.targets.first.change({'text': 'A phantom kite.'}).toJson(),
    ];
    lessons.add(
      pageTwo.change({
        'id': 'legacy-unmatched-page-four',
        'title': '旧解析器未匹配内容',
        'startPage': 4,
        'endPage': 4,
        'targets': <Map<String, dynamic>>[],
      }).toJson(),
    );
    final localCourse = File(
      '${root.path}/textbooks/english-courses/${book.pdfSha256}.json',
    );
    await localCourse.writeAsString(jsonEncode(raw));

    final upgradedService = EnglishCourseGenerationService(
      repository,
      _Installed(),
      open: ({
        required path,
        required book,
        required cache,
        required token,
      }) async => makeSource(token, old: false),
    );
    await upgradedService.run(book, TextbookDraftToken(), (m, d, t) {}, () {});

    final upgraded = (await repository.load(book))!;
    expect(upgraded.parserVersion, EnglishCourseParser.version);
    expect(upgraded.lessons.any((lesson) => lesson.id == pageTwo.id), isFalse);
    expect(
      upgraded.lessons
          .expand((lesson) => lesson.targets)
          .any((target) => target.text == 'A phantom kite.'),
      isFalse,
    );
    expect(upgraded.lesson(pageThree.id)!.edited, isTrue);
    expect(upgraded.pending.map((lesson) => lesson.id), contains(pageThree.id));
    expect(upgraded.lesson('legacy-unmatched-page-four'), isNotNull);
    expect(upgraded.coverage[2], '未提取到可用文字；扫描图片目前不支持 OCR');
  });

  test('解析器升级后整册都无法提取文字时清理旧自动内容并保留家长修改', () async {
    final root = await Directory.systemTemp.createTemp(
      'english-parser-upgrade-scan-only-',
    );
    addTearDown(() => root.delete(recursive: true));
    final book = englishBook(pages: 3);
    final repository = EnglishCourseRepository(
      directoryProvider: () async => root,
    );
    final initialService = EnglishCourseGenerationService(
      repository,
      _Installed(),
      open:
          ({
            required path,
            required book,
            required cache,
            required token,
          }) async => DraftFixtureSource(
            token,
            pages: {
              1: layoutFixturePage(1, ['Unit 1 Garden']),
              2: layoutFixturePage(2, ['Lesson 1', 'I see a kite.']),
              3: layoutFixturePage(3, ['A blue bird.']),
            },
          ),
    );
    await initialService.run(book, TextbookDraftToken(), (m, d, t) {}, () {});

    var previous = (await repository.load(book))!;
    final lesson = previous.lessons.firstWhere((item) => item.startPage == 2);
    await repository.saveLesson(
      book,
      lesson.change({'edited': true}),
      expectedRevision: previous.revision,
      check: () {},
    );
    previous = (await repository.load(book))!;
    final raw =
        jsonDecode(jsonEncode(previous.toJson())) as Map<String, dynamic>;
    raw['parserVersion'] = EnglishCourseParser.version - 1;
    final localCourse = File(
      '${root.path}/textbooks/english-courses/${book.pdfSha256}.json',
    );
    await localCourse.writeAsString(jsonEncode(raw));

    final scanOnlyService = EnglishCourseGenerationService(
      repository,
      _Installed(),
      open:
          ({
            required path,
            required book,
            required cache,
            required token,
          }) async => DraftFixtureSource(
            token,
            pages: {
              for (var page = 1; page <= 3; page++)
                page: TextbookPageText(
                  page: page,
                  text: '',
                  width: 600,
                  height: 800,
                  status: 'no_text',
                ),
            },
          ),
    );
    await expectLater(
      scanOnlyService.run(book, TextbookDraftToken(), (m, d, t) {}, () {}),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('纯扫描件暂不支持 OCR'),
        ),
      ),
    );

    final upgraded = (await repository.load(book))!;
    expect(upgraded.parserVersion, EnglishCourseParser.version);
    expect(upgraded.lessons.map((item) => item.id), [lesson.id]);
    expect(upgraded.lesson(lesson.id)!.edited, isTrue);
    expect(upgraded.coverage.keys, {1, 2, 3});
    expect(
      upgraded.coverage.values.every((issue) => issue.startsWith('未提取到可用文字')),
      isTrue,
    );
  });
}
