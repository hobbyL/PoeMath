import 'dart:async';
import 'dart:convert';

import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/data/models/math_worksheet.dart';
import 'package:poemath/data/repositories/math_worksheet_repository.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';

typedef MathWorksheetOcrSettingsLoader =
    Future<PaddleOcrSettingsSnapshot> Function();

/// 试卷页级 OCR 队列。
///
/// 队列明确以用户一次点击为边界，默认单并发，不保存远端任务标识。
/// 页面重新回到前台时不会自行调用 [start]。
class MathWorksheetOcrQueue {
  MathWorksheetOcrQueue(
    this._repository,
    this._recognizer,
    this._settingsLoader,
  );

  final MathWorksheetRepository _repository;
  final PaddleOcrDocumentRecognizer _recognizer;
  final MathWorksheetOcrSettingsLoader _settingsLoader;
  final _changes = StreamController<String?>.broadcast(sync: true);
  PaddleOcrCancelToken? _cancelToken;
  bool _running = false;
  bool _cancelRequested = false;
  String? _currentPageId;

  bool get isRunning => _running;
  String? get currentPageId => _currentPageId;
  Stream<String?> get changes => _changes.stream;

  Future<void> start(String worksheetId, {Iterable<String>? pageIds}) async {
    if (_running) return;
    _running = true;
    _cancelRequested = false;
    try {
      final settings = await _settingsLoader();
      if (!settings.enabled || !settings.hasToken) {
        throw StateError('请先在 OCR 设置中保存 Token 并启用整页识别');
      }
      final requested = pageIds?.toSet();
      final pages = _repository
          .pagesFor(worksheetId)
          .where((page) => requested == null || requested.contains(page.id))
          .where(
            (page) =>
                page.status == MathWorksheetPageStatus.pending ||
                page.status == MathWorksheetPageStatus.failed ||
                page.status == MathWorksheetPageStatus.interrupted ||
                // 应用进程可能在上传过程中被系统回收。该页不会自动重传，
                // 但下一次用户主动开始时应允许手动继续。
                page.status == MathWorksheetPageStatus.recognizing,
          )
          .toList();
      for (final page in pages) {
        if (_cancelRequested) break;
        await _recognizePage(page, settings);
      }
    } finally {
      _currentPageId = null;
      _cancelToken = null;
      _running = false;
      _changes.add(null);
    }
  }

  Future<void> retryPage(String pageId) async {
    final page = _repository.pageById(pageId);
    if (page == null) return;
    await start(page.worksheetId, pageIds: [pageId]);
  }

  void cancel() {
    if (!_running) return;
    _cancelRequested = true;
    _cancelToken?.cancel();
  }

  Future<void> _recognizePage(
    MathWorksheetPage page,
    PaddleOcrSettingsSnapshot settings,
  ) async {
    _currentPageId = page.id;
    _changes.add(page.id);
    await _repository.markPageRecognizing(page.id);
    final token = PaddleOcrCancelToken();
    _cancelToken = token;
    try {
      final image = await _repository.images.read(page.imageRelativePath);
      final result = await _recognizer(
        imageBytes: image,
        token: settings.token!,
        model: settings.model,
        cancelToken: token,
      );
      if (_cancelRequested) {
        await _repository.markPageInterrupted(page.id);
        return;
      }
      await _repository.markPageCompleted(
        page.id,
        ocrText: result.text,
        blocksJson: jsonEncode(result.blocks),
      );
      await _createCandidates(page, result.text, result.blocks);
    } on PaddleOcrException catch (error) {
      if (_cancelRequested || error.message.contains('取消')) {
        await _repository.markPageInterrupted(page.id);
      } else {
        await _repository.markPageFailed(page.id, _userMessage(error));
      }
    } on Object {
      if (_cancelRequested) {
        await _repository.markPageInterrupted(page.id);
      } else {
        await _repository.markPageFailed(page.id, '本页识别失败，请检查网络后重试');
      }
    }
  }

  Future<void> _createCandidates(
    MathWorksheetPage page,
    String recognizedText,
    List<Map<String, Object?>> blocks,
  ) async {
    final current = _repository.pageById(page.id);
    if (current == null || current.questionIds.isNotEmpty) return;
    final lines = _candidateLines(recognizedText, blocks);
    final bounds = lines.map((line) => _polygonBounds(line.polygon)).toList();
    var pageRight = 0.0;
    var pageBottom = 0.0;
    for (final blockBounds in bounds) {
      if (blockBounds == null) continue;
      if (blockBounds.right > pageRight) pageRight = blockBounds.right;
      if (blockBounds.bottom > pageBottom) pageBottom = blockBounds.bottom;
    }

    for (var index = 0; index < lines.length; index++) {
      final line = lines[index].text;
      final blockBounds = bounds[index];
      var hasQuestionBelow = false;
      if (blockBounds != null) {
        for (
          var laterIndex = index + 1;
          laterIndex < lines.length;
          laterIndex++
        ) {
          final laterBounds = bounds[laterIndex];
          if (laterBounds != null &&
              laterBounds.top > blockBounds.bottom &&
              _hasQuestionEvidence(lines[laterIndex].text)) {
            hasQuestionBelow = true;
            break;
          }
        }
      }
      final isTopCenteredHeader = _isTopCenteredHeader(
        blockBounds,
        pageRight: pageRight,
        pageBottom: pageBottom,
        hasQuestionBelow: hasQuestionBelow,
      );
      if (_isWorksheetHeadingOrInstruction(
        line,
        isTopCenteredHeader: isTopCenteredHeader,
      )) {
        continue;
      }
      await _repository.addQuestion(
        worksheetId: page.worksheetId,
        pageId: page.id,
        originalText: line,
        type: _guessType(line),
        sourceRectJson: lines[index].polygon == null
            ? null
            : jsonEncode(lines[index].polygon),
      );
    }
  }

  static List<({String text, Object? polygon})> _candidateLines(
    String recognizedText,
    List<Map<String, Object?>> blocks,
  ) {
    if (blocks.any((block) => block['text'] is String)) {
      return [
        for (final block in blocks)
          if (block['text'] case final String text)
            for (final line in _nonEmptyLines(text))
              (text: line, polygon: block['polygon']),
      ];
    }
    return [
      for (final line in _nonEmptyLines(recognizedText))
        (text: line, polygon: null),
    ];
  }

  static List<String> _nonEmptyLines(String value) => value
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();

  static final _worksheetHeadingWords = RegExp(
    r'练习|试卷|试题|测验|测试|作业|姓名|班级|学号|日期|年级|上册|下册|综合练习|期中|期末',
  );
  static final _sectionHeadingPrefix = RegExp(
    r'^(?:[一二三四五六七八九十]+|\d+)\s*[、.．:：]\s*',
  );
  static final _instructionPrefix = RegExp(
    r'^(?:在.{0,20}(?:括号|空格|横线|方框).{0,20}(?:填|写|选择)|(?:请)?(?:直接写出|计算(?:下面|下列|各题|算式)?|填入|填上|圈出|选择|比较(?:大小)?|脱式计算|口算|笔算|解决问题|判断正误|完成下列|根据.*回答|按.*顺序))',
  );
  static final _mathOperator = RegExp(r'[+＋\-−×*÷/＝=<>＜＞≤≥≠]');
  static final _questionCue = RegExp(
    r'[?？]|多少|几个|几人|几只|几本|几张|几辆|几元|几米|几厘米|还剩|一共|谁|什么|哪一个|请问',
  );
  static final _quantity = RegExp(
    r'\d+(?:个|本|元|米|厘米|千克|斤|人|只|辆|张|块|支|盒|瓶|条|岁|分钟|小时|千米|升|吨)',
  );
  static final _choiceMarker = RegExp(r'(^|\s)[A-DＡ-Ｄ][.、)]');

  static bool _isWorksheetHeadingOrInstruction(
    String text, {
    required bool isTopCenteredHeader,
  }) {
    if (_hasQuestionEvidence(text)) return false;
    return _worksheetHeadingWords.hasMatch(text) ||
        _sectionHeadingPrefix.hasMatch(text) ||
        _instructionPrefix.hasMatch(text) ||
        isTopCenteredHeader;
  }

  static bool _hasQuestionEvidence(String text) =>
      _mathOperator.hasMatch(text) ||
      _questionCue.hasMatch(text) ||
      _quantity.hasMatch(text) ||
      _choiceMarker.hasMatch(text);

  static bool _isTopCenteredHeader(
    ({double left, double top, double right, double bottom})? bounds, {
    required double pageRight,
    required double pageBottom,
    required bool hasQuestionBelow,
  }) {
    if (bounds == null ||
        pageRight <= 0 ||
        pageBottom <= 0 ||
        !hasQuestionBelow) {
      return false;
    }
    final centerRatio = ((bounds.left + bounds.right) / 2) / pageRight;
    final widthRatio = (bounds.right - bounds.left) / pageRight;
    return bounds.top / pageBottom <= 0.18 &&
        centerRatio >= 0.25 &&
        centerRatio <= 0.75 &&
        widthRatio <= 0.8;
  }

  static ({double left, double top, double right, double bottom})?
  _polygonBounds(Object? polygon) {
    if (polygon is! List) return null;
    final points = <(double, double)>[];
    if (polygon.length == 4 && polygon.every((value) => value is num)) {
      final left = (polygon[0] as num).toDouble();
      final top = (polygon[1] as num).toDouble();
      final right = (polygon[2] as num).toDouble();
      final bottom = (polygon[3] as num).toDouble();
      return (left: left, top: top, right: right, bottom: bottom);
    }
    for (final point in polygon) {
      if (point is List &&
          point.length >= 2 &&
          point[0] is num &&
          point[1] is num) {
        points.add((
          (point[0] as num).toDouble(),
          (point[1] as num).toDouble(),
        ));
      }
    }
    if (points.isEmpty) return null;
    var left = points.first.$1;
    var top = points.first.$2;
    var right = left;
    var bottom = top;
    for (final point in points.skip(1)) {
      if (point.$1 < left) left = point.$1;
      if (point.$1 > right) right = point.$1;
      if (point.$2 < top) top = point.$2;
      if (point.$2 > bottom) bottom = point.$2;
    }
    return (left: left, top: top, right: right, bottom: bottom);
  }

  static MathWorksheetQuestionType _guessType(String text) {
    if (RegExp(r'(^|\s)[A-DＡ-Ｄ][.、)]').hasMatch(text)) {
      return MathWorksheetQuestionType.choice;
    }
    if (RegExp(r'[+＋\-−×*÷/＝=<>＜＞]').hasMatch(text) &&
        RegExp(r'\d').hasMatch(text)) {
      return MathWorksheetQuestionType.calculation;
    }
    if (text.contains('米') || text.contains('元') || text.contains('一共')) {
      return MathWorksheetQuestionType.wordProblem;
    }
    return MathWorksheetQuestionType.other;
  }

  static String _userMessage(PaddleOcrException error) =>
      switch (error.failure) {
        PaddleOcrFailure.credentials => _credentialsMessage(error),
        PaddleOcrFailure.quotaExceeded =>
          '此模型今日可识别页数已用完，请明日重试或查看百度 AI Studio 配额',
        PaddleOcrFailure.rateLimited => 'OCR 请求过于频繁，请稍后重试',
        PaddleOcrFailure.timeout => 'OCR 请求超时，请稍后重试',
        PaddleOcrFailure.noText => '本页没有识别出文字，请查看原图或重试',
        PaddleOcrFailure.invalidResult => 'OCR 返回内容无法读取，请重试',
        PaddleOcrFailure.network => '网络连接失败，请检查网络后重试',
        PaddleOcrFailure.service => 'OCR 服务暂时不可用，请重试',
      };

  static String _credentialsMessage(PaddleOcrException error) {
    final statusCode = error.httpStatusCode;
    final apiCode = error.apiCode;
    if (statusCode == 401 || apiCode == 401) {
      return '百度返回 HTTP 401，Token 无效。请从 PaddleOCR 当前模型的 API 调用示例重新复制 Token';
    }
    if (statusCode == 403) {
      final codeText = apiCode == null ? '' : '，服务错误码 $apiCode';
      return '百度返回 HTTP 403$codeText。请核对 Token 来源和模型配额';
    }
    return 'OCR 授权失败，请检查 Token';
  }

  Future<void> dispose() async {
    cancel();
    await _changes.close();
  }
}
