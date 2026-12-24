import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/textbook_course.dart'
    show textbookTextDigest;
import 'package:poemath/data/repositories/english_phonics_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_phonics.dart';
import 'package:poemath/domain/english_practice.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/phonics/phonics_providers.dart';
import 'package:poemath/features/english/phonics/phonics_widgets.dart';

class EnglishPhonicsPracticePage extends ConsumerWidget {
  const EnglishPhonicsPracticePage({
    super.key,
    required this.lessonId,
    this.due = false,
    this.retry = false,
  });
  final String lessonId;
  final bool due, retry;
  @override
  Widget build(BuildContext context, WidgetRef ref) => PhonicsCourseBody(
    pageTitle: '拼读练习',
    builder: (course) {
      final lesson = course.lesson(lessonId);
      if (lesson == null) {
        return AppScaffold(
          appBar: AppBar(title: const Text('拼读练习')),
          body: const AppEmptyState(
            icon: Icons.menu_book_outlined,
            title: '这节拼读课暂时不可用',
          ),
        );
      }
      final repository = ref.watch(phonicsRepositoryProvider);
      return _PracticeContent(
        key: ObjectKey(repository),
        course: course,
        lesson: lesson,
        repository: repository,
        due: due,
        retry: retry,
      );
    },
  );
}

class _PracticeContent extends ConsumerStatefulWidget {
  const _PracticeContent({
    super.key,
    required this.course,
    required this.lesson,
    required this.repository,
    required this.due,
    required this.retry,
  });
  final EnglishPhonicsCourse course;
  final PhonicsLesson lesson;
  final EnglishPhonicsRepository repository;
  final bool due, retry;
  @override
  ConsumerState<_PracticeContent> createState() => _PracticeContentState();
}

class _PracticeContentState extends PhonicsAudioState<_PracticeContent> {
  final _drafts = PracticeDraftRepository();
  final _watch = Stopwatch()..start();
  late final String _scope;
  String _sessionId = newEnglishId();
  String? _voiceKey, _selected;
  late List<EnglishQuestion> _questions;
  final _answers = <EnglishAnswer>[];
  final _heard = <String>{};
  final _letters = <int>[];
  int _index = 0, _previousSeconds = 0;
  bool _busy = false, _hinted = false, _saved = false;
  String? _initialError;
  EnglishAttempt? _completion;
  bool get finished => _index >= _questions.length;
  bool get answered => !finished && _answers.length > _index;
  EnglishQuestion get question => _questions[_index];
  String get _signature => textbookTextDigest(
    jsonEncode([
      for (final q in _questions) [q.recordKey, q.target.fingerprint],
    ]),
  );
  @override
  void initState() {
    super.initState();
    _scope =
        '$englishPhonicsCourseId/${widget.lesson.id}/phonics-${widget.due
            ? 'due'
            : widget.retry
            ? 'retry'
            : 'all'}';
    final voice = ref.read(englishVoiceProvider);
    _voiceKey = voice == null ? null : englishVoiceKey(voice);
    final all = buildPhonicsQuestions(
      widget.course,
      widget.lesson,
      listening: _voiceKey != null,
      voiceKey: _voiceKey,
    );
    final keys = widget.due || widget.retry
        ? phonicsReviewKeys(
            widget.course,
            widget.repository.load(),
            DateTime.now(),
            voiceKey: _voiceKey,
            retry: widget.retry,
          )
        : null;
    _questions = all
        .where((q) => keys == null || keys.contains(q.recordKey))
        .toList();
    _drafts.claim('englishPractice', scope: _scope);
    try {
      final draft = _drafts.get('englishPractice', scope: _scope);
      if (draft == null) return;
      final restoredKeys = (draft['recordKeys'] as List).cast<String>();
      final restored = all
          .where((q) => restoredKeys.contains(q.recordKey))
          .toList();
      final signature = textbookTextDigest(
        jsonEncode([
          for (final q in restored) [q.recordKey, q.target.fingerprint],
        ]),
      );
      if (signature != draft['signature'] ||
          restored.length != restoredKeys.length ||
          draft['voiceKey'] != _voiceKey) {
        _initialError = '课程或英语音色已变化，本次从当前内容重新练习。';
        return;
      }
      final answers = (draft['answers'] as List)
          .map(EnglishAnswer.fromJson)
          .toList();
      final index = draft['index'] as int;
      if (index < 0 ||
          index > restored.length ||
          answers.length > restored.length ||
          (answers.length != index && answers.length != index + 1) ||
          answers.indexed.any(
            (e) =>
                e.$2.question.target.fingerprint !=
                restored[e.$1].target.fingerprint,
          )) {
        throw const FormatException('练习检查点无效');
      }
      _questions = restored;
      _answers.addAll(answers);
      _index = index;
      _sessionId = draft['sessionId'] as String;
      _selected = draft['selected'] as String?;
      _hinted = draft['hinted'] == true;
      _heard.addAll((draft['heard'] as List).cast<String>());
      _letters.addAll((draft['letters'] as List).cast<int>());
      if (!finished &&
          (_letters.any((i) => i < 0 || i >= question.options.length) ||
              _letters.toSet().length != _letters.length)) {
        throw const FormatException('拼写检查点无效');
      }
      _previousSeconds = draft['seconds'] as int;
      if (draft['completion'] != null) {
        _completion = EnglishAttempt.fromJson(draft['completion']);
      }
      if (finished) {
        _completion ??= EnglishAttempt(
          id: _sessionId,
          lessonId: widget.lesson.id,
          title: widget.lesson.title,
          kind: 'practice',
          completedAt: DateTime.now(),
          durationSeconds: _previousSeconds.clamp(0, 86400),
          answers: _answers,
        );
      }
      final saved = widget.repository
          .load()
          .attempts
          .where((a) => a.id == _sessionId)
          .firstOrNull;
      if (saved != null) {
        _saved = true;
        _completion = saved;
        _index = _questions.length;
      }
    } on Object {
      _answers.clear();
      _heard.clear();
      _letters.clear();
      _index = 0;
      _hinted = false;
      _previousSeconds = 0;
      _saved = false;
      _selected = null;
      _completion = null;
      _sessionId = newEnglishId();
      _initialError = '上次练习暂时无法恢复，已保留学习记录，可以重新练习。';
    }
  }

  Future<void> _checkpoint() => _drafts.save('englishPractice', {
    'sessionId': _sessionId,
    'lessonId': widget.lesson.id,
    'practiceKind': 'phonics',
    'recordKeys': _questions.map((q) => q.recordKey).toList(),
    'signature': _signature,
    'voiceKey': _voiceKey,
    'answers': _answers.map((a) => a.toJson()).toList(),
    'index': _index,
    'selected': _selected,
    'letters': _letters.toList(),
    'hinted': _hinted,
    'heard': _heard.toList(),
    'seconds': (_previousSeconds + _watch.elapsed.inSeconds).clamp(0, 86400),
    if (_completion != null) 'completion': _completion!.toJson(),
  }, scope: _scope);
  Future<void> _change(VoidCallback mutation) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      mutation();
    });
    try {
      await _checkpoint();
    } on Object catch (error) {
      if (mounted) englishMessage(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _listen() async {
    if (_busy || answered || finished) return;
    final q = question;
    final voice = ref.read(englishVoiceProvider);
    if (voice == null || englishVoiceKey(voice) != _voiceKey) {
      AppFeedback.show(
        context,
        '英语音色已变化，请重新进入练习后再听。',
        kind: AppFeedbackKind.warning,
      );
      return;
    }
    if (await play(q.audioText!) &&
        mounted &&
        !finished &&
        question.id == q.id) {
      await _change(() => _heard.add(q.recordKey));
    }
  }

  Future<void> _submit({bool skip = false}) async {
    if (_busy || answered || (!skip && _selected == null)) return;
    if (!skip &&
        question.audioText != null &&
        !_heard.contains(question.recordKey)) {
      return;
    }
    await stopAudio();
    await _change(
      () => _answers.add(
        EnglishAnswer(
          question: question,
          answer: skip ? '' : _selected!,
          correct: skip ? null : question.accepts(_selected!),
          hinted: _hinted,
          skipped: skip,
        ),
      ),
    );
  }

  Future<void> _advance() async {
    if (_busy || !answered) return;
    await stopAudio();
    await _change(() {
      _index++;
      _selected = null;
      _letters.clear();
      _hinted = false;
    });
    if (finished && mounted) await _saveResult();
  }

  Future<void> _saveResult() async {
    if (_busy || _saved) return;
    setState(() => _busy = true);
    try {
      _completion ??= EnglishAttempt(
        id: _sessionId,
        lessonId: widget.lesson.id,
        title: widget.lesson.title,
        kind: 'practice',
        completedAt: DateTime.now(),
        durationSeconds: (_previousSeconds + _watch.elapsed.inSeconds).clamp(
          0,
          86400,
        ),
        answers: _answers,
      );
      await _checkpoint();
      _drafts.assertOwner('englishPractice', scope: _scope);
      await widget.repository.completePractice(
        widget.course,
        _completion!,
        heardKeys: _heard,
        voiceKey: _voiceKey,
      );
      _completion = widget.repository.load().attempts.firstWhere(
        (a) => a.id == _sessionId,
      );
      if (mounted) setState(() => _saved = true);
      await _drafts.remove(
        'englishPractice',
        sessionId: _sessionId,
        scope: _scope,
      );
    } on Object catch (error) {
      if (mounted) englishMessage(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      if (!_saved) _watch.start();
    } else {
      _watch.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final playing = ref.watch(englishAudioProvider(audioKey));
    if (_questions.isEmpty) {
      return AppScaffold(
        appBar: AppBar(title: const Text('拼读练习')),
        body: const AppEmptyState(
          icon: Icons.event_available_outlined,
          title: '当前没有需要练习的题目',
        ),
      );
    }
    final result = _completion;
    final answer = answered ? _answers[_index] : null;
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(
        title: Text(finished ? '本次练习结果' : phonicsQuestionLabel(question)),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            if (_voiceKey == null && !finished)
              const Padding(
                padding: EdgeInsets.only(bottom: SpacingTokens.sm),
                child: Text('本轮进行文字练习；配置英语朗读音色后可加入听辨。'),
              ),
            if (_initialError != null)
              Padding(
                padding: const EdgeInsets.only(bottom: SpacingTokens.sm),
                child: Text(_initialError!),
              ),
            if (finished && result != null) ...[
              PhonicsSectionCard(
                title: _saved ? '练习结果已保存' : '结果尚未保存',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.lesson.title,
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: SpacingTokens.sm),
                    Text(
                      '字音、词义、拼写与阅读：${result.answers.where((a) => a.question.kind != EnglishPracticeKind.listening && a.objectiveCorrect).length} 项独立答对 / ${result.answers.where((a) => a.question.kind != EnglishPracticeKind.listening && !a.skipped).length} 项作答',
                    ),
                    Text(
                      '听辨：${result.answers.where((a) => a.question.kind == EnglishPracticeKind.listening && a.objectiveCorrect).length} 项独立答对 / ${result.answers.where((a) => a.question.kind == EnglishPracticeKind.listening && !a.skipped).length} 项作答',
                    ),
                    Text(
                      '跳过 ${result.answers.where((a) => a.skipped).length} 项 · 使用提示 ${result.answers.where((a) => a.hinted).length} 项',
                    ),
                    const Text('练习记录会安排后续复习；跟读录音单独保存。'),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
              AppTileGroup(
                children: [
                  for (final a in result.answers.where(
                    (a) => !a.objectiveCorrect,
                  ))
                    AppTile(
                      icon: a.skipped ? Icons.skip_next_outlined : Icons.replay,
                      iconColor: theme.colorScheme.primary,
                      title:
                          '${phonicsQuestionLabel(a.question)} · ${a.question.prompt}',
                      titleMaxLines: 4,
                      subtitle: a.skipped
                          ? '已跳过，未记错'
                          : a.question.target.meaning,
                      trailing: const SizedBox.shrink(),
                    ),
                ],
              ),
            ] else if (!finished) ...[
              Text(
                '${_index + 1} / ${_questions.length}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: SpacingTokens.sm),
              PhonicsSectionCard(
                title: phonicsQuestionLabel(question),
                trailing: answer == null
                    ? null
                    : PhonicsFeedback(
                        correct: answer.objectiveCorrect,
                        text: answer.skipped
                            ? '已跳过，未记错'
                            : answer.hinted
                            ? '参考了提示'
                            : answer.correct == true
                            ? '答对了'
                            : '再练一练',
                      ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (question.target.id == 'phonics-reading') ...[
                      Text(
                        widget.lesson.reading,
                        style: theme.textTheme.titleLarge,
                      ),
                      TextButton(
                        onPressed: answered || _busy
                            ? null
                            : () => _change(() => _hinted = true),
                        child: const Text('看看短句的意思'),
                      ),
                      if (_hinted) Text(widget.lesson.readingMeaning),
                      const SizedBox(height: SpacingTokens.md),
                    ],
                    Text(
                      question.prompt,
                      key: const ValueKey('phonics-question-prompt'),
                      style: theme.textTheme.headlineSmall,
                    ),
                    if (question.audioText != null) ...[
                      const SizedBox(height: SpacingTokens.md),
                      FilledButton.icon(
                        key: const ValueKey('phonics-question-listen'),
                        onPressed: _busy || answered ? null : _listen,
                        icon: const Icon(Icons.volume_up_outlined),
                        label: Text(playing.busy ? '正在播放示范' : '听示范'),
                      ),
                      if (!_heard.contains(question.recordKey))
                        const Text('听完示范后再选；无法播放时可以跳过。'),
                    ],
                    const SizedBox(height: SpacingTokens.md),
                    if (question.kind == EnglishPracticeKind.spelling) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _selected == null || _selected!.isEmpty
                                  ? '按顺序选择字母'
                                  : _selected!,
                              key: const ValueKey('phonics-practice-spelling'),
                              style: theme.textTheme.headlineSmall,
                            ),
                          ),
                          IconButton(
                            tooltip: '清空重拼',
                            onPressed: _busy || answered
                                ? null
                                : () => _change(() {
                                    _letters.clear();
                                    _selected = null;
                                  }),
                            icon: const Icon(Icons.backspace_outlined),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          for (final (index, letter)
                              in question.options.indexed)
                            FilledButton.tonal(
                              key: ValueKey('phonics-practice-letter-$index'),
                              onPressed:
                                  _busy || answered || _letters.contains(index)
                                  ? null
                                  : () => _change(() {
                                      _letters.add(index);
                                      _selected = _letters
                                          .map((i) => question.options[i])
                                          .join();
                                    }),
                              child: Text(
                                letter,
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                        ],
                      ),
                    ] else
                      Wrap(
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          for (final option in question.options)
                            ChoiceChip(
                              key: ValueKey('phonics-answer-$option'),
                              label: Text(option),
                              selected: _selected == option,
                              onSelected:
                                  _busy ||
                                      answered ||
                                      (question.audioText != null &&
                                          !_heard.contains(question.recordKey))
                                  ? null
                                  : (_) => _change(() => _selected = option),
                            ),
                        ],
                      ),
                    if (answer != null && !answer.skipped) ...[
                      const SizedBox(height: SpacingTokens.md),
                      Text(
                        question.target.meaning,
                        style: theme.textTheme.bodyLarge,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(SpacingTokens.md),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: SpacingTokens.sm,
            runSpacing: SpacingTokens.sm,
            children: [
              if (finished) ...[
                if (_saved)
                  OutlinedButton(
                    onPressed: () =>
                        context.push(AppRoutes.englishPhonicsHistory),
                    child: const Text('查看记录'),
                  ),
                FilledButton(
                  onPressed: _busy
                      ? null
                      : _saved
                      ? () => context.pop()
                      : _saveResult,
                  child: Text(_saved ? '返回课程' : '重试保存'),
                ),
              ] else if (answered)
                FilledButton(
                  key: const ValueKey('phonics-next-question'),
                  onPressed: _busy ? null : _advance,
                  child: Text(_index == _questions.length - 1 ? '完成练习' : '下一题'),
                )
              else ...[
                TextButton(
                  key: const ValueKey('phonics-skip-question'),
                  onPressed: _busy ? null : () => _submit(skip: true),
                  child: const Text('跳过'),
                ),
                FilledButton(
                  key: const ValueKey('phonics-submit-answer'),
                  onPressed:
                      _busy ||
                          _selected == null ||
                          (question.audioText != null &&
                              !_heard.contains(question.recordKey))
                      ? null
                      : _submit,
                  child: const Text('提交答案'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
