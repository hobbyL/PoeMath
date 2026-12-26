// 口算页面负责入口选择、页面生命周期与反馈；答题状态由控制器持有。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/widgets/app_feedback.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/services/sound_service.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/celebration_dialog.dart';
import 'package:poemath/core/widgets/confetti_overlay.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/math/application/math_practice_controller.dart';
import 'package:poemath/features/math/application/math_practice_settlement_service.dart';
import 'package:poemath/features/math/application/math_practice_state.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/practice_resume_prompt.dart';
import 'package:poemath/features/math/providers/math_practice_services.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/math/widgets/math_practice_view.dart';
import 'package:poemath/features/math/widgets/session_result_dialog.dart';
import 'package:poemath/math_engine/math_engine_api.dart';

class MathPracticePage extends ConsumerStatefulWidget {
  const MathPracticePage({
    super.key,
    this.resume = false,
    this.adventureNode,
    this.fromMap = false,
  });
  final bool resume;
  final MathAdventureNode? adventureNode;
  final bool fromMap;

  @override
  ConsumerState<MathPracticePage> createState() => _MathPracticePageState();
}

class _MathPracticePageState extends ConsumerState<MathPracticePage> {
  late final MathPracticeController _controller;
  late final CelebrationController _confettiController;
  MathPracticeState get _state => _controller.state;
  // 锁定反馈/结果弹窗阶段；持久化防重入独立由控制器负责。
  bool _handlingAction = false;
  bool _leavingPractice = false;
  bool _exitApproved = false;
  String? _shownDraftSaveError;
  String? _adventureFeedback;
  Set<MathAdventureRegion> _adventureSouvenirs = const {};

  @override
  void initState() {
    super.initState();
    _controller = ref.read(mathPracticeControllerFactoryProvider)(
      widget.adventureNode,
    );
    _controller.addListener(_onStateChanged);
    _confettiController = CelebrationController();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_initialize());
    });
  }

  void _onStateChanged() {
    if (!mounted) return;
    final error = _state.draftSaveError;
    if (error != null && error != _shownDraftSaveError) {
      _shownDraftSaveError = error;
      AppFeedback.show(
        context,
        '$error，当前笔迹仍保留在本页。',
        kind: AppFeedbackKind.error,
        action: AppFeedbackAction(
          label: '重试',
          onPressed: () =>
              unawaited(_controller.saveDraft().catchError((Object _) {})),
        ),
      );
    } else if (error == null) {
      _shownDraftSaveError = null;
    }
    setState(() {});
  }

  @override
  void dispose() {
    _controller.removeListener(_onStateChanged);
    _controller.dispose();
    _confettiController.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      final draft = _controller.readDraft();
      // 弹窗前捕获一次性入口意图；取消时不消费、不删除草稿。
      final intent = widget.adventureNode == null
          ? ref.read(nextMathPracticeRequestProvider.notifier).peek()
          : null;
      if (draft != null) {
        final draftIsVertical =
            (draft['request'] as Map<String, dynamic>?)?['mode'] ==
            ProblemMode.vertical.name;
        final sameScheme =
            widget.adventureNode != null ||
            intent == null ||
            draftIsVertical == (intent.mode == ProblemMode.vertical);
        final resume = !sameScheme
            ? false
            : widget.resume
            ? true
            : await choosePracticeResume(
                context,
                widget.adventureNode?.skill.label ?? '口算',
              );
        if (!mounted) return;
        if (resume == null) {
          if (widget.adventureNode != null) {
            _returnToMap();
          } else if (context.canPop()) {
            context.pop();
          } else {
            context.go(AppRoutes.home);
          }
          return;
        }
        if (resume) {
          if (widget.adventureNode == null) {
            ref.read(nextMathPracticeRequestProvider.notifier).consume();
          }
          final result = await _controller.restore(draft);
          if (!mounted) return;
          _refreshProgress();
          if (result != null) {
            setState(() => _handlingAction = true);
            try {
              await _presentResult(result);
            } finally {
              if (mounted) setState(() => _handlingAction = false);
            }
          }
          return;
        }
        // 探险须先校验当前册次和可见关卡，才允许丢弃旧组。
        final adventureRequest = widget.adventureNode == null
            ? null
            : _adventureRequest();
        await _controller.discardDraft(draft);
        if (!mounted) return;
        _start(adventureRequest ?? _ordinaryRequest());
        return;
      }
      _start(
        widget.adventureNode == null ? _ordinaryRequest() : _adventureRequest(),
      );
    } catch (error, stack) {
      AppLogger.e(
        '续练初始化失败',
        tag: 'MathPractice',
        error: error,
        stackTrace: stack,
      );
      if (!mounted) return;
      if (_state.ready) {
        _showError('练习已恢复，进度或结算暂未保存，请重试');
      } else {
        _controller.initializationFailed(
          widget.adventureNode != null && error is StateError
              ? error.message.toString()
              : '上次练习暂时无法恢复，请返回首页放弃草稿后重试',
        );
      }
    }
  }

  MathPracticeRequest _ordinaryRequest() {
    if (_state.request case final request?) return request;
    final settings = ref.read(settingsRepositoryProvider);
    final batchSize = ref
        .read(mathBatchSizeOverrideProvider.notifier)
        .consumeOr(settings.mathBatchSize);
    final mode = ref.read(mathPracticeModeProvider);
    final modes = mode == null ? ref.read(mathPracticeModesProvider) : null;
    return ref.read(nextMathPracticeRequestProvider.notifier).consume() ??
        MathPracticeRequest(
          grade: ref.read(mathGradeProvider),
          semester: ref.read(mathSemesterProvider),
          count: batchSize,
          mode: mode,
          modes: modes,
          difficulty: DifficultyLevel.values.firstWhere(
            (d) => d.name == settings.mathDifficulty,
            orElse: () => DifficultyLevel.medium,
          ),
          operationCounts: mode == ProblemMode.vertical
              ? null
              : modes == null
              ? settings.mathOperationCounts?.forMode(mode)
              : settings.mathOperationCounts?.forModes(modes),
        );
  }

  MathPracticeRequest _adventureRequest() {
    final node = widget.adventureNode!;
    final settings = ref.read(settingsRepositoryProvider);
    if (settings.selectedGrade != node.grade ||
        settings.selectedSemester != node.semester) {
      throw StateError('学习册次已变化，请返回地图选择当前关卡');
    }
    final difficulty = DifficultyLevel.values.byName(settings.mathDifficulty);
    _controller.adventure!.assertCanStart(node, difficulty);
    return MathPracticeRequest(
      grade: node.grade,
      semester: node.semester,
      count: settings.mathBatchSize,
      difficulty: difficulty,
      skillId: node.skillId,
      adventureProfileId: _controller.profileId,
    );
  }

  void _start(MathPracticeRequest request) {
    final generated = _controller.start(request);
    if (generated.clearPreferredMode) {
      ref.read(mathPracticeModeProvider.notifier).state = null;
    }
    for (final message in generated.messages) {
      _showError(message);
    }
  }

  void _returnToMap() {
    if (!mounted || _exitApproved) return;
    setState(() => _exitApproved = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.fromMap && context.canPop()) {
        context.pop();
      } else {
        context.go(AppRoutes.mathAdventure);
      }
    });
  }

  Future<void> _leavePractice() async {
    if (_leavingPractice || _handlingAction || _state.busy) return;
    _leavingPractice = true;
    try {
      await _controller.saveBeforeLeaving();
      if (!mounted) return;
      if (widget.adventureNode != null) {
        _returnToMap();
      } else {
        _exitApproved = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (context.canPop()) {
            context.pop();
          } else {
            context.go(AppRoutes.home);
          }
        });
      }
    } catch (_) {
      if (mounted && _state.draftSaveError == null) {
        _showError('练习暂未保存，请重试返回。');
      }
    } finally {
      _leavingPractice = false;
      if (mounted) setState(() {});
    }
  }

  void _showError(String message) {
    AppFeedback.show(context, message, kind: AppFeedbackKind.error);
  }

  void _refreshProgress() {
    ref.invalidate(userStatsProvider);
    ref.invalidate(todayMathCountProvider);
    ref.invalidate(mathMistakeRepoProvider);
  }

  Future<void> _submit({String? comparison}) async {
    if (_handlingAction || _state.busy || _leavingPractice) return;
    setState(() => _handlingAction = true);
    try {
      final judgement = await _controller.submit(comparison: comparison);
      if (!mounted || judgement == null) return;
      _refreshProgress();
      ref
          .read(soundServiceProvider)
          .play(judgement.isCorrect ? SoundEffect.correct : SoundEffect.wrong);
      final haptic = ref.read(hapticServiceProvider);
      if (judgement.isCorrect) {
        await haptic.medium();
        if (mounted) _confettiController.play();
      } else {
        await haptic.heavy();
      }
    } catch (error, stack) {
      AppLogger.e(
        '答题反馈失败',
        tag: 'MathPractice',
        error: error,
        stackTrace: stack,
      );
      if (mounted && _state.draftSaveError == null) {
        _showError('本题进度暂未保存，下一步会重试，请勿强制关闭应用');
      }
    } finally {
      if (mounted) setState(() => _handlingAction = false);
    }
  }

  Future<void> _nextProblem() async {
    if (_handlingAction || _state.busy || _leavingPractice) return;
    setState(() => _handlingAction = true);
    try {
      final result = await _controller.next();
      if (!mounted) return;
      _refreshProgress();
      if (result != null) await _presentResult(result);
    } catch (error, stack) {
      AppLogger.e(
        '答题进度或结算保存失败',
        tag: 'MathPractice',
        error: error,
        stackTrace: stack,
      );
      if (mounted && _state.draftSaveError == null) {
        _showError('答题进度或结算保存失败，请重试');
      }
    } finally {
      if (mounted) setState(() => _handlingAction = false);
    }
  }

  Future<void> _presentResult(MathPracticeSettlementResult result) async {
    final session = result.session;
    final problems = _state.problems;
    final correctCount = session.correctCount;
    final duration = session.durationSeconds;
    final stars = session.starsEarned;
    if (widget.adventureNode case final node?) {
      _adventureSouvenirs = const {};
      final completion = result.adventureCompletion;
      if (completion != null) {
        _adventureSouvenirs = completion.newRegions
            .map((id) => MathAdventureRegion.fromId(id)!)
            .toSet();
        final next = MathAdventureCatalog.current(
          MathAdventureCatalog.route(
            grade: node.grade,
            semester: node.semester,
            difficulty: _state.request!.difficulty,
          ),
          completion.progress.completedSkillIds,
        );
        _adventureFeedback = completion.newRegions.isNotEmpty
            ? '收集到${_adventureSouvenirs.map((r) => r.souvenir).join('、')}！'
            : next == null
            ? '本册小路已走完，新的发现都在纪念册里。'
            : '${node.skill.label}已通过，下一站：${next.label}';
      } else {
        _adventureFeedback =
            '本组有 ${_state.records.where((r) => !r.isCorrect).length} 道错题。'
            '先看看错题，再挑战一次；整组全对才能解锁下一站。';
      }
    }

    if (!mounted) return;
    if (result.levelAfterReward > result.levelBeforeReward) {
      showCelebration(
        context,
        type: CelebrationType.levelUp,
        subtitle: result.levelAfterReward < UserStats.levelNames.length
            ? UserStats.levelNames[result.levelAfterReward]
            : '诗仙',
      );
    }

    // 普通口算沿用结算后的检查时机，探险已在清除草稿前完成成就检查。
    final newlyUnlocked =
        result.adventureAchievements ??
        await ref
            .read(achievementServiceProvider)
            .check(latestSession: session, mutation: _controller.drafts);
    if (!mounted) return;

    // 刷新首页统计 providers
    ref.invalidate(userStatsProvider);
    ref.invalidate(todayCheckInProvider);
    ref.invalidate(todayMathCountProvider);
    ref.invalidate(todayMathPracticeGroupsProvider);
    ref.invalidate(todayMathCheckInAccuracyMetProvider);
    ref.invalidate(unlockedAchievementsCountProvider);
    ref.invalidate(recentSessionsProvider);
    ref.invalidate(totalProblemsCountProvider);
    ref.invalidate(overallAccuracyProvider);

    if (!mounted) return;

    // 成就解锁庆祝
    if (newlyUnlocked.isNotEmpty) {
      _confettiController.play();
      final names = newlyUnlocked.map((a) => a.title).join('、');
      // await 到庆祝弹窗关闭为止，再弹结果对话框（避免两窗重叠）。
      await showCelebration(
        context,
        type: CelebrationType.achievement,
        subtitle: names,
      );
      if (!mounted) return;
    }

    ref.read(soundServiceProvider).playCompletion();
    final action = await showDialog<String>(
      context: context,
      // 允许点击空白收起：返回值 null 走 else 分支（返回上一页）。
      barrierDismissible: true,
      builder: (context) => SessionResultDialog(
        totalProblems: problems.length,
        correctCount: correctCount,
        durationSeconds: duration,
        starsEarned: stars,
        checkInAccuracyRequired:
            widget.adventureNode == null &&
            ref.read(dailyGoalTypesProvider).contains(DailyGoalActivity.math) &&
            !ref.read(todayMathCheckInAccuracyMetProvider),
        checkInAccuracyPercent: ref
            .read(settingsRepositoryProvider)
            .mathCheckInAccuracyPercent,
        reviewLabel: '看本轮错题（${problems.length - correctCount}）',
        adventureFeedback: _adventureFeedback,
        adventureNode: widget.adventureNode,
        adventureSouvenirs: _adventureSouvenirs,
      ),
    );

    if (!mounted) return;

    if (action == 'review') {
      if (widget.adventureNode != null) {
        await context.push(
          '${AppRoutes.mathSessionDetail}?mistakesOnly=1',
          extra: session,
        );
        if (mounted) _returnToMap();
        return;
      }
      context.pushReplacement(
        '${AppRoutes.mathSessionDetail}?mistakesOnly=1',
        extra: session,
      );
    } else if (action == 'retry') {
      _retrySession();
    } else {
      if (widget.adventureNode != null) {
        _returnToMap();
        return;
      }
      // 'home' 或 dismiss → 返回上一页。
      // 深链直达 /math/practice 时栈内没有上一页，pop 会断言失败（用户卡在
      // 结算后的空白页），此时直接回首页。
      if (context.canPop()) {
        context.pop();
      } else {
        context.go(AppRoutes.home);
      }
    }
  }

  void _retrySession() {
    try {
      final request = widget.adventureNode == null
          ? _ordinaryRequest()
          : _adventureRequest();
      _start(request);
      _adventureFeedback = null;
      _adventureSouvenirs = const {};
    } catch (error, stack) {
      AppLogger.e(
        '重新开始练习失败',
        tag: 'MathPractice',
        error: error,
        stackTrace: stack,
      );
      if (widget.adventureNode != null) {
        _returnToMap();
      } else {
        _showError('练习已失效，请返回首页重新进入');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = MathPracticeView(
      state: _state,
      busy: _handlingAction || _state.busy || _leavingPractice,
      adventureNode: widget.adventureNode,
      confettiController: _confettiController,
      onSubmit: () => unawaited(_submit()),
      onCompare: (symbol) => unawaited(_submit(comparison: symbol)),
      onNext: () => unawaited(_nextProblem()),
      onNumber: _controller.appendInput,
      onBackspace: _controller.backspace,
      onVerticalField: _controller.selectVerticalField,
      onScratchpadChanged: _controller.updateScratchpad,
      onLeavePractice: () => unawaited(_leavePractice()),
      onReturnToMap: _returnToMap,
    );
    return PopScope<Object?>(
      canPop: _exitApproved || !_state.ready || _controller.draftDisabled,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_leavePractice());
      },
      child: page,
    );
  }
}
