import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/math_worksheet_ocr_queue.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/data/models/math_worksheet.dart';
import 'package:poemath/data/repositories/math_worksheet_repository.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';

import '../../helpers/hive_test_helper.dart';

void main() {
  late Directory root;
  late MathWorksheetImageStore images;
  late MathWorksheetRepository repository;

  setUp(() async {
    await setUpHiveForTesting();
    root = await Directory.systemTemp.createTemp('worksheet_ocr_queue_');
    images = MathWorksheetImageStore(directoryProvider: () async => root);
    repository = MathWorksheetRepository(images: images);
  });

  tearDown(() async {
    await tearDownHiveForTesting();
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('仅显式启动时逐页识别并保留每页题目草稿', () async {
    final worksheet = await repository.createWorksheet();
    final first = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final second = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([2]),
    );
    var calls = 0;
    var activeCalls = 0;
    var maxActiveCalls = 0;
    final queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async {
        calls++;
        activeCalls++;
        if (activeCalls > maxActiveCalls) maxActiveCalls = activeCalls;
        await Future<void>.delayed(Duration.zero);
        activeCalls--;
        return const PaddleOcrDocumentResult(
          text: '1. 2 + 3 = ?\n2. 8 - 4 = ?',
        );
      },
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    addTearDown(queue.dispose);

    expect(calls, 0);
    await queue.start(worksheet.id);

    expect(calls, 2);
    expect(maxActiveCalls, 1);
    expect(
      repository.pageById(first.id)?.status,
      MathWorksheetPageStatus.completed,
    );
    expect(
      repository.pageById(second.id)?.status,
      MathWorksheetPageStatus.completed,
    );
    expect(repository.questionsFor(worksheet.id), hasLength(4));
  });

  test('按本次导入页 ID 启动时保留其他待处理页', () async {
    final worksheet = await repository.createWorksheet();
    final existingPage = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final importedPage = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([2]),
    );
    final recognizedImages = <Uint8List>[];
    final queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async {
        recognizedImages.add(imageBytes);
        return const PaddleOcrDocumentResult(text: '本次导入页');
      },
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    addTearDown(queue.dispose);

    await queue.start(worksheet.id, pageIds: [importedPage.id]);

    expect(recognizedImages.map((bytes) => bytes.toList()).toList(), [
      <int>[2],
    ]);
    expect(
      repository.pageById(existingPage.id)?.status,
      MathWorksheetPageStatus.pending,
    );
    expect(
      repository.pageById(importedPage.id)?.status,
      MathWorksheetPageStatus.completed,
    );
  });

  test('保留完整 OCR 原文并跳过标题和章节说明候选', () async {
    final worksheet = await repository.createWorksheet();
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final blocks = [
      _ocrBlock('二上计算综合练习', 100, 40, 400, 70),
      _ocrBlock('秋季数学', 350, 75, 550, 100),
      _ocrBlock('一、直接写出得数', 70, 120, 320, 150),
      _ocrBlock('18÷2+28=37', 70, 180, 300, 210),
      _ocrBlock('小红有3个苹果，又买了2个，一共有几个？', 70, 500, 750, 535),
      _ocrBlock('9×9−41=40', 70, 900, 300, 930),
    ];
    final recognizedText = blocks
        .map((block) => block['text'] as String)
        .join('\n');
    final queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async => PaddleOcrDocumentResult(text: recognizedText, blocks: blocks),
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    addTearDown(queue.dispose);

    await queue.start(worksheet.id);

    expect(repository.pageById(page.id)?.ocrText, recognizedText);
    final questions = repository.questionsFor(worksheet.id);
    expect(questions.map((question) => question.originalText).toList(), [
      '18÷2+28=37',
      '小红有3个苹果，又买了2个，一共有几个？',
      '9×9−41=40',
    ]);
    expect(jsonDecode(questions.first.sourceRectJson!), [
      [70, 180],
      [300, 180],
      [300, 210],
      [70, 210],
    ]);
  });

  test('用户停止队列后当前页中断，后续页保持待处理', () async {
    final worksheet = await repository.createWorksheet();
    final first = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final second = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([2]),
    );
    final started = Completer<void>();
    var calls = 0;
    final queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async {
        calls++;
        if (!started.isCompleted) started.complete();
        return cancelToken.wait(Completer<PaddleOcrDocumentResult>().future);
      },
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    addTearDown(queue.dispose);

    final running = queue.start(worksheet.id);
    await started.future;
    queue.cancel();
    await running;

    expect(calls, 1);
    expect(
      repository.pageById(first.id)?.status,
      MathWorksheetPageStatus.interrupted,
    );
    expect(
      repository.pageById(second.id)?.status,
      MathWorksheetPageStatus.pending,
    );
  });

  test('当日额度错误显示配额说明，不误导家长更换 Token', () async {
    final worksheet = await repository.createWorksheet();
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async {
        throw const PaddleOcrException(
          'PaddleOCR 当日页数额度已用完',
          PaddleOcrFailure.quotaExceeded,
        );
      },
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    addTearDown(queue.dispose);

    await queue.start(worksheet.id);

    expect(repository.pageById(page.id)?.errorMessage, contains('今日可识别页数已用完'));
    expect(
      repository.pageById(page.id)?.errorMessage,
      isNot(contains('Token')),
    );
  });

  test('非额度 403 显示服务状态码，避免笼统归因 Token', () async {
    final worksheet = await repository.createWorksheet();
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async {
        throw const PaddleOcrException(
          'PaddleOCR 授权失败',
          PaddleOcrFailure.credentials,
          403,
          403,
        );
      },
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    addTearDown(queue.dispose);

    await queue.start(worksheet.id);

    expect(repository.pageById(page.id)?.errorMessage, contains('HTTP 403'));
    expect(repository.pageById(page.id)?.errorMessage, contains('服务错误码 403'));
  });
}

Map<String, Object?> _ocrBlock(
  String text,
  num left,
  num top,
  num right,
  num bottom,
) => {
  'text': text,
  'polygon': [
    [left, top],
    [right, top],
    [right, bottom],
    [left, bottom],
  ],
};
