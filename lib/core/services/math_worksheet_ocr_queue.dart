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
    final lines = recognizedText
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      final block = index < blocks.length ? blocks[index] : null;
      final polygon = block?['polygon'];
      await _repository.addQuestion(
        worksheetId: page.worksheetId,
        pageId: page.id,
        originalText: line,
        type: _guessType(line),
        sourceRectJson: polygon == null ? null : jsonEncode(polygon),
      );
    }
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
