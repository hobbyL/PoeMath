import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_initiation_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/models/textbook_course.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/initiation/initiation_providers.dart';
import 'package:poemath/features/english/initiation/initiation_widgets.dart';

class EnglishInitiationPracticePage extends ConsumerWidget {
  const EnglishInitiationPracticePage({
    super.key,
    required this.lessonId,
    this.mode = 'learn',
  });
  final String lessonId, mode;
  @override
  Widget build(BuildContext context, WidgetRef ref) => InitiationCourseBody(
    pageTitle: '主题练习',
    builder: (c) {
      final repository = ref.watch(initiationRepositoryProvider),
          lesson = c.lesson(lessonId);
      try {
        if (lesson == null) throw const FormatException('未找到课时');
        repository.assertLesson(c, lesson, practice: true);
      } on Object catch (e) {
        return AppScaffold(
          appBar: AppBar(title: const Text('主题练习')),
          body: AppEmptyState(
            icon: Icons.lock_outline,
            title: '当前练习不可用',
            description: '$e',
          ),
        );
      }
      return _Practice(
        key: ValueKey((repository, lesson.id, mode)),
        course: c,
        lesson: lesson,
        repository: repository,
        questions: lesson.questions,
        mode: mode,
      );
    },
  );
}

class _Practice extends ConsumerStatefulWidget {
  const _Practice({
    super.key,
    required this.course,
    required this.lesson,
    required this.repository,
    required this.questions,
    required this.mode,
  });
  final EnglishInitiationCourse course;
  final InitiationLesson lesson;
  final EnglishInitiationRepository repository;
  final List<InitiationQuestion> questions;
  final String mode;
  @override
  ConsumerState<_Practice> createState() => _PracticeState();
}

class _PracticeState extends InitiationAudioState<_Practice> {
  final _draft = PracticeDraftRepository();
  late final List<InitiationQuestion> _questions;
  int _elapsedSeconds = 0;
  int? _savedDuration;
  final _watch = Stopwatch()..start();
  final _heard = <String>{};
  final _answers = <EnglishAnswer>[];
  final _selected = <String>[];
  String _sessionId = newEnglishId();
  String? _voiceKey;
  DateTime? _completedAt;
  int _index = 0;
  bool _hint = false, _busy = false, _saved = false, _feedback = false;
  InitiationQuestion get question => _questions[_index];
  String get scope =>
      'initiation/${widget.course.editionId}/${widget.lesson.id}/${widget.mode}/practice';
  String get signature => textbookContentDigest({
    'course': widget.course.fingerprint(widget.lesson),
    'voice': _voiceKey,
    'questions': _questions.map((q) => q.id).toList(),
  });
  @override
  void initState() {
    super.initState();
    final voice = ref.read(englishVoiceProvider);
    _voiceKey = voice == null ? null : englishVoiceKey(voice);
    _draft.claim('englishPractice', scope: scope);
    final saved = _draft.get('englishPractice', scope: scope);
    final savedIds = saved?['questionIds'];
    final keys = widget.mode == 'learn'
        ? null
        : initiationReviewKeys(
            widget.course,
            widget.repository.load(widget.course),
            DateTime.now(),
            retry: widget.mode == 'retry',
            voiceKey: _voiceKey,
          );
    _questions = widget.questions
        .where(
          (q) =>
              (savedIds is List && savedIds.contains(q.id)) ||
              (savedIds == null &&
                  (keys == null ||
                      keys.contains(
                        initiationQuestion(
                          widget.course,
                          q,
                          voiceKey: _voiceKey,
                        ).recordKey,
                      ))),
        )
        .toList();
    if (_questions.isEmpty) return;
    try {
      if (saved != null) {
        if (saved['signature'] != signature) {
          throw const FormatException('内容或音色已变化，已重新开始；历史记录保留。');
        }
        _sessionId = englishString(saved['sessionId']);
        _index = englishInt(saved['index'], max: _questions.length - 1);
        _answers.addAll(
          englishList(saved['answers'], EnglishAnswer.fromJson, max: 100),
        );
        _heard.addAll(
          englishList(saved['heard'], (v) => englishString(v), max: 100),
        );
        _selected.addAll(
          englishList(saved['selected'], (v) => englishString(v), max: 30),
        );
        _hint = saved['hint'] == true;
        _feedback = saved['feedback'] == true;
        _completedAt = saved['completedAt'] == null
            ? null
            : DateTime.parse(saved['completedAt'] as String);
        _elapsedSeconds = englishInt(saved['elapsedSeconds'] ?? 0, max: 604800);
        _savedDuration = saved['savedDuration'] == null
            ? null
            : englishInt(saved['savedDuration'], max: 604800);
        if (_answers.length != _index + (_feedback ? 1 : 0) ||
            _selected.toSet().length != _selected.length ||
            _selected.any((id) => !question.options.containsKey(id)) ||
            _heard.any((id) => !_questions.any((q) => q.id == id)) ||
            (_completedAt != null &&
                (_answers.isEmpty || _savedDuration == null))) {
          throw const FormatException('练习草稿已失效');
        }
        for (final (index, answer) in _answers.indexed) {
          final canonical = initiationQuestion(
            widget.course,
            _questions[index],
            voiceKey: _voiceKey,
          );
          if (textbookContentDigest(canonical.toJson()) !=
              textbookContentDigest(answer.question.toJson())) {
            throw const FormatException('草稿题目已变化，请重新开始');
          }
        }
      }
    } on Object catch (e) {
      _answers.clear();
      _heard.clear();
      _selected.clear();
      _index = 0;
      _hint = false;
      _feedback = false;
      _completedAt = null;
      _savedDuration = null;
      _elapsedSeconds = 0;
      _sessionId = newEnglishId();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) englishMessage(context, e);
      });
    }
  }

  Future<void> checkpoint() async {
    widget.repository.check();
    _draft.assertOwner('englishPractice', scope: scope);
    await _draft.save('englishPractice', {
      'sessionId': _sessionId,
      'questionIds': _questions.map((q) => q.id).toList(),
      'signature': signature,
      'index': _index,
      'answers': _answers.map((a) => a.toJson()).toList(),
      'heard': _heard.toList(),
      'selected': _selected,
      'hint': _hint,
      'feedback': _feedback,
      'completedAt': _completedAt?.toIso8601String(),
      'elapsedSeconds': _elapsedSeconds + _watch.elapsed.inSeconds,
      'savedDuration': _savedDuration,
    }, scope: scope);
  }

  Future<void> change(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> listen() async {
    final q = question;
    final voice = ref.read(englishVoiceProvider);
    if ((voice == null ? null : englishVoiceKey(voice)) != _voiceKey) {
      AppFeedback.show(
        context,
        '朗读音色已变化，请重新进入练习。',
        kind: AppFeedbackKind.warning,
      );
      return;
    }
    for (final id in q.sourceRefs) {
      if (!await playText(widget.course.items[id]!.text)) return;
    }
    if (!mounted || q.id != question.id) return;
    _heard.add(q.id);
    await checkpoint();
    if (mounted) setState(() {});
  }

  Future<void> answer({bool skip = false}) async {
    if (_feedback) return;
    if (!skip && question.audioRequired && !_heard.contains(question.id)) {
      return;
    }
    final canonical = initiationQuestion(
      widget.course,
      question,
      voiceKey: _voiceKey,
    );
    final value = skip ? '' : jsonEncode(_selected);
    _answers.add(
      EnglishAnswer(
        question: canonical,
        answer: value,
        correct: skip ? null : canonical.accepts(value),
        hinted: _hint,
        skipped: skip,
      ),
    );
    _feedback = true;
    await checkpoint();
  }

  Future<void> finish() async {
    _completedAt ??= DateTime.now();
    _savedDuration ??= _elapsedSeconds + _watch.elapsed.inSeconds;
    await checkpoint();
    final attempt = EnglishAttempt(
      id: _sessionId,
      lessonId: widget.lesson.id,
      title: widget.lesson.title,
      kind: 'practice',
      completedAt: _completedAt!,
      durationSeconds: _savedDuration!,
      answers: _answers,
    );
    await widget.repository.completePractice(
      widget.course,
      attempt,
      heardIds: _heard,
      voiceKey: _voiceKey,
    );
    // Mark saved before cleanup: a failed cache removal must not create a new attempt.
    _saved = true;
    await _draft.remove('englishPractice', sessionId: _sessionId, scope: scope);
    if (mounted) ref.invalidate(initiationProgressProvider(widget.course));
  }

  @override
  Widget build(BuildContext context) {
    if (_questions.isEmpty) {
      return AppScaffold(
        appBar: AppBar(title: const Text('主题练习')),
        body: const AppEmptyState(
          icon: Icons.event_available_outlined,
          title: '当前没有需要练习的题目',
        ),
      );
    }
    final playing = ref.watch(englishAudioProvider(audioKey)),
        theme = Theme.of(context);
    if (_completedAt != null && !_saved) {
      return AppScaffold(
        appBar: AppBar(title: const Text('结果尚未保存')),
        body: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            InitiationCard(
              title: '保留了本轮作答',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('已答 ${_answers.length}题，重试会保存同一份结果。'),
                  const SizedBox(height: SpacingTokens.sm),
                  FilledButton(
                    onPressed: _busy ? null : () => change(finish),
                    child: Text(_busy ? '正在保存…' : '重试保存'),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    final enabled =
        !_busy &&
        !playing.busy &&
        !_feedback &&
        (!question.audioRequired || _heard.contains(question.id));
    return AppScaffold(
      appBar: AppBar(title: Text(_saved ? '本课练习结果' : question.label)),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            if (_saved) ...[
              InitiationCard(
                title: '练习已保存',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '无提示答对 ${_answers.where((a) => a.objectiveCorrect).length} / ${_answers.length}',
                    ),
                    Text(
                      '提示后完成 ${_answers.where((a) => a.hinted && !a.skipped && a.correct == true).length} · 跳过 ${_answers.where((a) => a.skipped).length}',
                    ),
                    Text(
                      '听辨独立答对 ${_answers.where((a) => a.question.audioText != null && a.objectiveCorrect).length}',
                    ),
                    const Text('练习结果与学习进度、口语记录分别保存。'),
                  ],
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('返回本课'),
              ),
            ] else ...[
              Text(
                '${_index + 1} / ${_questions.length}',
                style: theme.textTheme.labelMedium,
              ),
              const SizedBox(height: SpacingTokens.sm),
              InitiationCard(
                title: question.prompt,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (playing.busy)
                      TextButton.icon(
                        onPressed: () => stopAudio(),
                        icon: const Icon(Icons.stop),
                        label: const Text('停止播放'),
                      ),
                    if (question.audioRequired)
                      OutlinedButton.icon(
                        onPressed: _busy || playing.busy
                            ? null
                            : () => change(listen),
                        icon: const Icon(Icons.volume_up_outlined),
                        label: Text(
                          _heard.contains(question.id) ? '再听一遍' : '先听声音',
                        ),
                      ),
                    if (!question.audioRequired || _hint) ...[
                      for (final id in question.sourceRefs) ...[
                        Text(
                          widget.course.items[id]!.text,
                          style: theme.textTheme.titleMedium,
                        ),
                        Text(
                          widget.course.items[id]!.meaning,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: SpacingTokens.md),
                    ],
                    if (question.sequence) ...[
                      Text(
                        _selected.isEmpty
                            ? '按材料中的事件顺序选择：'
                            : _selected
                                  .map((id) => question.options[id])
                                  .join(' → '),
                      ),
                      TextButton(
                        onPressed: enabled
                            ? () => change(() async {
                                _selected.clear();
                                await checkpoint();
                              })
                            : null,
                        child: const Text('清空重排'),
                      ),
                    ],
                    for (final entry in question.options.entries)
                      Padding(
                        padding: const EdgeInsets.only(
                          bottom: SpacingTokens.sm,
                        ),
                        child: OutlinedButton(
                          key: ValueKey('initiation-option-${entry.key}'),
                          onPressed:
                              enabled &&
                                  (!question.sequence ||
                                      !_selected.contains(entry.key))
                              ? () => change(() async {
                                  if (question.sequence) {
                                    _selected.add(entry.key);
                                  } else {
                                    _selected
                                      ..clear()
                                      ..add(entry.key);
                                  }
                                  await checkpoint();
                                })
                              : null,
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '${_selected.contains(entry.key) ? '✓ ' : ''}${entry.value}',
                            ),
                          ),
                        ),
                      ),
                    if (!_feedback)
                      Wrap(
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          FilledButton(
                            onPressed:
                                enabled &&
                                    _selected.length ==
                                        (question.sequence
                                            ? question.options.length
                                            : 1)
                                ? () => change(() => answer())
                                : null,
                            child: const Text('确认答案'),
                          ),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => change(() async {
                                    await stopAudio();
                                    await answer(skip: true);
                                  }),
                            child: const Text('跳过这题'),
                          ),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => change(() async {
                                    _hint = true;
                                    await checkpoint();
                                  }),
                            child: const Text('查看材料提示'),
                          ),
                        ],
                      ),
                    if (_feedback) ...[
                      Text(
                        _answers.last.skipped
                            ? '已跳过，不计答错'
                            : _answers.last.correct == true
                            ? (_hint ? '提示后完成' : '答对了')
                            : '再看看材料和解释',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: _answers.last.correct == true
                              ? theme.semantic.success
                              : null,
                        ),
                      ),
                      Text(
                        '答案：${question.answerOptionIds.map((id) => question.options[id]).join(' → ')}',
                      ),
                      Text(question.explanation),
                      const SizedBox(height: SpacingTokens.sm),
                      FilledButton(
                        onPressed: _busy
                            ? null
                            : () => change(() async {
                                await stopAudio();
                                if (_index == _questions.length - 1) {
                                  await finish();
                                } else {
                                  _index++;
                                  _selected.clear();
                                  _hint = false;
                                  _feedback = false;
                                  await checkpoint();
                                }
                              }),
                        child: Text(
                          _index == _questions.length - 1 ? '保存练习' : '下一题',
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (_answers.isNotEmpty && !_saved)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => change(() async {
                          await stopAudio();
                          await finish();
                        }),
                  child: const Text('结束并保存已答题目'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
