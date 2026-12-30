import 'dart:async';
import 'dart:ui' as ui;

import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/routing/page_transitions.dart';

import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/services/llm/llm_explain_providers.dart';
import 'package:poemath/core/services/picture_story_feedback_service.dart';
import 'package:poemath/data/models/picture_story_evaluation.dart';
import 'package:poemath/core/theme/spacing_tokens.dart';
import 'package:poemath/core/theme/typography_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/picture_story_answer_validation.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/speech_recognition_consent.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/llm_runtime_providers.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/features/chinese/expression/picture_story_audio_service.dart';
import 'package:poemath/features/chinese/expression/picture_story_review_page.dart';
import 'package:poemath/features/chinese/expression/providers/picture_story_providers.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_illustration.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_guidance.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_feedback.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_image_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_takes_view.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_text_area.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_scene_scaffold.dart';
import 'package:poemath/features/chinese/expression/widgets/picture_story_unavailable_view.dart';
import 'package:poemath/features/home/providers/home_providers.dart';

class PictureStoryPracticePage extends ConsumerStatefulWidget {
  const PictureStoryPracticePage({
    super.key,
    required this.promptId,
    this.recordId,
  });

  final String promptId;
  final String? recordId;

  @override
  ConsumerState<PictureStoryPracticePage> createState() =>
      _PictureStoryPracticePageState();
}

class _PictureStoryPracticePageState
    extends ConsumerState<PictureStoryPracticePage>
    with WidgetsBindingObserver {
  static const _freeNarrationAnswerId = 'free-narration';

  late final PictureStoryAudioService _audio;
  final _player = AudioPlayer();
  final _disposals = Expando<Future<void>>();
  final _textControllers = <String, TextEditingController>{};
  final _answerExpansionControllers = <String, ExpansibleController>{};
  Timer? _timer;
  StreamSubscription<String>? _transcriptSubscription;
  StreamSubscription<void>? _playbackSubscription;
  SpeechRecognitionService? _speech;
  PictureStoryFeedbackService? _feedbackService;
  PictureStoryPracticeRecord? _record;
  PictureStoryPracticeRecord? _savedRecord;
  bool get _completed =>
      _savedRecord?.status == 'completed' && _retellingDraft == null;
  PictureStoryPracticeRecord? _parentRecord;
  PictureStoryRetellingDraft? _retellingDraft;
  Future<void> _retellingWrites = Future.value();
  bool _guided = true;
  int _questionIndex = 0;
  final _speakingKey = GlobalKey();
  List<PictureStorySegment> _segments = [];
  String _liveText = '';
  String? _acceptanceFeedbackJson;
  String? _message;
  String? _expandedAnswerId;
  String? _playingId;
  int _elapsedSeconds = 0;
  int _generation = 0;
  int _playRequest = 0;
  int _draftRevision = 0;
  bool _foreground = false;
  bool _starting = false;
  bool _recording = false;
  bool _processing = false;
  int? _recordingQuestionIndex;
  bool _finishing = false;
  bool _deleting = false;
  bool _showHints = true;
  bool _usedHints = false;
  bool _answerExpansionInitialized = false;
  bool _leaving = false;
  Future<void>? _exitDraftSave;
  int _lastExitDraftRevision = -1;
  late final PictureStoryRepository _repository;
  late final String _profile;
  late final int _profileRevision;
  StreamSubscription<String>? _profileChanges;
  PictureStoryPrompt? _prompt;
  bool _promptReadFailed = false;

  bool get _busy =>
      _starting || _recording || _processing || _finishing || _deleting;

  bool get _showExpression =>
      _busy ||
      _segments.isNotEmpty ||
      _retellingDraft != null ||
      _message != null;

  bool get _canComplete =>
      _foreground &&
      !_starting &&
      !_recording &&
      !_processing &&
      !_finishing &&
      !_deleting &&
      !_completed &&
      _record != null;

  Set<int> _answeredQuestionIndices(int questionCount) => {
    for (final segment in _segments)
      if (segment.questionIndex case final index?)
        if (index >= 0 &&
            index < questionCount &&
            PictureStoryAnswerValidation.inspect(segment.answerText)
                    .meaningfulCharacterCount >
                0)
          index,
  };

  int _resumeQuestionIndex(
    PictureStoryPrompt prompt,
    Iterable<PictureStorySegment> segments,
  ) {
    if (prompt.questions.isEmpty) return 0;
    final answered = <int>{
      for (final segment in segments)
        if (segment.questionIndex case final index?)
          if (index >= 0 &&
              index < prompt.questions.length &&
              PictureStoryAnswerValidation.inspect(segment.answerText)
                      .meaningfulCharacterCount >
                  0)
            index,
    };
    for (var index = 0; index < prompt.questions.length; index++) {
      if (!answered.contains(index)) return index;
    }
    return prompt.questions.length - 1;
  }

  bool _isFreeNarrationDraft(Iterable<PictureStorySegment> segments) {
    final savedSegments = segments.toList(growable: false);
    return savedSegments.isNotEmpty &&
        savedSegments.every((segment) => segment.questionIndex == null);
  }

  bool _hasUnassignedNarration(int questionCount) => _segments.any((segment) {
    final index = segment.questionIndex;
    return (index == null || index < 0 || index >= questionCount) &&
        PictureStoryAnswerValidation.inspect(segment.answerText)
                .meaningfulCharacterCount >
            0;
  });

  @override
  void initState() {
    super.initState();
    _profile = ProfileScope.currentId;
    _profileRevision = ProfileScope.revision;
    _profileChanges = ProfileScope.changes.listen(
      (_) => _invalidateRecording(),
    );
    _foreground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    _audio = ref.read(pictureStoryAudioServiceProvider);
    _repository = ref.read(pictureStoryRepositoryProvider);
    try {
      if (widget.recordId case final recordId?) {
        final saved = _repository.find(recordId)?.copy();
        if (saved == null ||
            saved.status != 'completed' ||
            saved.promptId != widget.promptId) {
          return;
        }
        _prompt = _repository
            .findPrompt(saved.promptId, version: saved.promptVersion)
            ?.copyWith();
        if (_prompt == null) return;
        _parentRecord = saved;
        _savedRecord = saved;
        _retellingDraft =
            saved.retellingDraft ??
            PictureStoryRetellingDraft(
              id: '${saved.id}:take:${DateTime.now().microsecondsSinceEpoch}',
              startedAt: DateTime.now(),
            );
        _guided = _retellingDraft!.guided;
        _usedHints = _retellingDraft!.usedHints;
        _segments = _retellingDraft!.segments.toList();
        _record = saved.copy()
          ..status = 'draft'
          ..setSegments(_segments);
        unawaited(_saveDraft());
        return;
      }
      final draft = _repository.findDraft(widget.promptId)?.copy();
      if (draft != null) {
        final resumedPrompt = _repository
            .findPrompt(widget.promptId, version: draft.promptVersion)
            ?.copyWith();
        if (resumedPrompt != null) {
          _prompt = resumedPrompt;
          _savedRecord = draft;
          _record = draft.copy();
          _segments = draft.segments.toList();
          _usedHints = draft.usedHints;
          _guided = !_isFreeNarrationDraft(_segments);
          _questionIndex = _resumeQuestionIndex(resumedPrompt, _segments);
          return;
        }
      }
      _prompt = _repository.findPrompt(widget.promptId)?.copyWith();
    } on Object {
      _promptReadFailed = true;
      _prompt = null;
    }
    // 入口捕获不可变版本；失效题目不能创建一个没有原题的草稿。
    if (_prompt == null) return;
    _record = PictureStoryPracticeRecord(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      profileId: ProfileScope.currentId,
      promptId: widget.promptId,
      promptVersion: _prompt!.version,
      startedAt: DateTime.now(),
      status: 'draft',
      segmentsJson: '[]',
    );
    unawaited(_saveDraft());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_answerExpansionInitialized) return;
    _answerExpansionInitialized = true;
    _scheduleCurrentAnswerExpansion();
  }

  @override
  void dispose() {
    unawaited(_profileChanges?.cancel());
    unawaited(_playbackSubscription?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    _invalidateRecording();
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    for (final controller in _answerExpansionControllers.values) {
      controller.dispose();
    }
    _player.dispose();
    super.dispose();
  }

  bool _current(int generation) =>
      mounted &&
      _foreground &&
      generation == _generation &&
      ProfileScope.currentId == _profile &&
      ProfileScope.revision == _profileRevision &&
      (ModalRoute.of(context)?.isCurrent ?? false);

  Future<void> _disposeSpeech(SpeechRecognitionService speech) {
    return _disposals[speech] ??= () async {
      try {
        await speech.dispose();
      } on Object catch (error) {
        AppLogger.e('看图说话录音清理失败', tag: 'PictureStory', error: error);
      }
    }();
  }

  Future<void> _cancelSpeech(SpeechRecognitionService speech) async {
    try {
      await speech.cancel();
    } on Object catch (error) {
      AppLogger.e('看图说话取消录音失败', tag: 'PictureStory', error: error);
    } finally {
      await _disposeSpeech(speech);
    }
  }

  void _invalidateRecording() {
    ++_generation;
    _recordingQuestionIndex = null;
    _feedbackService?.cancel();
    _timer?.cancel();
    _timer = null;
    final subscription = _transcriptSubscription;
    _transcriptSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    final speech = _speech;
    _speech = null;
    if (speech != null) unawaited(_cancelSpeech(speech));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      final active = _starting || _recording || _processing;
      _invalidateRecording();
      unawaited(_player.stop());
      // Persist only the segments already accepted while the page was active.
      if (!_finishing && !_deleting && !_completed) unawaited(_saveDraft());
      if (mounted) {
        setState(() {
          _starting = false;
          _recording = false;
          _processing = false;
          _finishing = false;
          _elapsedSeconds = 0;
          _liveText = '';
          _playingId = null;
          if (active) _message = '录音已取消，回到前台后请重新开始';
        });
      }
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _startRecording() async {
    if (!_foreground ||
        _starting ||
        _recording ||
        _processing ||
        _finishing ||
        _deleting ||
        _completed) {
      return;
    }
    _collapsePracticeAnswers();
    _scheduleAnswerExpansion(_questionIndex);
    final promptQuestionCount = _prompt?.questions.length ?? 0;
    _recordingQuestionIndex =
        _guided && _questionIndex >= 0 && _questionIndex < promptQuestionCount
        ? _questionIndex
        : null;
    final generation = ++_generation;
    setState(() {
      _starting = true;
      _liveText = '';
      _message = null;
      _acceptanceFeedbackJson = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _starting) _showSpeaking();
    });
    SpeechRecognitionService? speech;
    StreamSubscription<String>? subscription;
    var started = false;
    try {
      await _stopPlayback();
      if (!mounted || !_current(generation)) return;
      if (!await ensureSpeechRecognitionConsent(
        context,
        ref.read(settingsRepositoryProvider),
      )) {
        return;
      }
      if (!_current(generation)) return;
      final factory = ref.read(speechRecognitionServiceFactoryProvider);
      // Each attempt owns its recorder; a late old start cannot cancel a new one.
      speech = factory();
      _speech = speech;
      await speech.initialize();
      if (!_current(generation)) return;
      if (speech is StreamingSpeechRecognitionService) {
        final streaming = speech as StreamingSpeechRecognitionService;
        subscription = streaming.transcriptStream.listen((String text) {
          if (_current(generation) &&
              (_starting || _recording || _processing)) {
            setState(() => _liveText = text);
          }
        });
        _transcriptSubscription = subscription;
      }
      await speech.start();
      if (!_current(generation)) return;
      started = true;
      _timer?.cancel();
      setState(() {
        _starting = false;
        _recording = true;
        _elapsedSeconds = 0;
        _liveText = '';
        _message = null;
      });
      _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!_current(generation) || !_recording) {
          timer.cancel();
          return;
        }
        final next = _elapsedSeconds + 1;
        setState(() => _elapsedSeconds = next);
        if (next >= 60) unawaited(_finishSegment());
      });
    } on SpeechRecognitionException catch (error) {
      if (_current(generation)) setState(() => _message = error.message);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '看图说话开始录音失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      if (_current(generation)) {
        setState(() => _message = '无法开始录音，请检查麦克风权限');
      }
    } finally {
      if (!started) {
        _recordingQuestionIndex = null;
        if (identical(_transcriptSubscription, subscription)) {
          _transcriptSubscription = null;
        }
        if (subscription != null) unawaited(subscription.cancel());
        if (identical(_speech, speech)) _speech = null;
        if (speech != null) unawaited(_cancelSpeech(speech));
        if (_current(generation)) {
          setState(() {
            _starting = false;
            _recording = false;
            _processing = false;
          });
        }
      }
    }
  }

  Future<void> _finishSegment() async {
    final speech = _speech;
    final generation = _generation;
    final questionIndex = _recordingQuestionIndex;
    if (!_current(generation) || !_recording || _processing || speech == null) {
      return;
    }
    final subscription = _transcriptSubscription;
    _timer?.cancel();
    setState(() {
      _recording = false;
      _processing = true;
      _message = null;
    });
    try {
      SpeechRecognitionResult? result;
      Object? recognitionError;
      try {
        result = await speech.stop();
      } on Object catch (error) {
        recognitionError = error;
      }
      if (!_current(generation)) return;
      final retained = speech is RetainedAudioSpeechRecognitionService
          ? (speech as RetainedAudioSpeechRecognitionService).takeLastAudio()
          : null;
      if (retained == null || retained.isEmpty) {
        setState(() {
          _message = recognitionError is SpeechRecognitionException
              ? recognitionError.message
              : '录音没有保存成功，请再试一次';
        });
        return;
      }
      final segmentId =
          '${_record!.id}-${_segments.length + 1}-${DateTime.now().microsecondsSinceEpoch}';
      final audioPath = await _audio.savePcm16(id: segmentId, pcm: retained);
      if (!_current(generation)) {
        // The new file has no record reference; keep all earlier saved clips.
        await _audio.delete(audioPath);
        return;
      }
      final transcript = result?.text.trim().isNotEmpty == true
          ? result!.text.trim()
          : _liveText.trim();
      final segment = PictureStorySegment(
        id: segmentId,
        position: _segments.length,
        audioPath: audioPath,
        durationSeconds: (retained.length / 32000).ceil(),
        transcript: transcript,
        editedText: transcript,
        questionIndex: questionIndex,
        recognitionMode: result?.mode ?? 'unavailable',
        recognitionError: recognitionError?.toString(),
      );
      setState(() {
        _segments = [..._segments, segment];
        _processing = false;
        _elapsedSeconds = 0;
        _liveText = '';
        _message = recognitionError == null ? null : '录音已保存，但文字识别失败，可以手动填写。';
      });
      final prompt = _prompt;
      final canAdvance =
          _guided &&
          questionIndex != null &&
          prompt != null &&
          questionIndex >= 0 &&
          questionIndex < prompt.questions.length - 1;
      if (canAdvance) {
        _setQuestionIndex(questionIndex + 1);
      } else if (_guided && questionIndex != null) {
        _scheduleAnswerExpansion(questionIndex);
      } else {
        _scheduleFreeNarrationExpansion();
      }
      _controllerFor(segment);
      _record!.setSegments(_segments);
      await _saveDraft(generation: generation);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '看图说话保存录音失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      if (_current(generation)) {
        setState(() => _message = '录音保存失败，请检查设备空间后重试');
      }
    } finally {
      _recordingQuestionIndex = null;
      if (identical(_transcriptSubscription, subscription)) {
        _transcriptSubscription = null;
      }
      if (subscription != null) unawaited(subscription.cancel());
      if (identical(_speech, speech)) _speech = null;
      unawaited(_disposeSpeech(speech));
      if (_current(generation)) setState(() => _processing = false);
    }
  }

  TextEditingController _controllerFor(PictureStorySegment segment) {
    return _textControllers.putIfAbsent(
      segment.id,
      () => TextEditingController(text: segment.answerText),
    );
  }

  Future<void> _deleteSegment(PictureStorySegment segment) async {
    if (!_canComplete || !_segments.any((item) => item.id == segment.id)) {
      return;
    }
    final next = _record!.copy()
      ..setSegments(_segments.where((item) => item.id != segment.id));
    setState(() {
      _deleting = true;
      _message = null;
    });
    try {
      // Do not remove the only audio copy until its reference is durably removed.
      if (!await _saveDraft(snapshot: next)) return;
      _record = next;
      _segments = next.segments;
      if (mounted) {
        final controller = _textControllers.remove(segment.id);
        setState(() {});
        // 等旧 TextField 从树上移除，再释放它使用的控制器。
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => controller?.dispose(),
        );
      }
      try {
        if (mounted && _playingId == segment.id) {
          _playingId = null;
          await _playbackSubscription?.cancel();
          await _player.stop();
        }
        final retained = _savedRecord?.allSegments.any(
          (item) => item.audioPath == segment.audioPath,
        );
        if (retained != true) await _audio.delete(segment.audioPath);
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '录音片段已删除，音频文件清理失败',
          tag: 'PictureStory',
          error: error,
          stackTrace: stackTrace,
        );
        if (mounted) {
          setState(() => _message = '片段已删除，但录音文件清理失败');
        }
        return;
      }
      if (!mounted || !_foreground) return;
      AppFeedback.show(context, '已删除这一段录音', kind: AppFeedbackKind.success);
    } finally {
      _deleting = false;
      if (mounted) setState(() {});
    }
  }

  bool _validateAnswerForCompletion(String answer) {
    final validation = PictureStoryAnswerValidation.inspect(answer);
    if (validation.readiness == PictureStoryAnswerReadiness.empty) {
      setState(() {
        _acceptanceFeedbackJson = null;
        _message = '请填写表达文字，不能只输入空白或标点。';
      });
      return false;
    }
    if (validation.readiness == PictureStoryAnswerReadiness.tooLong) {
      setState(() {
        _acceptanceFeedbackJson = null;
        _message = '表达超过 6000 字，请精简后再完成练习。';
      });
      return false;
    }
    return true;
  }

  void _showAcceptanceFeedback(String feedbackJson) {
    final status = PictureStoryAchievementStatus.fromFeedbackJson(feedbackJson);
    setState(() {
      _acceptanceFeedbackJson = feedbackJson;
      _message = switch (status) {
        PictureStoryAchievementStatus.notMet =>
          '整体表达还需要补充或调整。请参考下面的点评修改后，再点“完成练习”重新验收。漏答引导题本身不会导致失败。',
        PictureStoryAchievementStatus.pending ||
        PictureStoryAchievementStatus.unassessed =>
          '现在无法确认表达是否达标。录音和文字已保留，请检查网络或看图点评模型，恢复后再点“完成练习”重试。',
        PictureStoryAchievementStatus.met => '',
      };
    });
  }

  Future<void> _complete() async {
    if (!_canComplete) return;
    if (_segments.isEmpty) {
      setState(() => _message = '请先点击“说一说”，录制一段表达。');
      return;
    }
    final generation = _generation;
    _record!.setSegments(_segments);
    if (!_validateAnswerForCompletion(_record!.answerText)) return;
    if (_retellingDraft != null) {
      await _completeRetelling();
      return;
    }
    setState(() {
      _finishing = true;
      _message = null;
      _acceptanceFeedbackJson = null;
    });
    try {
      // Persist the current answer before the network request so an unavailable
      // evaluator can never leave the user's only copy in page memory.
      if (!await _saveDraft(generation: generation) || !_current(generation)) {
        return;
      }
      final image = await _captureIllustration();
      if (!_current(generation)) return;
      final aiFeedback = await _generateAiFeedback(
        prompt: _prompt!,
        generation: generation,
        image: image,
      );
      if (!_current(generation) || aiFeedback == null) return;
      if (PictureStoryAchievementStatus.fromFeedbackJson(aiFeedback) !=
          PictureStoryAchievementStatus.met) {
        _showAcceptanceFeedback(aiFeedback);
        return;
      }

      final completed = _record!.copy();
      completed.setSegments(_segments);
      completed.status = 'completed';
      completed.completedAt = DateTime.now();
      completed.usedHints = _usedHints;
      // The successful acceptance result is also the saved AI feedback.
      completed.feedbackJson = aiFeedback;
      completed.petRewardIntentJson ??= ref
          .read(learningActivityRepositoryProvider)
          .capturePetReward(
            id: 'picture-story:${completed.id}',
            activityType: LearningActivityType.pictureStoryExpression,
            completedAt: completed.completedAt!,
            petRewardEvidence: PetRewardEvidence(
              activityCompletedAndSaved: true,
              hasRealParticipation:
                  completed.answerText.trim().isNotEmpty ||
                  completed.segments.any(
                    (segment) => segment.durationSeconds > 0,
                  ),
            ),
          );
      if (!await _saveDraft(generation: generation, snapshot: completed)) {
        return;
      }
      if (!_current(generation)) return;
      _record = completed;
      await _recordExpressionActivity(completed);
    } finally {
      if (_current(generation)) setState(() => _finishing = false);
    }
  }

  Future<void> _completeRetelling() async {
    final generation = _generation;
    setState(() {
      _finishing = true;
      _message = null;
      _acceptanceFeedbackJson = null;
    });
    try {
      if (!await _saveDraft(generation: generation) || !_current(generation)) {
        return;
      }
      if (!_current(generation)) return;
      final image = await _captureIllustration();
      if (!_current(generation)) return;
      final feedback = await _generateAiFeedback(
        prompt: _prompt!,
        generation: generation,
        image: image,
      );
      if (!_current(generation) || feedback == null) return;
      if (PictureStoryAchievementStatus.fromFeedbackJson(feedback) !=
          PictureStoryAchievementStatus.met) {
        _showAcceptanceFeedback(feedback);
        return;
      }
      final completed = await _repository.completeRetelling(
        _parentRecord!,
        feedbackJson: feedback,
        check: () {
          if (!_current(generation)) {
            throw const _PictureStoryRecordingCancelled();
          }
        },
      );
      _parentRecord = completed;
      _savedRecord = completed;
      _record = completed.copy();
      _retellingDraft = null;
    } on _PictureStoryRecordingCancelled {
      // 退出页面后，旧会话不能提交迟到的验收结果。
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '重讲保存失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      if (_current(generation)) {
        setState(
          () => _message = _retellingDraft == null
              ? '这遍表达已保存，点评未能保存，可稍后重试。'
              : '这遍表达暂未完成保存，已录内容保留，请重试。',
        );
      }
    } finally {
      if (_current(generation)) setState(() => _finishing = false);
    }
  }

  Future<void> _recordExpressionActivity(
    PictureStoryPracticeRecord record,
  ) async {
    final completedAt = record.completedAt;
    if (completedAt == null) return;
    try {
      await ref
          .read(learningActivityRepositoryProvider)
          .recordExpressionCompletion(record);
      ref.invalidate(todayLearningActivityCountsProvider);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '看图表达完成活动保存失败',
        tag: 'PictureStoryPractice',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<bool> _saveDraft({
    int? generation,
    PictureStoryPracticeRecord? snapshot,
  }) async {
    final record = (snapshot ?? _record)?.copy();
    if (record == null) return false;
    final revision = ++_draftRevision;
    void check() {
      if (ProfileScope.currentId != _profile ||
          ProfileScope.revision != _profileRevision) {
        throw const _PictureStoryRecordingCancelled();
      }
      if (generation != null && !_current(generation)) {
        throw const _PictureStoryRecordingCancelled();
      }
    }

    try {
      if (_retellingDraft case final workingDraft?) {
        final draft = workingDraft.copyWith(
          segments: record.segments,
          usedHints: _usedHints,
          guided: _guided,
        );
        final write = _retellingWrites.then((_) async {
          check();
          final saved = await _repository.saveRetellingDraft(
            _parentRecord!,
            draft,
            check: check,
          );
          _parentRecord = saved;
          return saved;
        });
        _retellingWrites = write.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        );
        final saved = await write;
        if (revision == _draftRevision) _savedRecord = saved;
      } else {
        await _repository.save(record, check: check);
      }
      if (revision == _draftRevision) {
        if (_retellingDraft == null) _savedRecord = record;
        if (mounted && _foreground) setState(() {});
      }
      return true;
    } on _PictureStoryRecordingCancelled {
      return false;
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '看图说话记录保存失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted &&
          _foreground &&
          revision == _draftRevision &&
          (generation == null || _current(generation))) {
        setState(() => _message = '练习暂时没有保存，请检查设备空间后重试');
      }
      return false;
    }
  }

  Future<void> _saveDraftOnExit() async {
    if (_completed || _record == null) return;
    if (_lastExitDraftRevision == _draftRevision && _draftRevision > 0) {
      return;
    }
    final ongoing = _exitDraftSave;
    if (ongoing != null) {
      await ongoing;
      return;
    }
    final save = _saveDraft();
    final tracked = save.then<void>((saved) {
      if (saved) _lastExitDraftRevision = _draftRevision;
    });
    _exitDraftSave = tracked;
    try {
      await tracked;
    } finally {
      if (identical(_exitDraftSave, tracked)) _exitDraftSave = null;
    }
  }

  Future<Uint8List?> _captureIllustration() async {
    final prompt = _prompt;
    if (!mounted || prompt == null) return null;
    if (prompt.image.isLocal) {
      try {
        // AI 使用完整的永久图片，不采集列表裁切或图片加载占位。
        return await ref
            .read(pictureStoryImageServiceProvider)
            .readForVision(prompt.image.value);
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '读取评价题图失败',
          tag: 'PictureStory',
          error: error,
          stackTrace: stackTrace,
        );
        return null;
      }
    }
    try {
      return await PictureStoryIllustration.renderForVision(
        kind: prompt.image.value,
        scheme: Theme.of(context).colorScheme,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '看图说话图片采集失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<String?> _generateAiFeedback({
    required PictureStoryPrompt prompt,
    required int generation,
    required Uint8List? image,
  }) async {
    final service = _feedbackService = PictureStoryFeedbackService(
      settings: ref.read(settingsRepositoryProvider),
      httpClient: ref.read(llmExplainHttpClientProvider),
      onSelectionChanged: () {
        if (_current(generation)) {
          ref.read(llmSelectionVersionProvider.notifier).state++;
        }
      },
    );
    final answer = _record!.answerText;
    Map<String, String>? answersByQuestion;
    String? unassignedAnswer;
    if (_guided) {
      final grouped = List.generate(prompt.questions.length, (_) => <String>[]);
      final unassigned = <String>[];
      for (final segment in _segments) {
        final text = segment.answerText.trim();
        if (text.isEmpty) continue;
        final index = segment.questionIndex;
        if (index == null || index < 0 || index >= grouped.length) {
          unassigned.add(text);
        } else {
          grouped[index].add(text);
        }
      }
      answersByQuestion = {
        for (var index = 0; index < grouped.length; index++)
          '${index + 1}': grouped[index].join('\n'),
      };
      unassignedAnswer = unassigned.join('\n');
    }
    if (!_current(generation)) return null;
    return service.evaluate(
      prompt: prompt,
      answer: answer,
      image: image,
      isActive: () => _current(generation),
      answersByQuestion: answersByQuestion,
      unassignedAnswer: unassignedAnswer,
    );
  }

  Future<void> _play(PictureStorySegment segment) async {
    final generation = _generation;
    final request = ++_playRequest;
    bool canPlay() =>
        _current(generation) &&
        !_deleting &&
        request == _playRequest &&
        (_segments.any((item) => item.id == segment.id) ||
            (_completed &&
                (_savedRecord?.allSegments.any((s) => s.id == segment.id) ??
                    false)));
    if (!canPlay()) return;
    try {
      final exists = await File(segment.audioPath).exists();
      if (!canPlay()) return;
      if (!exists) {
        setState(() => _message = '录音文件已清理，文字记录仍然保留');
        return;
      }
      await _playbackSubscription?.cancel();
      await _player.stop();
      if (!canPlay()) return;
      if (_playingId == segment.id) {
        setState(() => _playingId = null);
        return;
      }
      setState(() => _playingId = segment.id);
      _playbackSubscription = _player.onPlayerComplete.listen((_) {
        if (canPlay() && _playingId == segment.id) {
          setState(() => _playingId = null);
        }
      });
      await _player.play(DeviceFileSource(segment.audioPath));
      // 准备播放期间可能已删除此片段；迟到结果不能重新播放它。
      if (!canPlay() && mounted && request == _playRequest) {
        await _player.stop();
      }
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '录音播放失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      if (canPlay()) {
        setState(() {
          _playingId = null;
          _message = '录音暂时无法播放，请重试';
        });
      }
    }
  }

  Future<void> _stopPlayback() async {
    ++_playRequest;
    await _playbackSubscription?.cancel();
    await _player.stop();
    if (mounted) setState(() => _playingId = null);
  }

  void _useHelp() {
    if (_finishing || _deleting || _completed) return;
    _usedHints = true;
    unawaited(_saveDraft());
  }

  void _showSpeaking() {
    final target = _speakingKey.currentContext;
    if (target != null) Scrollable.ensureVisible(target, alignment: .2);
  }

  Future<void> _retell(PictureStoryPracticeRecord record) async {
    await _stopPlayback();
    if (!mounted) return;
    await context.push(
      AppRoutes.pictureStoryPracticeOf(record.promptId, recordId: record.id),
    );
    if (!mounted || ProfileScope.revision != _profileRevision) return;
    final saved = _repository.find(record.id)?.copy();
    if (saved != null) {
      setState(() {
        _savedRecord = saved;
        _record = saved.copy();
      });
    }
  }

  Future<void> _discardRetelling() async {
    if (_busy || _retellingDraft == null) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃这一遍重讲？'),
        content: const Text('这一遍未完成的录音和文字将被移除，之前完成的表达会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续讲'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃这一遍'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted || !_current(_generation)) return;
    final generation = _generation;
    setState(() => _deleting = true);
    try {
      await _retellingWrites;
      if (!_current(generation)) return;
      final removed = _parentRecord!.retellingDraft?.segments ?? _segments;
      final saved = await _repository.discardRetellingDraft(
        _parentRecord!,
        check: () {
          if (!_current(generation)) {
            throw const _PictureStoryRecordingCancelled();
          }
        },
      );
      _parentRecord = saved;
      _savedRecord = saved;
      _record = saved.copy();
      _retellingDraft = null;
      _segments = saved.segments;
      await _stopPlayback();
      final retained = saved.allSegments.map((s) => s.audioPath).toSet();
      for (final segment in removed) {
        if (!retained.contains(segment.audioPath)) {
          await _audio.delete(segment.audioPath);
        }
      }
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '取消重讲失败',
        tag: 'PictureStory',
        error: error,
        stackTrace: stackTrace,
      );
      if (_current(generation)) {
        setState(
          () => _message = _retellingDraft == null
              ? '重讲草稿已移除，录音文件未能清理。'
              : '暂时无法移除草稿，已录内容仍保留，请重试。',
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final prompt = _prompt;
    if (prompt == null) {
      return AppScaffold(
        backgroundScene: PineInkScene.study,
        appBar: AppBar(title: const Text('看图说话')),
        body: PictureStoryUnavailableView(
          message: _promptReadFailed ? '题目暂时无法读取，请返回题库重试。' : '题目不存在，请返回选择其他题目。',
        ),
      );
    }
    if (_completed) {
      return _buildResult(theme, prompt, _savedRecord!);
    }
    if (MediaQuery.orientationOf(context) == Orientation.landscape) {
      return PopScope<void>(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) unawaited(_saveDraftOnExit());
        },
        child: _buildLandscapePractice(theme, prompt),
      );
    }
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) unawaited(_saveDraftOnExit());
      },
      child: PictureStorySceneScaffold(
        image: prompt.image,
        semanticLabel: '看图说话练习：${prompt.title}',
        onBack: () => unawaited(_leavePractice()),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(SpacingTokens.md),
            child: _recordingActions(),
          ),
        ),
        actions: _practiceActions(),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth >= ResponsiveLayout.wideBreakpoint;
            final content = _buildContent(theme, prompt);
            return wide
                ? content.length == 1
                      ? content.single
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: content.first),
                            const SizedBox(width: SpacingTokens.lg),
                            Expanded(child: content.last),
                          ],
                        )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      content.first,
                      if (content.length > 1) ...[
                        const SizedBox(height: SpacingTokens.md),
                        content.last,
                      ],
                    ],
                  );
          },
        ),
      ),
    );
  }

  List<Widget> _practiceActions() => [
    IconButton(
      onPressed: () => setState(() {
        _showHints = !_showHints;
        if (_showHints) _useHelp();
      }),
      isSelected: _showHints,
      tooltip: _showHints ? '隐藏提示' : '显示提示',
      icon: const Icon(Icons.lightbulb_outline),
      selectedIcon: const Icon(Icons.tips_and_updates_outlined),
    ),
  ];

  Widget _buildLandscapePractice(ThemeData theme, PictureStoryPrompt prompt) {
    final imageHeight = MediaQuery.sizeOf(context).height * .36;
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(
        leading: BackButton(onPressed: () => unawaited(_leavePractice())),
        title: const Text('看图说话'),
        actions: _practiceActions(),
      ),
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
                      height: imageHeight,
                      child: ColoredCard(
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
                            Center(
                              child: PictureStoryImageView(
                                image: prompt.image,
                                fit: BoxFit.contain,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    Expanded(
                      child: ListView(
                        padding: EdgeInsets.zero,
                        children: [_promptGuidance(theme, prompt)],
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
                      padding: const EdgeInsets.all(SpacingTokens.md),
                      children: [
                        _expressionCard(
                          theme,
                          prompt,
                          alwaysShow: true,
                          collapsibleAnswers: true,
                        ),
                      ],
                    ),
                  ),
                  SafeArea(
                    top: false,
                    child: Padding(
                      padding: const EdgeInsets.all(SpacingTokens.md),
                      child: _recordingActions(),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _leavePractice() async {
    if (_leaving) return;
    _leaving = true;
    await _saveDraftOnExit();
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
    } else {
      GoRouter.maybeOf(context)?.go(AppRoutes.chineseSectionOf('expression'));
    }
  }

  Widget _buildResult(
    ThemeData theme,
    PictureStoryPrompt prompt,
    PictureStoryPracticeRecord record,
  ) {
    final actionButtonStyle = FilledButton.styleFrom(
      minimumSize: const Size(0, SpacingTokens.minTapTarget),
      padding: const EdgeInsets.all(SpacingTokens.sm),
    );
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(title: const Text('本次表达')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            ColoredCard(
              color: theme.colorScheme.primary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('练习已完成', style: theme.textTheme.titleLarge),
                  Text(prompt.title, style: theme.textTheme.titleMedium),
                  const SizedBox(height: SpacingTokens.sm),
                  PictureStoryTakesView(
                    record: record,
                    playingId: _playingId,
                    onPlay: (segment) => _play(segment),
                    onSelectionChanged: () => unawaited(_stopPlayback()),
                  ),
                  if (_finishing) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    const LinearProgressIndicator(semanticsLabel: '正在保存完成记录'),
                    const Text('验收通过，正在记录本次练习…'),
                  ],
                  const SizedBox(height: SpacingTokens.md),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: actionButtonStyle,
                            onPressed: _finishing
                                ? null
                                : () => _retell(record),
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
                          child: FilledButton.tonalIcon(
                            style: actionButtonStyle,
                            onPressed: _finishing
                                ? null
                                : () async {
                                    await _player.stop();
                                    if (!mounted) return;
                                    await Navigator.of(context).push(
                                      fadeSlideRoute<void>(
                                        builder: (_) => PictureStoryReviewPage(
                                          recordId: record.id,
                                        ),
                                      ),
                                    );
                                    if (!mounted ||
                                        ProfileScope.currentId != _profile ||
                                        ProfileScope.revision !=
                                            _profileRevision) {
                                      return;
                                    }
                                    setState(() {
                                      _savedRecord = _repository
                                          .find(record.id)
                                          ?.copy();
                                      _record = _savedRecord?.copy();
                                      _playingId = null;
                                    });
                                  },
                            icon: const Icon(Icons.edit_outlined),
                            label: const Text(
                              '修改表达并重新点评',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_message != null) ...[
                    const SizedBox(height: SpacingTokens.sm),
                    Text(_message!),
                  ],
                ],
              ),
            ),
            const SizedBox(height: SpacingTokens.md),
            FilledButton(
              onPressed: () {
                if (context.canPop()) {
                  context.pop();
                } else {
                  context.go(AppRoutes.chineseSectionOf('expression'));
                }
              },
              child: const Text('完成'),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildContent(ThemeData theme, PictureStoryPrompt prompt) {
    return [
      _promptGuidance(theme, prompt),
      if (_showExpression)
        _expressionCard(theme, prompt, collapsibleAnswers: true),
    ];
  }

  Widget _promptGuidance(ThemeData theme, PictureStoryPrompt prompt) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PictureStoryGuidance(
          prompt: prompt,
          guided: _guided,
          questionIndex: _questionIndex,
          answeredQuestionIndices: _answeredQuestionIndices(
            prompt.questions.length,
          ),
          hasUnassignedNarration: _hasUnassignedNarration(
            prompt.questions.length,
          ),
          busy: _busy,
          onQuestionChanged: _setQuestionIndex,
          onModeChanged: (value) {
            _collapsePracticeAnswers();
            setState(() => _guided = value);
            _scheduleCurrentAnswerExpansion();
            unawaited(_saveDraft());
          },
        ),
        if (_showHints) ...[
          const SizedBox(height: SpacingTokens.sm),
          ColoredCard(
            color: theme.colorScheme.primary,
            child: PictureStoryLanguageHelp(
              prompt: prompt,
              canViewReference: (_savedRecord?.segments.isNotEmpty ?? false),
              onUsed: _useHelp,
            ),
          ),
        ],
      ],
    );
  }

  Widget _expressionCard(
    ThemeData theme,
    PictureStoryPrompt prompt, {
    bool alwaysShow = false,
    bool collapsibleAnswers = false,
  }) {
    final titleStyle = theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
    );
    final bodyStyle = theme.textTheme.bodySmall?.copyWith(
      fontSize: TypographyTokens.fsLabel,
      height: 1.2,
    );
    return ColoredCard(
      key: _speakingKey,
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('我的表达', style: titleStyle),
          if (_retellingDraft != null) ...[
            const SizedBox(height: SpacingTokens.xs),
            Text(
              '第 ${(_parentRecord?.takes.length ?? 1) + 1} 遍，之前的表达已保留。',
              style: bodyStyle,
            ),
          ],
          const SizedBox(height: SpacingTokens.sm),
          if (_segments.isEmpty && !_recording && !_processing)
            Text(
              alwaysShow
                  ? '回答会显示在这里，点击下方“说一说”开始表达。'
                  : '录完一段后，识别文字会自动填在这里。你可以修改文字。',
              style: bodyStyle,
            ),
          if (collapsibleAnswers)
            for (final group in _answerGroups(prompt))
              _answerGroupTile(theme, prompt, group, bodyStyle)
          else
            for (final segment in _segments)
              _segmentTile(theme, segment, bodyStyle),
          if (_recording)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: SpacingTokens.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _liveText.isEmpty
                          ? '正在听你说… $_elapsedSeconds/60 秒'
                          : _liveText,
                      style: bodyStyle?.copyWith(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.xs),
                    Text(
                      '${pictureStoryTextLength(_liveText)} 字',
                      textAlign: TextAlign.end,
                      style: bodyStyle?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (_starting || _processing || _finishing || _deleting)
            const LinearProgressIndicator(),
          if (_finishing) const Text('正在检查这段表达是否符合看图说话要求…'),
          if (_message != null) ...[
            const SizedBox(height: SpacingTokens.sm),
            Text(
              _message!,
              style: bodyStyle?.copyWith(color: theme.colorScheme.error),
            ),
          ],
          if (_acceptanceFeedbackJson case final feedback?)
            PictureStoryFeedback(feedbackJson: feedback),
          if (_retellingDraft != null) ...[
            const SizedBox(height: SpacingTokens.sm),
            TextButton(
              onPressed: _busy ? null : _discardRetelling,
              child: const Text('放弃这一遍重讲'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _recordingActions() => Row(
    children: [
      Expanded(
        child: FilledButton.icon(
          onPressed:
              !_foreground ||
                  _starting ||
                  _processing ||
                  _finishing ||
                  _deleting
              ? null
              : (_recording ? _finishSegment : _startRecording),
          icon: Icon(_recording ? Icons.stop : Icons.mic_none_outlined),
          label: Text(_starting ? '正在准备…' : (_recording ? '说好了' : '说一说')),
        ),
      ),
      const SizedBox(width: SpacingTokens.sm),
      Tooltip(
        message: '完成练习',
        child: FilledButton.icon(
          onPressed: _canComplete ? _complete : null,
          icon: const Icon(Icons.done_all_outlined),
          label: const Text('完成练习'),
        ),
      ),
    ],
  );

  void _collapsePracticeAnswers() {
    _expandedAnswerId = null;
    for (final controller in _answerExpansionControllers.values) {
      if (controller.isExpanded) controller.collapse();
    }
  }

  void _setQuestionIndex(int value) {
    final prompt = _prompt;
    if (prompt == null || value < 0 || value >= prompt.questions.length) {
      return;
    }
    if (_questionIndex == value) {
      _scheduleAnswerExpansion(value);
      return;
    }
    _collapsePracticeAnswers();
    setState(() => _questionIndex = value);
    _scheduleAnswerExpansion(value);
  }

  void _scheduleAnswerExpansion(int questionIndex) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_guided || _questionIndex != questionIndex) return;
      final controller = _answerExpansionControllers['question-$questionIndex'];
      if (controller == null || controller.isExpanded) return;
      controller.expand();
    });
  }

  void _scheduleCurrentAnswerExpansion() {
    if (_guided) {
      _scheduleAnswerExpansion(_questionIndex);
    } else {
      _scheduleFreeNarrationExpansion();
    }
  }

  void _scheduleFreeNarrationExpansion() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _guided) return;
      final controller = _answerExpansionControllers[_freeNarrationAnswerId];
      if (controller == null || controller.isExpanded) return;
      controller.expand();
    });
  }

  void _answerExpansionChanged(String id, bool expanded) {
    if (expanded) {
      setState(() => _expandedAnswerId = id);
      for (final entry in _answerExpansionControllers.entries) {
        if (entry.key != id && entry.value.isExpanded) {
          entry.value.collapse();
        }
      }
    } else if (_expandedAnswerId == id) {
      setState(() => _expandedAnswerId = null);
    }
  }

  List<({String id, List<PictureStorySegment> segments})> _answerGroups(
    PictureStoryPrompt prompt,
  ) {
    final grouped = <String, List<PictureStorySegment>>{};
    for (final segment in _segments) {
      final questionIndex = segment.questionIndex;
      final canGroup =
          _guided &&
          questionIndex != null &&
          questionIndex >= 0 &&
          questionIndex < prompt.questions.length;
      final id = canGroup
          ? 'question-$questionIndex'
          : (_guided ? 'segment-${segment.id}' : _freeNarrationAnswerId);
      grouped.putIfAbsent(id, () => []).add(segment);
    }
    return [
      for (final entry in grouped.entries)
        (id: entry.key, segments: List.unmodifiable(entry.value)),
    ];
  }

  Widget _answerGroupTile(
    ThemeData theme,
    PictureStoryPrompt prompt,
    ({String id, List<PictureStorySegment> segments}) group,
    TextStyle? bodyStyle,
  ) {
    final expansionController = _answerExpansionControllers.putIfAbsent(
      group.id,
      ExpansibleController.new,
    );
    final keySuffix = group.segments.length == 1
        ? group.segments.single.id
        : group.id;
    return Material(
      type: MaterialType.transparency,
      child: ExpansionTile(
        key: ValueKey(
          'picture-story-practice-answer-${_record?.id}-$keySuffix',
        ),
        controller: expansionController,
        initiallyExpanded: false,
        shape: _guided
            ? null
            : Border(
                top: BorderSide(color: theme.dividerColor),
                bottom: const BorderSide(color: Colors.transparent),
              ),
        dense: true,
        visualDensity: VisualDensity.compact,
        minTileHeight: SpacingTokens.minTapTarget,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.sm,
        ),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        onExpansionChanged: (expanded) =>
            _answerExpansionChanged(group.id, expanded),
        title: Text(
          _segmentQuestionTitle(prompt, group.segments.first),
          style: theme.textTheme.bodySmall,
        ),
        children: [
          for (final (index, segment) in group.segments.indexed) ...[
            _segmentContent(
              theme,
              segment,
              bodyStyle,
              showCharacterCountInsideBorder: !_guided,
            ),
            if (index < group.segments.length - 1)
              const Divider(height: SpacingTokens.md),
          ],
        ],
      ),
    );
  }

  Widget _segmentTile(
    ThemeData theme,
    PictureStorySegment segment,
    TextStyle? bodyStyle,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: SpacingTokens.sm),
      child: Column(
        children: [
          const Divider(height: SpacingTokens.md),
          _segmentContent(
            theme,
            segment,
            bodyStyle,
            showCharacterCountInsideBorder: !_guided,
          ),
          const SizedBox(height: SpacingTokens.xs),
        ],
      ),
    );
  }

  Widget _segmentContent(
    ThemeData theme,
    PictureStorySegment segment,
    TextStyle? bodyStyle, {
    required bool showCharacterCountInsideBorder,
  }) {
    final controller = _controllerFor(segment);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              onPressed: _deleting ? null : () => _play(segment),
              icon: Icon(
                _playingId == segment.id
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline,
              ),
              tooltip: '播放',
            ),
            Expanded(
              child: Text(
                '第 ${segment.position + 1} 段 · ${segment.durationSeconds} 秒',
                style: bodyStyle,
              ),
            ),
            IconButton(
              onPressed: _canComplete ? () => _deleteSegment(segment) : null,
              icon: const Icon(Icons.delete_outline),
              tooltip: '删除这段',
            ),
          ],
        ),
        PictureStoryTextArea(
          controller: controller,
          readOnly: _finishing || _deleting,
          maxLength: PictureStoryAnswerValidation.maxLength,
          style: bodyStyle,
          showCharacterCountInsideBorder: showCharacterCountInsideBorder,
          onChanged: (value) {
            if (_deleting || _finishing) return;
            final index = _segments.indexWhere((item) => item.id == segment.id);
            if (index < 0) return;
            setState(() {
              _segments[index] = _segments[index].copyWith(editedText: value);
              _record?.setSegments(_segments);
              _message = null;
              _acceptanceFeedbackJson = null;
            });
            unawaited(_saveDraft());
          },
        ),
        if (segment.recognitionError != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Text('识别失败，可直接填写答案', style: bodyStyle),
          ),
      ],
    );
  }

  String _segmentQuestionTitle(
    PictureStoryPrompt prompt,
    PictureStorySegment segment,
  ) {
    final questionIndex = segment.questionIndex;
    if (questionIndex != null &&
        questionIndex >= 0 &&
        questionIndex < prompt.questions.length &&
        prompt.questions[questionIndex].trim().isNotEmpty) {
      return prompt.questions[questionIndex];
    }
    return '自由讲述';
  }
}

class _PictureStoryRecordingCancelled implements Exception {
  const _PictureStoryRecordingCancelled();
}
