import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:hive/hive.dart';
import 'package:poemath/core/services/cache_file_storage.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/models/math_worksheet.dart';

class MathWorksheetRepository {
  MathWorksheetRepository({
    Box<MathWorksheet>? worksheets,
    Box<MathWorksheetPage>? pages,
    Box<MathWorksheetQuestion>? questions,
    MathWorksheetImageStore? images,
    DateTime Function()? now,
    Random? random,
  }) : _worksheets = worksheets ?? HiveBoxes.mathWorksheets,
       _pages = pages ?? HiveBoxes.mathWorksheetPages,
       _questions = questions ?? HiveBoxes.mathWorksheetQuestions,
       _images = images ?? MathWorksheetImageStore(),
       _now = now ?? DateTime.now,
       _random = random ?? Random.secure();

  final Box<MathWorksheet> _worksheets;
  final Box<MathWorksheetPage> _pages;
  final Box<MathWorksheetQuestion> _questions;
  final MathWorksheetImageStore _images;
  final DateTime Function() _now;
  final Random _random;

  String _id(String prefix) =>
      '$prefix-${_now().microsecondsSinceEpoch}-${_random.nextInt(1 << 32).toRadixString(16)}';

  String _key(String id) => ProfileScope.key(id);

  List<MathWorksheet> getAll() =>
      _worksheets.values
          .where((item) => item.profileId == ProfileScope.currentId)
          .toList()
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  MathWorksheet? getById(String id) => _worksheets.get(_key(id));

  List<MathWorksheetPage> pagesFor(String worksheetId) =>
      _pages.values
          .where(
            (page) =>
                page.profileId == ProfileScope.currentId &&
                page.worksheetId == worksheetId,
          )
          .toList()
        ..sort((a, b) => a.position.compareTo(b.position));

  MathWorksheetPage? pageById(String id) => _pages.get(_key(id));

  List<MathWorksheetQuestion> questionsFor(String worksheetId) =>
      _questions.values
          .where(
            (question) =>
                question.profileId == ProfileScope.currentId &&
                question.worksheetId == worksheetId,
          )
          .toList()
        ..sort((a, b) => a.position.compareTo(b.position));

  Iterable<String> get allImagePaths =>
      _pages.values.map((page) => page.imageRelativePath);

  CacheUsage get structuredDataUsage {
    final records = <Map<String, Object?>>[
      ..._worksheets.values.map((item) => item.toJson()),
      ..._pages.values.map((item) => item.toJson()),
      ..._questions.values.map((item) => item.toJson()),
    ];
    return CacheUsage(
      bytes: utf8.encode(jsonEncode(records)).length,
      entries: records.length,
    );
  }

  MathWorksheetQuestion? questionById(String id) => _questions.get(_key(id));

  MathWorksheetMistakeSource mistakeSourceForQuestion(
    MathWorksheetQuestion question,
  ) {
    final worksheet = getById(question.worksheetId);
    final page = pageById(question.pageId);
    return MathWorksheetMistakeSource(
      worksheetId: question.worksheetId,
      pageId: question.pageId,
      questionId: question.id,
      sourceRectJson: question.sourceRectJson,
      worksheetTitle: worksheet?.title,
      pageNumber: page?.position,
      problemText: question.displayText,
    );
  }

  MathWorksheetQuestion? questionForMistakeSource(
    MathWorksheetMistakeSource source, {
    String? fallbackProblemText,
  }) {
    final sourceTexts = {
      for (final text in [source.problemText, fallbackProblemText])
        if (_normalizeQuestionText(text ?? '').isNotEmpty)
          _normalizeQuestionText(text!),
    };
    final exact = questionById(source.questionId);
    if (exact?.worksheetId == source.worksheetId &&
        (sourceTexts.isEmpty ||
            sourceTexts.contains(_normalizeQuestionText(exact!.displayText)))) {
      return exact;
    }
    if (sourceTexts.isEmpty) return null;
    final questions = questionsFor(source.worksheetId);
    final samePage = questions
        .where((question) => question.pageId == source.pageId)
        .toList();
    final candidates = samePage
        .where(
          (question) => sourceTexts.contains(
            _normalizeQuestionText(question.displayText),
          ),
        )
        .toList();
    if (candidates.length == 1) return candidates.single;
    final worksheetCandidates = questions
        .where(
          (question) => sourceTexts.contains(
            _normalizeQuestionText(question.displayText),
          ),
        )
        .toList();
    return worksheetCandidates.length == 1 ? worksheetCandidates.single : null;
  }

  static String _normalizeQuestionText(String text) => text
      .trim()
      .replaceAll(RegExp(r'\$+'), '')
      .replaceAll(RegExp(r'\\(?:left|right)\b'), '')
      .replaceAll(r'\times', '×')
      .replaceAll(r'\cdot', '·')
      .replaceAll(r'\div', '÷')
      .replaceAll(r'\bigcirc', '○')
      .replaceAll(r'\circ', '○')
      .replaceAll(r'\square', '□')
      .replaceAll(RegExp(r'\s+'), '');

  /// 检查本页是否已经存在题目，避免补录时重复预填整页识别内容。
  bool hasQuestionsForPage({
    required String worksheetId,
    required String pageId,
  }) {
    return questionsFor(worksheetId)
        .any((question) => question.pageId == pageId);
  }

  /// 本页第一次补录时带入 OCR，之后的新题目留空供家长录入。
  String initialSupplementQuestionText({
    required String worksheetId,
    required String pageId,
    required String recognizedText,
  }) => hasQuestionsForPage(worksheetId: worksheetId, pageId: pageId)
      ? ''
      : recognizedText;

  Future<MathWorksheet> createWorksheet({String? title}) async {
    final now = _now();
    final worksheet = MathWorksheet(
      id: _id('worksheet'),
      profileId: ProfileScope.currentId,
      title: title?.trim().isNotEmpty == true ? title!.trim() : '数学练习卷',
      createdAt: now,
      updatedAt: now,
      status: MathWorksheetStatus.importing,
    );
    await _worksheets.put(_key(worksheet.id), worksheet);
    return worksheet;
  }

  Future<MathWorksheetPage> addPageFromFile(
    String worksheetId,
    File source,
  ) async {
    final worksheet = getById(worksheetId);
    if (worksheet == null) throw StateError('试卷不存在');
    final pageId = _id('page');
    final stored = await _images.importFile(source: source, imageId: pageId);
    final page = MathWorksheetPage(
      id: pageId,
      profileId: ProfileScope.currentId,
      worksheetId: worksheetId,
      position: pagesFor(worksheetId).length,
      imageRelativePath: stored.relativePath,
      imageBytes: stored.bytes,
      imageSha256: stored.sha256,
    );
    try {
      await _pages.put(_key(page.id), page);
      await _touchWorksheet(worksheet);
      return page;
    } on Object {
      await _images.delete(stored.relativePath);
      rethrow;
    }
  }

  Future<MathWorksheetPage> addPageFromBytes(
    String worksheetId,
    Uint8List bytes,
  ) async {
    final worksheet = getById(worksheetId);
    if (worksheet == null) throw StateError('试卷不存在');
    final pageId = _id('page');
    final stored = await _images.importBytes(bytes: bytes, imageId: pageId);
    final page = MathWorksheetPage(
      id: pageId,
      profileId: ProfileScope.currentId,
      worksheetId: worksheetId,
      position: pagesFor(worksheetId).length,
      imageRelativePath: stored.relativePath,
      imageBytes: stored.bytes,
      imageSha256: stored.sha256,
    );
    try {
      await _pages.put(_key(page.id), page);
      await _touchWorksheet(worksheet);
      return page;
    } on Object {
      await _images.delete(stored.relativePath);
      rethrow;
    }
  }

  Future<void> updatePage(MathWorksheetPage page) async {
    if (page.profileId != ProfileScope.currentId) {
      throw StateError('无权修改试卷页面');
    }
    page.updatedAt = _now();
    await _pages.put(_key(page.id), page);
    final worksheet = getById(page.worksheetId);
    if (worksheet != null) await _refreshWorksheetStatus(worksheet);
  }

  Future<void> updateQuestion(MathWorksheetQuestion question) async {
    if (question.profileId != ProfileScope.currentId) {
      throw StateError('无权修改试卷题目');
    }
    question.updatedAt = _now();
    await _questions.put(_key(question.id), question);
    final page = pageById(question.pageId);
    if (page != null) {
      final ids = page.questionIds.toSet()..add(question.id);
      page.questionIdsJson = jsonEncode(ids.toList());
      await updatePage(page);
    } else {
      final worksheet = getById(question.worksheetId);
      if (worksheet != null) await _refreshWorksheetStatus(worksheet);
    }
  }

  Future<MathWorksheetQuestion> addQuestion({
    required String worksheetId,
    required String pageId,
    required String originalText,
    MathWorksheetQuestionType type = MathWorksheetQuestionType.other,
    String? sourceRectJson,
  }) async {
    final question = MathWorksheetQuestion(
      id: _id('question'),
      profileId: ProfileScope.currentId,
      worksheetId: worksheetId,
      pageId: pageId,
      position: questionsFor(worksheetId).length,
      originalText: originalText,
      questionType: type,
      sourceRectJson: sourceRectJson,
    );
    await updateQuestion(question);
    return question;
  }

  Future<void> reorderQuestions(
    String worksheetId,
    String pageId,
    List<String> orderedQuestionIds,
  ) async {
    final page = pageById(pageId);
    if (page == null || page.worksheetId != worksheetId) {
      throw StateError('试卷页面不存在');
    }
    final currentPageQuestions = questionsFor(worksheetId)
        .where((question) => question.pageId == pageId)
        .toList();
    if (currentPageQuestions.isEmpty && orderedQuestionIds.isEmpty) return;
    if (orderedQuestionIds.length != currentPageQuestions.length ||
        orderedQuestionIds.toSet().length != orderedQuestionIds.length ||
        !orderedQuestionIds.toSet().containsAll(
          currentPageQuestions.map((question) => question.id),
        )) {
      throw ArgumentError('题目顺序与当前页面不匹配');
    }
    final byId = {
      for (final question in currentPageQuestions) question.id: question,
    };
    final reorderedPageQuestions = orderedQuestionIds
        .map((id) => byId[id]!)
        .toList(growable: false);
    final allQuestions = questionsFor(worksheetId);
    final pagePositions = allQuestions
        .where((question) => question.pageId == pageId)
        .map((question) => question.position)
        .toList();
    final firstPosition = pagePositions.reduce((a, b) => a < b ? a : b);
    final otherBefore = allQuestions
        .where(
          (question) =>
              question.pageId != pageId && question.position < firstPosition,
        )
        .toList();
    final otherAfter = allQuestions
        .where(
          (question) =>
              question.pageId != pageId && question.position >= firstPosition,
        )
        .toList();
    final completeOrder = [
      ...otherBefore,
      ...reorderedPageQuestions,
      ...otherAfter,
    ];
    for (var index = 0; index < completeOrder.length; index++) {
      final question = completeOrder[index]..position = index;
      question.updatedAt = _now();
      await _questions.put(_key(question.id), question);
    }
    page.questionIdsJson = jsonEncode(orderedQuestionIds);
    await updatePage(page);
  }

  Future<void> deleteQuestion(String questionId) async {
    final question = questionById(questionId);
    if (question == null) return;
    if (question.profileId != ProfileScope.currentId) {
      throw StateError('无权删除试卷题目');
    }
    final page = pageById(question.pageId);
    await _questions.delete(_key(questionId));
    if (page != null) {
      page.questionIdsJson = jsonEncode(
        page.questionIds.where((id) => id != questionId).toList(),
      );
      await updatePage(page);
    }
    final remaining = questionsFor(question.worksheetId);
    for (var index = 0; index < remaining.length; index++) {
      final item = remaining[index]..position = index;
      item.updatedAt = _now();
      await _questions.put(_key(item.id), item);
    }
  }

  Future<void> markPageRecognizing(String pageId) async {
    final page = pageById(pageId);
    if (page == null) return;
    page
      ..status = MathWorksheetPageStatus.recognizing
      ..errorMessage = null;
    await updatePage(page);
  }

  Future<void> markPageCompleted(
    String pageId, {
    required String ocrText,
    String blocksJson = '[]',
  }) async {
    final page = pageById(pageId);
    if (page == null) return;
    page
      ..status = MathWorksheetPageStatus.completed
      ..ocrText = ocrText
      ..ocrBlocksJson = blocksJson
      ..errorMessage = null;
    await updatePage(page);
  }

  Future<void> updateRecognizedText(String pageId, String text) async {
    final page = pageById(pageId);
    if (page == null) throw StateError('试卷页面不存在');
    page.ocrText = text;
    await updatePage(page);
  }

  Future<void> markPageFailed(String pageId, String message) async {
    final page = pageById(pageId);
    if (page == null) return;
    page
      ..status = MathWorksheetPageStatus.failed
      ..errorMessage = message;
    await updatePage(page);
  }

  Future<void> markPageInterrupted(String pageId) async {
    final page = pageById(pageId);
    if (page == null) return;
    page
      ..status = MathWorksheetPageStatus.interrupted
      ..errorMessage = '识别被中断，请手动继续';
    await updatePage(page);
  }

  Future<void> markRecognizingAsInterrupted() async {
    for (final page in _pages.values.where(
      (page) =>
          page.profileId == ProfileScope.currentId &&
          page.status == MathWorksheetPageStatus.recognizing,
    )) {
      page
        ..status = MathWorksheetPageStatus.interrupted
        ..errorMessage = '识别被中断，请手动继续';
      await updatePage(page);
    }
  }

  Future<void> reorderPages(String worksheetId, List<String> pageIds) async {
    final pages = pagesFor(worksheetId);
    if (pages.length != pageIds.length ||
        pages.map((page) => page.id).toSet().length != pageIds.toSet().length ||
        !pages.every((page) => pageIds.contains(page.id))) {
      throw const FormatException('试卷页序无效');
    }
    for (var index = 0; index < pageIds.length; index++) {
      final page = pageById(pageIds[index]);
      if (page == null) throw const FormatException('试卷页面不存在');
      page.position = index;
      await updatePage(page);
    }
  }

  Future<void> deleteWorksheet(String worksheetId) async {
    final worksheet = getById(worksheetId);
    if (worksheet == null) return;
    final pages = pagesFor(worksheetId);
    // 先删文件，任一文件删除失败时保留 Hive 引用，避免出现“题目还在但原图
    // 已经无法定位”的半删除状态。
    for (final page in pages) {
      await _images.delete(page.imageRelativePath);
    }
    for (final question in questionsFor(worksheetId)) {
      await _questions.delete(_key(question.id));
    }
    for (final page in pages) {
      await _pages.delete(_key(page.id));
    }
    await _worksheets.delete(_key(worksheetId));
  }

  MathWorksheetImageStore get images => _images;

  Future<void> _touchWorksheet(MathWorksheet worksheet) async {
    await _refreshWorksheetStatus(worksheet);
  }

  Future<void> _refreshWorksheetStatus(MathWorksheet worksheet) async {
    final pages = pagesFor(worksheet.id);
    final questions = questionsFor(worksheet.id);
    final allCompleted =
        pages.isNotEmpty &&
        pages.every((page) => page.status == MathWorksheetPageStatus.completed);
    final allReviewed =
        questions.isNotEmpty &&
        questions.every(
          (question) =>
              question.answerConfirmed ||
              question.reviewStatus ==
                  MathWorksheetReviewStatus.manuallyCorrect ||
              question.reviewStatus == MathWorksheetReviewStatus.manuallyWrong,
        );
    worksheet
      ..updatedAt = _now()
      ..status = allCompleted && allReviewed
          ? MathWorksheetStatus.ready
          : allCompleted
          ? MathWorksheetStatus.reviewing
          : MathWorksheetStatus.importing;
    await _worksheets.put(_key(worksheet.id), worksheet);
  }
}
