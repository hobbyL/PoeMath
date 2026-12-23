import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_course.dart' show newEnglishId;
import 'package:poemath/data/models/english_phonics_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_phonics_repository.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/phonics/phonics_providers.dart';
import 'package:poemath/features/english/phonics/phonics_widgets.dart';

class EnglishPhonicsLessonPage extends ConsumerWidget {
  const EnglishPhonicsLessonPage({super.key, required this.lessonId});
  final String lessonId;
  @override
  Widget build(BuildContext context, WidgetRef ref) => PhonicsCourseBody(
    pageTitle: '拼读',
    builder: (course) {
      final lesson = course.lesson(lessonId);
      if (lesson == null) {
        return AppScaffold(
          appBar: AppBar(title: const Text('拼读')),
          body: const AppEmptyState(
            icon: Icons.menu_book_outlined,
            title: '这节拼读课暂时不可用',
          ),
        );
      }
      final repository = ref.watch(phonicsRepositoryProvider);
      return _LessonContent(
        key: ObjectKey(repository),
        course: course,
        lesson: lesson,
        repository: repository,
      );
    },
  );
}

class _LessonContent extends ConsumerStatefulWidget {
  const _LessonContent({
    super.key,
    required this.course,
    required this.lesson,
    required this.repository,
  });
  final EnglishPhonicsCourse course;
  final PhonicsLesson lesson;
  final EnglishPhonicsRepository repository;
  @override
  ConsumerState<_LessonContent> createState() => _LessonContentState();
}

class _LessonContentState extends PhonicsAudioState<_LessonContent> {
  int _index = 0;
  String? _soundChoice, _readingChoice;
  final _spelling = <int>[];
  final _visited = <int>{};
  bool _busy = false, _translation = false;
  final _watch = Stopwatch()..start();
  final _recordingWatch = Stopwatch();
  EnglishAttempt? _studyAttempt, _speakingAttempt;
  PhonicsWord get word => widget.lesson.words[_index];
  List<String> get letters =>
      word.text.split('')..sort((a, b) => b.compareTo(a));
  String get spelling => _spelling.map((index) => letters[index]).join();
  @override
  void initState() {
    super.initState();
    final progress = widget.repository.load();
    if (progress.lastLessonId == widget.lesson.id) {
      final found = widget.lesson.words.indexWhere(
        (word) => word.text == progress.lastTargetId,
      );
      if (found >= 0) _index = found;
    }
    _visited.add(_index);
  }

  Future<void> _selectWord(int index) async {
    if (_busy ||
        audio.recording ||
        audio.hasUnsaved ||
        index < 0 ||
        index >= widget.lesson.words.length) {
      return;
    }
    setState(() => _busy = true);
    try {
      await stopAudio();
      await widget.repository.remember(
        widget.course,
        widget.lesson.id,
        widget.lesson.words[index].text,
      );
      if (!mounted) return;
      setState(() {
        _index = index;
        _spelling.clear();
        _visited.add(index);
      });
    } on Object catch (error) {
      if (mounted) englishMessage(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finishStudy() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      _studyAttempt ??= EnglishAttempt(
        id: newEnglishId(),
        lessonId: widget.lesson.id,
        title: widget.lesson.title,
        kind: 'study',
        completedAt: DateTime.now(),
        durationSeconds: _watch.elapsed.inSeconds,
      );
      await widget.repository.completeStudy(widget.course, _studyAttempt!);
      if (mounted) {
        AppFeedback.show(
          context,
          '本课学习已记录，可以开始练习。',
          kind: AppFeedbackKind.success,
        );
      }
    } on Object catch (error) {
      if (mounted) englishMessage(context, error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _record() async {
    if (_busy) return;
    if (audio.recording) {
      _recordingWatch.stop();
      await audio.finishRecording();
      return;
    }
    _speakingAttempt = null;
    await stopAudio();
    await audio.startRecording();
    if (audio.recording) {
      _recordingWatch.reset();
      _recordingWatch.start();
    }
    if (mounted && !audio.recording) {
      AppFeedback.show(context, audio.message, kind: AppFeedbackKind.warning);
    }
  }

  Future<void> _saveRecording() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final id = await audio.saveRecording();
      _speakingAttempt ??= EnglishAttempt(
        id: newEnglishId(),
        lessonId: widget.lesson.id,
        title: '${widget.lesson.title} · ${word.text}',
        kind: 'speaking',
        completedAt: DateTime.now(),
        durationSeconds: _recordingWatch.elapsed.inSeconds.clamp(0, 60),
        spokenTexts: [word.text],
        recordingIds: [id],
        spokenFingerprints: {
          word.text: widget.course.fingerprint(widget.lesson, word),
        },
      );
      await widget.repository.completeSpeaking(
        widget.course,
        _speakingAttempt!,
      );
      audio.acknowledgeRecording();
      if (mounted) {
        AppFeedback.show(context, '跟读录音已保存在本机。', kind: AppFeedbackKind.success);
      }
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
      _watch.start();
    } else {
      _watch.stop();
      _recordingWatch.stop();
    }
  }

  Widget _choices(
    List<String> values,
    String? choice,
    ValueChanged<String> select,
    String prefix,
  ) => Wrap(
    spacing: SpacingTokens.sm,
    runSpacing: SpacingTokens.sm,
    children: [
      for (final value in values)
        ChoiceChip(
          key: ValueKey('$prefix-$value'),
          label: Text(value),
          selected: value == choice,
          onSelected: (_) => select(value),
        ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final course = widget.course,
        lesson = widget.lesson,
        theme = Theme.of(context);
    final playing = ref.watch(englishAudioProvider(audioKey));
    final progress = ref.watch(phonicsProgressProvider);
    final saved = progress.attempts.any(
      (attempt) => attempt.id == _studyAttempt?.id,
    );
    final lastRecording = progress.attempts.reversed
        .where(
          (a) =>
              a.kind == 'speaking' &&
              a.lessonId == lesson.id &&
              a.spokenFingerprints[word.text] ==
                  course.fingerprint(lesson, word),
        )
        .firstOrNull;
    final locked = _busy || playing.recording || playing.hasUnsaved;
    final sortedLetters = letters;
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(
        title: Text(
          '第 ${course.lessons.indexOf(lesson) + 1} 课 · ${lesson.title}',
        ),
        actions: [
          IconButton(
            tooltip: '拼读学习记录',
            onPressed: locked
                ? null
                : () async {
                    await stopAudio();
                    if (context.mounted) {
                      await context.push(AppRoutes.englishPhonicsHistory);
                    }
                  },
            icon: const Icon(Icons.history),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          key: const ValueKey('english-phonics-sample-list'),
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            ResponsiveCardGrid(
              children: [
                PhonicsSectionCard(
                  key: const ValueKey('phonics-section-intro'),
                  title: '先认识这些声音',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(lesson.goal, style: theme.textTheme.bodyLarge),
                      const SizedBox(height: SpacingTokens.sm),
                      Wrap(
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          for (final (index, item) in lesson.words.indexed)
                            ChoiceChip(
                              label: Text(item.text),
                              selected: index == _index,
                              onSelected: locked
                                  ? null
                                  : (_) => _selectWord(index),
                            ),
                        ],
                      ),
                      if (lesson.introduces.isNotEmpty) ...[
                        const SizedBox(height: SpacingTokens.sm),
                        Text(
                          '本课认识：${lesson.introduces.map((id) => course.rules[id]!.letters).toSet().join(' · ')}',
                          style: theme.textTheme.bodyMedium,
                        ),
                        Material(
                          type: MaterialType.transparency,
                          child: ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            childrenPadding: EdgeInsets.zero,
                            title: const Text('字形与发音提示'),
                            children: [
                              for (final id in lesson.introduces)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    bottom: SpacingTokens.sm,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      course.rules[id]!.note,
                                      style: theme.textTheme.bodyMedium,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                PhonicsSectionCard(
                  key: const ValueKey('phonics-section-sound'),
                  title: '1 · 字音辨一辨',
                  trailing: _soundChoice == null
                      ? null
                      : PhonicsFeedback(
                          textKey: const ValueKey('phonics-sound-result'),
                          correct: _soundChoice == lesson.soundAnswer,
                          text: _soundChoice == lesson.soundAnswer
                              ? lesson.soundExplanation
                              : '再试一试。',
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lesson.soundPrompt,
                        style: theme.textTheme.bodyLarge,
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      _choices(
                        lesson.soundOptions,
                        _soundChoice,
                        (value) => setState(() => _soundChoice = value),
                        'phonics-sound',
                      ),
                    ],
                  ),
                ),
                PhonicsSectionCard(
                  key: const ValueKey('phonics-section-blend'),
                  title: '2 · 合音读出来',
                  trailing: PhonicsActionButton(
                    key: const ValueKey('phonics-blend-play'),
                    tooltip: '朗读 ${word.text}',
                    icon: Icons.volume_up_outlined,
                    onPressed: playing.recording || _busy
                        ? null
                        : () => play(word.text),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${word.text} · ${word.meaning}',
                        style: theme.textTheme.headlineSmall,
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: SpacingTokens.xs,
                        runSpacing: SpacingTokens.xs,
                        children: [
                          for (final (index, id) in word.segments.indexed) ...[
                            if (index > 0)
                              Icon(
                                Icons.add,
                                size: SpacingTokens.md,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            Chip(label: Text(course.rules[id]!.letters)),
                          ],
                        ],
                      ),
                      Text(
                        '${word.segments.map((id) => course.rules[id]!.ipa.isEmpty ? '不发音' : '/${course.rules[id]!.ipa}/').join(' · ')} → ${word.text}',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                PhonicsSectionCard(
                  key: const ValueKey('phonics-section-spelling'),
                  title: '3 · 拆音拼写',
                  bodyContainsAction: true,
                  trailing: _spelling.isEmpty
                      ? null
                      : PhonicsFeedback(
                          textKey: const ValueKey('phonics-spelling-result'),
                          correct: spelling == word.text,
                          text: spelling == word.text
                              ? '拼对了：${word.text}。'
                              : '按声音的顺序试一试。',
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      PhonicsSectionCard.inset(
                        Text(
                          '把“${word.meaning}”拼出来。',
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _spelling.isEmpty
                                  ? List.filled(word.text.length, '＿').join(' ')
                                  : spelling,
                              key: const ValueKey('phonics-spelling-answer'),
                              style: theme.textTheme.headlineMedium,
                            ),
                          ),
                          PhonicsActionButton(
                            key: const ValueKey('phonics-spelling-clear'),
                            tooltip: '清空重来',
                            icon: Icons.backspace_outlined,
                            onPressed: _spelling.isEmpty
                                ? null
                                : () => setState(_spelling.clear),
                          ),
                        ],
                      ),
                      PhonicsSectionCard.inset(
                        Wrap(
                          spacing: SpacingTokens.sm,
                          runSpacing: SpacingTokens.sm,
                          children: [
                            for (final (index, letter) in sortedLetters.indexed)
                              FilledButton.tonal(
                                key: ValueKey('phonics-letter-$index'),
                                onPressed: _spelling.contains(index)
                                    ? null
                                    : () =>
                                          setState(() => _spelling.add(index)),
                                child: Text(letter),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                PhonicsSectionCard(
                  key: const ValueKey('phonics-section-reading'),
                  title: '4 · 放进短句里',
                  bodyContainsAction: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              lesson.reading,
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                          PhonicsActionButton(
                            key: const ValueKey('phonics-reading-play'),
                            tooltip: '朗读短句',
                            icon: Icons.volume_up_outlined,
                            onPressed: playing.recording || _busy
                                ? null
                                : () => play(lesson.reading),
                          ),
                        ],
                      ),
                      PhonicsSectionCard.inset(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextButton(
                              onPressed: () =>
                                  setState(() => _translation = !_translation),
                              child: Text(_translation ? '收起意思' : '看看意思'),
                            ),
                            if (_translation) Text(lesson.readingMeaning),
                            if (lesson.supportWords.isNotEmpty)
                              Text(
                                '先听再认识：${lesson.supportWords.entries.map((e) => '${e.key}（${e.value}）').join('、')}',
                                style: theme.textTheme.bodySmall,
                              ),
                            const SizedBox(height: SpacingTokens.sm),
                            Text(
                              lesson.readingPrompt,
                              style: theme.textTheme.bodyLarge,
                            ),
                            const SizedBox(height: SpacingTokens.sm),
                            _choices(
                              lesson.readingOptions,
                              _readingChoice,
                              (value) => setState(() => _readingChoice = value),
                              'phonics-reading',
                            ),
                            if (_readingChoice != null)
                              Text(
                                _readingChoice == lesson.readingAnswer
                                    ? lesson.readingExplanation
                                    : '再读一遍短句，或听示范后想一想。',
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                PhonicsSectionCard(
                  title: '跟读与回听',
                  trailing: PhonicsActionButton(
                    tooltip: '朗读 ${word.text}',
                    icon: Icons.volume_up_outlined,
                    onPressed: playing.recording || _busy
                        ? null
                        : () => play(word.text),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(word.text, style: theme.textTheme.titleLarge),
                      const Text('听示范，自己读一遍，再回听。录音仅保存在本机，不作为发音通过的判断。'),
                      const SizedBox(height: SpacingTokens.sm),
                      Wrap(
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          OutlinedButton.icon(
                            onPressed: _busy || playing.busy ? null : _record,
                            icon: Icon(
                              playing.recording ? Icons.stop : Icons.mic_none,
                            ),
                            label: Text(
                              playing.recording
                                  ? '结束录音'
                                  : playing.hasUnsaved
                                  ? '重录'
                                  : '录一遍',
                            ),
                          ),
                          if (playing.hasUnsaved) ...[
                            OutlinedButton(
                              onPressed: _busy || playing.busy
                                  ? null
                                  : () => replay(),
                              child: const Text('回听'),
                            ),
                            FilledButton(
                              onPressed: _busy || playing.busy
                                  ? null
                                  : _saveRecording,
                              child: const Text('保存录音'),
                            ),
                            TextButton(
                              onPressed: _busy || playing.busy
                                  ? null
                                  : () async {
                                      await stopAudio();
                                      audio.acknowledgeRecording();
                                    },
                              child: const Text('放弃录音'),
                            ),
                          ] else if (lastRecording?.recordingIds.isNotEmpty ==
                              true)
                            OutlinedButton(
                              onPressed: _busy || playing.busy
                                  ? null
                                  : () => replay(
                                      id: lastRecording!.recordingIds.single,
                                    ),
                              child: const Text('回听上次录音'),
                            ),
                        ],
                      ),
                      if (playing.recording || playing.hasUnsaved)
                        Text(playing.message, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: SpacingTokens.md),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.sm,
              children: [
                OutlinedButton(
                  onPressed: locked || _index == 0
                      ? null
                      : () => _selectWord(_index - 1),
                  child: const Text('上一个词'),
                ),
                Text('${_index + 1} / ${lesson.words.length}'),
                OutlinedButton(
                  onPressed: locked || _index == lesson.words.length - 1
                      ? null
                      : () => _selectWord(_index + 1),
                  child: const Text('下一个词'),
                ),
              ],
            ),
            const SizedBox(height: SpacingTokens.sm),
            Wrap(
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.sm,
              children: [
                OutlinedButton(
                  onPressed:
                      locked || _visited.length != lesson.words.length || saved
                      ? null
                      : _finishStudy,
                  child: Text(saved ? '本课学习已记录' : '学完本课'),
                ),
                if (course.lessons.indexOf(lesson) < course.lessons.length - 1)
                  OutlinedButton(
                    onPressed: locked
                        ? null
                        : () async {
                            await stopAudio();
                            if (context.mounted) {
                              context.pushReplacement(
                                AppRoutes.englishPhonicsLessonOf(
                                  course
                                      .lessons[course.lessons.indexOf(lesson) +
                                          1]
                                      .id,
                                ),
                              );
                            }
                          },
                    child: const Text('下一课'),
                  ),
                FilledButton.icon(
                  onPressed: locked
                      ? null
                      : () async {
                          await stopAudio();
                          if (context.mounted) {
                            await context.push(
                              AppRoutes.englishPhonicsLessonOf(
                                lesson.id,
                                practice: true,
                              ),
                            );
                          }
                        },
                  icon: const Icon(Icons.spellcheck_outlined),
                  label: const Text('本课练习'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
