// lib/features/textbook/widgets/textbook_cache_manager_sheet.dart
//
// 层级：features/textbook/widgets（单本书的缓存管理）
// 职责：列出这本书在本机保存了什么、各占多少空间，并允许逐项清理可重建数据。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/textbook_file_service.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/utils/format_bytes.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';
import 'package:poemath/features/textbook/providers/math_textbook_providers.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_audio.dart';

Future<void> showTextbookCacheSheet(BuildContext context, Textbook book) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => TextbookCacheSheet(book: book),
  );
}

/// 一本教材的存储清单。
///
/// 原书只展示不清理（需要重新导入/下载）；课程内容（读一读/认一认/
/// 写一写）可删除，但不能自动重建，确认框里会明确提醒；其余派生缓存
/// 随时可重建。
class TextbookCacheSheet extends ConsumerStatefulWidget {
  const TextbookCacheSheet({super.key, required this.book});

  final Textbook book;

  @override
  ConsumerState<TextbookCacheSheet> createState() => _TextbookCacheSheetState();
}

class _TextbookCacheSheetState extends ConsumerState<TextbookCacheSheet> {
  TextbookStorageUsage? _usage;
  bool _loading = true;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final usage = await ref
          .read(textbookFileServiceProvider)
          .storageUsage(widget.book);
      if (!mounted) return;
      setState(() {
        _usage = usage;
        _loading = false;
        _failed = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  Future<bool> _confirm(
    String label, {
    String? warning,
    bool danger = false,
  }) async {
    final verb = danger ? '删除' : '清理';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('$verb$label？'),
        content: Text(warning ?? '清理后再次用到会重新生成，不影响原书、课程内容与学习进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(dialog).colorScheme.error,
                    foregroundColor: Theme.of(dialog).colorScheme.onError,
                  )
                : null,
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(verb),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _clear(
    String label,
    Future<void> Function() action, {
    String? warning,
    bool danger = false,
  }) async {
    if (_busy || !await _confirm(label, warning: warning, danger: danger)) {
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      assertParentAccess(context);
      await action();
      if (!mounted) return;
      AppFeedback.show(
        context,
        danger ? '已删除$label' : '已清理$label',
        kind: AppFeedbackKind.success,
      );
      await _load();
    } on Object {
      if (!mounted) return;
      AppFeedback.show(
        context,
        danger ? '删除失败，请稍后重试' : '清理失败，请稍后重试',
        kind: AppFeedbackKind.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 删除本书：连同书目、阅读位置与学习进度一并清除，不可恢复。
  ///
  /// 顺序：进度 → 课程 → 原书文件与缓存 → 书目登记。书目登记最后删，
  /// 中途失败时本书仍在列表中可重试，不会产生「幽灵书」。
  Future<void> _deleteBook() async {
    if (_busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('删除本书？'),
        content: const Text(
          '将一并删除：\n'
          '· 原书 PDF 及其封面、目录缓存\n'
          '· 朗读音频\n'
          '· 课程内容（含待确认差异与审核记录）\n'
          '· 书目登记\n'
          '· 全部档案的阅读位置\n'
          '· 全部档案的认一认、写一写、习题与数学教材进度\n'
          '· 数学教材作答、家长核对和本书练习草稿\n'
          '· 本书英语进度、练习草稿与全部档案的跟读录音\n\n'
          '学习进度删除后不可恢复；重新导入同一 PDF 将从零开始。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialog).colorScheme.error,
              foregroundColor: Theme.of(dialog).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('删除本书'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final id = widget.book.pdfSha256;
    setState(() => _busy = true);
    try {
      assertParentAccess(context);
      final mathCourses = ref.read(mathTextbookRepositoryProvider);
      final englishGeneration = ref.read(englishGenerationProvider.notifier);
      englishGeneration.pause(id);
      await englishGeneration.drain();
      if (!mounted) return;
      assertParentAccess(context);
      if (widget.book.subject == TextbookSubject.english) {
        await ref.read(englishAudioProvider(englishAudioKey(id))).stop();
        await ref
            .read(englishRecordingStoreProvider)
            .deleteBook(id, () => assertParentAccess(context));
        await ref
            .read(englishCourseRepositoryProvider)
            .clear(widget.book, check: () => assertParentAccess(context));
      }
      mathCourses.invalidate(id);
      await ref.read(mathTextbookGenerationProvider.notifier).stop(id);
      await mathCourses.drain();
      if (!mounted) return;
      assertParentAccess(context);
      await ref
          .read(textbookProgressCleanupProvider)
          .deleteBookProgress(id); // 1. 学习进度（可先删，重导入后从零开始）
      if (!mounted) return;
      assertParentAccess(context);
      await ref
          .read(textbookCourseRepositoryProvider)
          .clear(widget.book); // 2. 课程数据
      if (!mounted) return;
      assertParentAccess(context);
      await ref.read(mathTextbookRepositoryProvider).clear(widget.book);
      if (!mounted) return;
      assertParentAccess(context);
      await ref.read(textbookFileServiceProvider).removePdf(id); // 3. 原书与派生缓存
      if (!mounted) return;
      assertParentAccess(context);
      await ref.read(textbookRepositoryProvider).delete(id); // 4. 书目与阅读位置
      if (!mounted) return;
      // 先关闭 sheet 再失效 provider，否则 sheet 会因 provider 失效重建。
      Navigator.of(context).pop();
      ref.invalidate(textbookLocalListProvider);
      ref.invalidate(textbookPathProvider(id));
      ref.invalidate(textbookCourseProvider(id));
      ref.invalidate(textbookCourseDocumentProvider(id));
      ref.invalidate(mathTextbookCourseProvider(id));
      ref.invalidate(mathTextbookLearningRepositoryProvider(id));
      ref.invalidate(mathTextbookProgressProvider(id));
      ref.invalidate(englishCourseProvider(id));
      ref.invalidate(englishProgressProvider(id));
    } on Object {
      if (!mounted) return;
      AppFeedback.show(
        context,
        '删除失败，已删除的部分不会恢复，请稍后重试',
        kind: AppFeedbackKind.warning,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _row({
    required Key key,
    Key? deleteKey,
    String? deleteTooltip,
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onDelete,
  }) {
    final theme = Theme.of(context);
    return AppTile(
      key: key,
      icon: icon,
      iconColor: theme.colorScheme.primary,
      title: title,
      subtitle: subtitle,
      subtitleMaxLines: 2,
      trailing: onDelete == null
          ? Icon(
              Icons.shield_outlined,
              size: SpacingTokens.md,
              color: theme.colorScheme.onSurfaceVariant,
            )
          : Tooltip(
              key: deleteKey,
              message: deleteTooltip ?? '清理$title',
              child: GestureDetector(
                onTap: _busy ? null : onDelete,
                behavior: HitTestBehavior.opaque,
                child: SizedBox(
                  width: SpacingTokens.minTapTarget,
                  height: SpacingTokens.minTapTarget,
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Icon(
                      Icons.delete_outline,
                      size: SpacingTokens.md,
                      color: _busy
                          ? theme.disabledColor
                          : theme.colorScheme.error,
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final usage = _usage;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            SpacingTokens.md,
            0,
            SpacingTokens.md,
            SpacingTokens.md,
          ),
          child: Column(
            key: const ValueKey('textbook-cache-sheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.book.title,
                key: const ValueKey('cache-book-title'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: SpacingTokens.xs),
              Text(
                '缓存管理',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(SpacingTokens.md),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_failed || usage == null)
                const AppEmptyState(
                  key: ValueKey('cache-failed'),
                  icon: Icons.error_outline,
                  title: '缓存统计失败',
                  description: '请稍后重试。',
                  padding: EdgeInsets.all(SpacingTokens.md),
                )
              else ...[
                ColoredCard(
                  color: theme.colorScheme.primary,
                  child: Row(
                    children: [
                      Text(
                        usage.hasDerived ? '可清理缓存' : '缓存合计',
                        style: theme.textTheme.bodyMedium,
                      ),
                      const Spacer(),
                      Text(
                        formatBytes(usage.derivedBytes),
                        key: const ValueKey('cache-derived-total'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!usage.hasDerived)
                  const AppEmptyState(
                    key: ValueKey('cache-empty'),
                    icon: Icons.cleaning_services_outlined,
                    title: '暂无缓存',
                    description: '目录、学习配图、封面和朗读音频会在使用时自动生成。',
                    padding: EdgeInsets.all(SpacingTokens.md),
                  ),
                const SizedBox(height: SpacingTokens.sm),
                _row(
                  key: const ValueKey('cache-row-pdf'),
                  icon: Icons.picture_as_pdf_outlined,
                  title: '原书 PDF',
                  subtitle: usage.pdfBytes > 0
                      ? '${formatBytes(usage.pdfBytes)} · 阅读必需'
                      : '未保存',
                ),
                const SizedBox(height: SpacingTokens.sm),
                _row(
                  key: const ValueKey('cache-row-cover'),
                  deleteKey: const ValueKey('cache-delete-cover'),
                  icon: Icons.image_outlined,
                  title: '封面',
                  subtitle: usage.coverBytes > 0
                      ? '${formatBytes(usage.coverBytes)} · 可重新生成'
                      : '未生成',
                  onDelete: () => _clear(
                    '封面',
                    () => ref
                        .read(textbookFileServiceProvider)
                        .clearCover(widget.book),
                  ),
                ),
                const SizedBox(height: SpacingTokens.sm),
                _row(
                  key: const ValueKey('cache-row-content'),
                  deleteKey: const ValueKey('cache-delete-content'),
                  icon: Icons.toc_outlined,
                  title: '目录与提取内容',
                  subtitle: usage.contentFiles > 0
                      ? '${usage.contentFiles} 个文件 · '
                            '${formatBytes(usage.contentBytes)} · 含文字与学习配图，可重新生成'
                      : '未生成',
                  onDelete: () => _clear(
                    '目录与提取内容',
                    () => ref
                        .read(textbookFileServiceProvider)
                        .clearExtractedContent(widget.book),
                  ),
                ),
                const SizedBox(height: SpacingTokens.sm),
                _row(
                  key: const ValueKey('cache-row-audio'),
                  deleteKey: const ValueKey('cache-delete-audio'),
                  icon: Icons.graphic_eq_outlined,
                  title: '朗读音频（句子/字/词）',
                  subtitle: usage.audioFiles > 0
                      ? '${usage.audioFiles} 段 · '
                            '${formatBytes(usage.audioBytes)} · 可重新生成'
                      : '未生成',
                  onDelete: () => _clear(
                    '朗读音频',
                    () => ref
                        .read(textbookFileServiceProvider)
                        .clearNarration(widget.book),
                  ),
                ),
                const SizedBox(height: SpacingTokens.sm),
                _row(
                  key: const ValueKey('cache-row-course'),
                  deleteKey: const ValueKey('cache-delete-course'),
                  deleteTooltip: '删除课程内容',
                  icon: Icons.school_outlined,
                  title: '课程内容',
                  subtitle: usage.courseBytes > 0
                      ? '${formatBytes(usage.courseBytes)} · '
                            '已整理的学习内容，删除后需重新整理核对'
                      : '未生成',
                  onDelete: () => _clear(
                    '课程内容',
                    () async {
                      if (widget.book.subject == TextbookSubject.english) {
                        final generation = ref.read(
                          englishGenerationProvider.notifier,
                        );
                        generation.pause(widget.book.pdfSha256);
                        await generation.drain();
                        if (!context.mounted) return;
                        assertParentAccess(context);
                        await ref
                            .read(englishCourseRepositoryProvider)
                            .clear(
                              widget.book,
                              check: () => assertParentAccess(context),
                            );
                        ref.invalidate(
                          englishCourseProvider(widget.book.pdfSha256),
                        );
                        return;
                      }
                      await ref
                          .read(textbookCourseRepositoryProvider)
                          .clear(widget.book);
                      ref.invalidate(
                        textbookCourseProvider(widget.book.pdfSha256),
                      );
                      ref.invalidate(
                        textbookCourseDocumentProvider(widget.book.pdfSha256),
                      );
                    },
                    warning: '将删除已整理的内容、人工改稿与核对记录，删除后不会自动恢复，需要重新整理核对后才能学习。原书、学习历史和已保存的跟读录音会保留。',
                    danger: true,
                  ),
                ),
                const SizedBox(height: SpacingTokens.md),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('cache-clear-all'),
                        onPressed: _busy || !usage.hasDerived
                            ? null
                            : () => _clear(
                                '全部缓存',
                                () => ref
                                    .read(textbookFileServiceProvider)
                                    .clearDerived(widget.book),
                              ),
                        icon: const Icon(Icons.delete_sweep_outlined),
                        label: const Text('清理全部缓存'),
                      ),
                    ),
                    const SizedBox(width: SpacingTokens.sm),
                    Builder(
                      builder: (context) {
                        final id = widget.book.pdfSha256;
                        final generationBusy =
                            (ref
                                    .watch(textbookGenerationProvider)[id]
                                    ?.running ??
                                false) ||
                            (ref
                                    .watch(mathTextbookGenerationProvider)[id]
                                    ?.running ??
                                false);
                        final downloading =
                            ref.watch(textbookDownloadsProvider)[id]?.active ??
                            false;
                        final blocked = generationBusy || downloading;
                        final englishBusy =
                            ref.watch(englishGenerationProvider)[id]?.running ??
                            false;
                        final button = OutlinedButton.icon(
                          key: const ValueKey('cache-delete-book'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: theme.colorScheme.error,
                            side: BorderSide(color: theme.colorScheme.error),
                          ),
                          onPressed: _busy || blocked || englishBusy
                              ? null
                              : _deleteBook,
                          icon: const Icon(Icons.delete_forever_outlined),
                          label: const Text('删除本书'),
                        );
                        if (!blocked) return button;
                        return Tooltip(
                          message: generationBusy
                              ? '课程整理进行中，请稍后再试'
                              : '下载进行中，请稍后再试',
                          child: button,
                        );
                      },
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
