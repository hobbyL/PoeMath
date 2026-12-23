import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_initiation_course.dart';
import 'package:poemath/data/models/english_initiation_progress.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/repositories/english_initiation_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_initiation.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';
import 'package:poemath/features/english/english_widgets.dart';
import 'package:poemath/features/english/initiation/initiation_providers.dart';
import 'package:poemath/features/english/initiation/initiation_widgets.dart';

class EnglishInitiationLessonPage extends ConsumerWidget {
  const EnglishInitiationLessonPage({
    super.key,
    required this.lessonId,
    this.targetId,
  });
  final String lessonId;
  final String? targetId;
  @override
  Widget build(BuildContext context, WidgetRef ref) => InitiationCourseBody(
    pageTitle: '主题学习',
    builder: (course) {
      final lesson = course.lesson(lessonId);
      final repository = ref.watch(initiationRepositoryProvider);
      if (lesson == null ||
          !initiationUnlocked(course, repository.load(course), lesson)) {
        return AppScaffold(
          appBar: AppBar(title: const Text('主题学习')),
          body: AppEmptyState(
            icon: Icons.lock_outline,
            title: lesson == null ? '未找到课时' : '这节课还未解锁',
            description: '先完成前一课，再继续学习。',
            actions: [
              TextButton(
                onPressed: () => context.go(AppRoutes.englishInitiation),
                child: const Text('返回主题课程'),
              ),
            ],
          ),
        );
      }
      return _Lesson(
        key: ValueKey((repository, lesson.id, targetId)),
        course: course,
        lesson: lesson,
        repository: repository,
        targetId: targetId,
      );
    },
  );
}

class _Lesson extends ConsumerStatefulWidget {
  const _Lesson({
    super.key,
    required this.course,
    required this.lesson,
    required this.repository,
    this.targetId,
  });
  final EnglishInitiationCourse course;
  final InitiationLesson lesson;
  final EnglishInitiationRepository repository;
  final String? targetId;
  @override
  ConsumerState<_Lesson> createState() => _LessonState();
}

class _LessonState extends InitiationAudioState<_Lesson> {
  final _draft = PracticeDraftRepository();
  final _recordingWatch = Stopwatch();
  final _scroll = ScrollController();
  String _sessionId = newEnglishId(), _mode = 'listenAll';
  String? _role, _blockId, _recordingTarget;
  int _step = 0, _turn = 0, _sequence = 0;
  bool _busy = false, _running = false, _summary = false;
  EnglishAttempt? _speakingAttempt;
  InitiationLesson get lesson => widget.lesson;
  EnglishInitiationCourse get course => widget.course;
  EnglishInitiationRepository get repository => widget.repository;
  String get scope => 'initiation/${course.editionId}/${lesson.id}/study';
  InitiationStep get step => lesson.steps[_step];
  bool get locked => _busy || audio.recording || audio.hasUnsaved;
  String _roleFor(InitiationBlock block) =>
      block.roles.containsKey(_role) ? _role! : block.roles.keys.first;
  @override
  void initState() {
    super.initState();
    final progress = repository.load(course);
    _step = initiationCompletedSteps(
      course,
      progress,
      lesson,
    ).clamp(0, lesson.steps.length - 1);
    _draft.claim('englishSpeaking', scope: scope);
    try {
      final saved = _draft.get('englishSpeaking', scope: scope);
      if (saved != null) {
        if (saved['signature'] != course.fingerprint(lesson)) {
          throw const FormatException('课程内容已更新，已回到当前学习步骤；历史记录保留。');
        }
        _sessionId = englishString(saved['sessionId']);
        _step = englishInt(saved['step'], max: _step);
        _mode = ['listenAll', 'repeatTurn', 'playRole'].contains(saved['mode'])
            ? saved['mode'] as String
            : 'listenAll';
        _role = saved['role'] as String?;
        _blockId = saved['block'] as String?;
        _turn = englishInt(saved['turn'], max: 100);
      }
    } on Object catch (e) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) englishMessage(context, e);
      });
    }
    if (widget.targetId case final target?) {
      try {
        repository.assertItem(course, lesson, target);
        _step = lesson.steps.indexWhere(
          (s) =>
              s.contentRefs.contains(target) ||
              s.contentRefs.any(
                (id) =>
                    course.blocks[id]?.items.any((t) => t.id == target) ??
                    false,
              ),
        );
        _blockId = step.contentRefs
            .where(
              (id) =>
                  course.blocks[id]?.items.any((t) => t.id == target) ?? false,
            )
            .firstOrNull;
        if (_blockId != null) {
          _turn = course.blocks[_blockId]!.items.indexWhere(
            (t) => t.id == target,
          );
          _mode = 'repeatTurn';
        }
      } on Object catch (e) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) englishMessage(context, e);
        });
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_visited());
    });
  }

  Future<void> _checkpoint() async {
    repository.check();
    _draft.assertOwner('englishSpeaking', scope: scope);
    await _draft.save('englishSpeaking', {
      'sessionId': _sessionId,
      'signature': course.fingerprint(lesson),
      'step': _step,
      'mode': _mode,
      'role': _role,
      'block': _blockId,
      'turn': _turn,
    }, scope: scope);
  }

  Future<void> _visited() async {
    try {
      for (final id in step.contentRefs) {
        for (final t
            in course.items.containsKey(id)
                ? [course.items[id]!]
                : course.blocks[id]?.items ?? <InitiationText>[]) {
          await repository.visit(course, lesson.id, t.id);
        }
      }
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    }
  }

  Future<void> _halt() async {
    _sequence++;
    _running = false;
    await stopAudio();
  }

  Future<bool> _play(InitiationText item) async {
    if (!item.canSpeak || audio.recording) return false;
    final voice = ref.read(englishVoiceProvider), generation = _sequence;
    final success = await playText(item.text);
    if (success && mounted && generation == _sequence && voice != null) {
      await repository.visit(
        course,
        lesson.id,
        item.id,
        heard: true,
        voiceKey: englishVoiceKey(voice),
      );
    }
    return success;
  }

  Future<void> _listen(InitiationBlock block, {bool resume = false}) async {
    await _halt();
    if (!mounted) return;
    final generation = _sequence;
    final mode = block.kind == 'dialogue' ? _mode : 'listenAll';
    final role = block.kind == 'dialogue' ? _roleFor(block) : null;
    setState(() {
      _blockId = block.id;
      if (!resume) _turn = 0;
      _running = true;
    });
    try {
      for (var i = _turn; i < block.items.length; i++) {
        if (!mounted || generation != _sequence) return;
        setState(() => _turn = i);
        await _checkpoint();
        if (mode == 'playRole' && block.items[i].role == role) break;
        if (!await _play(block.items[i])) break;
        if (mode == 'repeatTurn') break;
        if (i == block.items.length - 1) {
          _turn = 0;
          await _checkpoint();
        }
      }
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    } finally {
      if (mounted && generation == _sequence) setState(() => _running = false);
    }
  }

  Future<void> _selectStep() async {
    if (locked) return;
    await _halt();
    if (!mounted) return;
    final frontier = initiationCompletedSteps(
      course,
      repository.load(course),
      lesson,
    );
    final selected = await AppSelectionSheet.show<int>(
      context: context,
      title: '本课步骤',
      builder: (sheet) => Column(
        children: [
          for (final (index, s) in lesson.steps.indexed)
            AppTile(
              flat: true,
              icon: index <= frontier
                  ? Icons.radio_button_unchecked
                  : Icons.lock_outline,
              selected: index == _step,
              iconColor: Theme.of(sheet).colorScheme.primary,
              leading: Icon(
                index == _step
                    ? Icons.radio_button_checked
                    : index <= frontier
                    ? Icons.radio_button_unchecked
                    : Icons.lock_outline,
              ),
              title: s.title,
              subtitle: index < frontier
                  ? '已完成'
                  : index == frontier
                  ? '当前步骤'
                  : '完成前一步后解锁',
              trailing: const SizedBox.shrink(),
              allowTapWithTrailing: true,
              onTap: index <= frontier
                  ? () => Navigator.pop(sheet, index)
                  : null,
            ),
        ],
      ),
    );
    if (selected != null && mounted) {
      try {
        await _changeStep(selected);
      } on Object catch (e) {
        if (mounted) englishMessage(context, e);
      }
    }
  }

  Future<void> _changeStep(int index) async {
    await _halt();
    repository.assertLesson(course, lesson, step: index);
    if (!mounted) return;
    setState(() {
      _step = index;
      _turn = 0;
      _blockId = null;
      _summary = false;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
    await _checkpoint();
    await _visited();
  }

  Future<void> _complete() async {
    if (locked) return;
    setState(() => _busy = true);
    try {
      await _halt();
      await repository.completeStep(course, lesson.id, step.id);
      if (!mounted) return;
      ref.invalidate(initiationProgressProvider(course));
      if (_step == lesson.steps.length - 1) {
        setState(() => _summary = true);
      } else {
        await _changeStep(_step + 1);
      }
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _record(InitiationText item) async {
    try {
      if (audio.recording) {
        await audio.finishRecording();
      } else {
        await _halt();
        _recordingTarget = item.id;
        _speakingAttempt = null;
        _recordingWatch
          ..reset()
          ..start();
        await audio.startRecording();
        if (!audio.recording && mounted) {
          AppFeedback.show(
            context,
            audio.message,
            kind: AppFeedbackKind.warning,
          );
        }
      }
      if (mounted) setState(() {});
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    }
  }

  Future<void> _saveTake() async {
    if (_busy || _recordingTarget == null) return;
    setState(() => _busy = true);
    try {
      final item = course.items[_recordingTarget]!;
      final id = await audio.saveRecording();
      repository.check();
      _speakingAttempt ??= EnglishAttempt(
        id: newEnglishId(),
        lessonId: lesson.id,
        title: lesson.title,
        kind: 'speaking',
        completedAt: DateTime.now(),
        durationSeconds: _recordingWatch.elapsed.inSeconds,
        spokenItems: [
          EnglishSpokenItem(
            targetId: item.id,
            text: item.text,
            fingerprint: item.fingerprint,
            recordedAt: DateTime.now(),
            recordingId: id,
          ),
        ],
      );
      await repository.completeSpeaking(course, _speakingAttempt!);
      audio.acknowledgeRecording();
      if (mounted) {
        ref.invalidate(initiationProgressProvider(course));
        AppFeedback.show(
          context,
          '录音已保存，仅记录练习，不评判发音。',
          kind: AppFeedbackKind.success,
        );
      }
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _replay([String? id]) async {
    await _halt();
    await audio.replay(id: id);
    if (mounted && audio.message != '回听结束') {
      AppFeedback.show(context, audio.message, kind: AppFeedbackKind.warning);
    }
  }

  Widget _word(InitiationText item) => AppTile(
    layout: AppTileLayout.stacked,
    iconColor: Theme.of(context).colorScheme.primary,
    title: item.text,
    subtitle: '${item.meaning}\n${_studyStatus(item)}',
    titleWrap: true,
    trailing: item.canSpeak
        ? IconButton(
            tooltip: '朗读 ${item.text}',
            onPressed: locked ? null : () => _single(item),
            icon: const Icon(Icons.volume_up_outlined),
          )
        : const SizedBox.shrink(),
  );
  String _studyStatus(InitiationText item) {
    final record = ref
        .watch(initiationProgressProvider(course))
        .studyItems[item.id];
    final voice = ref.watch(englishVoiceProvider);
    if (record?.fingerprint != item.fingerprint) return '还未看过';
    if (voice != null &&
        record!.heardAt != null &&
        record.voiceKey == englishVoiceKey(voice)) {
      return '看过 · 已听过';
    }
    return item.canSpeak ? '看过 · 还未听过' : '看过 · 句型';
  }

  Future<void> _single(InitiationText item) async {
    try {
      await _halt();
      await _play(item);
    } on Object catch (e) {
      if (mounted) englishMessage(context, e);
    }
  }

  Widget _block(InitiationBlock block) {
    final active = _blockId == block.id
        ? _turn.clamp(0, block.items.length - 1)
        : 0;
    final current = block.items[active],
        p = ref.watch(initiationProgressProvider(course));
    final role = block.kind == 'dialogue' ? _roleFor(block) : null;
    final latest = p.attempts
        .expand((a) => a.spokenItems)
        .where(
          (t) =>
              t.targetId == current.id && t.fingerprint == current.fingerprint,
        )
        .lastOrNull;
    return InitiationCard(
      title: block.kind == 'dialogue' ? '情景对话' : '一起听读',
      action: IconButton(
        tooltip: _running
            ? '停止示范'
            : block.kind == 'dialogue' && _mode == 'repeatTurn'
            ? '播放当前句'
            : block.kind == 'dialogue' && _mode == 'playRole'
            ? '开始角色轮练'
            : '播放完整${block.kind == 'dialogue' ? '对话' : '听读'}',
        onPressed: locked
            ? null
            : () => _running
                  ? _halt()
                  : _listen(
                      block,
                      resume:
                          block.kind == 'dialogue' &&
                          _mode != 'listenAll' &&
                          _blockId == block.id,
                    ),
        icon: Icon(_running ? Icons.stop : Icons.play_arrow),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (block.kind == 'dialogue') ...[
            Wrap(
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.sm,
              children: [
                for (final e in const {
                  'listenAll': '听完整对话',
                  'repeatTurn': '逐句跟读',
                  'playRole': '我演一个角色',
                }.entries)
                  ChoiceChip(
                    label: Text(e.value),
                    selected: _mode == e.key,
                    onSelected: locked
                        ? null
                        : (_) async {
                            await _halt();
                            if (!mounted) return;
                            setState(() {
                              _mode = e.key;
                              _blockId = block.id;
                              _turn = 0;
                              _role = role;
                            });
                            await _checkpoint();
                          },
                  ),
              ],
            ),
            if (_mode == 'playRole')
              TextButton(
                onPressed: locked
                    ? null
                    : () async {
                        await _halt();
                        if (!mounted) return;
                        final selectedRole =
                            await AppSelectionSheet.show<String>(
                              context: context,
                              title: '选择角色',
                              builder: (sheet) => Column(
                                children: [
                                  for (final e in block.roles.entries)
                                    AppTile(
                                      flat: true,
                                      iconColor: Theme.of(sheet)
                                          .colorScheme
                                          .primary,
                                      leading: Icon(
                                        role == e.key
                                            ? Icons.check
                                            : Icons.person_outline,
                                      ),
                                      title: e.key,
                                      subtitle: e.value,
                                      trailing: const SizedBox.shrink(),
                                      allowTapWithTrailing: true,
                                      onTap: () => Navigator.pop(sheet, e.key),
                                    ),
                                ],
                              ),
                            );
                        if (selectedRole != null && mounted) {
                          setState(() {
                            _role = selectedRole;
                            _blockId = block.id;
                            _turn = 0;
                          });
                          await _checkpoint();
                        }
                      },
                child: Text('我演：$role'),
              ),
            const SizedBox(height: SpacingTokens.sm),
          ],
          for (final (index, item) in block.items.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: SpacingTokens.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (item.role != null)
                          Text(
                            '${item.role} · ${block.roles[item.role]}',
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        Text(
                          item.text,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                color:
                                    _blockId == block.id &&
                                        _turn == index &&
                                        _running
                                    ? Theme.of(context).colorScheme.primary
                                    : null,
                              ),
                        ),
                        Text(
                          item.meaning,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        Text(
                          _studyStatus(item),
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '朗读第${index + 1}句',
                    onPressed:
                        locked ||
                            (block.kind == 'dialogue' &&
                                _mode == 'playRole' &&
                                item.role == role)
                        ? null
                        : () async {
                            await _halt();
                            if (!mounted) return;
                            setState(() {
                              _blockId = block.id;
                              _turn = index;
                            });
                            await _checkpoint();
                            await _play(item);
                          },
                    icon: const Icon(Icons.volume_up_outlined),
                  ),
                ],
              ),
            ),
          if (block.kind == 'dialogue') ...[
            Text('当前第${active + 1}句 · ${current.role ?? ''}'),
            if (_mode == 'playRole')
              Text(
                current.role == role ? '轮到你了，可以主动录音或跳过。' : '播放对方台词后，停在你的句子。',
              ),
            Wrap(
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.sm,
              children: [
                if (_mode != 'listenAll')
                  OutlinedButton(
                    onPressed:
                        _busy ||
                            audio.busy ||
                            ((_mode == 'playRole') && current.role != role) ||
                            ((audio.recording || audio.hasUnsaved) &&
                                _recordingTarget != current.id)
                        ? null
                        : () => _record(current),
                    child: Text(
                      audio.recording
                          ? '结束录音'
                          : audio.hasUnsaved
                          ? '重录这一句'
                          : '录这一句',
                    ),
                  ),
                if (audio.hasUnsaved && _recordingTarget == current.id) ...[
                  OutlinedButton(
                    onPressed: _busy || audio.busy ? null : () => _replay(),
                    child: const Text('回听'),
                  ),
                  FilledButton(
                    onPressed: _busy || audio.busy ? null : _saveTake,
                    child: const Text('保存录音'),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            await _halt();
                            audio.acknowledgeRecording();
                          },
                    child: const Text('放弃录音'),
                  ),
                ] else if (latest != null)
                  OutlinedButton(
                    onPressed: locked || latest.recordingId == null
                        ? null
                        : () => _replay(latest.recordingId),
                    child: Text(
                      latest.recordingId == null ? '录音仅在原设备' : '回听上次录音',
                    ),
                  ),
                if (_mode != 'listenAll')
                  OutlinedButton(
                    onPressed: locked
                        ? null
                        : () async {
                            await _halt();
                            if (!mounted) return;
                            setState(() {
                              _blockId = block.id;
                              _turn = (active + 1) % block.items.length;
                            });
                            await _checkpoint();
                            if (_mode == 'playRole') {
                              await _listen(block, resume: true);
                            }
                          },
                    child: const Text('下一句／跳过'),
                  ),
                TextButton(
                  onPressed: locked
                      ? null
                      : () async {
                          try {
                            await repository.setSpeakingQueue(
                              course,
                              lesson.id,
                              current.id,
                              !p.speakingQueue.containsKey(current.id),
                            );
                            if (mounted) {
                              ref.invalidate(
                                initiationProgressProvider(course),
                              );
                            }
                          } on Object catch (e) {
                            if (mounted) englishMessage(context, e);
                          }
                        },
                  child: Text(
                    p.speakingQueue.containsKey(current.id)
                        ? '移出口语再练'
                        : '加入口语再练',
                  ),
                ),
              ],
            ),
            if (audio.recording || audio.hasUnsaved) Text(audio.message),
            Text(
              '主动开麦，录音只留在本机，不评判发音。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(englishAudioProvider(audioKey));
    final p = ref.watch(initiationProgressProvider(course));
    final next = initiationContinue(course, p);
    final content = switch (step.kind) {
      'listenAndUnderstand' => ResponsiveCardGrid(
        preferredTileWidth: ResponsiveLayout.compactCardWidth,
        children: [for (final item in lesson.study) _word(item)],
      ),
      'dialogue' || 'supportedReading' => Column(
        children: [
          for (final id in step.contentRefs) ...[
            _block(course.blocks[id]!),
            const SizedBox(height: SpacingTokens.md),
          ],
        ],
      ),
      'activity' => Column(
        children: [
          for (final a in lesson.activities)
            InitiationCard(
              title: '用一用',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(a.instruction),
                  const SizedBox(height: SpacingTokens.sm),
                  Text(a.observation),
                  const SizedBox(height: SpacingTokens.sm),
                  const Text('可以尝试，也可以暂时跳过，不判对错。'),
                ],
              ),
            ),
        ],
      ),
      _ => InitiationCard(
        title: '理解小练习',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${lesson.questions.length}题 · 听辨、情境理解和听读分别记录。'),
            const SizedBox(height: SpacingTokens.sm),
            FilledButton(
              onPressed: locked
                  ? null
                  : () async {
                      await _halt();
                      await _checkpoint();
                      if (context.mounted) {
                        await context.push(
                          AppRoutes.englishInitiationPracticeOf(lesson.id),
                        );
                      }
                    },
              child: const Text('开始本课练习'),
            ),
            const Text('可以先结束学习，稍后再练；练习成绩不作为解锁条件。'),
          ],
        ),
      ),
    };
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(
        title: Text('${lesson.code} · ${lesson.title}'),
        actions: [
          IconButton(
            tooltip: '本课步骤',
            onPressed: locked ? null : _selectStep,
            icon: const Icon(Icons.format_list_numbered),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            if (_summary) ...[
              InitiationCard(
                title: '本课学过了',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text('已完成学习流程。练习、听辨和口语结果分别保留。'),
                    Text(
                      '客观练习 ${p.attempts.where((a) => a.lessonId == lesson.id && a.kind == 'practice').length}次 · 口语练习 ${p.attempts.where((a) => a.lessonId == lesson.id && a.kind == 'speaking').length}次',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
              if (next != null)
                FilledButton(
                  onPressed: () => context.pushReplacement(
                    AppRoutes.englishInitiationLessonOf(next.id),
                  ),
                  child: Text('继续 · ${next.title}'),
                ),
              TextButton(
                onPressed: () => context.go(AppRoutes.englishInitiation),
                child: const Text('返回主题课程'),
              ),
            ] else ...[
              Text(
                '${_step + 1} / ${lesson.steps.length} · ${step.title}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: SpacingTokens.sm),
              if (_step == 0) ...[
                Text(lesson.scene),
                Text(lesson.goal),
                const SizedBox(height: SpacingTokens.md),
              ],
              content,
              const SizedBox(height: SpacingTokens.md),
              FilledButton(
                key: const ValueKey('initiation-complete-step'),
                onPressed: locked ? null : _complete,
                child: Text(
                  _busy
                      ? '正在保存…'
                      : _step == lesson.steps.length - 1
                      ? '完成本课'
                      : '完成这步，继续',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _sequence++;
    _scroll.dispose();
    super.dispose();
  }
}
