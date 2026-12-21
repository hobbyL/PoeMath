import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/confetti_overlay.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/application/math_practice_state.dart';
import 'package:poemath/features/math/widgets/math_ai_explain_sheet.dart';
import 'package:poemath/features/math/widgets/math_scratchpad_floating_panel.dart';
import 'package:poemath/features/math/widgets/math_text.dart';
import 'package:poemath/features/math/widgets/calculation_work_view.dart';
import 'package:poemath/features/math/widgets/number_keypad.dart';
import 'package:poemath/features/math/widgets/vertical_calc_widget.dart';
import 'package:poemath/features/math/widgets/vertical_process_input.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/models/vertical_attempt.dart';

/// 只显示会话状态并转发操作；不读取仓储、不保存草稿、不判分。
class MathPracticeView extends StatefulWidget {
  const MathPracticeView({
    super.key,
    required this.state,
    required this.busy,
    required this.confettiController,
    required this.onSubmit,
    required this.onCompare,
    required this.onNext,
    required this.onNumber,
    required this.onBackspace,
    required this.onVerticalField,
    required this.onScratchpadChanged,
    required this.onLeavePractice,
    required this.onReturnToMap,
    this.adventureNode,
  });

  final MathPracticeState state;
  final bool busy;
  final CelebrationController confettiController;
  final VoidCallback onSubmit;
  final ValueChanged<String> onCompare;
  final VoidCallback onNext;
  final ValueChanged<String> onNumber;
  final VoidCallback onBackspace;
  final ValueChanged<String> onVerticalField;
  final ValueChanged<MathScratchpadDocument> onScratchpadChanged;
  final VoidCallback onLeavePractice;
  final VoidCallback onReturnToMap;
  final MathAdventureNode? adventureNode;

  @override
  State<MathPracticeView> createState() => _MathPracticeViewState();
}

class _MathPracticeViewState extends State<MathPracticeView> {
  MathPracticeState get _state => widget.state;
  final ScrollController _questionAreaScrollController = ScrollController();
  bool _showSteps = false;
  bool _scratchpadOpen = false;
  bool _scratchpadExpanded = false;
  Offset? _scratchpadPosition;
  Size? _scratchpadSize;

  @override
  void didUpdateWidget(covariant MathPracticeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.sessionId != _state.sessionId ||
        oldWidget.state.index != _state.index ||
        oldWidget.state.judgement != _state.judgement) {
      _showSteps = false;
    }
  }

  @override
  void dispose() {
    _questionAreaScrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final problems = _state.problems;
    final currentIndex = _state.index;
    final correctCount = _state.correctCount;
    final problem = _state.currentProblem;
    final theme = Theme.of(context);

    if (!_state.ready || problems.isEmpty || problem == null) {
      return AppScaffold(
        appBar: AppBar(
          title: Text(widget.adventureNode == null ? '口算练习' : '数学探险'),
          leading: widget.adventureNode == null
              ? null
              : BackButton(onPressed: widget.onReturnToMap),
        ),
        body: Center(
          child: _state.generationError == null
              ? const CircularProgressIndicator()
              : Padding(
                  padding: const EdgeInsets.all(SpacingTokens.lg),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _state.generationError!,
                        textAlign: TextAlign.center,
                      ),
                      if (widget.adventureNode != null) ...[
                        const SizedBox(height: SpacingTokens.md),
                        FilledButton(
                          onPressed: widget.onReturnToMap,
                          child: const Text('回到探险地图'),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      );
    }

    final size = MediaQuery.sizeOf(context);
    final sideBySide =
        size.width >= ResponsiveLayout.mediumBreakpoint &&
        size.width > size.height;
    return AppScaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: widget.busy ? null : widget.onLeavePractice,
        ),
        title: Text('${currentIndex + 1} / ${problems.length}'),
        actions: [
          _buildAiExplainAction(context),
          Padding(
            padding: const EdgeInsets.only(right: SpacingTokens.md),
            child: Center(
              child: Text(
                '✓ $correctCount',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.semantic.success,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: sideBySide ? null : _buildAnswerControls(context),
      body: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.adventureNode case final node?)
                SafeArea(
                  top: false,
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SpacingTokens.md,
                      vertical: SpacingTokens.xs,
                    ),
                    child: Text(
                      '${node.region.title} · ${node.skill.label}\n整组全对，解锁下一站',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              // 进度属于整轮练习，横跨题目和答题操作区。
              SafeArea(
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.md,
                    vertical: SpacingTokens.sm,
                  ),
                  child: LinearProgressIndicator(
                    value: (currentIndex + 1) / problems.length,
                    backgroundColor: theme.colorScheme.primary.withValues(
                      alpha: 0.1,
                    ),
                    color: theme.colorScheme.primary,
                    borderRadius: BorderRadius.circular(
                      SpacingTokens.radiusSmall,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: sideBySide && _state.judgement == null
                    ? SafeArea(
                        top: false,
                        bottom: false,
                        child: Row(
                          key: const ValueKey('math-practice-split-layout'),
                          children: [
                            Expanded(
                              child: SafeArea(
                                top: false,
                                left: false,
                                right: false,
                                child: _buildQuestionArea(context),
                              ),
                            ),
                            Expanded(
                              child: SafeArea(
                                top: false,
                                left: false,
                                right: false,
                                child: Align(
                                  alignment: Alignment.center,
                                  child: SingleChildScrollView(
                                    child: _buildAnswerControls(context),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : _buildQuestionArea(
                        context,
                        showNextProblemButton: sideBySide,
                      ),
              ),
            ],
          ),
          ConfettiOverlay(controller: widget.confettiController),
          if (_state.currentProblem != null)
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final inset = SpacingTokens.md;
                  // Scaffold 已扣除顶栏和底部答题区；旋转后还需重新扣除
                  // 当前安全区和浮窗边距，尺寸、拖动和拉伸共用这一区域。
                  final safePadding = MediaQuery.paddingOf(context);
                  final bounds = Rect.fromLTWH(
                    safePadding.left + inset,
                    inset,
                    (constraints.maxWidth - safePadding.horizontal - inset * 2)
                        .clamp(0.0, constraints.maxWidth)
                        .toDouble(),
                    (constraints.maxHeight - safePadding.bottom - inset * 2)
                        .clamp(0.0, constraints.maxHeight)
                        .toDouble(),
                  );
                  final maxWidth = bounds.width;
                  final maxHeight = bounds.height;
                  final landscape = maxWidth > maxHeight;
                  final defaultWidth = maxWidth
                      .clamp(0.0, MathScratchpadFloatingPanel.preferredWidth)
                      .toDouble();
                  final defaultHeight = maxHeight
                      .clamp(0.0, landscape ? 190.0 : 250.0)
                      .toDouble();
                  final panelWidth = _scratchpadExpanded
                      ? maxWidth
                      : (_scratchpadSize?.width ?? defaultWidth)
                            .clamp(0.0, maxWidth)
                            .toDouble();
                  final panelHeight = _scratchpadExpanded
                      ? maxHeight
                      : (_scratchpadSize?.height ?? defaultHeight)
                            .clamp(0.0, maxHeight)
                            .toDouble();
                  final initial = Offset(
                    landscape ? bounds.left : bounds.right - panelWidth,
                    bounds.top,
                  );
                  final position = _scratchpadExpanded
                      ? bounds.topLeft
                      : _scratchpadPosition ?? initial;
                  final clamped = Offset(
                    bounds.left +
                        (position.dx - bounds.left)
                            .clamp(0.0, maxWidth - panelWidth)
                            .toDouble(),
                    bounds.top +
                        (position.dy - bounds.top)
                            .clamp(0.0, maxHeight - panelHeight)
                            .toDouble(),
                  );
                  if (!_scratchpadOpen) {
                    if (_state.judgement != null) {
                      return const SizedBox.shrink();
                    }
                    return Stack(
                      children: [
                        PositionedDirectional(
                          end: inset,
                          bottom: inset,
                          child: _buildScratchpadButton(),
                        ),
                      ],
                    );
                  }
                  return Stack(
                    children: [
                      Positioned(
                        left: clamped.dx,
                        top: clamped.dy,
                        width: panelWidth,
                        height: panelHeight,
                        child: MathScratchpadFloatingPanel(
                          key: ValueKey('${_state.sessionId}-${_state.index}'),
                          document:
                              _state.scratchpads[_state.index] ??
                              const MathScratchpadDocument.empty(),
                          onChanged: widget.onScratchpadChanged,
                          expanded: _scratchpadExpanded,
                          onResize: (expanded) => setState(() {
                            _scratchpadExpanded = expanded;
                          }),
                          onSizeChanged: (size) => setState(() {
                            final availableWidth = bounds.right - clamped.dx;
                            final availableHeight = bounds.bottom - clamped.dy;
                            _scratchpadSize = Size(
                              size.width
                                  .clamp(
                                    MathScratchpadFloatingPanel.minimumWidth
                                        .clamp(0.0, availableWidth),
                                    availableWidth,
                                  )
                                  .toDouble(),
                              size.height
                                  .clamp(
                                    MathScratchpadFloatingPanel.minimumHeight
                                        .clamp(0.0, availableHeight),
                                    availableHeight,
                                  )
                                  .toDouble(),
                            );
                            _scratchpadExpanded = false;
                            _scratchpadPosition = clamped;
                          }),
                          onMove: (delta) => setState(() {
                            _scratchpadPosition = clamped + delta;
                          }),
                          onClose: () => setState(() {
                            _scratchpadOpen = false;
                            _scratchpadExpanded = false;
                          }),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildQuestionArea(
    BuildContext context, {
    bool showNextProblemButton = false,
  }) {
    final currentIndex = _state.index;
    final problem = _state.currentProblem!;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SpacingTokens.md,
        vertical: SpacingTokens.sm,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final filledAnswer = _state.judgement == null
              ? null
              : _state.judgement!.isCorrect
              ? problem.answerText
              : _userAnswerOfCurrent();
          final questionText = filledAnswer == null
              ? problem.problemText
              : problem.problemText.replaceFirst(
                  problem.mode.isComparison ? '○' : '?',
                  filledAnswer,
                );
          final questionContent = KeyedSubtree(
            key: ValueKey('q_$currentIndex'),
            child:
                (problem.mode == ProblemMode.vertical
                        ? VerticalCalcWidget(
                            problem: problem,
                            answerText: filledAnswer,
                            answerIsCorrect:
                                _state.judgement?.isCorrect ?? false,
                          ) as Widget
                        : MathText(
                            questionText,
                            style: TypographyTokens.mathProblemStyle(
                              color: theme.colorScheme.onSurface,
                            ),
                            textAlign: TextAlign.center,
                          ))
                    .animatePage(context)
                    .fadeIn(duration: 350.ms)
                    .slideX(
                      begin: 0.12,
                      end: 0,
                      duration: 350.ms,
                      curve: Curves.easeOutCubic,
                    ),
          );
          final isInlineFeedback =
              showNextProblemButton && _state.judgement != null;
          final judgementFeedback = _state.judgement == null
              ? null
              : _buildJudgementFeedback(context)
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
                      color: _state.judgement!.isCorrect
                          ? theme.semantic.success.withValues(alpha: 0.3)
                          : Colors.transparent,
                    );
          final viewportSize = MediaQuery.sizeOf(context);
          final keepQuestionVisible =
              viewportSize.width > viewportSize.height &&
              _state.judgement != null &&
              !_state.judgement!.isCorrect &&
              _showSteps;
          if (keepQuestionVisible) {
            return LayoutBuilder(
              builder: (context, constraints) => Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: constraints.maxHeight * 0.6,
                    ),
                    child: SingleChildScrollView(
                      key: const ValueKey(
                        'math-practice-landscape-question-scroll',
                      ),
                      primary: false,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: questionContent,
                      ),
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                  Expanded(
                    child: SingleChildScrollView(
                      key: const ValueKey(
                        'math-practice-landscape-steps-scroll',
                      ),
                      primary: false,
                      child: Column(
                        children: [
                          judgementFeedback!,
                          const SizedBox(height: SpacingTokens.md),
                          _buildStepsSection(
                            context,
                            showNextProblemButton: showNextProblemButton,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          }
          final question = Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (isInlineFeedback)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(child: questionContent),
                    const SizedBox(width: SpacingTokens.lg),
                    if (_state.judgement!.isCorrect)
                      judgementFeedback!
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * 0.45,
                        ),
                        child: judgementFeedback!,
                      ),
                  ],
                )
              else
                questionContent,
              if (_state.judgement != null && !isInlineFeedback) ...[
                const SizedBox(height: SpacingTokens.xl),
                judgementFeedback!,
              ],
              if (_state.judgement != null) ...[
                const SizedBox(height: SpacingTokens.md),
                if (_state.judgement!.correctSteps.isNotEmpty ||
                    showNextProblemButton)
                  _buildStepsSection(
                    context,
                    showNextProblemButton: showNextProblemButton,
                  ),
              ],
            ],
          );
          return SingleChildScrollView(
            controller: _questionAreaScrollController,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  question,
                  if (_state.judgement == null && !problem.mode.isComparison)
                    _buildAnswerInput(context),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildJudgementFeedback(BuildContext context) {
    final judgement = _state.judgement!;
    final problem = _state.currentProblem!;
    final theme = Theme.of(context);

    final feedbackRow = Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: SpacingTokens.sm,
      runSpacing: SpacingTokens.xs,
      children: [
        Icon(
          judgement.isCorrect
              ? Icons.check_circle_rounded
              : Icons.lightbulb_outline_rounded,
          color: judgement.isCorrect
              ? theme.semantic.success
              : theme.colorScheme.error,
          size: 24,
        ),
        Text(
          judgement.isCorrect ? '回答正确！' : '再想想',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: judgement.isCorrect
                ? theme.semantic.success
                : theme.colorScheme.error,
          ),
        ),
        if (!judgement.isCorrect) ...[
          Text(
            '正确答案：${problem.answerText}',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ],
      ],
    );

    if (judgement.isCorrect) return Center(child: feedbackRow);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        feedbackRow,
        if (judgement.diagnosis != null) ...[
          const SizedBox(height: SpacingTokens.xs),
          Text(
            judgement.diagnosis!.message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  bool _shouldShowStepResultHint(
    SolutionStep step, {
    required int index,
    required int stepCount,
    required String answerText,
  }) {
    final resultHint = step.resultHint.trim();
    if (resultHint.isEmpty) return false;
    final resultAlreadyInEquation = RegExp(
      '(?:=|＝)\\s*${RegExp.escape(resultHint)}\$',
    ).hasMatch(_stepDescription(step).trim());
    return !resultAlreadyInEquation &&
        !(index == stepCount - 1 && resultHint == answerText);
  }

  String _stepDescription(SolutionStep step) {
    final description = step.description.trimRight();
    final resultHint = step.resultHint.trim();
    final equalsIndex = step.expression.lastIndexOf('=');
    if (resultHint.isEmpty || equalsIndex < 0) return step.description;

    final expressionResult = step.expression.substring(equalsIndex + 1).trim();
    if (expressionResult != resultHint) return step.description;
    final expression = step.expression.substring(0, equalsIndex).trimRight();
    if (!description.endsWith(expression)) return step.description;
    return '$description = $resultHint';
  }

  Widget _buildStepsSection(
    BuildContext context, {
    bool showNextProblemButton = false,
  }) {
    final judgement = _state.judgement!;
    final theme = Theme.of(context);
    final answerText = _state.currentProblem!.answerText;
    final steps = judgement.correctSteps
        .where(
          (step) =>
              step.description.trim() != '最终结果' ||
              step.resultHint.trim() != answerText,
        )
        .toList(growable: false);
    final hasSteps = judgement.correctSteps.isNotEmpty;

    final stepsButton = hasSteps
        ? TextButton.icon(
            onPressed: () {
              if (!_showSteps &&
                  MediaQuery.sizeOf(context).width >
                      MediaQuery.sizeOf(context).height &&
                  _questionAreaScrollController.hasClients) {
                _questionAreaScrollController.jumpTo(0);
              }
              setState(() => _showSteps = !_showSteps);
            },
            icon: Icon(_showSteps ? Icons.expand_less : Icons.expand_more),
            label: Text(_showSteps ? '收起解题步骤' : '查看解题步骤'),
          )
        : null;

    return Column(
      children: [
        if (showNextProblemButton)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (stepsButton != null) ...[
                  stepsButton,
                  const SizedBox(width: SpacingTokens.sm),
                ],
                _buildNextProblemButton(),
                if (!_scratchpadOpen) ...[
                  const SizedBox(width: SpacingTokens.sm),
                  _buildScratchpadButton(),
                ],
              ],
            ),
          )
        else if (stepsButton != null)
          stepsButton,
        if (_showSteps)
          Center(
            child: ConstrainedBox(
              key: const ValueKey('math-practice-steps-content'),
              constraints: const BoxConstraints(
                maxWidth: ResponsiveLayout.mediumBreakpoint,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < steps.length; i++) ...[
                    if (i > 0) const SizedBox(height: SpacingTokens.sm),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          key: ValueKey('math-practice-step-marker-${i + 1}'),
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${i + 1}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              // 实色主色底与 onPrimary 前景配对，跟随亮暗主题。
                              color: theme.colorScheme.onPrimary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Flexible(
                          fit: FlexFit.loose,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _stepDescription(steps[i]),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                              if (steps[i].calculationWork case final work?)
                                CalculationWorkView(work: work),
                              if (_shouldShowStepResultHint(
                                steps[i],
                                index: i,
                                stepCount: steps.length,
                                answerText: answerText,
                              ))
                                Text(
                                  steps[i].resultHint,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: SpacingTokens.sm),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        key: ValueKey(
                          'math-practice-step-marker-${steps.length + 1}',
                        ),
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '${steps.length + 1}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onPrimary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: SpacingTokens.sm),
                      Text(
                        '最终结果：$answerText',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// AppBar 的 AI 解析入口：宽屏图标+文字，窄屏仅图标（参考口算页顶部导航）。
  /// 只做讲解展示，不参与判分/错题/统计；未判分时不显示。
  Widget _buildAiExplainAction(BuildContext context) {
    final problem = _state.currentProblem;
    final judgement = _state.judgement;
    if (problem == null || judgement == null) return const SizedBox.shrink();
    final isWide = MediaQuery.sizeOf(context).width >= 420;
    void open() => showMathAiExplainSheet(
      context,
      problemText: problem.problemText,
      correctAnswer: problem.answerText,
      userAnswer: judgement.isCorrect ? null : _userAnswerOfCurrent(),
      diagnosisCategory: judgement.diagnosis?.category,
    );
    return isWide
        ? TextButton.icon(
            onPressed: open,
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            label: const Text('AI 帮我讲'),
          )
        : IconButton(
            onPressed: open,
            // 与宽屏按钮同尺寸（18）：默认 24 的实心图标在仅图标态下偏大。
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            tooltip: 'AI 帮我讲',
          );
  }

  String? _userAnswerOfCurrent() => _state.currentAnswer;

  Widget _buildNextProblemButton() {
    final isLastProblem = _state.index + 1 >= _state.problems.length;
    return FilledButton.icon(
      key: const ValueKey('math-next-problem-button'),
      onPressed: widget.busy ? null : widget.onNext,
      icon: const Icon(Icons.arrow_forward_rounded),
      iconAlignment: IconAlignment.end,
      label: Text(isLastProblem ? '查看成绩' : '下一题'),
    );
  }

  Widget _buildScratchpadButton() => FilledButton.tonalIcon(
    key: const ValueKey('math-scratchpad-open'),
    onPressed: () => setState(() {
      _scratchpadOpen = true;
    }),
    icon: const Icon(Icons.edit_note_rounded),
    label: const Text('草稿'),
  );

  Widget _buildAnswerControls(BuildContext context) {
    if (_state.judgement != null) {
      // 已作答，显示"下一题"按钮
      return SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.md,
          vertical: SpacingTokens.sm,
        ),
        child:
            Row(
                  children: [
                    Expanded(child: _buildNextProblemButton()),
                    if (!_scratchpadOpen) ...[
                      const SizedBox(width: SpacingTokens.sm),
                      _buildScratchpadButton(),
                    ],
                  ],
                )
                .animatePage(context)
                .fadeIn(duration: 250.ms)
                .slideY(
                  begin: 0.2,
                  end: 0,
                  duration: 250.ms,
                  curve: Curves.easeOutCubic,
                ),
      );
    }

    // 比大小模式：显示 > < = 三个按钮
    final problem = _state.currentProblem;
    if (problem?.mode.isComparison ?? false) {
      return SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.md,
          vertical: SpacingTokens.sm,
        ),
        child: _buildCompareButtons(context),
      );
    }

    final process = problem != null && VerticalAttempt.supports(problem);
    return NumberKeypad(
      onNumberTap: widget.onNumber,
      onBackspace: widget.onBackspace,
      onSubmit: widget.onSubmit,
      submitEnabled:
          !widget.busy &&
          (process
              ? _state.verticalAttempt.complete(problem)
              : _state.input.isNotEmpty),
      showDecimal: problem?.answerHasDecimalPoint ?? false,
      showEllipsis: problem?.resultForm == ResultForm.withRemainder,
      showSlash: problem?.resultForm == ResultForm.fraction,
      showNegative: problem?.result.isNegative ?? false,
    );
  }

  /// 作答内容位于可滚动题目区，数字键盘独立位于底部或横屏右侧。
  Widget _buildAnswerInput(BuildContext context) {
    final problem = _state.currentProblem;
    // 余数模式：显示商…余格式提示
    final isRemainder = problem?.resultForm == ResultForm.withRemainder;

    // 数字键盘独立布局，此处仅展示当前输入。
    final theme = Theme.of(context);
    final process = problem != null && VerticalAttempt.supports(problem);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (process)
          VerticalProcessInput(
            problem: problem,
            attempt: _state.verticalAttempt,
            selectedField: _state.verticalField,
            onSelect: widget.onVerticalField,
          )
        else
          ColoredCard(
            color: theme.colorScheme.primary,
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: SpacingTokens.md,
              vertical: SpacingTokens.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _state.input.isEmpty
                      ? (isRemainder ? '输入答案（格式：商…余）' : '输入答案')
                      : _state.input,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: TypographyTokens.fsTitle,
                    fontWeight: FontWeight.bold,
                    color: _state.input.isEmpty
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.onSurface,
                  ),
                ),
                if (isRemainder && _state.input.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: SpacingTokens.xs),
                    child: Text(
                      '例如：3…2',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (problem?.mode == ProblemMode.vertical && !process)
          Padding(
            padding: const EdgeInsets.only(top: SpacingTokens.xs),
            child: Text('请使用数字键盘填写完整结果。', style: theme.textTheme.bodySmall),
          ),
      ],
    );
  }

  /// 比大小模式的三个按钮：> < =
  Widget _buildCompareButtons(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        for (final symbol in const ['<', '=', '>']) ...[
          if (symbol != '<') const SizedBox(width: SpacingTokens.md),
          Expanded(
            child: SizedBox(
              height: 64,
              child: OutlinedButton(
                onPressed: () => widget.onCompare(symbol),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: theme.colorScheme.primary, width: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      SpacingTokens.radiusMedium,
                    ),
                  ),
                ),
                child: Text(
                  symbol,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
