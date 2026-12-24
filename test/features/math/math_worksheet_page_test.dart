import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/services/math_worksheet_ocr_queue.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/widgets/app_selection_sheet.dart';
import 'package:poemath/core/widgets/app_tile.dart';
import 'package:poemath/core/widgets/app_tile_group.dart';
import 'package:poemath/core/widgets/colored_card.dart';
import 'package:poemath/core/widgets/ocr_markdown_content.dart';
import 'package:poemath/data/models/math_worksheet.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/math_worksheet_repository.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';
import 'package:poemath/features/math/math_worksheet_page.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/parent_access_test_helper.dart';
import '../../helpers/picture_story_fixture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MathWorksheetRepository repository;
  late MathWorksheetOcrQueue queue;
  late Uint8List imageBytes;
  late MathWorksheet worksheet;
  late MathWorksheetQuestion geometryQuestion;

  setUp(() async {
    await setUpHiveForTesting();
    root = await Directory.systemTemp.createTemp('worksheet_page_widget_');
    imageBytes = await pictureStoryPng(width: 96, height: 72);
    final images = _ImmediateImageStore(
      directoryProvider: () async => root,
      bytes: imageBytes,
    );
    repository = MathWorksheetRepository(images: images);
    queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async => const PaddleOcrDocumentResult(text: ''),
      () async => const PaddleOcrSettingsSnapshot(token: null, enabled: false),
    );
    worksheet = await repository.createWorksheet(title: '几何练习卷');
    final page = await repository.addPageFromBytes(worksheet.id, imageBytes);
    page
      ..width = 96
      ..height = 72;
    await repository.updatePage(page);
    await repository.markPageCompleted(page.id, ocrText: '本页 OCR 结果保留在本机');
    geometryQuestion = await repository.addQuestion(
      worksheetId: worksheet.id,
      pageId: page.id,
      originalText: '求这个图形的面积',
      type: MathWorksheetQuestionType.geometry,
    );
  });

  tearDown(() async {
    ParentAccessService.instance.lock();
    queue.dispose();
    await tearDownHiveForTesting();
    if (await root.exists()) await root.delete(recursive: true);
  });

  testWidgets('空态在四套主题和明暗模式下均可显示', (tester) async {
    await tester.runAsync(() => repository.deleteWorksheet(worksheet.id));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              mathWorksheetRepositoryProvider.overrideWithValue(repository),
              mathWorksheetOcrQueueProvider.overrideWithValue(queue),
            ],
            child: MaterialApp(
              theme: AppTheme.resolve(subject: subject, brightness: brightness),
              home: const MathWorksheetListPage(),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('数学练习卷'), findsOneWidget);
        expect(find.text('还没有练习卷'), findsOneWidget);
        expect(find.byTooltip('添加练习卷'), findsOneWidget);
        expect(find.text('从相册导入多页'), findsNothing);
        expect(find.text('拍照添加一页'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('导入入口收进导航栏添加按钮并使用通用选择 sheet', (tester) async {
    await tester.runAsync(() => repository.deleteWorksheet(worksheet.id));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: const MathWorksheetListPage(),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('添加练习卷'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('添加练习卷页面'), findsOneWidget);
    expect(find.text('从相册导入多页'), findsOneWidget);
    expect(find.text('拍照添加一页'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(ModalBarrier).last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('已添加的试卷使用项目通用列表分组样式', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: const MathWorksheetListPage(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('几何练习卷'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('几何练习卷'),
        matching: find.byType(AppTileGroup),
      ),
      findsOneWidget,
    );
    expect(find.byType(AppTileGroup), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('裁剪导入后详情页自动识别本轮新增页面', (tester) async {
    await tester.runAsync(() => unlockParentForTesting());
    expect(ParentAccessService.instance.isUnlocked, isTrue);
    final importedPage = await tester.runAsync(
      () => repository.addPageFromBytes(worksheet.id, imageBytes),
    );
    if (importedPage == null) throw StateError('测试页面导入未完成');
    expect(importedPage.status, MathWorksheetPageStatus.pending);
    final recognizedImages = <List<int>>[];
    await queue.dispose();
    queue = MathWorksheetOcrQueue(
      repository,
      ({
        required Uint8List imageBytes,
        required String token,
        required PaddleOcrModel model,
        required PaddleOcrCancelToken cancelToken,
      }) async {
        recognizedImages.add(imageBytes.toList());
        return const PaddleOcrDocumentResult(text: '本次裁剪导入页');
      },
      () async =>
          const PaddleOcrSettingsSnapshot(token: 'test-token', enabled: true),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(
            worksheetId: worksheet.id,
            initialRecognitionPageIds: [importedPage.id],
          ),
        ),
      ),
    );
    await tester.pump();
    for (var attempt = 0; attempt < 20 && queue.isRunning; attempt++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pump();

    expect(find.text('家长解锁'), findsNothing);
    expect(find.text('OCR 设置不可用，请先配置并启用 PaddleOCR'), findsNothing);
    expect(queue.isRunning, isFalse);
    expect(importedPage.id, isNotEmpty);

    expect(recognizedImages, [imageBytes]);
    expect(
      repository.pageById(importedPage.id)?.status,
      MathWorksheetPageStatus.completed,
    );
    expect(repository.pageById(importedPage.id)?.ocrText, '本次裁剪导入页');
    expect(
      repository.pageById(repository.pagesFor(worksheet.id).first.id)?.status,
      MathWorksheetPageStatus.completed,
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('几何题作答入口与画布适配四套主题及明暗模式', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              mathWorksheetRepositoryProvider.overrideWithValue(repository),
              mathWorksheetOcrQueueProvider.overrideWithValue(queue),
            ],
            child: MaterialApp(
              theme: AppTheme.resolve(subject: subject, brightness: brightness),
              home: MathWorksheetDetailPage(worksheetId: worksheet.id),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        final questionTitle = find.text(geometryQuestion.displayText);
        await tester.tap(questionTitle);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        expect(find.text('第 1 题'), findsOneWidget);
        expect(find.text('我的答案'), findsOneWidget);
        expect(find.text('交给家长核对'), findsOneWidget);
        expect(find.byType(InfiniteScratchCanvas), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    }

    await drainHiveWritesForTesting(tester);
  });

  testWidgets('家长核对使用独立页面展示题目编辑与核对操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final configurations = [
      for (final subject in AppSubject.values)
        for (final brightness in Brightness.values)
          (
            subject: subject,
            brightness: brightness,
            size: const Size(800, 1000),
            textScale: 1.0,
          ),
      (
        subject: AppSubject.math,
        brightness: Brightness.light,
        size: const Size(320, 720),
        textScale: 1.5,
      ),
      (
        subject: AppSubject.math,
        brightness: Brightness.dark,
        size: const Size(800, 390),
        textScale: 1.0,
      ),
    ];

    for (final configuration in configurations) {
      tester.view.physicalSize = configuration.size;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mathWorksheetRepositoryProvider.overrideWithValue(repository),
            mathWorksheetOcrQueueProvider.overrideWithValue(queue),
          ],
          child: MaterialApp(
            theme: AppTheme.resolve(
              subject: configuration.subject,
              brightness: configuration.brightness,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(configuration.textScale),
              ),
              child: child!,
            ),
            home: MathWorksheetQuestionReviewPage(
              worksheetId: worksheet.id,
              questionId: geometryQuestion.id,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();

      expect(find.text('核对第 1 题'), findsOneWidget);
      expect(find.text('题目'), findsOneWidget);
      expect(find.byTooltip('编辑题目'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('标准答案（确认后才可自动判题）'), findsOneWidget);
      expect(find.text('孩子作答（文字）'), findsOneWidget);
      expect(find.byTooltip('更多题目操作'), findsOneWidget);
      expect(find.text('保存核对'), findsOneWidget);
      expect(find.text('保存并加入错题本'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('打开练习卷详情时同步已确认答案到旧错题快照', (tester) async {
    geometryQuestion
      ..answerText = '42'
      ..answerConfirmed = true;
    await tester.runAsync(() async {
      final mistake =
          MathMistake(
            id: 'worksheet-mistake',
            profileId: 'default',
            problemText: geometryQuestion.displayText,
            correctAnswer: '',
            userAnswer: '41',
            problemType: 'worksheet',
            grade: 3,
            answerConfirmed: false,
          )..addWorksheetSource(
            MathWorksheetMistakeSource(
              worksheetId: worksheet.id,
              pageId: 'stale-page-id',
              questionId: 'stale-question-id',
            ),
          );
      await HiveBoxes.mathMistakes.put('default_worksheet-mistake', mistake);
      await repository.updateQuestion(geometryQuestion);
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    final synced = HiveBoxes.mathMistakes.get('default_worksheet-mistake');
    expect(synced?.correctAnswer, '42');
    expect(synced?.answerConfirmed, isTrue);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('没有孩子作答时不允许标为错题，输入作答后才显示加入操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetQuestionReviewPage(
            worksheetId: worksheet.id,
            questionId: geometryQuestion.id,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(find.text('保存并加入错题本'), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('worksheet-child-answer')),
      '孩子写下的答案',
    );
    await tester.pump();
    expect(find.text('保存并加入错题本'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('没有孩子作答的旧需订正状态不再显示为需订正', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    geometryQuestion
      ..answerText = '42'
      ..answerConfirmed = true
      ..childAnswer = ''
      ..drawingJson = null
      ..reviewStatus = MathWorksheetReviewStatus.manuallyWrong;
    await tester.runAsync(() => repository.updateQuestion(geometryQuestion));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(find.text('答案已确认，可以开始作答'), findsOneWidget);
    expect(find.text('需订正'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  test('孩子绘图作答只有包含笔画时才算已作答', () {
    geometryQuestion.drawingJson =
        '{"version":1,"scale":1,"translateX":0,"translateY":0,"strokes":[]}';
    expect(geometryQuestion.hasChildResponse, isFalse);

    geometryQuestion.drawingJson =
        '{"version":1,"scale":1,"translateX":0,"translateY":0,"strokes":[{}]}';
    expect(geometryQuestion.hasChildResponse, isTrue);
  });

  testWidgets('答案字段使用普通文本键盘且可直接输入比较符号', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetQuestionReviewPage(
            worksheetId: worksheet.id,
            questionId: geometryQuestion.id,
          ),
        ),
      ),
    );
    await tester.pump();

    final standardFieldFinder = find.byKey(
      const ValueKey('worksheet-standard-answer'),
    );
    final standardField = tester.widget<TextField>(standardFieldFinder);
    final standardController = standardField.controller!;
    expect(standardField.keyboardType, TextInputType.text);
    await tester.enterText(standardFieldFinder, '<=>');
    await tester.pump();
    expect(standardController.text, '<=>');
    expect(find.text('比大小符号'), findsNothing);
    expect(
      find.byKey(const ValueKey('worksheet-answer-symbol-standard-<')),
      findsNothing,
    );

    final childFieldFinder = find.byKey(
      const ValueKey('worksheet-child-answer'),
    );
    final childField = tester.widget<TextField>(childFieldFinder);
    final childController = childField.controller!;
    expect(childField.keyboardType, TextInputType.text);
    await tester.enterText(childFieldFinder, '<=>');
    await tester.pump();
    expect(childController.text, '<=>');
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('补录页的题型和更多操作使用通用选择 sheet，题目输入框更紧凑', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetQuestionReviewPage(
            worksheetId: worksheet.id,
            questionId: geometryQuestion.id,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('worksheet-question-preview')),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('编辑题目'));
    await tester.pump();

    final questionField = tester.widget<TextField>(
      find.byKey(const ValueKey('worksheet-question-text')),
    );
    expect(questionField.decoration?.labelText, '题目');
    expect(questionField.minLines, 1);
    expect(questionField.maxLines, 3);
    expect(
      tester
          .getRect(find.byKey(const ValueKey('worksheet-question-text')))
          .height,
      lessThan(80),
    );
    expect(find.text('题面'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('worksheet-question-type')));
    await tester.pumpAndSettle();
    expect(find.byType(AppSelectionSheet), findsOneWidget);
    expect(find.text('选择题型'), findsOneWidget);
    await tester.tap(find.text('计算题'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSelectionSheet), findsNothing);
    expect(find.text('计算题'), findsOneWidget);

    await tester.tap(find.byTooltip('更多题目操作'));
    await tester.pumpAndSettle();
    expect(find.byType(AppSelectionSheet), findsOneWidget);
    expect(find.text('题目操作'), findsOneWidget);
    expect(find.text('拆分题目'), findsOneWidget);
    expect(find.text('删除题目'), findsOneWidget);
    expect(find.text('合并下一题'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(ModalBarrier).last);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('补录题目时将本页 OCR 内容预填到题目输入框', (tester) async {
    final page = repository.pagesFor(worksheet.id).single;
    page.ocrText = r'计算：$7\times9$';
    await tester.runAsync(() => repository.updatePage(page));
    final question = await tester.runAsync(
      () => repository.addQuestion(
        worksheetId: worksheet.id,
        pageId: page.id,
        originalText: page.ocrText,
      ),
    );
    expect(question, isNotNull);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetQuestionReviewPage(
            worksheetId: worksheet.id,
            questionId: question!.id,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('worksheet-question-preview')),
      findsOneWidget,
    );
    expect(find.byType(Math), findsOneWidget);
    expect(find.text(r'计算：$7\times9$'), findsNothing);
    await tester.tap(find.byTooltip('编辑题目'));
    await tester.pump();
    final questionField = tester.widget<TextField>(
      find.byKey(const ValueKey('worksheet-question-text')),
    );
    expect(questionField.controller?.text, page.ocrText);
    expect(find.text('预览题目'), findsOneWidget);
    await tester.tap(find.text('预览题目'));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('worksheet-question-preview')),
      findsOneWidget,
    );
    expect(find.byType(Math), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('识别内容可由家长编辑并保存，详情页不显示多余提示', (tester) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final parentAccess = ParentAccessService.instance;
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({});
      await parentAccess.initialize();
      await parentAccess.configure('246810');
      final page = repository.pagesFor(worksheet.id).single;
      await repository.updateRecognizedText(
        page.id,
        r'\$7\times9\bigcirc40\div5\$',
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          builder: appFeedbackTestBuilder,
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(find.text('已保留识别结果，可逐题核对'), findsNothing);
    expect(find.text('识别内容'), findsNothing);
    expect(find.text('题目与作答'), findsNothing);
    expect(find.byTooltip('编辑识别内容'), findsOneWidget);
    expect(find.text('编辑'), findsNothing);
    expect(find.byType(Math), findsWidgets);
    expect(find.textContaining(r'\bigcirc', findRichText: true), findsNothing);
    final recognizedContent = tester.getRect(
      find.byType(OcrMarkdownContent).first,
    );
    final pageCard = tester.getRect(
      find.byKey(
        ValueKey(
          'worksheet-page-${repository.pagesFor(worksheet.id).first.id}',
        ),
      ),
    );
    expect(
      recognizedContent.left,
      closeTo(pageCard.left + SpacingTokens.md, 1),
    );
    final editButton = tester.getRect(find.byTooltip('编辑识别内容'));
    final recognizedStack = tester.widget<Stack>(
      find
          .ancestor(of: find.byTooltip('编辑识别内容'), matching: find.byType(Stack))
          .first,
    );
    expect(recognizedStack.clipBehavior, Clip.none);
    expect(editButton.left, greaterThanOrEqualTo(pageCard.left));
    expect(editButton.right, lessThanOrEqualTo(pageCard.right));
    expect(
      editButton.top + SpacingTokens.md,
      closeTo(recognizedContent.top, 8),
    );
    await tester.tap(find.byTooltip('编辑识别内容'));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('recognized-text-editor')),
      findsOneWidget,
    );
    expect(find.text('公式预览'), findsNothing);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('recognized-text-editor')),
          )
          .controller
          ?.text,
      '7 × 9 ○ 40 ÷ 5',
    );
    final editor = tester.getRect(
      find.byKey(const ValueKey('recognized-text-editor')),
    );
    expect(
      tester.getRect(find.byKey(const ValueKey('save-recognized-text'))).top,
      greaterThan(editor.bottom),
    );
    expect(tester.getRect(find.text('取消')).top, greaterThan(editor.bottom));

    await tester.enterText(
      find.byKey(const ValueKey('recognized-text-editor')),
      '人工修正后的题目',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('save-recognized-text')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('save-recognized-text')));
    await tester.pump();
    await drainHiveWritesForTesting(tester);
    await tester.pump();

    final page = repository.pagesFor(worksheet.id).single;
    expect(page.ocrText, '人工修正后的题目');
    expect(find.byKey(const ValueKey('recognized-text-editor')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
    parentAccess.lock();
  });

  testWidgets('题目候选已完整呈现识别结果时不重复显示原文', (tester) async {
    final page = repository.pagesFor(worksheet.id).single;
    await tester.runAsync(() async {
      page.ocrText = '7 + 8 = 15';
      geometryQuestion.editedText = page.ocrText;
      await repository.updatePage(page);
      await repository.updateQuestion(geometryQuestion);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(find.byType(OcrMarkdownContent), findsOneWidget);
    expect(find.byTooltip('编辑识别内容'), findsNothing);
    expect(find.text('识别内容'), findsNothing);
    final pageImageRect = tester.getRect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == '第 1 页原图，点击查看大图',
      ),
    );
    final questionRect = tester.getRect(
      find.byKey(ValueKey('worksheet-question-${geometryQuestion.id}')),
    );
    expect(
      questionRect.top,
      closeTo(pageImageRect.bottom + SpacingTokens.md, 1),
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('超宽试卷图片按原图比例收起视口空白', (tester) async {
    await tester.runAsync(() async {
      await repository.deleteQuestion(geometryQuestion.id);
      final page = repository.pagesFor(worksheet.id).single;
      page
        ..ocrText = ''
        ..width = 1080
        ..height = 298;
      await repository.updatePage(page);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    final pageImage = tester.getRect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == '第 1 页原图，点击查看大图',
      ),
    );
    expect(pageImage.height, closeTo(768 * 298 / 1080, 2));
    expect(pageImage.height, lessThan(260));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('空白待补录占位题不显示，保留顶部补录入口和已有题目', (tester) async {
    await tester.runAsync(
      () => repository.addQuestion(
        worksheetId: worksheet.id,
        pageId: repository.pagesFor(worksheet.id).single.id,
        originalText: '',
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    expect(find.text('待补录题目'), findsNothing);
    expect(find.byTooltip('补录题目'), findsOneWidget);
    expect(find.byTooltip('家长核对'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('题目排序回调会保存拖动后的顺序', (tester) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    late MathWorksheetQuestion secondQuestion;
    await tester.runAsync(() async {
      secondQuestion = await repository.addQuestion(
        worksheetId: worksheet.id,
        pageId: repository.pagesFor(worksheet.id).single.id,
        originalText: '第二道练习题',
      );
      await unlockParentForTesting();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    final reorderableList = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView),
    );
    reorderableList.onReorderItem!(0, 1);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await drainHiveWritesForTesting(tester);

    expect(
      repository
          .questionsFor(worksheet.id)
          .where(
            (question) =>
                question.pageId == repository.pagesFor(worksheet.id).single.id,
          )
          .map((question) => question.id),
      [secondQuestion.id, geometryQuestion.id],
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('长按拖动排序手柄会触发列表换位', (tester) async {
    final order = <int>[0, 1];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              const SizedBox(height: 300),
              StatefulBuilder(
                builder: (context, setState) => ReorderableListView(
                  shrinkWrap: true,
                  primary: false,
                  physics: const NeverScrollableScrollPhysics(),
                  buildDefaultDragHandles: false,
                  onReorderItem: (oldIndex, newIndex) => setState(() {
                    order.insert(newIndex, order.removeAt(oldIndex));
                  }),
                  children: [
                    for (var index = 0; index < order.length; index++)
                      AppTile(
                        key: ValueKey('drag-row-${order[index]}'),
                        flat: true,
                        flatLeadingEdgeAligned: true,
                        flatTrailingEdgeAligned: true,
                        leadingGap: SpacingTokens.xs,
                        iconColor: Colors.green,
                        leading: ReorderableDelayedDragStartListener(
                          key: ValueKey('drag-handle-${order[index]}'),
                          index: index,
                          child: const SizedBox(
                            width: SpacingTokens.navigationArrowSize,
                            height: SpacingTokens.minTapTarget,
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: Icon(Icons.drag_indicator),
                            ),
                          ),
                        ),
                        title: '题目 ${order[index]}',
                        subtitle: '题目状态',
                        onTap: () {},
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final source = tester.getCenter(
      find.byKey(const ValueKey('drag-handle-0')),
    );
    final targetRow = tester.getRect(find.byKey(const ValueKey('drag-row-1')));
    final gesture = await tester.startGesture(source);
    await tester.pump(kLongPressTimeout);
    await gesture.moveTo(
      Offset(source.dx, targetRow.top + targetRow.height * .35),
    );
    await tester.pump(const Duration(milliseconds: 300));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(order, [1, 0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情页在横屏、小屏和大字号下可显示', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    for (final (size, textScale) in [
      (const Size(800, 390), 1.0),
      (const Size(411, 914), 1.0),
      (const Size(360, 800), 1.3),
      (const Size(320, 720), 1.5),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            mathWorksheetRepositoryProvider.overrideWithValue(repository),
            mathWorksheetOcrQueueProvider.overrideWithValue(queue),
          ],
          child: MaterialApp(
            theme: AppTheme.resolve(
              subject: AppSubject.math,
              brightness: Brightness.light,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: MathWorksheetDetailPage(worksheetId: worksheet.id),
          ),
        ),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();

      expect(find.text('几何练习卷'), findsOneWidget);
      expect(find.text('开始识别'), findsOneWidget);
      expect(find.text('开始识别练习卷？'), findsNothing);
      expect(find.byTooltip('家长核对'), findsOneWidget);
      expect(find.byTooltip('删除题目'), findsOneWidget);
      expect(find.byTooltip('上移题目'), findsNothing);
      expect(find.byTooltip('下移题目'), findsNothing);
      expect(find.byType(ReorderableListView), findsOneWidget);
      expect(find.byIcon(Icons.drag_indicator), findsOneWidget);
      expect(
        tester.getSize(
          find.byKey(
            ValueKey('worksheet-question-drag-${geometryQuestion.id}'),
          ),
        ),
        const Size(
          SpacingTokens.navigationArrowSize,
          SpacingTokens.minTapTarget,
        ),
      );
      final recognizedTextRect = tester.getRect(
        find.byType(OcrMarkdownContent).first,
      );
      final dragHandleRect = tester.getRect(find.byIcon(Icons.drag_indicator));
      expect(
        dragHandleRect.left,
        closeTo(recognizedTextRect.left - SpacingTokens.xs, 1),
      );
      final questionTextRect = tester.getRect(
        find.byType(OcrMarkdownContent).at(1),
      );
      expect(
        questionTextRect.left,
        closeTo(
          recognizedTextRect.left +
              SpacingTokens.navigationArrowSize +
              SpacingTokens.xs,
          1,
        ),
      );
      final questionActionRects = [
        find.byTooltip('家长核对'),
        find.byTooltip('删除题目'),
      ].map((finder) => tester.getRect(finder)).toList();
      expect(
        questionActionRects.last.center.dx -
            questionActionRects.first.center.dx,
        closeTo(SpacingTokens.minTapTarget + SpacingTokens.xs, 1),
      );
      for (final actionRect in questionActionRects) {
        expect(
          actionRect.width,
          closeTo(SpacingTokens.minTapTarget + SpacingTokens.xs, 1),
        );
        expect(
          actionRect.height,
          closeTo(SpacingTokens.minTapTarget + SpacingTokens.xs, 1),
        );
      }
      final pageCardRect = tester.getRect(
        find.byKey(
          ValueKey(
            'worksheet-page-${repository.pagesFor(worksheet.id).single.id}',
          ),
        ),
      );
      final pageActionRow = find
          .ancestor(of: find.byTooltip('补录题目'), matching: find.byType(Row))
          .first;
      expect(
        tester.getRect(pageActionRow).right,
        closeTo(pageCardRect.right - SpacingTokens.sm, 2),
      );
      expect(find.byIcon(Icons.rate_review_outlined), findsNothing);
      expect(find.byIcon(Icons.edit_outlined), findsNWidgets(2));
      expect(find.byIcon(Icons.edit_note_outlined), findsOneWidget);
      expect(find.byTooltip('添加页面'), findsOneWidget);
      expect(find.byTooltip('拍照添加页面'), findsNothing);
      expect(find.byTooltip('从相册添加页面'), findsNothing);
      await tester.tap(find.byTooltip('添加页面'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('添加练习卷页面'), findsOneWidget);
      expect(find.text('从相册导入多页'), findsOneWidget);
      expect(find.text('拍照添加一页'), findsOneWidget);
      expect(find.byType(AppTileGroup), findsWidgets);
      await tester.tap(find.byType(ModalBarrier).last);
      await tester.pump(const Duration(milliseconds: 300));
      final moveUp = tester.getRect(find.byTooltip('上移页面'));
      final moveDown = tester.getRect(find.byTooltip('下移页面'));
      final addQuestion = tester.getRect(find.byTooltip('补录题目'));
      final pageImageFinder = find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == '第 1 页原图，点击查看大图',
      );
      final pageImage = tester.getRect(pageImageFinder);
      final pageStatus = tester.getRect(find.text('第 1 页 · 已完成'));
      expect(moveUp.left, lessThan(moveDown.left));
      expect(moveDown.left, lessThan(addQuestion.left));
      expect(moveUp.top, closeTo(moveDown.top, 1));
      expect(moveDown.top, closeTo(addQuestion.top, 1));
      expect(pageStatus.center.dy, closeTo(moveUp.center.dy, 1));
      expect(moveUp.top, lessThan(pageImage.top + 80));
      expect(moveUp.right, greaterThan(pageImage.center.dx));
      expect(
        find.ancestor(
          of: find.byTooltip('上移页面'),
          matching: find.byType(ColoredCard),
        ),
        findsOneWidget,
      );
      expect(pageStatus.left, lessThan(pageImage.center.dx));
      expect(pageStatus.top, lessThan(pageImage.top + 80));
      expect(find.text('等待识别'), findsNothing);
      expect(find.byIcon(Icons.schedule_outlined), findsNothing);
      await tester.tap(pageImageFinder);
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      expect(find.byTooltip('关闭大图'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭大图'));
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsNothing);
      expect(
        tester.getBottomRight(find.text('开始识别')).dy,
        greaterThan(size.height - 100),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
    await drainHiveWritesForTesting(tester);
  });

  testWidgets('待处理页没有结果内容时图片下方不保留空白区', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final page = repository.pagesFor(worksheet.id).single;
    await tester.runAsync(() async {
      page
        ..status = MathWorksheetPageStatus.pending
        ..ocrText = ''
        ..errorMessage = null;
      await repository.updatePage(page);
      await repository.deleteQuestion(geometryQuestion.id);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mathWorksheetRepositoryProvider.overrideWithValue(repository),
          mathWorksheetOcrQueueProvider.overrideWithValue(queue),
        ],
        child: MaterialApp(
          theme: AppTheme.resolve(
            subject: AppSubject.math,
            brightness: Brightness.light,
          ),
          home: MathWorksheetDetailPage(worksheetId: worksheet.id),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();

    final pageImage = find.byWidgetPredicate(
      (widget) =>
          widget is Semantics && widget.properties.label == '第 1 页原图，点击查看大图',
    );
    expect(tester.getRect(pageImage).height, 260);
    expect(find.text('等待识别'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await drainHiveWritesForTesting(tester);
  });
}

class _ImmediateImageStore extends MathWorksheetImageStore {
  _ImmediateImageStore({required super.directoryProvider, required this.bytes});

  final Uint8List bytes;

  @override
  Future<Uint8List> read(String relativePath) async => bytes;
}
