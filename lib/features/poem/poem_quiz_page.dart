// lib/features/poem/poem_quiz_page.dart
//
// 诗词选择题页；保留旧填空草稿的恢复能力。

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/services/sound_service.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/celebration_dialog.dart';
import 'package:poemath/core/widgets/confetti_overlay.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/features/poem/poem_practice_history_page.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/poem/poem_practice_result.dart';
import 'package:poemath/features/poem/poem_practice_score.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';
import 'package:poemath/features/poem/quiz/quiz_engine.dart';
import 'package:poemath/features/poem/quiz/quiz_models.dart';
import 'package:poemath/features/poem/poem_practice_draft.dart';
import 'package:poemath/core/routing/app_routes.dart';

class PoemQuizPage extends ConsumerStatefulWidget {
  const PoemQuizPage({super.key, required this.poemId, required this.quizType});

  final String poemId;
  final QuizType quizType;

  @override
  ConsumerState<PoemQuizPage> createState() => _PoemQuizPageState();
}

class _PoemQuizPageState extends ConsumerState<PoemQuizPage> {
  late final _learningWrites = ref.read(
    poemPracticeDraftRepositoryFactoryProvider,
  )();
  QuizSession? _session;
  bool _answered = false;
  final _fillController = TextEditingController();
  final _fillFocusNode = FocusNode();
  late final CelebrationController _confettiController;
  QuizType? _effectiveQuizType;
  bool _allowResultPop = false;
  bool _isFinishing = false;
  bool _settled = false;
  String? _settlementError;
  int _starsEarned = 0;
  String? _activityId;
  DateTime? _completedAt;
  String? _petRewardIntentJson;
  int? _settledDuration;
  String? _detailsJson;
  bool _progressRecorded = false;
  PoemProgress? _recordedProgress;
  PoemPracticeDraft? _draft;

  QuizType get _quizType => _effectiveQuizType ?? widget.quizType;

  void _update(VoidCallback action) {
    setState(action);
    _draft?.changed();
  }

  Map<String, dynamic> _captureDraft() => {
    'activityId': _activityId,
    'session': _session!.toJson(),
    'input': _fillController.text,
    'answered': _answered,
    'completedAt': _completedAt?.toIso8601String(),
    'petRewardIntentJson': _petRewardIntentJson,
    'duration': _settledDuration,
    'details': _detailsJson,
  };

  void _restoreDraft(Map<String, dynamic> data) {
    final session = QuizSession.fromJson(
      data['session'] as Map<String, dynamic>,
    );
    if (session.poemId != widget.poemId || session.type != _quizType) {
      throw const FormatException('测试模式不匹配');
    }
    final input = data['input'] as String;
    final answered = data['answered'] as bool;
    if (!session.isFinished &&
        answered != (session.userAnswers[session.currentIndex] != null)) {
      throw const FormatException('测试作答状态不完整');
    }
    final completed = data['completedAt'] == null
        ? null
        : DateTime.parse(data['completedAt'] as String);
    final duration = data['duration'] as int?;
    final details = data['details'] as String?;
    final id = data['activityId'] as String;
    _session = session;
    _activityId = id;
    _answered = answered;
    _fillController.text = input;
    _completedAt = completed;
    _petRewardIntentJson =
        data['petRewardIntentJson'] as String? ??
        (completed == null ? null : '');
    _settledDuration = duration;
    _detailsJson = details;
  }

  PoemPracticeDraft _createDraft(Poem poem, QuizType type) {
    final routeType = switch (type) {
      QuizType.fillBlank => 'fill',
      QuizType.multipleChoice => 'choice',
      QuizType.chooseAuthor => 'author',
      QuizType.chooseDynasty => 'dynasty',
    };
    return PoemPracticeDraft(
      identity: PoemDraftIdentity(
        kind: 'poemQuiz',
        poem: poem,
        variant: type.name,
        label: type.label,
        route:
            '${AppRoutes.poemQuizOf(Uri.encodeComponent(widget.poemId))}?type=$routeType',
      ),
      capture: _captureDraft,
      repository: _learningWrites,
    );
  }

  Future<void> _openPractice() async {
    if (!mounted) return;
    final poem = ref.read(poemByIdProvider(widget.poemId));
    if (poem == null) return;
    var activeType = widget.quizType;
    var draft = _draft = _createDraft(poem, activeType);
    var opened = await draft.open(context, _restoreDraft);
    if (!mounted) return;
    if (!opened) {
      Navigator.of(context).pop();
      return;
    }

    if (activeType == QuizType.fillBlank && !draft.restored) {
      draft.abandon();
      draft.dispose();
      activeType = QuizType.multipleChoice;
      _effectiveQuizType = activeType;
      draft = _draft = _createDraft(poem, activeType);
      opened = await draft.open(context, _restoreDraft);
      if (!mounted) return;
      if (!opened) {
        Navigator.of(context).pop();
        return;
      }
    }

    if (draft.restored) {
      _update(() {});
      if (_session!.isFinished) unawaited(_finishQuiz());
    } else {
      _initQuiz();
    }
  }

  @override
  void initState() {
    super.initState();
    _confettiController = CelebrationController();
    // 延迟初始化，等 ref 可用
    _fillController.addListener(_saveInput);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPractice());
  }

  @override
  void dispose() {
    _draft?.dispose();
    _session?.stop();
    _fillController.dispose();
    _fillFocusNode.dispose();
    _confettiController.dispose();
    super.dispose();
  }

  void _saveInput() => _draft?.changed();

  void _initQuiz() {
    _detailsJson = null;
    // 侧信道纪律：进入时清空，防止上一次练习的陈旧分数被误消费。
    ref.read(lastPracticeScoreProvider.notifier).state = null;
    final poem = ref.read(poemByIdProvider(widget.poemId));
    if (poem == null) return;

    final random = Random();
    List<QuizQuestion> questions;

    switch (_quizType) {
      case QuizType.fillBlank:
        questions = QuizEngine.generateFillBlank(poem, random: random);
      case QuizType.multipleChoice:
        // 收集干扰行
        final allPoems = ref.read(filteredPoemsProvider);
        final extraLines = QuizEngine.collectExtraLines(
          allPoems,
          excludeId: widget.poemId,
          random: random,
        );
        // 生成混合选择题：上下句 + 选作者 + 选朝代
        final choiceQuestions = QuizEngine.generateMultipleChoice(
          poem,
          extraLines: extraLines,
          random: random,
          maxQuestions: 3,
        );
        final authorQuestions = QuizEngine.generateChooseAuthor(
          poem,
          allPoems: allPoems,
          maxQuestions: 2,
          random: random,
        );
        final dynastyQuestions = QuizEngine.generateChooseDynasty(
          poem,
          allPoems: allPoems,
          maxQuestions: 1,
          random: random,
        );
        questions = [
          ...choiceQuestions,
          ...authorQuestions,
          ...dynastyQuestions,
        ]..shuffle(random);
        // 限制总题数
        if (questions.length > 8) {
          questions = questions.sublist(0, 8);
        }
      case QuizType.chooseAuthor:
        final allPoems = ref.read(filteredPoemsProvider);
        questions = QuizEngine.generateChooseAuthor(
          poem,
          allPoems: allPoems,
          random: random,
        );
      case QuizType.chooseDynasty:
        final allPoems = ref.read(filteredPoemsProvider);
        questions = QuizEngine.generateChooseDynasty(
          poem,
          allPoems: allPoems,
          random: random,
        );
    }

    if (questions.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('该诗词无法生成测试题目')));
        Navigator.pop(context);
      }
      return;
    }

    _update(() {
      _activityId =
          'poem_quiz:${widget.poemId}:${DateTime.now().microsecondsSinceEpoch}';
      _session = QuizSession(
        poemId: widget.poemId,
        type: _quizType,
        questions: questions,
      );
    });
  }

  void _submitFillAnswer() {
    final text = _fillController.text.trim();
    if (text.isEmpty || _answered) return;
    _session!.submitAnswer(text);
    _update(() => _answered = true);
    _playAnswerFeedback();
  }

  void _submitChoiceAnswer(String choice) {
    if (_answered) return;
    _session!.submitAnswer(choice);
    _update(() => _answered = true);
    _playAnswerFeedback();
  }

  /// 答题后播放音效和触觉反馈。
  void _playAnswerFeedback() {
    final isCorrect = _session!.isCurrentCorrect();
    final sound = ref.read(soundServiceProvider);
    final haptic = ref.read(hapticServiceProvider);
    if (isCorrect) {
      sound.play(SoundEffect.correct);
      haptic.medium();
      _confettiController.play();
    } else {
      sound.play(SoundEffect.wrong);
      haptic.heavy();
    }
  }

  void _nextQuestion() {
    _session!.advance();
    _fillController.clear();
    _update(() => _answered = false);
    if (!_session!.isFinished) {
      _fillFocusNode.requestFocus();
    }
  }

  Future<void> _finishQuiz() async {
    if (_isFinishing || _settled) return;
    _isFinishing = true;
    _settlementError = null;
    if (mounted) _update(() {});

    final session = _session!;
    final activityId = _activityId!;
    final detailsJson = _detailsJson ??= PoemPracticeDetails(
      mode: 'quiz',
      quizType: session.type.name,
      score: session.accuracy,
      lines: [
        for (var i = 0; i < session.questions.length; i++)
          if (session.questions[i].sourceLineIndex != null)
            PoemLineResult(
              lineIndex: session.questions[i].sourceLineIndex!,
              lineText: session.questions[i].sourceLineText!,
              expected: session.questions[i].correctAnswer,
              answer: session.userAnswers[i] ?? '',
              wholeLine: false,
              passed:
                  normalizePoemAnswer(session.userAnswers[i] ?? '') ==
                  normalizePoemAnswer(session.questions[i].correctAnswer),
            ),
      ],
    ).encode();
    final stars = LearningRewardCalculator.calculateStars(
      activityType: LearningActivityType.poemQuiz,
      totalItems: session.questions.length,
      successfulItems: session.correctCount,
    );
    final completedAt = _completedAt ??= DateTime.now();
    _draft?.clock.finish();
    final duration = _settledDuration ??= _draft!.clock.elapsedSeconds;
    _starsEarned = stars;
    final progressRepo = ref.read(poemProgressRepoProvider);
    final statsRepo = ref.read(userStatsRepoProvider);
    final activityRepo = ref.read(learningActivityRepositoryProvider);
    final checkInRepo = ref.read(checkInRepoProvider);
    final reviewRepo = ref.read(reviewRepoProvider);
    _petRewardIntentJson ??= activityRepo.capturePetReward(
      id: activityId,
      activityType: LearningActivityType.poemQuiz,
      completedAt: completedAt,
      petRewardEvidence: PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: session.userAnswers.any(
          (answer) => answer?.trim().isNotEmpty == true,
        ),
      ),
    );

    try {
      await _draft!.saveOrThrow();
      await _learningWrites.guard(() async {
        if (!_progressRecorded) {
          _recordedProgress = await progressRepo.recordStudy(
            widget.poemId,
            activityId: activityId,
            completedAt: completedAt,
          );
          _progressRecorded = true;
        }
        // 更新全局统计
        final learnedCount = progressRepo.learnedCount;
        _draft!.assertCurrent();
        await statsRepo.updatePoemStats(learned: learnedCount);
        _draft!.assertCurrent();
        await activityRepo.record(
          id: activityId,
          activityType: LearningActivityType.poemQuiz,
          totalItems: session.questions.length,
          successfulItems: session.correctCount,
          poemId: widget.poemId,
          starsEarned: stars,
          durationSeconds: duration,
          completedAt: completedAt,
          detailsJson: detailsJson,
          petRewardIntentJson: _petRewardIntentJson,
        );
        if (stars > 0) {
          _draft!.assertCurrent();
          await statsRepo.addStars(stars, activityId: activityId);
        }
        _draft!.assertCurrent();
        await checkInRepo.updateForDate(
          completedAt,
          activityId: activityId,
          addPoems: 1,
          addStars: stars,
          addDuration: duration,
        );
        // 通过时更新掌握等级、状态和复习计划
        if (session.isPassed) {
          // 结算可能中断后重试；使用当前进度，保留期间其他练习的次数与幂等标记。
          final progress =
              (progressRepo.get(widget.poemId) ?? _recordedProgress!)
                  .copyWith();
          var needSave = false;

          if (progress.masteryLevel < 5) {
            progress.masteryLevel = 5; // 测试通过 = 等级 5
            needSave = true;
          }

          // 测试通过 → 进入复习阶段
          if (progress.status == LearningStatus.learning) {
            progress.status = LearningStatus.reviewing;
            needSave = true;
          }

          if (needSave) {
            _draft!.assertCurrent();
            await progressRepo.save(progress);
          }

          // 首次通过 → 创建艾宾浩斯复习计划
          final existing = reviewRepo.get(widget.poemId);
          if (existing == null) {
            _draft!.assertCurrent();
            await reviewRepo.createSchedule(widget.poemId);
          }
        }
      });

      await _draft!.complete(activityId);
      _settled = true;
      if (!mounted) return;
      unawaited(ref.read(soundServiceProvider).playCompletion());
      ref.invalidate(learnedCountProvider);
      ref.invalidate(userStatsProvider);
      ref.invalidate(todayPoemCountProvider);
      ref.invalidate(todayCheckInProvider);
      // R5：学习状态筛选下 filteredPoemsProvider 读了进度，
      // 完成后失效，返回列表时状态及时刷新。
      ref.invalidate(filteredPoemsProvider);

      ref.invalidate(poemProgressProvider(widget.poemId));
      // 成就自动检查
      final newlyUnlocked = await _checkAchievementsSafely();
      if (!mounted) return;
      ref.invalidate(unlockedAchievementsCountProvider);

      if (mounted && newlyUnlocked.isNotEmpty) {
        _confettiController.play();
        final names = newlyUnlocked.map((a) => a.title).join('、');
        showCelebration(
          context,
          type: CelebrationType.achievement,
          subtitle: names,
        );
      }
    } on Object catch (error, stack) {
      AppLogger.e('测试结算失败', tag: 'PoemQuiz', error: error, stackTrace: stack);
      _settlementError = '学习记录保存失败，请重试';
    } finally {
      _isFinishing = false;
      if (mounted) _update(() {});
    }
  }

  Future<List<Achievement>> _checkAchievementsSafely() async {
    try {
      return await ref
          .read(achievementServiceProvider)
          .check(mutation: _learningWrites);
    } on Object catch (error, stack) {
      AppLogger.e('成就检查失败', tag: 'PoemQuiz', error: error, stackTrace: stack);
      return const [];
    }
  }

  void _exitWithResult() {
    if (_allowResultPop || !_settled) return;
    final session = _session;
    if (session == null || !session.isFinished) return;

    // R3：同步 pop，消除 postFrameCallback 帧间隙内 canPop 已翻 true
    // 导致第二击 pop(null) 丢失结果的竞态。pop 本身触发路由移除，
    // 无需 setState 通知 canPop。
    _allowResultPop = true;
    // 侧信道纪律：pop 前写入本次最终得分，复习页读取后推进自适应分层。
    ref.read(lastPracticeScoreProvider.notifier).state = session.accuracy;
    final result = session.isPassed
        ? PoemPracticeResult.quizPassed
        : PoemPracticeResult.quizFailed;
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final poem = ref.watch(poemByIdProvider(widget.poemId));
    final theme = Theme.of(context);

    if (poem == null) {
      return AppScaffold(
        backgroundScene: PineInkScene.branch,
        appBar: AppBar(title: const Text('诗词测试')),
        body: const AppEmptyState(
          icon: Icons.menu_book_outlined,
          title: '诗词未找到',
          description: '请返回诗词列表重新选择。',
        ),
      );
    }

    if (_session == null) {
      return AppScaffold(
        backgroundScene: PineInkScene.branch,
        appBar: AppBar(title: Text('${_quizType.label} · ${poem.title}')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final session = _session!;

    return PopScope<PoemPracticeResult>(
      canPop: _allowResultPop,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (session.isFinished && _settled) {
          _exitWithResult();
        } else {
          unawaited(_draft?.exit(context));
        }
      },
      child: AppScaffold(
        backgroundScene: PineInkScene.branch,
        appBar: AppBar(title: Text('${_quizType.label} · ${poem.title}')),
        body: PoemDraftSaveStatus(
          draft: _draft,
          child: Stack(
            children: [
              session.isFinished
                  ? _buildResult(context, session)
                  : _buildQuestion(context, session, theme),
              ConfettiOverlay(controller: _confettiController),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuestion(
    BuildContext context,
    QuizSession session,
    ThemeData theme,
  ) {
    final q = session.currentQuestion;
    final progress = (session.currentIndex + 1) / session.questions.length;

    return Padding(
      padding: const EdgeInsets.all(SpacingTokens.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 进度条
          Row(
            children: [
              Expanded(
                child: LinearProgressIndicator(
                  value: progress,
                  borderRadius: BorderRadius.circular(
                    SpacingTokens.radiusSmall,
                  ),
                ),
              ),
              const SizedBox(width: SpacingTokens.sm),
              Text(
                '${session.currentIndex + 1}/${session.questions.length}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: SpacingTokens.lg),

          // 题目卡片
          Expanded(
            child: SingleChildScrollView(
              child: ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 上下文提示
                    Text(
                      q.contextLine,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.8,
                        fontFamilyFallback: TypographyTokens.serifFallback,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.md),

                    // 题干
                    Text(
                      q.type == QuizType.fillBlank
                          ? q.promptLine
                          : q.promptLine,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                        height: 1.8,
                        fontFamilyFallback: TypographyTokens.serifFallback,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.lg),

                    // 作答区域
                    if (q.type == QuizType.fillBlank)
                      _buildFillBlankInput(context, q, theme)
                    else if (q.type.isChoice)
                      _buildChoiceOptions(context, q, theme),

                    // 反馈区域
                    if (_answered) ...[
                      const SizedBox(height: SpacingTokens.md),
                      _buildFeedback(context, session, q, theme)
                          .animatePage(context)
                          .fadeIn(duration: 300.ms)
                          .scale(
                            begin: const Offset(0.9, 0.9),
                            end: const Offset(1, 1),
                            duration: 300.ms,
                            curve: Curves.easeOutBack,
                          )
                          .then()
                          .shimmer(
                            delay: 200.ms,
                            duration: 600.ms,
                            color: session.isCurrentCorrect()
                                ? theme.semantic.success.withValues(alpha: 0.3)
                                : Colors.transparent,
                          ),
                    ],
                  ],
                ),
              ),
            ),
          ),

          // 底部按钮
          if (_answered) ...[
            const SizedBox(height: SpacingTokens.md),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _isFinishing
                    ? null
                    : session.currentIndex < session.questions.length - 1
                    ? _nextQuestion
                    : () async {
                        session.advance();
                        await _finishQuiz();
                      },
                icon: Icon(
                  session.currentIndex < session.questions.length - 1
                      ? Icons.arrow_forward
                      : Icons.check_circle_outline,
                ),
                label: Text(
                  session.currentIndex < session.questions.length - 1
                      ? '下一题'
                      : '查看结果',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFillBlankInput(
    BuildContext context,
    QuizQuestion q,
    ThemeData theme,
  ) {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _fillController,
            focusNode: _fillFocusNode,
            enabled: !_answered,
            autofocus: true,
            decoration: InputDecoration(
              hintText: '请输入答案…',
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(SpacingTokens.radiusMedium),
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: SpacingTokens.md,
                vertical: SpacingTokens.sm,
              ),
            ),
            onSubmitted: (_) => _submitFillAnswer(),
          ),
        ),
        if (!_answered) ...[
          const SizedBox(width: SpacingTokens.sm),
          FilledButton(onPressed: _submitFillAnswer, child: const Text('提交')),
        ],
      ],
    );
  }

  Widget _buildChoiceOptions(
    BuildContext context,
    QuizQuestion q,
    ThemeData theme,
  ) {
    return Column(
      children: q.options!.asMap().entries.map((entry) {
        final i = entry.key;
        final option = entry.value;
        Color? bgColor;
        Color? borderColor;
        Color? textColor;
        final isCorrectOption = option == q.correctAnswer;
        final isUserWrong =
            _answered &&
            !isCorrectOption &&
            option == _session!.userAnswers[_session!.currentIndex];

        if (_answered) {
          if (isCorrectOption) {
            bgColor = theme.semantic.success.withValues(alpha: 0.12);
            borderColor = theme.semantic.success;
            textColor = theme.semantic.success;
          } else if (isUserWrong) {
            bgColor = theme.colorScheme.error.withValues(alpha: 0.12);
            borderColor = theme.colorScheme.error;
            textColor = theme.colorScheme.error;
          }
        }

        Widget optionWidget = Padding(
          padding: const EdgeInsets.only(bottom: SpacingTokens.sm),
          child: SizedBox(
            width: double.infinity,
            child: OutlinedButton(
              onPressed: _answered ? null : () => _submitChoiceAnswer(option),
              style: OutlinedButton.styleFrom(
                backgroundColor: bgColor,
                side: borderColor != null
                    ? BorderSide(color: borderColor, width: 2)
                    : null,
                foregroundColor: textColor,
                padding: const EdgeInsets.all(SpacingTokens.md),
                alignment: Alignment.centerLeft,
              ),
              child: Text(
                option,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: textColor,
                  height: 1.6,
                ),
              ),
            ),
          ),
        );

        // 交错入场
        optionWidget = optionWidget
            .animatePage(context)
            .fadeIn(delay: (100 * i).ms, duration: 300.ms)
            .slideX(
              begin: 0.15,
              end: 0,
              delay: (100 * i).ms,
              duration: 300.ms,
              curve: Curves.easeOutCubic,
            );

        // 答对选项：额外弹跳 + 光泽
        if (_answered && isCorrectOption) {
          optionWidget = optionWidget
              .animate(delay: 100.ms)
              .scale(
                begin: const Offset(1, 1),
                end: const Offset(1.03, 1.03),
                duration: 200.ms,
                curve: Curves.easeOut,
              )
              .then()
              .scale(
                begin: const Offset(1.03, 1.03),
                end: const Offset(1, 1),
                duration: 200.ms,
              )
              .shimmer(
                delay: 100.ms,
                duration: 600.ms,
                color: theme.semantic.success.withValues(alpha: 0.4),
              );
        }

        // 答错选项：抖动
        if (isUserWrong) {
          optionWidget = optionWidget
              .animate(delay: 100.ms)
              .shakeX(duration: 400.ms, hz: 4, amount: 4);
        }

        return optionWidget;
      }).toList(),
    );
  }

  Widget _buildFeedback(
    BuildContext context,
    QuizSession session,
    QuizQuestion q,
    ThemeData theme,
  ) {
    final isCorrect = session.isCurrentCorrect();
    return ColoredCard(
      color: isCorrect ? theme.semantic.success : theme.colorScheme.error,
      backgroundOpacity: 0.1,
      width: double.infinity,
      child: Row(
        children: [
          Icon(
            isCorrect ? Icons.check_circle : Icons.cancel,
            color: isCorrect ? theme.semantic.success : theme.colorScheme.error,
          ),
          const SizedBox(width: SpacingTokens.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isCorrect ? '回答正确！' : '回答错误',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: isCorrect
                        ? theme.semantic.success
                        : theme.colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (!isCorrect) ...[
                  const SizedBox(height: SpacingTokens.xs),
                  Text(
                    '正确答案：${q.correctAnswer}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResult(BuildContext context, QuizSession session) {
    final theme = Theme.of(context);
    final poem = ref.watch(poemByIdProvider(widget.poemId));

    String ratingText;
    IconData ratingIcon;
    Color ratingColor;

    if (session.accuracy >= 1.0) {
      ratingText = '满分！完美！';
      ratingIcon = Icons.emoji_events;
      ratingColor = theme.semantic.caution;
    } else if (session.isPassed) {
      ratingText = '表现不错，继续加油！';
      ratingIcon = Icons.thumb_up;
      ratingColor = theme.semantic.success;
    } else {
      ratingText = '还需努力，多多复习哦';
      ratingIcon = Icons.auto_stories;
      ratingColor = theme.semantic.secondaryForeground;
    }

    final minutes = (_settledDuration ?? _draft!.clock.elapsedSeconds) ~/ 60;
    final seconds = (_settledDuration ?? _draft!.clock.elapsedSeconds) % 60;
    final timeText = minutes > 0 ? '$minutes 分 $seconds 秒' : '$seconds 秒';

    return SingleChildScrollView(
      padding: const EdgeInsets.all(SpacingTokens.lg),
      child: Column(
        children: [
          const SizedBox(height: SpacingTokens.lg),

          // 评级图标
          Icon(ratingIcon, size: 80, color: ratingColor)
              .animate()
              .scale(
                begin: const Offset(0, 0),
                end: const Offset(1, 1),
                duration: 500.ms,
                curve: Curves.elasticOut,
              )
              .shimmer(
                delay: 400.ms,
                duration: 800.ms,
                color: ratingColor.withValues(alpha: 0.3),
              ),
          const SizedBox(height: SpacingTokens.md),

          // 评语
          Text(
            ratingText,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
            textAlign: TextAlign.center,
          ).animatePage(context).fadeIn(delay: 400.ms, duration: 400.ms),
          const SizedBox(height: SpacingTokens.xl),

          // 统计卡片（滑入）
          ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  children: [
                    Text(
                      poem?.title ?? '',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        _buildStatItem(
                          context,
                          '${session.correctCount}/${session.questions.length}',
                          '正确',
                        ),
                        Container(
                          width: 1,
                          height: 40,
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.2,
                          ),
                        ),
                        _buildStatItem(
                          context,
                          '${(session.accuracy * 100).toStringAsFixed(0)}%',
                          '正确率',
                        ),
                        Container(
                          width: 1,
                          height: 40,
                          color: theme.colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.2,
                          ),
                        ),
                        _buildStatItem(context, timeText, '用时'),
                      ],
                    ),
                    const SizedBox(height: SpacingTokens.sm),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.star_rounded,
                          size: 18,
                          color: theme.semantic.secondaryForeground,
                        ),
                        const SizedBox(width: SpacingTokens.xs),
                        Text(
                          _starsEarned > 0 ? '获得 $_starsEarned 颗星星' : '本次未获得星星',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    if (session.isPassed) ...[
                      const SizedBox(height: SpacingTokens.md),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.schedule,
                            size: 16,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: SpacingTokens.xs),
                          Text(
                            '已加入艾宾浩斯复习计划',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              )
              .animatePage(context)
              .fadeIn(delay: 600.ms, duration: 400.ms)
              .slideY(
                begin: 0.15,
                end: 0,
                delay: 600.ms,
                duration: 400.ms,
                curve: Curves.easeOutCubic,
              ),

          const SizedBox(height: SpacingTokens.lg),

          // 操作按钮
          if (_settlementError != null) ...[
            Text(
              _settlementError!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
            TextButton(
              onPressed: _isFinishing ? null : _finishQuiz,
              child: const Text('重试保存'),
            ),
          ],
          TextButton.icon(
            onPressed: _settled
                ? () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) =>
                          PoemPracticeHistoryPage(poemId: widget.poemId),
                    ),
                  )
                : null,
            icon: const Icon(Icons.history),
            label: const Text('回看作答与错句'),
          ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: !_settled
                      ? null
                      : () {
                          // 重新测试
                          _update(() {
                            _completedAt = null;
                            _petRewardIntentJson = null;
                            _settledDuration = null;
                            _progressRecorded = false;
                            _recordedProgress = null;
                            _settled = false;
                            _settlementError = null;
                            _session = null;
                            _answered = false;
                            _allowResultPop = false;
                            _fillController.clear();
                          });
                          _draft?.restart();
                          _initQuiz();
                        },
                  icon: const Icon(Icons.refresh),
                  label: const Text('再测一次'),
                ),
              ),
              const SizedBox(width: SpacingTokens.md),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _settled ? _exitWithResult : null,
                  icon: const Icon(Icons.check),
                  label: const Text('完成'),
                ),
              ),
            ],
          ).animatePage(context).fadeIn(delay: 800.ms, duration: 400.ms),
        ],
      ),
    );
  }

  Widget _buildStatItem(BuildContext context, String value, String label) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
            color: theme.colorScheme.primary,
          ),
        ),
        const SizedBox(height: SpacingTokens.xs),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
