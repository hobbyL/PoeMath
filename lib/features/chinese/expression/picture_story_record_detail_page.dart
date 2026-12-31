import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/routing/page_transitions.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/features/chinese/expression/picture_story_review_page.dart';
import 'package:poemath/features/chinese/expression/providers/picture_story_providers.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_image_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_takes_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_history_prompt_card.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_scene_scaffold.dart';

/// 查看一次已完成练习；只有主动进入重评页后才允许修改表达。
class PictureStoryRecordDetailPage extends ConsumerStatefulWidget {
  const PictureStoryRecordDetailPage({super.key, required this.recordId});

  final String recordId;

  @override
  ConsumerState<PictureStoryRecordDetailPage> createState() =>
      _PictureStoryRecordDetailPageState();
}

class _PictureStoryRecordDetailPageState
    extends ConsumerState<PictureStoryRecordDetailPage>
    with WidgetsBindingObserver {
  final _player = AudioPlayer();
  late final int _profileRevision;
  late final StreamSubscription<String> _profileChanges;
  late final StreamSubscription<void> _playbackComplete;
  String? _playing;
  int _playRequest = 0;
  bool? _showPrompt;

  bool get _sameProfile => _profileRevision == ProfileScope.revision;

  @override
  void initState() {
    super.initState();
    _profileRevision = ProfileScope.revision;
    WidgetsBinding.instance.addObserver(this);
    _profileChanges = ProfileScope.changes.listen((_) {
      unawaited(_stopPlayback());
    });
    _playbackComplete = _player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _playing = null);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(_stopPlayback());
  }

  @override
  void dispose() {
    _playRequest++;
    WidgetsBinding.instance.removeObserver(this);
    _profileChanges.cancel();
    _playbackComplete.cancel();
    _player.dispose();
    super.dispose();
  }

  Future<void> _stopPlayback() async {
    _playRequest++;
    if (mounted) setState(() => _playing = null);
    await _player.stop();
  }

  Future<void> _play(PictureStorySegment segment) async {
    if (!_sameProfile) return;
    if (_playing == segment.id) {
      await _stopPlayback();
      return;
    }
    final request = ++_playRequest;
    setState(() => _playing = null);
    try {
      await _player.stop();
      if (!mounted || request != _playRequest) return;
      final exists = await File(segment.audioPath).exists();
      if (!mounted || request != _playRequest) return;
      if (!exists) throw const FileSystemException('录音文件不存在');
      setState(() => _playing = segment.id);
      await _player.play(DeviceFileSource(segment.audioPath));
    } on Object {
      if (!mounted || request != _playRequest) return;
      setState(() => _playing = null);
      AppFeedback.show(
        context,
        '这段录音暂时无法播放，表达文字仍保留。',
        kind: AppFeedbackKind.error,
      );
    }
  }

  Future<void> _edit(PictureStoryPracticeRecord record) async {
    await _stopPlayback();
    if (!mounted || !_sameProfile) return;
    await Navigator.of(context).push(
      fadeSlideRoute<void>(
        builder: (_) => PictureStoryReviewPage(recordId: record.id),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final records = ref.watch(pictureStoryHistoryProvider);
    final record = _sameProfile
        ? records.where((item) => item.id == widget.recordId).firstOrNull
        : null;
    PictureStoryPrompt? prompt;
    if (record != null) {
      try {
        prompt = ref.watch(
          pictureStoryPromptVersionProvider((
            id: record.promptId,
            version: record.promptVersion,
          )),
        );
      } on Object {
        // 原题缺失时仍保留该次表达、点评与录音。
      }
    }
    final showPrompt = _showPrompt ?? prompt != null;
    final togglePrompt = record == null
        ? null
        : IconButton(
            tooltip: showPrompt ? '隐藏题目' : '查看题目',
            isSelected: showPrompt,
            icon: const Icon(Icons.image_outlined),
            selectedIcon: const Icon(Icons.image),
            onPressed: () => setState(() => _showPrompt = !showPrompt),
          );
    final reviewAction = record == null ? null : _reviewAction(context, record);
    final content = record == null
        ? const <Widget>[]
        : _recordContent(context, record, prompt, showPrompt: showPrompt);
    if (showPrompt && prompt != null && record != null) {
      if (MediaQuery.orientationOf(context) == Orientation.landscape) {
        return _landscapePromptDetail(
          record: record,
          prompt: prompt,
          togglePrompt: togglePrompt!,
          reviewAction: reviewAction,
        );
      }
      return PictureStorySceneScaffold(
        image: prompt.image,
        semanticLabel: '练习详情：${prompt.title}',
        actions: [togglePrompt!],
        bottomNavigationBar: reviewAction,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: content,
        ),
      );
    }
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(
        title: const Text('练习详情'),
        actions: [if (togglePrompt != null) togglePrompt],
      ),
      bottomNavigationBar: reviewAction,
      body: record == null
          ? AppEmptyState(
              icon: Icons.history_outlined,
              title: '暂时无法打开这次练习',
              description: _sameProfile
                  ? '记录不存在或尚未完成，请返回练习记录。'
                  : '孩子档案已切换，请返回重新打开记录。',
            )
          : SafeArea(
              top: false,
              bottom: false,
              child: ListView(
                // 展开题图使用独立滚动区域，收起后回到原先阅读位置。
                key: PageStorageKey('record-expression-${record.id}'),
                padding: const EdgeInsets.all(SpacingTokens.md),
                children: content,
              ),
            ),
    );
  }

  Widget _landscapePromptDetail({
    required PictureStoryPracticeRecord record,
    required PictureStoryPrompt prompt,
    required Widget togglePrompt,
    required Widget? reviewAction,
  }) {
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(title: const Text('练习详情'), actions: [togglePrompt]),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.all(SpacingTokens.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height: MediaQuery.sizeOf(context).height * .55,
                      child: _pinnedPromptImage(prompt),
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    Expanded(
                      child: ListView(
                        key: PageStorageKey(
                          'record-expression-prompt-${record.id}',
                        ),
                        padding: EdgeInsets.zero,
                        children: [
                          PictureStoryHistoryPromptCard(
                            prompt: prompt,
                            showImage: false,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const VerticalDivider(width: SpacingTokens.md),
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: ListView(
                      key: PageStorageKey(
                        'record-expression-answers-${record.id}',
                      ),
                      padding: const EdgeInsets.all(SpacingTokens.md),
                      children: _recordAnswerContent(
                        context,
                        record,
                        prompt,
                        collapsibleSegments: true,
                      ),
                    ),
                  ),
                  if (reviewAction != null) reviewAction,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pinnedPromptImage(PictureStoryPrompt prompt) {
    final theme = Theme.of(context);
    return ColoredCard(
      color: theme.colorScheme.primary,
      padding: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            child: IgnorePointer(
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: SpacingTokens.imageBackdropBlur,
                  sigmaY: SpacingTokens.imageBackdropBlur,
                  tileMode: TileMode.clamp,
                ),
                child: PictureStoryImageView(
                  image: prompt.image,
                  preview: true,
                  fit: BoxFit.cover,
                  borderRadius: BorderRadius.zero,
                ),
              ),
            ),
          ),
          Center(child: PictureStoryImageView(image: prompt.image)),
        ],
      ),
    );
  }

  Widget _reviewAction(
    BuildContext context,
    PictureStoryPracticeRecord record,
  ) {
    final theme = Theme.of(context);
    final actionButtonStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, SpacingTokens.minTapTarget),
      padding: const EdgeInsets.symmetric(
        horizontal: SpacingTokens.sm,
        vertical: SpacingTokens.sm,
      ),
    );
    return SafeArea(
      top: false,
      child: Align(
        heightFactor: 1,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            SpacingTokens.md,
            SpacingTokens.sm,
            SpacingTokens.md,
            SpacingTokens.md,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (record.revisionDraft != null) ...[
                Text(
                  '有尚未点评的修改',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: SpacingTokens.sm),
              ],
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: actionButtonStyle,
                        onPressed: !_sameProfile
                            ? null
                            : () async {
                                await _stopPlayback();
                                if (!context.mounted || !_sameProfile) return;
                                await context.push(
                                  AppRoutes.pictureStoryPracticeOf(
                                    record.promptId,
                                    recordId: record.id,
                                  ),
                                );
                              },
                        icon: const Icon(Icons.mic_none_outlined),
                        label: Text(
                          record.retellingDraftJson == null
                              ? '再讲一遍'
                              : '继续未完成的重讲',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                    const SizedBox(width: SpacingTokens.sm),
                    Expanded(
                      child: FilledButton.icon(
                        style: actionButtonStyle,
                        onPressed: () => _edit(record),
                        icon: const Icon(Icons.edit_outlined),
                        label: Text(
                          record.retellingStateJson == null
                              ? '修改表达并重新点评'
                              : '修改最新一遍并重新点评',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _recordContent(
    BuildContext context,
    PictureStoryPracticeRecord record,
    PictureStoryPrompt? prompt, {
    required bool showPrompt,
  }) {
    return [
      if (showPrompt) ...[
        PictureStoryHistoryPromptCard(prompt: prompt, showImage: false),
        const SizedBox(height: SpacingTokens.lg),
      ],
      ..._recordAnswerContent(context, record, prompt),
    ];
  }

  List<Widget> _recordAnswerContent(
    BuildContext context,
    PictureStoryPracticeRecord record,
    PictureStoryPrompt? prompt, {
    bool collapsibleSegments = false,
  }) {
    return [
      _expressionHeading(context, record.startedAt),
      const SizedBox(height: SpacingTokens.md),
      if (prompt == null) ...[
        const Text('原题版本暂时无法读取，表达与录音记录仍保留。'),
        const SizedBox(height: SpacingTokens.sm),
      ],
      PictureStoryTakesView(
        record: record,
        playingId: _playing,
        collapsibleSegments: collapsibleSegments,
        questionTitles: prompt?.questions,
        onPlay: (segment) => _play(segment),
        onSelectionChanged: () => unawaited(_stopPlayback()),
      ),
    ];
  }

  Widget _expressionHeading(BuildContext context, DateTime startedAt) {
    final theme = Theme.of(context);
    final date = pictureStoryHistoryDate(startedAt);
    final titleStyle = theme.textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.w600,
    );
    final dateStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        double textWidth(String text, TextStyle? style) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width;
        }

        final title = Text('我的表达', style: titleStyle);
        final time = Text(date, textAlign: TextAlign.end, style: dateStyle);
        if (textWidth('我的表达', titleStyle) +
                textWidth(date, dateStyle) +
                SpacingTokens.md >
            constraints.maxWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              title,
              const SizedBox(height: SpacingTokens.xs),
              time,
            ],
          );
        }
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [title, time],
        );
      },
    );
  }
}
