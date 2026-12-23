import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';

import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/services/math_worksheet_image_cropper.dart';
import 'package:poemath/core/services/math_worksheet_ocr_queue.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/models/math_worksheet.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/repositories/math_worksheet_repository.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/features/math/widgets/infinite_scratch_canvas.dart';
import 'package:poemath/features/math/widgets/math_worksheet_crop_page.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

const double _geometryDrawingLogicalWidth = 1000;

Future<MathWorksheetPage> _storeWorksheetPhoto(
  MathWorksheetRepository repository,
  String worksheetId,
  File file,
  MathWorksheetCropRect? cropRect,
  List<MathWorksheetImageTransform> imageTransforms,
) async {
  if (cropRect == null && imageTransforms.isEmpty) {
    return repository.addPageFromFile(worksheetId, file);
  }
  final bytes = await file.readAsBytes();
  final cropped = await const MathWorksheetImageCropper().crop(
    bytes,
    cropRect:
        cropRect ??
        const MathWorksheetCropRect(left: 0, top: 0, right: 1, bottom: 1),
    transforms: imageTransforms,
  );
  if (cropped == null || cropped.isEmpty) {
    throw const FormatException('无法生成裁剪后的图片');
  }
  return repository.addPageFromBytes(worksheetId, cropped);
}

class MathWorksheetListPage extends ConsumerStatefulWidget {
  const MathWorksheetListPage({super.key});

  @override
  ConsumerState<MathWorksheetListPage> createState() =>
      _MathWorksheetListPageState();
}

class _MathWorksheetListPageState extends ConsumerState<MathWorksheetListPage> {
  bool _busy = false;

  Future<void> _pick(ImageSource source, {bool multi = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final approved = await _confirmParent();
      if (!approved || !mounted) return;
      final picker = ImagePicker();
      final files = multi
          ? await picker.pickMultiImage(requestFullMetadata: false)
          : [
              if (await picker.pickImage(
                    source: source,
                    requestFullMetadata: false,
                  )
                  case final file?)
                file,
            ];
      if (!mounted || files.isEmpty) return;
      final repository = ref.read(mathWorksheetRepositoryProvider);
      final worksheet = await repository.createWorksheet(
        title: '数学练习卷 ${DateTime.now().month}月${DateTime.now().day}日',
      );
      var added = 0;
      var cancelled = false;
      Object? lastError;
      final addedPageIds = <String>[];
      for (final file in files) {
        try {
          final decision = await _chooseCrop(File(file.path));
          if (decision == null || decision.cancelled) {
            cancelled = true;
            break;
          }
          final page = await _storeWorksheetPhoto(
            repository,
            worksheet.id,
            File(file.path),
            decision.cropRect,
            decision.imageTransforms,
          );
          addedPageIds.add(page.id);
          added++;
        } on Object catch (error) {
          lastError = error;
          if (_isWorksheetStorageFull(error)) break;
        }
      }
      if (!mounted) return;
      if (added == 0) {
        await repository.deleteWorksheet(worksheet.id);
        if (!cancelled) {
          _showError(lastError ?? const FormatException('没有成功导入图片'));
        }
        return;
      }
      if (lastError != null) {
        _showMessage(_worksheetImportMessage(lastError, added));
      }
      setState(() {});
      // 点击裁剪页的“保存”是本次导入的明确用户操作。详情页只自动识别
      // 这批刚保存的页面，不会重新上传试卷里已有的页面。
      await context.push(
        AppRoutes.mathWorksheetOf(worksheet.id),
        extra: List<String>.unmodifiable(addedPageIds),
      );
      if (mounted) setState(() {});
    } on Object catch (error) {
      if (mounted) _showError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmParent() async {
    // 试卷原图属于家长数据。入口由父母保护路由包裹，导入前再确认一次，
    // 以覆盖从系统相册返回期间授权可能已经过期的情况。
    return ensureParentAccess(context);
  }

  Future<MathWorksheetCropDecision?> _chooseCrop(File file) =>
      Navigator.of(context).push<MathWorksheetCropDecision>(
        MaterialPageRoute<MathWorksheetCropDecision>(
          fullscreenDialog: true,
          builder: (_) => MathWorksheetCropPage(file: file),
        ),
      );

  Future<void> _showImportSheet() async {
    if (_busy) return;
    final source = await AppSelectionSheet.show<ImageSource>(
      context: context,
      title: '添加练习卷页面',
      builder: (sheetContext) => AppTileGroup(
        children: [
          AppTile(
            icon: Icons.photo_library_outlined,
            iconColor: Theme.of(sheetContext).colorScheme.primary,
            title: '从相册导入多页',
            subtitle: '一次选择多张图片，每张图片最多 20 MiB',
            allowTapWithTrailing: true,
            trailing: const SizedBox.shrink(),
            onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
          ),
          AppTile(
            icon: Icons.camera_alt_outlined,
            iconColor: Theme.of(sheetContext).colorScheme.primary,
            title: '拍照添加一页',
            subtitle: '可以继续向同一份试卷追加照片',
            allowTapWithTrailing: true,
            trailing: const SizedBox.shrink(),
            onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
          ),
        ],
      ),
    );
    if (!mounted || source == null) return;
    await _pick(source, multi: source == ImageSource.gallery);
  }

  void _showMessage(String message) {
    AppFeedback.show(context, message, kind: AppFeedbackKind.info);
  }

  void _showError(Object error) {
    final message = error is MathWorksheetImageLimitException
        ? error.toString()
        : _worksheetImportMessage(error, 0);
    AppFeedback.show(context, message, kind: AppFeedbackKind.error);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final repository = ref.watch(mathWorksheetRepositoryProvider);
    final worksheets = repository.getAll();
    return AppScaffold(
      appBar: AppBar(
        title: const Text('数学练习卷'),
        actions: [
          IconButton(
            tooltip: '添加练习卷',
            icon: const Icon(Icons.add_outlined),
            onPressed: _busy ? null : _showImportSheet,
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            if (_busy) ...[
              const SizedBox(height: SpacingTokens.md),
              const LinearProgressIndicator(),
            ],
            if (worksheets.isEmpty)
              const AppEmptyState(
                icon: Icons.assignment_outlined,
                title: '还没有练习卷',
                description: '导入照片后，可以逐页识别、核对题目并整理错题。',
              )
            else
              AppTileGroup(
                children: [
                  for (final worksheet in worksheets)
                    AppTile(
                      icon: Icons.assignment_outlined,
                      iconColor: theme.colorScheme.primary,
                      title: worksheet.title,
                      subtitle:
                          '${repository.pagesFor(worksheet.id).length} 页 · ${_status(worksheet.status)}',
                      onTap: () async {
                        await context.push(
                          AppRoutes.mathWorksheetOf(worksheet.id),
                        );
                        if (mounted) setState(() {});
                      },
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  static String _status(MathWorksheetStatus status) => switch (status) {
    MathWorksheetStatus.draft => '草稿',
    MathWorksheetStatus.importing => '导入中',
    MathWorksheetStatus.reviewing => '待核对',
    MathWorksheetStatus.ready => '可练习',
    MathWorksheetStatus.archived => '已归档',
  };
}

class MathWorksheetDetailPage extends ConsumerStatefulWidget {
  const MathWorksheetDetailPage({
    super.key,
    required this.worksheetId,
    this.initialRecognitionPageIds = const <String>[],
  });

  final String worksheetId;
  final List<String> initialRecognitionPageIds;

  @override
  ConsumerState<MathWorksheetDetailPage> createState() =>
      _MathWorksheetDetailPageState();
}

class _MathWorksheetDetailPageState
    extends ConsumerState<MathWorksheetDetailPage>
    with WidgetsBindingObserver {
  StreamSubscription<String?>? _queueSubscription;
  late MathWorksheetOcrQueue _queue;
  final _recognizedTextController = TextEditingController();
  String? _editingRecognizedPageId;
  bool _busy = false;
  bool _savingRecognizedText = false;
  final Set<String> _addingQuestionPageIds = {};
  final Map<String, Future<Uint8List>> _imageFutures = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_recoverInterruptedPages());
    unawaited(_syncConfirmedAnswersToMistakeBook());
    unawaited(_ensurePageDimensions());
    _queue = ref.read(mathWorksheetOcrQueueProvider);
    _queueSubscription = _queue.changes.listen((_) {
      if (mounted) setState(() {});
    });
    if (widget.initialRecognitionPageIds.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_startRecognition(pageIds: widget.initialRecognitionPageIds));
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      ref.read(mathWorksheetOcrQueueProvider).cancel();
    }
  }

  Future<void> _recoverInterruptedPages() async {
    await ref
        .read(mathWorksheetRepositoryProvider)
        .markRecognizingAsInterrupted();
    if (mounted) setState(() {});
  }

  Future<void> _syncConfirmedAnswersToMistakeBook() async {
    final worksheetRepository = ref.read(mathWorksheetRepositoryProvider);
    final worksheet = worksheetRepository.getById(widget.worksheetId);
    if (worksheet == null) return;
    final mistakeRepository = ref.read(mathMistakeRepoProvider);
    for (final mistake in mistakeRepository.getAll()) {
      for (final source in mistake.worksheetSources.where(
        (item) => item.worksheetId == widget.worksheetId,
      )) {
        final question = worksheetRepository.questionForMistakeSource(
          source,
          fallbackProblemText: mistake.problemText,
        );
        if (question == null ||
            !question.answerConfirmed ||
            question.answerText.trim().isEmpty) {
          continue;
        }
        await mistakeRepository.syncConfirmedWorksheetAnswer(
          source,
          question.answerText,
          fallbackProblemText: question.displayText,
        );
      }
    }
  }

  Future<void> _ensurePageDimensions() async {
    final repository = ref.read(mathWorksheetRepositoryProvider);
    var changed = false;
    for (final page in repository.pagesFor(widget.worksheetId)) {
      if ((page.width ?? 0) > 0 && (page.height ?? 0) > 0) continue;
      try {
        final bytes = await repository.images.read(page.imageRelativePath);
        final codec = await ui.instantiateImageCodec(bytes);
        try {
          final frame = await codec.getNextFrame();
          page
            ..width = frame.image.width
            ..height = frame.image.height;
          frame.image.dispose();
          await repository.updatePage(page);
          changed = true;
        } finally {
          codec.dispose();
        }
      } on Object {
        // 原图损坏时由卡片显示读取失败，不能阻塞整个详情页。
      }
    }
    if (changed && mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _queue.cancel();
    unawaited(_queueSubscription?.cancel());
    _recognizedTextController.dispose();
    super.dispose();
  }

  Future<void> _startRecognition({
    String? pageId,
    Iterable<String>? pageIds,
  }) async {
    if (_busy) return;
    final repository = ref.read(mathWorksheetRepositoryProvider);
    final pages = repository.pagesFor(widget.worksheetId);
    final requestedPageIds = pageIds?.toSet();
    final selected = pageId == null
        ? pages.where((page) {
            return (requestedPageIds == null ||
                    requestedPageIds.contains(page.id)) &&
                (page.status == MathWorksheetPageStatus.pending ||
                    page.status == MathWorksheetPageStatus.failed ||
                    page.status == MathWorksheetPageStatus.interrupted ||
                    page.status == MathWorksheetPageStatus.recognizing);
          }).toList()
        : pages.where((page) => page.id == pageId).toList();
    if (selected.isEmpty) return;
    if (!await ensureParentAccess(context) || !mounted) return;
    setState(() => _busy = true);
    try {
      final queue = ref.read(mathWorksheetOcrQueueProvider);
      if (pageId == null) {
        await queue.start(widget.worksheetId, pageIds: requestedPageIds);
      } else {
        await queue.retryPage(pageId);
      }
    } on Object catch (_) {
      if (mounted) {
        AppFeedback.show(
          context,
          'OCR 设置不可用，请先配置并启用 PaddleOCR',
          kind: AppFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _cancelRecognition() => ref.read(mathWorksheetOcrQueueProvider).cancel();

  Future<void> _showAddPagesSheet() async {
    if (_busy) return;
    final source = await AppSelectionSheet.show<ImageSource>(
      context: context,
      title: '添加练习卷页面',
      builder: (sheetContext) => AppTileGroup(
        children: [
          AppTile(
            icon: Icons.photo_library_outlined,
            iconColor: Theme.of(sheetContext).colorScheme.primary,
            title: '从相册导入多页',
            subtitle: '一次选择多张图片，每张图片最多 20 MiB',
            allowTapWithTrailing: true,
            trailing: const SizedBox.shrink(),
            onTap: () => Navigator.pop(sheetContext, ImageSource.gallery),
          ),
          AppTile(
            icon: Icons.camera_alt_outlined,
            iconColor: Theme.of(sheetContext).colorScheme.primary,
            title: '拍照添加一页',
            subtitle: '可以继续向同一份试卷追加照片',
            allowTapWithTrailing: true,
            trailing: const SizedBox.shrink(),
            onTap: () => Navigator.pop(sheetContext, ImageSource.camera),
          ),
        ],
      ),
    );
    if (!mounted || source == null) return;
    await _addPages(source, multi: source == ImageSource.gallery);
  }

  Future<void> _addPages(ImageSource source, {bool multi = false}) async {
    if (_busy) return;
    if (!await ensureParentAccess(context) || !mounted) return;
    setState(() => _busy = true);
    final addedPageIds = <String>[];
    try {
      final picker = ImagePicker();
      final files = multi
          ? await picker.pickMultiImage(requestFullMetadata: false)
          : [
              if (await picker.pickImage(
                    source: source,
                    requestFullMetadata: false,
                  )
                  case final file?)
                file,
            ];
      if (!mounted || files.isEmpty) return;
      ParentAccessService.instance.assertAllowed();
      final repository = ref.read(mathWorksheetRepositoryProvider);
      var added = 0;
      var cancelled = false;
      Object? lastError;
      for (final file in files) {
        try {
          final decision = await _chooseCrop(File(file.path));
          if (decision == null || decision.cancelled) {
            cancelled = true;
            break;
          }
          final page = await _storeWorksheetPhoto(
            repository,
            widget.worksheetId,
            File(file.path),
            decision.cropRect,
            decision.imageTransforms,
          );
          addedPageIds.add(page.id);
          added++;
        } on Object catch (error) {
          lastError = error;
          if (_isWorksheetStorageFull(error)) break;
        }
      }
      if (!mounted) return;
      if (lastError != null) {
        AppFeedback.show(
          context,
          _worksheetImportMessage(lastError, added),
          kind: added == 0 ? AppFeedbackKind.error : AppFeedbackKind.warning,
        );
      } else if (added > 0) {
        AppFeedback.show(
          context,
          '已添加 $added 页',
          kind: AppFeedbackKind.success,
        );
      } else if (!cancelled && files.isNotEmpty) {
        AppFeedback.show(context, '没有成功导入图片', kind: AppFeedbackKind.error);
      }
      setState(() {});
    } on Object {
      if (mounted) {
        AppFeedback.show(
          context,
          '添加照片失败，请检查图片和本机存储空间后重试',
          kind: AppFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    // 保存裁剪结果后自动提交本次新页。OCR 队列仍执行家长授权和配置检查。
    if (mounted && addedPageIds.isNotEmpty) {
      await _startRecognition(pageIds: addedPageIds);
    }
  }

  Future<MathWorksheetCropDecision?> _chooseCrop(File file) =>
      Navigator.of(context).push<MathWorksheetCropDecision>(
        MaterialPageRoute<MathWorksheetCropDecision>(
          fullscreenDialog: true,
          builder: (_) => MathWorksheetCropPage(file: file),
        ),
      );

  Future<void> _deleteWorksheet() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这份试卷？'),
        content: const Text('会删除试卷原图、识别结果和题目草稿，已整理到错题本的题目会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!await ensureParentAccess(context) || !mounted) return;
    try {
      await ref
          .read(mathWorksheetRepositoryProvider)
          .deleteWorksheet(widget.worksheetId);
    } on Object {
      if (mounted) {
        AppFeedback.show(
          context,
          '删除未完成，请检查存储空间后重试',
          kind: AppFeedbackKind.error,
        );
      }
      return;
    }
    if (mounted) context.pop();
  }

  Future<void> _movePage(MathWorksheetPage page, int offset) async {
    if (!await ensureParentAccess(context) || !mounted) return;
    final repository = ref.read(mathWorksheetRepositoryProvider);
    final pages = repository.pagesFor(widget.worksheetId);
    final index = pages.indexWhere((item) => item.id == page.id);
    final destination = index + offset;
    if (index < 0 || destination < 0 || destination >= pages.length) return;
    final ids = pages.map((item) => item.id).toList();
    final moved = ids.removeAt(index);
    ids.insert(destination, moved);
    await repository.reorderPages(widget.worksheetId, ids);
    if (mounted) setState(() {});
  }

  Future<void> _addQuestion(MathWorksheetPage page) async {
    if (!_addingQuestionPageIds.add(page.id)) return;
    try {
      if (!await ensureParentAccess(context) || !mounted) return;
      final repository = ref.read(mathWorksheetRepositoryProvider);
      final question = await repository.addQuestion(
        worksheetId: widget.worksheetId,
        pageId: page.id,
        originalText: repository.initialSupplementQuestionText(
          worksheetId: widget.worksheetId,
          pageId: page.id,
          recognizedText: page.ocrText,
        ),
      );
      await _editQuestion(question);
      final saved = repository.questionById(question.id);
      if (saved != null &&
          (saved.editedText == null || saved.displayText.trim().isEmpty)) {
        await repository.deleteQuestion(question.id);
      }
      if (mounted) setState(() {});
    } finally {
      _addingQuestionPageIds.remove(page.id);
    }
  }

  Future<void> _editRecognizedText(MathWorksheetPage page) async {
    if (!await ensureParentAccess(context) || !mounted) return;
    _recognizedTextController.text = readableOcrMathText(page.ocrText);
    setState(() => _editingRecognizedPageId = page.id);
  }

  void _cancelRecognizedTextEdit() {
    setState(() => _editingRecognizedPageId = null);
  }

  Future<void> _saveRecognizedText(MathWorksheetPage page) async {
    final text = _recognizedTextController.text;
    if (text.trim().isEmpty) {
      AppFeedback.show(context, '识别内容不能为空', kind: AppFeedbackKind.warning);
      return;
    }
    if (!await ensureParentAccess(context) || !mounted) return;
    setState(() => _savingRecognizedText = true);
    try {
      await ref
          .read(mathWorksheetRepositoryProvider)
          .updateRecognizedText(page.id, text);
      if (!mounted) return;
      setState(() => _editingRecognizedPageId = null);
      AppFeedback.show(context, '识别内容已保存', kind: AppFeedbackKind.success);
    } on Object {
      if (mounted) {
        AppFeedback.show(context, '保存识别内容失败，请重试', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) setState(() => _savingRecognizedText = false);
    }
  }

  Future<void> _reorderQuestions(
    String pageId,
    List<MathWorksheetQuestion> visibleQuestions,
    int oldIndex,
    int newIndex,
  ) async {
    if (oldIndex == newIndex ||
        oldIndex < 0 ||
        oldIndex >= visibleQuestions.length) {
      return;
    }
    if (!await ensureParentAccess(context) || !mounted) return;
    final repository = ref.read(mathWorksheetRepositoryProvider);
    final destination = newIndex;
    if (destination < 0 || destination >= visibleQuestions.length) return;
    final reorderedVisibleQuestions = [...visibleQuestions];
    final movedQuestion = reorderedVisibleQuestions.removeAt(oldIndex);
    reorderedVisibleQuestions.insert(destination, movedQuestion);
    final visibleQuestionIds = visibleQuestions
        .map((question) => question.id)
        .toSet();
    var visibleIndex = 0;
    final orderedQuestionIds = repository
        .questionsFor(widget.worksheetId)
        .where((question) => question.pageId == pageId)
        .map(
          (question) => visibleQuestionIds.contains(question.id)
              ? reorderedVisibleQuestions[visibleIndex++].id
              : question.id,
        )
        .toList();
    try {
      await repository.reorderQuestions(
        widget.worksheetId,
        pageId,
        orderedQuestionIds,
      );
    } on Object {
      if (mounted) {
        AppFeedback.show(context, '调整题目顺序失败，请重试', kind: AppFeedbackKind.error);
      }
      return;
    }
    if (mounted) setState(() {});
  }

  Future<void> _deleteQuestion(MathWorksheetQuestion question) async {
    if (!await ensureParentAccess(context) || !mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这道题？'),
        content: const Text('这道题将从试卷中移除，已保存到错题本的记录会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await ref
          .read(mathWorksheetRepositoryProvider)
          .deleteQuestion(question.id);
    } on Object {
      if (mounted) {
        AppFeedback.show(context, '删除题目失败，请重试', kind: AppFeedbackKind.error);
      }
      return;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final repository = ref.watch(mathWorksheetRepositoryProvider);
    final worksheet = repository.getById(widget.worksheetId);
    if (worksheet == null) {
      return AppScaffold(
        appBar: AppBar(title: const Text('数学练习卷')),
        body: const AppEmptyState(
          icon: Icons.assignment_late_outlined,
          title: '试卷不存在',
          description: '这份试卷可能已被删除或尚未恢复。',
        ),
      );
    }
    final pages = repository.pagesFor(widget.worksheetId);
    final queue = ref.watch(mathWorksheetOcrQueueProvider);
    final canStartRecognition = pages.any(
      (page) =>
          page.status == MathWorksheetPageStatus.pending ||
          page.status == MathWorksheetPageStatus.failed ||
          page.status == MathWorksheetPageStatus.interrupted ||
          page.status == MathWorksheetPageStatus.recognizing,
    );
    return AppScaffold(
      appBar: AppBar(
        title: Text(worksheet.title),
        actions: [
          IconButton(
            tooltip: '添加页面',
            icon: const Icon(Icons.add_outlined),
            onPressed: _busy ? null : _showAddPagesSheet,
          ),
          IconButton(
            tooltip: '删除试卷',
            icon: const Icon(Icons.delete_outline),
            onPressed: _busy ? null : _deleteWorksheet,
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(SpacingTokens.md),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: queue.isRunning || _busy
                  ? _cancelRecognition
                  : canStartRecognition
                  ? () => _startRecognition()
                  : null,
              icon: Icon(
                queue.isRunning
                    ? Icons.stop_outlined
                    : Icons.document_scanner_outlined,
              ),
              label: Text(queue.isRunning ? '停止识别' : '开始识别'),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            for (final page in pages) ...[
              _PageCard(
                page: page,
                imageSize: (page.width ?? 0) > 0 && (page.height ?? 0) > 0
                    ? Size(page.width!.toDouble(), page.height!.toDouble())
                    : null,
                imageFuture: _imageFutures.putIfAbsent(
                  page.imageRelativePath,
                  () => repository.images.read(page.imageRelativePath),
                ),
                onRetry: () => _startRecognition(pageId: page.id),
                onEditQuestion: (question) => _editQuestion(question),
                onAnswerQuestion: (question) => _answerQuestion(question),
                onDeleteQuestion: (question) => _deleteQuestion(question),
                canMoveUp: page.position > 0,
                canMoveDown: page.position < pages.length - 1,
                onMoveUp: () => _movePage(page, -1),
                onMoveDown: () => _movePage(page, 1),
                onAddQuestion: () => _addQuestion(page),
                isEditingRecognizedText: _editingRecognizedPageId == page.id,
                recognizedTextController: _recognizedTextController,
                savingRecognizedText: _savingRecognizedText,
                onEditRecognizedText: () => _editRecognizedText(page),
                onCancelRecognizedTextEdit: _cancelRecognizedTextEdit,
                onSaveRecognizedText: () => _saveRecognizedText(page),
                onReorderQuestions: (visibleQuestions, oldIndex, newIndex) =>
                    _reorderQuestions(
                      page.id,
                      visibleQuestions,
                      oldIndex,
                      newIndex,
                    ),
                questions: repository
                    .questionsFor(widget.worksheetId)
                    .where((question) => question.pageId == page.id)
                    .toList(),
              ),
              const SizedBox(height: SpacingTokens.md),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _editQuestion(MathWorksheetQuestion question) async {
    if (!await ensureParentAccess(context) || !mounted) return;
    final repository = ref.read(mathWorksheetRepositoryProvider);
    final pageQuestions = repository
        .questionsFor(widget.worksheetId)
        .where((item) => item.pageId == question.pageId)
        .toList();
    final questionIndex = pageQuestions.indexWhere(
      (item) => item.id == question.id,
    );
    final nextQuestion =
        questionIndex >= 0 && questionIndex + 1 < pageQuestions.length
        ? pageQuestions[questionIndex + 1]
        : null;
    final result = await context.push<_WorksheetQuestionReviewResult>(
      AppRoutes.mathWorksheetQuestionReviewOf(widget.worksheetId, question.id),
    );
    if (result == null || !mounted) return;
    final action = result.action;
    if (action == 'delete') {
      await repository.deleteQuestion(question.id);
      if (mounted) setState(() {});
      return;
    }
    var editedText = result.editedText.trim();
    if (action == 'mergeNext' && nextQuestion != null) {
      editedText = '$editedText\n${nextQuestion.displayText}'.trim();
    }
    final answer = result.answerText.trim();
    final childAnswer = result.childAnswer.trim();
    final hasChildResponse = childAnswer.isNotEmpty || !result.drawing.isEmpty;
    final canGradeChildAnswer = action == 'grade' && childAnswer.isNotEmpty;
    question
      ..editedText = editedText
      ..questionType = result.questionType
      ..answerText = answer
      ..answerConfirmed = answer.isNotEmpty
      ..childAnswer = childAnswer
      ..drawingJson = result.drawing.isEmpty
          ? null
          : jsonEncode(result.drawing.toJson())
      ..reviewStatus = action == 'wrong' && hasChildResponse
          ? MathWorksheetReviewStatus.manuallyWrong
          : canGradeChildAnswer
          ? (_judge(result.questionType, childAnswer, answer)
                ? MathWorksheetReviewStatus.manuallyCorrect
                : MathWorksheetReviewStatus.manuallyWrong)
          : answer.isEmpty
          ? MathWorksheetReviewStatus.questionConfirmed
          : MathWorksheetReviewStatus.answerConfirmed;
    await repository.updateQuestion(question);
    if (action == 'mergeNext' && nextQuestion != null) {
      await repository.deleteQuestion(nextQuestion.id);
    }
    if (action == 'split') {
      await _splitQuestion(question);
      if (mounted) setState(() {});
      return;
    }
    final page = repository.pageById(question.pageId);
    final worksheet = repository.getById(question.worksheetId);
    final source = MathWorksheetMistakeSource(
      worksheetId: question.worksheetId,
      pageId: question.pageId,
      questionId: question.id,
      sourceRectJson: question.sourceRectJson,
      worksheetTitle: worksheet?.title,
      pageNumber: page?.position,
      problemText: question.displayText,
    );
    if (question.isInMistakeBook && question.answerConfirmed) {
      await ref
          .read(mathMistakeRepoProvider)
          .syncConfirmedWorksheetAnswer(
            source,
            answer,
            fallbackProblemText: question.displayText,
          );
    }
    final autoWrong =
        canGradeChildAnswer &&
        !_judge(result.questionType, childAnswer, answer);
    if ((action == 'wrong' && hasChildResponse) ||
        autoWrong ||
        (question.isInMistakeBook && hasChildResponse && answer.isNotEmpty)) {
      final mistakeRepository = ref.read(mathMistakeRepoProvider);
      await mistakeRepository.recordWorksheetReview(
        problemText: question.displayText,
        correctAnswer: answer,
        userAnswer: question.childAnswer,
        problemType: _mistakeType(result.questionType),
        grade: ref.read(mathGradeProvider),
        source: source,
        answerConfirmed: question.answerConfirmed,
      );
      question.isInMistakeBook = true;
      await repository.updateQuestion(question);
    } else if (canGradeChildAnswer) {
      await ref.read(mathMistakeRepoProvider).resolveWorksheetQuestion(source);
      question.isInMistakeBook = false;
      await repository.updateQuestion(question);
    }
    if (mounted) setState(() {});
  }

  Future<void> _splitQuestion(MathWorksheetQuestion question) async {
    if (question.isInMistakeBook) return;
    final firstController = TextEditingController(text: question.displayText);
    final secondController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('拆分为两道题'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: firstController,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(labelText: '第一道题'),
              ),
              const SizedBox(height: SpacingTokens.sm),
              TextField(
                controller: secondController,
                minLines: 2,
                maxLines: 5,
                decoration: const InputDecoration(labelText: '第二道题'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('拆分并保存'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      firstController.dispose();
      secondController.dispose();
      return;
    }
    final firstText = firstController.text.trim();
    final secondText = secondController.text.trim();
    firstController.dispose();
    secondController.dispose();
    if (firstText.isEmpty || secondText.isEmpty) {
      AppFeedback.show(context, '两道题都需要填写内容', kind: AppFeedbackKind.warning);
      return;
    }
    final repository = ref.read(mathWorksheetRepositoryProvider);
    question
      ..editedText = firstText
      ..answerText = ''
      ..answerConfirmed = false
      ..childAnswer = ''
      ..drawingJson = null
      ..reviewStatus = MathWorksheetReviewStatus.pending;
    await repository.updateQuestion(question);
    final added = await repository.addQuestion(
      worksheetId: question.worksheetId,
      pageId: question.pageId,
      originalText: secondText,
      type: question.questionType,
      sourceRectJson: question.sourceRectJson,
    );
    final pageQuestions = repository
        .questionsFor(question.worksheetId)
        .where((item) => item.pageId == question.pageId)
        .toList();
    final ids = pageQuestions.map((item) => item.id).toList()..remove(added.id);
    final index = ids.indexOf(question.id);
    ids.insert(index < 0 ? ids.length : index + 1, added.id);
    await repository.reorderQuestions(
      question.worksheetId,
      question.pageId,
      ids,
    );
  }

  Future<void> _answerQuestion(MathWorksheetQuestion question) async {
    final sourceImage = await _sourceImage(question);
    if (!mounted) return;
    final sourcePage = ref
        .read(mathWorksheetRepositoryProvider)
        .pageById(question.pageId);
    final answerController = TextEditingController(text: question.childAnswer);
    var drawing = _decodeDrawing(question.drawingJson);
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('第 ${question.position + 1} 题'),
        content: StatefulBuilder(
          builder: (context, setDialogState) => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (sourceImage != null) ...[
                  Image.memory(sourceImage, height: 180, fit: BoxFit.contain),
                  const SizedBox(height: SpacingTokens.sm),
                ],
                OcrMarkdownContent(
                  question.displayText,
                  style: Theme.of(context).textTheme.bodyLarge,
                  selectable: true,
                ),
                const SizedBox(height: SpacingTokens.md),
                TextField(
                  controller: answerController,
                  minLines: 1,
                  maxLines: 4,
                  decoration: const InputDecoration(labelText: '我的答案'),
                ),
                if (question.questionType ==
                    MathWorksheetQuestionType.geometry) ...[
                  const SizedBox(height: SpacingTokens.sm),
                  _geometryCanvas(
                    context,
                    sourceImage: sourceImage,
                    page: sourcePage,
                    drawing: drawing,
                    onChanged: (next) {
                      drawing = next;
                      setDialogState(() {});
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('返回'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('交给家长核对'),
          ),
        ],
      ),
    );
    final childAnswer = answerController.text.trim();
    answerController.dispose();
    if (submitted != true || !mounted) return;
    question
      ..childAnswer = childAnswer
      ..drawingJson = drawing.isEmpty ? null : jsonEncode(drawing.toJson())
      ..reviewStatus = MathWorksheetReviewStatus.pendingManualReview;
    await ref.read(mathWorksheetRepositoryProvider).updateQuestion(question);
    if (mounted) {
      AppFeedback.show(context, '作答已保存，等待家长核对', kind: AppFeedbackKind.success);
      setState(() {});
    }
  }

  Future<Uint8List?> _sourceImage(MathWorksheetQuestion question) async {
    final repository = ref.read(mathWorksheetRepositoryProvider);
    final page = repository.pageById(question.pageId);
    if (page == null) return null;
    try {
      final bytes = await repository.images.read(page.imageRelativePath);
      if ((page.width ?? 0) <= 0 || (page.height ?? 0) <= 0) {
        final codec = await ui.instantiateImageCodec(bytes);
        try {
          final frame = await codec.getNextFrame();
          page
            ..width = frame.image.width
            ..height = frame.image.height;
          frame.image.dispose();
          await repository.updatePage(page);
        } finally {
          codec.dispose();
        }
      }
      return bytes;
    } on Object {
      return null;
    }
  }

  static Widget _geometryCanvas(
    BuildContext context, {
    required Uint8List? sourceImage,
    required MathWorksheetPage? page,
    required MathScratchpadDocument drawing,
    required ValueChanged<MathScratchpadDocument> onChanged,
  }) {
    final ratio = (page?.width ?? 0) > 0 && (page?.height ?? 0) > 0
        ? page!.width! / page.height!
        : 4 / 3;
    final screen = MediaQuery.sizeOf(context);
    final maxWidth = screen.width < 600 ? screen.width * .78 : 440.0;
    final maxHeight = screen.height * .25;
    var width = maxWidth;
    var height = width / ratio;
    if (height > maxHeight) {
      height = maxHeight;
      width = height * ratio;
    }
    return Center(
      child: SizedBox(
        width: width,
        height: height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (sourceImage != null)
              Image.memory(sourceImage, fit: BoxFit.fill),
            FittedBox(
              fit: BoxFit.fill,
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: _geometryDrawingLogicalWidth,
                height: _geometryDrawingLogicalWidth / ratio,
                child: InfiniteScratchCanvas(
                  document: drawing,
                  onChanged: onChanged,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static MathScratchpadDocument _decodeDrawing(String? encoded) {
    if (encoded == null || encoded.isEmpty) {
      return const MathScratchpadDocument.empty();
    }
    try {
      return MathScratchpadDocument.fromJson(jsonDecode(encoded));
    } on Object {
      return const MathScratchpadDocument.empty();
    }
  }

  static String _mistakeType(MathWorksheetQuestionType type) => switch (type) {
    MathWorksheetQuestionType.calculation => 'arithmetic',
    MathWorksheetQuestionType.choice => 'choice',
    MathWorksheetQuestionType.wordProblem => 'llm_word_problem',
    MathWorksheetQuestionType.geometry => 'geometry',
    MathWorksheetQuestionType.other => 'worksheet',
  };

  static String _typeLabel(MathWorksheetQuestionType type) => switch (type) {
    MathWorksheetQuestionType.calculation => '计算题',
    MathWorksheetQuestionType.choice => '选择题',
    MathWorksheetQuestionType.wordProblem => '应用题',
    MathWorksheetQuestionType.geometry => '几何题',
    MathWorksheetQuestionType.other => '其他',
  };

  static bool _canAutoGradeType(MathWorksheetQuestionType type) =>
      type == MathWorksheetQuestionType.calculation ||
      type == MathWorksheetQuestionType.choice ||
      type == MathWorksheetQuestionType.wordProblem;

  static bool _judge(
    MathWorksheetQuestionType type,
    String childAnswer,
    String standardAnswer,
  ) {
    if (childAnswer.trim().isEmpty || standardAnswer.trim().isEmpty) {
      return false;
    }
    if (type == MathWorksheetQuestionType.wordProblem) {
      return childAnswer.trim() == standardAnswer.trim();
    }
    return MathEngine.answersEquivalent(childAnswer, standardAnswer);
  }
}

class _WorksheetQuestionReviewResult {
  const _WorksheetQuestionReviewResult({
    required this.action,
    required this.editedText,
    required this.questionType,
    required this.answerText,
    required this.childAnswer,
    required this.drawing,
  });

  final String action;
  final String editedText;
  final MathWorksheetQuestionType questionType;
  final String answerText;
  final String childAnswer;
  final MathScratchpadDocument drawing;
}

class MathWorksheetQuestionReviewPage extends ConsumerStatefulWidget {
  const MathWorksheetQuestionReviewPage({
    super.key,
    required this.worksheetId,
    required this.questionId,
  });

  final String worksheetId;
  final String questionId;

  @override
  ConsumerState<MathWorksheetQuestionReviewPage> createState() =>
      _MathWorksheetQuestionReviewPageState();
}

class _MathWorksheetQuestionReviewPageState
    extends ConsumerState<MathWorksheetQuestionReviewPage> {
  MathWorksheetQuestion? _question;
  MathWorksheetPage? _sourcePage;
  Uint8List? _sourceImageBytes;
  bool _imageLoading = false;
  late final TextEditingController _textController;
  late final TextEditingController _answerController;
  late final TextEditingController _childAnswerController;
  late final Future<Uint8List?> _sourceImage;
  late MathWorksheetQuestionType _questionType;
  late MathScratchpadDocument _drawing;
  late bool _isEditingQuestionText;

  @override
  void initState() {
    super.initState();
    final question = ref
        .read(mathWorksheetRepositoryProvider)
        .questionById(widget.questionId);
    _question = question?.worksheetId == widget.worksheetId ? question : null;
    _textController = TextEditingController(text: _question?.displayText ?? '');
    _answerController = TextEditingController(text: _question?.answerText ?? '')
      ..addListener(_refresh);
    _childAnswerController = TextEditingController(
      text: _question?.childAnswer ?? '',
    )..addListener(_refresh);
    _questionType = _question?.questionType ?? MathWorksheetQuestionType.other;
    _isEditingQuestionText = _question?.displayText.trim().isEmpty ?? true;
    _drawing = _MathWorksheetDetailPageState._decodeDrawing(
      _question?.drawingJson,
    );
    _sourceImage = _question == null
        ? Future<Uint8List?>.value(null)
        : _loadSourceImage(_question!);
    _imageLoading = _question != null;
    unawaited(
      _sourceImage.then((image) {
        if (!mounted) return;
        setState(() {
          _sourceImageBytes = image;
          _imageLoading = false;
        });
      }),
    );
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<Uint8List?> _loadSourceImage(MathWorksheetQuestion question) async {
    final repository = ref.read(mathWorksheetRepositoryProvider);
    final page = repository.pageById(question.pageId);
    _sourcePage = page;
    if (page == null) return null;
    try {
      final bytes = await repository.images.read(page.imageRelativePath);
      if ((page.width ?? 0) <= 0 || (page.height ?? 0) <= 0) {
        final codec = await ui.instantiateImageCodec(bytes);
        try {
          final frame = await codec.getNextFrame();
          page
            ..width = frame.image.width
            ..height = frame.image.height;
          frame.image.dispose();
          await repository.updatePage(page);
        } finally {
          codec.dispose();
        }
      }
      return bytes;
    } on Object {
      return null;
    }
  }

  void _finish(String action) {
    final question = _question;
    if (question == null) return;
    context.pop(
      _WorksheetQuestionReviewResult(
        action: action,
        editedText: _textController.text,
        questionType: _questionType,
        answerText: _answerController.text,
        childAnswer: _childAnswerController.text,
        drawing: _drawing,
      ),
    );
  }

  Future<void> _showQuestionActions(
    MathWorksheetQuestion question,
    MathWorksheetQuestion? nextQuestion,
  ) async {
    final action = await AppSelectionSheet.show<String>(
      context: context,
      title: '题目操作',
      builder: (sheetContext) => AppTileGroup(
        children: [
          if (!question.isInMistakeBook)
            AppTile(
              icon: Icons.call_split,
              iconColor: Theme.of(sheetContext).colorScheme.primary,
              title: '拆分题目',
              subtitle: '将识别内容拆成多道题目',
              allowTapWithTrailing: true,
              trailing: const SizedBox.shrink(),
              onTap: () => Navigator.pop(sheetContext, 'split'),
            ),
          if (nextQuestion != null &&
              !question.isInMistakeBook &&
              !nextQuestion.isInMistakeBook)
            AppTile(
              icon: Icons.merge_type,
              iconColor: Theme.of(sheetContext).colorScheme.primary,
              title: '合并下一题',
              subtitle: '与下一道题合并',
              allowTapWithTrailing: true,
              trailing: const SizedBox.shrink(),
              onTap: () => Navigator.pop(sheetContext, 'mergeNext'),
            ),
          AppTile(
            icon: Icons.delete_outline,
            iconColor: Theme.of(sheetContext).colorScheme.error,
            title: '删除题目',
            subtitle: '从试卷中移除此题',
            allowTapWithTrailing: true,
            trailing: const SizedBox.shrink(),
            onTap: () => Navigator.pop(sheetContext, 'delete'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'delete') {
      await _confirmDelete();
    } else {
      _finish(action);
    }
  }

  Future<void> _selectQuestionType() async {
    final questionType =
        await AppSelectionSheet.show<MathWorksheetQuestionType>(
          context: context,
          title: '选择题型',
          builder: (sheetContext) =>
              AppTileChoiceGroup<MathWorksheetQuestionType>(
                choices: [
                  for (final type in MathWorksheetQuestionType.values)
                    AppTileChoice(
                      value: type,
                      title: _MathWorksheetDetailPageState._typeLabel(type),
                    ),
                ],
                selectedValue: _questionType,
                onChanged: (value) => Navigator.pop(sheetContext, value),
              ),
        );
    if (questionType != null && mounted) {
      setState(() => _questionType = questionType);
    }
  }

  Future<void> _confirmDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这道题？'),
        content: const Text('会删除试卷中的题目草稿，已保存到错题本的来源记录会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) _finish('delete');
  }

  @override
  void dispose() {
    _textController.dispose();
    _answerController
      ..removeListener(_refresh)
      ..dispose();
    _childAnswerController
      ..removeListener(_refresh)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final question = _question;
    if (question == null) {
      return AppScaffold(
        appBar: AppBar(title: const Text('题目核对')),
        body: const AppEmptyState(
          icon: Icons.assignment_late_outlined,
          title: '题目不存在',
          description: '题目可能已被删除，请返回试卷查看。',
        ),
      );
    }
    final repository = ref.watch(mathWorksheetRepositoryProvider);
    final pageQuestions = repository
        .questionsFor(widget.worksheetId)
        .where((item) => item.pageId == question.pageId)
        .toList();
    final questionIndex = pageQuestions.indexWhere(
      (item) => item.id == question.id,
    );
    final nextQuestion =
        questionIndex >= 0 && questionIndex + 1 < pageQuestions.length
        ? pageQuestions[questionIndex + 1]
        : null;
    final isNewQuestion = question.displayText.trim().isEmpty;
    final theme = Theme.of(context);
    return AppScaffold(
      appBar: AppBar(
        title: Text(
          isNewQuestion
              ? '补录第 ${question.position + 1} 题'
              : '核对第 ${question.position + 1} 题',
        ),
        actions: [
          IconButton(
            tooltip: '更多题目操作',
            onPressed: () => _showQuestionActions(question, nextQuestion),
            icon: const Icon(Icons.more_vert),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(SpacingTokens.md),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: SpacingTokens.sm,
            runSpacing: SpacingTokens.sm,
            children: [
              OutlinedButton.icon(
                onPressed: () => _finish('save'),
                icon: const Icon(Icons.save_outlined),
                label: const Text('保存核对'),
              ),
              if (_childAnswerController.text.trim().isNotEmpty ||
                  !_drawing.isEmpty)
                FilledButton.icon(
                  onPressed: () => _finish('wrong'),
                  icon: const Icon(Icons.playlist_add_check_outlined),
                  label: const Text('保存并加入错题本'),
                ),
              if (_MathWorksheetDetailPageState._canAutoGradeType(
                _questionType,
              ))
                FilledButton.tonalIcon(
                  onPressed:
                      _answerController.text.trim().isEmpty ||
                          _childAnswerController.text.trim().isEmpty
                      ? null
                      : () => _finish('grade'),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: const Text('确认答案并判题'),
                ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            if (_sourceImageBytes != null) ...[
              ColoredCard(
                color: theme.colorScheme.primary,
                padding: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: SizedBox(
                  height: 220,
                  child: Center(
                    child: Image.memory(
                      _sourceImageBytes!,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
            ] else if (_imageLoading)
              ColoredCard(
                color: theme.colorScheme.primary,
                child: const SizedBox(
                  height: 160,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ),
            ColoredCard(
              color: theme.colorScheme.primary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_isEditingQuestionText) ...[
                    TextField(
                      key: const ValueKey('worksheet-question-text'),
                      controller: _textController,
                      minLines: 1,
                      maxLines: 3,
                      decoration: const InputDecoration(labelText: '题目'),
                    ),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton.icon(
                        onPressed: () =>
                            setState(() => _isEditingQuestionText = false),
                        icon: const Icon(Icons.visibility_outlined),
                        label: const Text('预览题目'),
                      ),
                    ),
                  ] else
                    InputDecorator(
                      key: const ValueKey('worksheet-question-preview'),
                      decoration: InputDecoration(
                        labelText: '题目',
                        suffixIcon: IconButton(
                          tooltip: '编辑题目',
                          onPressed: () =>
                              setState(() => _isEditingQuestionText = true),
                          icon: const Icon(Icons.edit_outlined),
                        ),
                      ),
                      child: _textController.text.trim().isEmpty
                          ? const Text('暂未填写题目内容')
                          : OcrMarkdownContent(
                              _textController.text,
                              style: theme.textTheme.bodyMedium,
                              selectable: true,
                            ),
                    ),
                  const SizedBox(height: SpacingTokens.sm),
                  Semantics(
                    button: true,
                    label:
                        '题型，当前为${_MathWorksheetDetailPageState._typeLabel(_questionType)}',
                    child: InkWell(
                      key: const ValueKey('worksheet-question-type'),
                      onTap: _selectQuestionType,
                      child: InputDecorator(
                        decoration: const InputDecoration(
                          labelText: '题型',
                          suffixIcon: Icon(Icons.expand_more),
                        ),
                        child: Text(
                          _MathWorksheetDetailPageState._typeLabel(
                            _questionType,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  TextField(
                    key: const ValueKey('worksheet-standard-answer'),
                    controller: _answerController,
                    keyboardType: TextInputType.text,
                    decoration: const InputDecoration(
                      labelText: '标准答案（确认后才可自动判题）',
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  TextField(
                    key: const ValueKey('worksheet-child-answer'),
                    controller: _childAnswerController,
                    keyboardType: TextInputType.text,
                    decoration: const InputDecoration(labelText: '孩子作答（文字）'),
                  ),
                  if (_questionType == MathWorksheetQuestionType.geometry) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    Text('几何作答（绘图或文字）', style: theme.textTheme.labelLarge),
                    const SizedBox(height: SpacingTokens.xs),
                    _MathWorksheetDetailPageState._geometryCanvas(
                      context,
                      sourceImage: _sourceImageBytes,
                      page: _sourcePage,
                      drawing: _drawing,
                      onChanged: (next) => setState(() => _drawing = next),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _isWorksheetStorageFull(Object? error) =>
    error is MathWorksheetImageStoreException && error.insufficientSpace;

Widget _questionActionButton({
  required String tooltip,
  required VoidCallback? onPressed,
  required IconData icon,
  Color? color,
}) => IconButton(
  tooltip: tooltip,
  onPressed: onPressed,
  padding: EdgeInsets.zero,
  constraints: const BoxConstraints(
    minWidth: SpacingTokens.minTapTarget + SpacingTokens.xs,
    minHeight: SpacingTokens.minTapTarget + SpacingTokens.xs,
  ),
  style: const ButtonStyle(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
  icon: Icon(icon, color: color),
);

String _worksheetImportMessage(Object? error, int added) {
  if (_isWorksheetStorageFull(error)) {
    return added == 0
        ? '本机存储空间不足，已停止导入。请清理设备空间后重试'
        : '本机存储空间不足，已停止导入。已保存 $added 页，请清理空间后继续添加';
  }
  return added == 0 ? '导入失败，请检查图片大小和本机存储空间后重试' : '已保存 $added 页，部分图片未保存，请检查后重试';
}

String _normalizedWorksheetText(String text) {
  final lines = readableOcrMathText(text)
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim().replaceAll(RegExp(r'\s+'), ' '))
      .where((line) => line.isNotEmpty)
      .toList();
  lines.sort();
  return lines.join('\n');
}

class _PageCard extends StatelessWidget {
  static const _imageViewportHeight = 260.0;

  const _PageCard({
    required this.page,
    required this.imageSize,
    required this.imageFuture,
    required this.onRetry,
    required this.onEditQuestion,
    required this.onAnswerQuestion,
    required this.onDeleteQuestion,
    required this.canMoveUp,
    required this.canMoveDown,
    required this.onMoveUp,
    required this.onMoveDown,
    required this.onAddQuestion,
    required this.isEditingRecognizedText,
    required this.recognizedTextController,
    required this.savingRecognizedText,
    required this.onEditRecognizedText,
    required this.onCancelRecognizedTextEdit,
    required this.onSaveRecognizedText,
    required this.onReorderQuestions,
    required this.questions,
  });

  final MathWorksheetPage page;
  final Size? imageSize;
  final Future<Uint8List> imageFuture;
  final VoidCallback onRetry;
  final ValueChanged<MathWorksheetQuestion> onEditQuestion;
  final ValueChanged<MathWorksheetQuestion> onAnswerQuestion;
  final ValueChanged<MathWorksheetQuestion> onDeleteQuestion;
  final bool canMoveUp;
  final bool canMoveDown;
  final VoidCallback onMoveUp;
  final VoidCallback onMoveDown;
  final VoidCallback onAddQuestion;
  final bool isEditingRecognizedText;
  final TextEditingController recognizedTextController;
  final bool savingRecognizedText;
  final VoidCallback onEditRecognizedText;
  final VoidCallback onCancelRecognizedTextEdit;
  final VoidCallback onSaveRecognizedText;
  final Future<void> Function(List<MathWorksheetQuestion>, int, int)
  onReorderQuestions;
  final List<MathWorksheetQuestion> questions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visibleQuestions = questions
        .where(
          (question) =>
              question.displayText.trim().isNotEmpty ||
              question.answerText.trim().isNotEmpty ||
              question.answerConfirmed ||
              question.childAnswer.trim().isNotEmpty ||
              question.drawingJson?.isNotEmpty == true ||
              question.sourceRectJson?.isNotEmpty == true ||
              question.reviewStatus != MathWorksheetReviewStatus.pending ||
              question.isInMistakeBook,
        )
        .toList(growable: false);
    final recognizedTextIsRepresentedByQuestions =
        visibleQuestions.isNotEmpty &&
        _normalizedWorksheetText(page.ocrText) ==
            _normalizedWorksheetText(
              visibleQuestions
                  .map((question) => question.displayText)
                  .join('\n'),
            );
    final canRetry =
        page.status == MathWorksheetPageStatus.failed ||
        page.status == MathWorksheetPageStatus.interrupted ||
        page.status == MathWorksheetPageStatus.recognizing;
    return ColoredCard(
      key: ValueKey('worksheet-page-${page.id}'),
      color: theme.colorScheme.primary,
      padding: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            children: [
              FutureBuilder<Uint8List>(
                future: imageFuture,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return const SizedBox(
                      height: _imageViewportHeight,
                      child: Center(child: Text('原图暂时无法读取')),
                    );
                  }
                  if (!snapshot.hasData) {
                    return const SizedBox(
                      height: _imageViewportHeight,
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  return LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth.isFinite
                          ? constraints.maxWidth
                          : MediaQuery.sizeOf(context).width;
                      final naturalHeight = imageSize == null
                          ? _imageViewportHeight
                          : width * imageSize!.height / imageSize!.width;
                      final imageHeight = naturalHeight.clamp(
                        1.0,
                        _imageViewportHeight,
                      );
                      return Semantics(
                        button: true,
                        label: '第 ${page.position + 1} 页原图，点击查看大图',
                        child: InkWell(
                          onTap: () =>
                              _showImagePreview(context, snapshot.data!),
                          child: SizedBox(
                            width: double.infinity,
                            height: imageHeight,
                            child: Image.memory(
                              snapshot.data!,
                              width: double.infinity,
                              height: imageHeight,
                              fit: BoxFit.contain,
                              filterQuality: FilterQuality.medium,
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
              Positioned(
                top: SpacingTokens.sm,
                left: SpacingTokens.sm,
                right: SpacingTokens.sm,
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ColoredCard(
                          color: theme.colorScheme.surface,
                          backgroundOpacity: .94,
                          paperSurface: false,
                          padding: const EdgeInsets.symmetric(
                            horizontal: SpacingTokens.sm,
                            vertical: SpacingTokens.xs,
                          ),
                          child: Text(
                            '第 ${page.position + 1} 页 · ${_statusText(page.status)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelLarge,
                          ),
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '上移页面',
                          onPressed: canMoveUp ? onMoveUp : null,
                          icon: const Icon(Icons.keyboard_arrow_up),
                        ),
                        IconButton(
                          tooltip: '下移页面',
                          onPressed: canMoveDown ? onMoveDown : null,
                          icon: const Icon(Icons.keyboard_arrow_down),
                        ),
                        IconButton(
                          tooltip: '补录题目',
                          onPressed: onAddQuestion,
                          icon: const Icon(Icons.edit_note_outlined),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (canRetry ||
              page.errorMessage != null ||
              page.ocrText.isNotEmpty ||
              visibleQuestions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(SpacingTokens.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (canRetry || page.errorMessage != null)
                    AppTile(
                      flat: true,
                      iconColor: theme.colorScheme.primary,
                      title: '',
                      subtitle: page.errorMessage ?? '本页尚未完成识别',
                      trailing: canRetry
                          ? IconButton(
                              tooltip: '重试本页',
                              onPressed: onRetry,
                              icon: const Icon(Icons.refresh_outlined),
                            )
                          : const SizedBox.shrink(),
                    ),
                  if (page.ocrText.isNotEmpty &&
                      (!recognizedTextIsRepresentedByQuestions ||
                          isEditingRecognizedText)) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    if (!isEditingRecognizedText)
                      Stack(
                        alignment: AlignmentDirectional.topStart,
                        clipBehavior: Clip.none,
                        children: [
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              end: SpacingTokens.minTapTarget,
                            ),
                            child: OcrMarkdownContent(
                              page.ocrText,
                              style: theme.textTheme.bodyMedium,
                              selectable: true,
                            ),
                          ),
                          PositionedDirectional(
                            top: 0,
                            end: 0,
                            child: Transform.translate(
                              offset: const Offset(0, -SpacingTokens.md),
                              child: IconButton(
                                tooltip: '编辑识别内容',
                                onPressed: onEditRecognizedText,
                                icon: const Icon(Icons.edit_outlined),
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (isEditingRecognizedText) ...[
                      TextField(
                        key: const ValueKey('recognized-text-editor'),
                        controller: recognizedTextController,
                        minLines: 4,
                        maxLines: null,
                        keyboardType: TextInputType.multiline,
                        textAlignVertical: TextAlignVertical.top,
                        decoration: const InputDecoration(
                          hintText: '识别内容',
                          alignLabelWithHint: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: SpacingTokens.sm,
                        children: [
                          TextButton(
                            onPressed: savingRecognizedText
                                ? null
                                : onCancelRecognizedTextEdit,
                            child: const Text('取消'),
                          ),
                          FilledButton.icon(
                            key: const ValueKey('save-recognized-text'),
                            onPressed: savingRecognizedText
                                ? null
                                : onSaveRecognizedText,
                            icon: const Icon(Icons.save_outlined),
                            label: const Text('保存'),
                          ),
                        ],
                      ),
                    ],
                  ],
                  if (visibleQuestions.isNotEmpty) ...[
                    if (!recognizedTextIsRepresentedByQuestions ||
                        isEditingRecognizedText)
                      const SizedBox(height: SpacingTokens.md),
                    ReorderableListView(
                      shrinkWrap: true,
                      primary: false,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      padding: EdgeInsets.zero,
                      onReorderItem: (oldIndex, newIndex) {
                        unawaited(
                          onReorderQuestions(
                            visibleQuestions,
                            oldIndex,
                            newIndex,
                          ),
                        );
                      },
                      children: [
                        for (
                          var index = 0;
                          index < visibleQuestions.length;
                          index++
                        )
                          _questionReorderItem(
                            context,
                            visibleQuestions[index],
                            index,
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _questionReorderItem(
    BuildContext context,
    MathWorksheetQuestion question,
    int index,
  ) {
    final theme = Theme.of(context);
    return AppTile(
      key: ValueKey('worksheet-question-${question.id}'),
      flat: true,
      flatLeadingEdgeAligned: true,
      flatTrailingEdgeAligned: true,
      leading: ReorderableDelayedDragStartListener(
        key: ValueKey('worksheet-question-drag-${question.id}'),
        index: index,
        child: SizedBox(
          width: SpacingTokens.navigationArrowSize,
          height: SpacingTokens.minTapTarget,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Transform.translate(
              offset: Offset(
                Directionality.of(context) == TextDirection.rtl
                    ? SpacingTokens.xs
                    : -SpacingTokens.xs,
                0,
              ),
              child: Icon(
                Icons.drag_indicator,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ),
      leadingGap: SpacingTokens.xs,
      iconColor: theme.colorScheme.primary,
      title: question.displayText.isEmpty ? '待补录题目' : '',
      titleContent: question.displayText.isEmpty
          ? null
          : OcrMarkdownContent(
              question.displayText,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
      subtitle: switch (question.reviewStatus) {
        MathWorksheetReviewStatus.pendingManualReview => '已作答，等待家长核对',
        MathWorksheetReviewStatus.manuallyCorrect => '已核对正确',
        MathWorksheetReviewStatus.manuallyWrong
            when question.hasChildResponse =>
          '需订正',
        _ => question.answerConfirmed ? '答案已确认，可以开始作答' : '答案待家长确认',
      },
      onTap: () => onAnswerQuestion(question),
      allowTapWithTrailing: true,
      trailing: Transform.translate(
        offset: const Offset(SpacingTokens.xs, 0),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _questionActionButton(
              tooltip: '家长核对',
              onPressed: () => onEditQuestion(question),
              icon: Icons.edit_outlined,
            ),
            _questionActionButton(
              tooltip: '删除题目',
              onPressed: () => onDeleteQuestion(question),
              icon: Icons.delete_outline,
              color: theme.colorScheme.error,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showImagePreview(BuildContext context, Uint8List bytes) {
    return showDialog<void>(
      context: context,
      barrierColor: Theme.of(context).colorScheme.scrim.withValues(alpha: .88),
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final size = MediaQuery.sizeOf(dialogContext);
        return Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(SpacingTokens.sm),
          child: SizedBox(
            width: size.width,
            height: size.height * .9,
            child: Stack(
              children: [
                InteractiveViewer(
                  minScale: 1,
                  maxScale: 4,
                  child: SizedBox(
                    width: double.infinity,
                    height: double.infinity,
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  ),
                ),
                Positioned(
                  top: SpacingTokens.sm,
                  right: SpacingTokens.sm,
                  child: ColoredCard(
                    color: theme.colorScheme.surface,
                    backgroundOpacity: .94,
                    paperSurface: false,
                    padding: EdgeInsets.zero,
                    child: IconButton(
                      tooltip: '关闭大图',
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      icon: const Icon(Icons.close),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _statusText(MathWorksheetPageStatus status) => switch (status) {
    MathWorksheetPageStatus.pending => '待处理',
    MathWorksheetPageStatus.recognizing => '识别中',
    MathWorksheetPageStatus.completed => '已完成',
    MathWorksheetPageStatus.failed => '失败',
    MathWorksheetPageStatus.interrupted => '已中断',
  };
}
