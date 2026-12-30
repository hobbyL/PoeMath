import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_achievement_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_feedback.dart';

/// 完成页与历史详情共用口述选择、比较和每遍原话/点评。
class PictureStoryTakesView extends StatefulWidget {
  const PictureStoryTakesView({
    super.key,
    required this.record,
    required this.playingId,
    required this.onPlay,
    required this.onSelectionChanged,
    this.collapsibleSegments = false,
    this.questionTitles,
  });

  final PictureStoryPracticeRecord record;
  final String? playingId;
  final ValueChanged<PictureStorySegment> onPlay;
  final VoidCallback onSelectionChanged;
  final bool collapsibleSegments;

  /// 按片段保存的问题编号对应的题目文本。
  ///
  /// 旧记录可能没有问题编号，找不到对应题目时使用“自由讲述”。
  final List<String>? questionTitles;

  @override
  State<PictureStoryTakesView> createState() => _PictureStoryTakesViewState();
}

class _PictureStoryTakesViewState extends State<PictureStoryTakesView> {
  static const _freeNarrationGroupId = 'free-narration';

  int? _selected;
  int? _previous;
  bool _comparing = false;
  String? _expandedAnswerSectionId;
  String? _defaultExpansionKey;
  final String _answerStorageScope = UniqueKey().toString();
  final Map<String, ExpansibleController> _answerControllers = {};

  @override
  void didUpdateWidget(PictureStoryTakesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.currentTake.id != widget.record.currentTake.id) {
      _selected = null;
      _previous = null;
      _expandedAnswerSectionId = null;
      _defaultExpansionKey = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _collapseAnswerSections();
      });
    }
  }

  @override
  void dispose() {
    for (final controller in _answerControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    List<PictureStoryTake> takes;
    try {
      takes = widget.record.takes;
    } on Object {
      return const Text('口述版本暂时无法读取，请保留记录并稍后重试。');
    }
    final selected = (_selected ?? takes.length - 1).clamp(0, takes.length - 1);
    final previous = (_previous ?? (selected > 0 ? selected - 1 : 1)).clamp(
      0,
      takes.length - 1,
    );
    void change(VoidCallback update) {
      _collapseAnswerSections();
      widget.onSelectionChanged();
      setState(update);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (takes.length > 1) ...[
          Wrap(
            spacing: SpacingTokens.sm,
            runSpacing: SpacingTokens.xs,
            children: [
              for (var i = 0; i < takes.length; i++)
                ChoiceChip(
                  label: Text('第 ${i + 1} 遍'),
                  selected: i == selected,
                  onSelected: (_) => change(() {
                    _selected = i;
                    if (previous == i) _previous = i == 0 ? 1 : i - 1;
                  }),
                ),
            ],
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              icon: Icon(_comparing ? Icons.unfold_less : Icons.compare_arrows),
              label: Text(_comparing ? '收起对比' : '比较两遍表达'),
              onPressed: () => change(() => _comparing = !_comparing),
            ),
          ),
          if (_comparing) ...[
            Text('和哪一遍比较', style: Theme.of(context).textTheme.labelLarge),
            Wrap(
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.xs,
              children: [
                for (var i = 0; i < takes.length; i++)
                  if (i != selected)
                    ChoiceChip(
                      label: Text('对比第 ${i + 1} 遍'),
                      selected: previous == i,
                      onSelected: (_) => change(() => _previous = i),
                    ),
              ],
            ),
            const SizedBox(height: SpacingTokens.md),
          ],
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final current = _take(
              context,
              takes[selected],
              selected,
              takes.length > 1,
            );
            if (!_comparing || takes.length == 1) return current;
            final prior = _take(context, takes[previous], previous, true);
            return constraints.maxWidth >= ResponsiveLayout.wideBreakpoint
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: prior),
                      const SizedBox(width: SpacingTokens.lg),
                      Expanded(child: current),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      prior,
                      const Divider(height: SpacingTokens.xl),
                      current,
                    ],
                  );
          },
        ),
      ],
    );
  }

  void _collapseAnswerSections() {
    _expandedAnswerSectionId = null;
    for (final controller in _answerControllers.values) {
      if (controller.isExpanded) controller.collapse();
    }
  }

  void _answerSectionExpansionChanged(String id, bool expanded) {
    if (expanded) {
      setState(() => _expandedAnswerSectionId = id);
      for (final entry in _answerControllers.entries) {
        if (entry.key != id && entry.value.isExpanded) {
          entry.value.collapse();
        }
      }
      return;
    }
    if (_expandedAnswerSectionId == id) {
      setState(() => _expandedAnswerSectionId = null);
    }
  }

  Widget _take(
    BuildContext context,
    PictureStoryTake take,
    int index,
    bool heading,
  ) {
    final theme = Theme.of(context);
    final answerBodyStyle = _answerBodyStyle(context);
    final rawRevisions = jsonDecode(take.revisionsJson) as List;
    if (widget.collapsibleSegments) _scheduleDefaultExpansion(take);
    return Column(
      key: ValueKey('picture-story-take-${take.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (heading) ...[
          Text('第 ${index + 1} 遍表达', style: theme.textTheme.titleMedium),
          const SizedBox(height: SpacingTokens.sm),
        ],
        if (widget.collapsibleSegments) ...[
          if (rawRevisions.isNotEmpty) ...[
            Text('文字已修改，录音保留这一遍最初的口述。', style: theme.textTheme.bodySmall),
            const SizedBox(height: SpacingTokens.xs),
          ],
          _collapsibleAnswers(context, take),
        ] else ...[
          Text(
            take.answerText.isEmpty ? '本次未保存表达文字' : take.answerText,
            style: theme.textTheme.bodyLarge,
          ),
          if (rawRevisions.isNotEmpty) ...[
            const SizedBox(height: SpacingTokens.xs),
            Text('文字已修改，录音保留这一遍最初的口述。', style: theme.textTheme.bodySmall),
          ],
          if (take.segments.isNotEmpty) ...[
            const SizedBox(height: SpacingTokens.sm),
            for (final (i, segment) in take.segments.indexed)
              _segmentAudioTile(segment, i),
          ],
        ],
        PictureStoryAchievementView(feedbackJson: take.feedbackJson),
        PictureStoryFeedback(
          feedbackJson: take.feedbackJson,
          legacyHeading: '点评',
          separated: true,
        ),
        if (rawRevisions.length > 1)
          Material(
            type: MaterialType.transparency,
            child: ExpansionTile(
              key: PageStorageKey(
                'picture-story-revisions-${widget.record.id}-${take.id}',
              ),
              tilePadding: EdgeInsets.zero,
              title: const Text('这一遍的文字修改记录'),
              children: [
                for (final raw in rawRevisions.take(rawRevisions.length - 1))
                  Builder(
                    builder: (context) {
                      final revision = PictureStoryAnswerRevision.fromJson(raw);
                      return Padding(
                        padding: const EdgeInsets.only(
                          bottom: SpacingTokens.md,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(revision.answer, style: answerBodyStyle),
                            PictureStoryAchievementView(
                              feedbackJson: revision.feedbackJson,
                            ),
                            PictureStoryFeedback(
                              feedbackJson: revision.feedbackJson,
                            ),
                          ],
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _collapsibleAnswers(BuildContext context, PictureStoryTake take) {
    final answerBodyStyle = _answerBodyStyle(context);
    final segments = take.segments;
    final reconstructedAnswer = segments
        .map((segment) => segment.answerText.trim())
        .where((answer) => answer.isNotEmpty)
        .join('\n');
    final canShowSegmentAnswers =
        segments.isNotEmpty && reconstructedAnswer == take.answerText;
    if (canShowSegmentAnswers) {
      final segmentIndexes = {
        for (final (index, segment) in segments.indexed) segment.id: index,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final group in _segmentGroups(segments))
            _answerExpansion(
              id: '${take.id}-${group.id}',
              title: _segmentQuestionTitle(group.segments.first),
              children: [
                for (final (index, segment) in group.segments.indexed) ...[
                  Text(
                    segment.answerText.trim().isEmpty
                        ? '本段未保存表达文字'
                        : segment.answerText.trim(),
                    style: answerBodyStyle,
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  _segmentAudioTile(segment, segmentIndexes[segment.id]!),
                  if (index < group.segments.length - 1)
                    const Divider(height: SpacingTokens.md),
                ],
              ],
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _answerExpansion(
          id: '${take.id}-saved-answer',
          title: '当前保存的完整表达',
          children: [
            Text(
              take.answerText.isEmpty ? '本次未保存表达文字' : take.answerText,
              style: answerBodyStyle,
            ),
          ],
        ),
        if (segments.isNotEmpty) ...[
          const SizedBox(height: SpacingTokens.sm),
          Text('原录音片段', style: Theme.of(context).textTheme.titleSmall),
          for (final (index, segment) in segments.indexed)
            _segmentAudioTile(segment, index),
        ],
      ],
    );
  }

  List<({String id, List<PictureStorySegment> segments})> _segmentGroups(
    List<PictureStorySegment> segments,
  ) {
    final grouped = <String, List<PictureStorySegment>>{};
    final allFreeNarration =
        segments.isNotEmpty &&
        segments.every((segment) => !_hasQuestionTitle(segment));
    for (final segment in segments) {
      final questionIndex = segment.questionIndex;
      final canGroup = _hasQuestionTitle(segment);
      final id = canGroup
          ? 'question-$questionIndex'
          : (allFreeNarration
                ? _freeNarrationGroupId
                : 'segment-${segment.id}');
      grouped.putIfAbsent(id, () => []).add(segment);
    }
    return [
      for (final entry in grouped.entries)
        (id: entry.key, segments: List.unmodifiable(entry.value)),
    ];
  }

  String _segmentQuestionTitle(PictureStorySegment segment) {
    final questionIndex = segment.questionIndex;
    final titles = widget.questionTitles;
    if (titles != null &&
        questionIndex != null &&
        questionIndex >= 0 &&
        questionIndex < titles.length &&
        titles[questionIndex].trim().isNotEmpty) {
      return titles[questionIndex];
    }
    return '自由讲述';
  }

  bool _hasQuestionTitle(PictureStorySegment segment) {
    final questionIndex = segment.questionIndex;
    final titles = widget.questionTitles;
    return titles != null &&
        questionIndex != null &&
        questionIndex >= 0 &&
        questionIndex < titles.length &&
        titles[questionIndex].trim().isNotEmpty;
  }

  bool _isFreeNarrationTake(PictureStoryTake take) {
    return take.segments.isNotEmpty &&
        take.segments.every((segment) => !_hasQuestionTitle(segment));
  }

  String? _defaultExpansionId(PictureStoryTake take) {
    if (!_isFreeNarrationTake(take)) return null;
    final reconstructedAnswer = take.segments
        .map((segment) => segment.answerText.trim())
        .where((answer) => answer.isNotEmpty)
        .join('\n');
    final canShowSegmentAnswers =
        reconstructedAnswer == take.answerText && take.segments.isNotEmpty;
    return canShowSegmentAnswers
        ? '${take.id}-$_freeNarrationGroupId'
        : '${take.id}-saved-answer';
  }

  void _scheduleDefaultExpansion(PictureStoryTake take) {
    final id = _defaultExpansionId(take);
    if (id == null || _defaultExpansionKey == id) return;
    _defaultExpansionKey = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final controller = _answerControllers[id];
      if (controller == null || controller.isExpanded) return;
      controller.expand();
    });
  }

  Widget _answerExpansion({
    required String id,
    required String title,
    required List<Widget> children,
  }) {
    final controller = _answerControllers.putIfAbsent(
      id,
      ExpansibleController.new,
    );
    return ExpansionTile(
      key: PageStorageKey(
        'picture-story-answer-$_answerStorageScope-${widget.record.id}-$id',
      ),
      controller: controller,
      initiallyExpanded: false,
      dense: true,
      visualDensity: VisualDensity.compact,
      minTileHeight: SpacingTokens.minTapTarget,
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.symmetric(horizontal: SpacingTokens.sm),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      onExpansionChanged: (expanded) =>
          _answerSectionExpansionChanged(id, expanded),
      title: Text(
        title,
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(fontSize: TypographyTokens.fsBodySmall),
      ),
      children: children,
    );
  }

  TextStyle? _answerBodyStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall
          ?.copyWith(fontSize: TypographyTokens.fsLabel, height: 1.2);

  Widget _segmentAudioTile(PictureStorySegment segment, int index) {
    final theme = Theme.of(context);
    return AppTile(
      flat: true,
      flatLeadingEdgeAligned: true,
      flatTrailingEdgeAligned: true,
      iconColor: theme.colorScheme.primary,
      trailingIcon: widget.playingId == segment.id
          ? Icons.stop_circle_outlined
          : Icons.play_circle_outline,
      title: '第 ${index + 1} 段录音',
      subtitle: '',
      trailingText: '${segment.durationSeconds} 秒',
      onTap: () => widget.onPlay(segment),
    );
  }
}
