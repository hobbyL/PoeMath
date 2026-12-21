import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/math_worksheet_archive_service.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/services/backup_history_service.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/models/math_worksheet.dart';
import 'package:poemath/data/repositories/math_worksheet_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

void main() {
  late MathWorksheetRepository repository;
  late MathWorksheetImageStore images;
  late Directory root;

  setUp(() async {
    await setUpHiveForTesting();
    root = await Directory.systemTemp.createTemp('worksheet_repo_');
    images = MathWorksheetImageStore(directoryProvider: () async => root);
    repository = MathWorksheetRepository(images: images);
  });

  tearDown(() async {
    await tearDownHiveForTesting();
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('试卷、页面、题目可独立保存并按页排序', () async {
    final worksheet = await repository.createWorksheet(title: '三年级练习');
    final first = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1, 2, 3]),
    );
    final second = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([4, 5, 6]),
    );
    await repository.reorderPages(worksheet.id, [second.id, first.id]);
    final question = await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: second.id,
      originalText: '25 + 38 = ?',
      type: MathWorksheetQuestionType.calculation,
    );

    expect(repository.getAll().single.id, worksheet.id);
    expect(repository.pagesFor(worksheet.id).map((p) => p.id), [
      second.id,
      first.id,
    ]);
    expect(repository.questionsFor(worksheet.id).single.id, question.id);
    expect(repository.questionById(question.id)?.canAutoGrade, isFalse);
  });

  test('错题来源题目 ID 指向同卷其他题时按唯一题面恢复关联', () async {
    final worksheet = await repository.createWorksheet(title: '关联恢复测试');
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final currentQuestion = await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '7 × 9 ○ 40 ÷ 5',
    );
    final unrelatedQuestion = await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '6 + 7 = 13',
    );

    final result = repository.questionForMistakeSource(
      MathWorksheetMistakeSource(
        worksheetId: worksheet.id,
        pageId: page.id,
        questionId: unrelatedQuestion.id,
        problemText: r'$$ 7\times9\bigcirc40\div5 $$',
      ),
    );

    expect(result?.id, currentQuestion.id);
  });

  test('错题来源题面在试卷内重复时不会猜测关联题目', () async {
    final worksheet = await repository.createWorksheet(title: '重复题面测试');
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '7 × 9 ○ 40 ÷ 5',
    );
    await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '7×9○40÷5',
    );

    final result = repository.questionForMistakeSource(
      MathWorksheetMistakeSource(
        worksheetId: worksheet.id,
        pageId: 'old-page-id',
        questionId: 'old-question-id',
        problemText: '7×9○40÷5',
      ),
    );

    expect(result, isNull);
  });

  test('中断时只将进行中的页标记为中断', () async {
    final worksheet = await repository.createWorksheet();
    final pending = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final completed = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([2]),
    );
    await repository.markPageRecognizing(pending.id);
    await repository.markPageCompleted(completed.id, ocrText: '已完成');
    await repository.markRecognizingAsInterrupted();

    expect(
      repository.pageById(pending.id)?.status,
      MathWorksheetPageStatus.interrupted,
    );
    expect(
      repository.pageById(completed.id)?.status,
      MathWorksheetPageStatus.completed,
    );
  });

  test('识别内容编辑后保存到试卷页', () async {
    final worksheet = await repository.createWorksheet();
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1, 2, 3]),
    );
    await repository.markPageCompleted(page.id, ocrText: '原识别内容');

    await repository.updateRecognizedText(
      page.id,
      '修正后的题目\n'
      r'$$3×9$$',
    );

    expect(
      repository.pageById(page.id)?.ocrText,
      '修正后的题目\n'
      r'$$3×9$$',
    );
  });

  test('题目支持同页排序和删除并同步页面索引', () async {
    final worksheet = await repository.createWorksheet();
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final first = await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '第一题',
    );
    final second = await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '第二题',
    );

    await repository.reorderQuestions(worksheet.id, page.id, [
      second.id,
      first.id,
    ]);
    expect(
      repository.questionsFor(worksheet.id).map((question) => question.id),
      [second.id, first.id],
    );
    expect(repository.pageById(page.id)?.questionIds, [second.id, first.id]);

    await repository.deleteQuestion(second.id);
    expect(repository.questionsFor(worksheet.id).map((item) => item.id), [
      first.id,
    ]);
    expect(repository.pageById(page.id)?.questionIds, [first.id]);
    expect(repository.questionById(second.id), isNull);
  });

  test('仅本页第一次补录预填整页识别内容', () async {
    final worksheet = await repository.createWorksheet();
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([1]),
    );
    final otherPage = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([2]),
    );

    expect(
      repository.initialSupplementQuestionText(
        worksheetId: worksheet.id,
        pageId: page.id,
        recognizedText: '整页 OCR 文本',
      ),
      '整页 OCR 文本',
    );
    await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '本页其中一道题',
    );

    expect(
      repository.initialSupplementQuestionText(
        worksheetId: worksheet.id,
        pageId: page.id,
        recognizedText: '整页 OCR 文本',
      ),
      isEmpty,
    );
    expect(
      repository.initialSupplementQuestionText(
        worksheetId: worksheet.id,
        pageId: otherPage.id,
        recognizedText: '另一页 OCR 文本',
      ),
      '另一页 OCR 文本',
    );
  });

  test('ZIP 归档包含原图和结构化题目并可恢复', () async {
    final worksheet = await repository.createWorksheet(title: '归档测试');
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([9, 8, 7]),
    );
    await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '选择题',
      type: MathWorksheetQuestionType.choice,
    );
    final archive = MathWorksheetArchiveService(
      images: images,
      temporaryDirectoryProvider: () async => root,
    );
    final bytes = await archive.exportArchive(backupJson: '{}');
    final file = File('${root.path}/round-trip.zip');
    await file.writeAsBytes(bytes);
    expect(await archive.readBackupJsonFile(file.path), '{}');
    await archive.validateArchiveFile(file.path);
    await repository.deleteWorksheet(worksheet.id);

    expect(await archive.importArchiveFile(file.path), 1);
    final restored = repository.getAll().single;
    expect(repository.pagesFor(restored.id), hasLength(1));
    expect(repository.questionsFor(restored.id), hasLength(1));
    expect(
      await images.read(
        repository.pagesFor(restored.id).single.imageRelativePath,
      ),
      [9, 8, 7],
    );
  });

  test('归档口令会加密试卷清单与图片，错误口令不写入任何试卷', () async {
    final worksheet = await repository.createWorksheet(title: '加密测试');
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([9, 8, 7, 6]),
    );
    final archive = MathWorksheetArchiveService(
      images: images,
      temporaryDirectoryProvider: () async => root,
    );
    final bytes = await archive.exportArchive(
      backupJson: '{}',
      passphrase: 'worksheet-secret',
    );
    await repository.deleteWorksheet(worksheet.id);

    await expectLater(
      archive.importArchive(bytes, passphrase: 'wrong'),
      throwsFormatException,
    );
    expect(repository.getAll(), isEmpty);
    expect(
      await archive.importArchive(bytes, passphrase: 'worksheet-secret'),
      1,
    );
    final restored = repository.getAll().single;
    expect(
      await images.read(
        repository.pagesFor(restored.id).single.imageRelativePath,
      ),
      [9, 8, 7, 6],
    );
    expect(page.imageSha256, isNotEmpty);
  });

  test('本机保护历史归档包含试卷原图且可恢复', () async {
    final worksheet = await repository.createWorksheet(title: '历史归档');
    final page = await repository.addPageFromBytes(
      worksheet.id,
      Uint8List.fromList([3, 2, 1]),
    );
    final archiveService = MathWorksheetArchiveService(
      images: images,
      temporaryDirectoryProvider: () async => root,
    );
    final backup = BackupService(worksheetArchive: archiveService);
    final history = BackupHistoryService(
      backup: backup,
      directoryProvider: () async => root,
      keyProvider: () async => List<int>.generate(32, (index) => index),
    );
    final snapshot = await history.create(reason: 'before_restore');
    expect(snapshot.isArchive, isTrue);
    await repository.deleteWorksheet(worksheet.id);

    final protected = await history.readArchive(snapshot.id);
    expect(protected.passphrase, isNotEmpty);
    expect(
      await archiveService.importArchive(
        protected.bytes,
        passphrase: protected.passphrase,
      ),
      1,
    );
    final restored = repository.getAll().single;
    expect(repository.pagesFor(restored.id), hasLength(1));
    expect(
      await images.read(
        repository.pagesFor(restored.id).single.imageRelativePath,
      ),
      [3, 2, 1],
    );
    expect(page.imageSha256, isNotEmpty);
  });

  test('归档恢复替换现有试卷域，重复导入不会累积副本', () async {
    final archived = await repository.createWorksheet(title: '备份中的试卷');
    await repository.addPageFromBytes(
      archived.id,
      Uint8List.fromList([1, 3, 5]),
    );
    final archiveService = MathWorksheetArchiveService(
      images: images,
      temporaryDirectoryProvider: () async => root,
    );
    final backup = BackupService(worksheetArchive: archiveService);
    final archiveBytes = await backup.exportToArchive(
      includeCredentials: false,
    );
    final backupJson = await backup.readArchiveBackupJson(archiveBytes);

    await repository.createWorksheet(title: '恢复时应被替换的试卷');
    await unlockParentForTesting();
    try {
      await backup.restoreFromArchive(
        archiveBytes,
        backupJsonOverride: backupJson,
      );
      await backup.restoreFromArchive(
        archiveBytes,
        backupJsonOverride: backupJson,
      );
    } finally {
      lockParentForTesting();
    }

    final restored = repository.getAll();
    expect(restored, hasLength(1));
    expect(restored.single.title, '备份中的试卷');
    expect(repository.pagesFor(restored.single.id), hasLength(1));
  });
}
