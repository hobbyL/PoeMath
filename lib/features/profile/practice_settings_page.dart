// lib/features/profile/practice_settings_page.dart
//
// 层级：features/profile
// 职责：配置每日参与类型与各类每日练习目标。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/routing/page_transitions.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/profile/math_practice_settings_page.dart';

class PracticeSettingsPage extends ConsumerStatefulWidget {
  const PracticeSettingsPage({super.key});

  @override
  ConsumerState<PracticeSettingsPage> createState() =>
      _PracticeSettingsPageState();
}

class _PracticeSettingsPageState extends ConsumerState<PracticeSettingsPage> {
  static const _poemMin = 1;
  static const _poemMax = 10;
  static const _mathMin = 1;
  static const _mathMax = 100;
  static const _otherGoalMin = 1;
  static const _otherGoalMax = 10;

  late int _poemGoal;
  late int _mathGroupGoal;
  late int _wordProblemGoal;
  late int _pictureStoryGoal;
  late bool _pictureStoryAiReviewEnabled;
  late Set<DailyGoalActivity> _dailyGoalTypes;
  bool _saving = false;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    final settings = ref.read(settingsRepositoryProvider);
    _poemGoal = settings.dailyPoemGoal;
    _mathGroupGoal = settings.dailyMathGroupGoal;
    _wordProblemGoal = settings.dailyWordProblemGoal;
    _pictureStoryGoal = settings.dailyPictureStoryGoal;
    _pictureStoryAiReviewEnabled = settings.pictureStoryAiReviewEnabled;
    _dailyGoalTypes = Set.of(settings.dailyGoalTypes);
    _initialized = true;
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final settings = ref.read(settingsRepositoryProvider);
    try {
      await settings.setDailyPoemGoal(_poemGoal);
      await settings.setDailyMathGroupGoal(_mathGroupGoal);
      await settings.setDailyWordProblemGoal(_wordProblemGoal);
      await settings.setDailyPictureStoryGoal(_pictureStoryGoal);
      await settings.setPictureStoryAiReviewEnabled(
        _pictureStoryAiReviewEnabled,
      );
      await settings.setDailyGoalTypes(_dailyGoalTypes);
      if (!mounted) return;

      ref.invalidate(settingsRepositoryProvider);
      ref.invalidate(dailyPoemGoalProvider);
      ref.invalidate(dailyMathGroupGoalProvider);
      ref.invalidate(dailyWordProblemGoalProvider);
      ref.invalidate(dailyPictureStoryGoalProvider);
      ref.invalidate(dailyGoalTypesProvider);
      Navigator.pop(context);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '每日练习目标保存失败',
        tag: 'PracticeSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        AppFeedback.show(context, '保存失败，请重试', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppScaffold(
      appBar: AppBar(
        title: const Text('练习设置'),
        actions: [
          IconButton(
            tooltip: '口算设置',
            onPressed: () => Navigator.of(context).push<void>(
              fadeSlideRoute(builder: (_) => const MathPracticeSettingsPage()),
            ),
            icon: const Icon(Icons.calculate_outlined),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(SpacingTokens.lg),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.check_circle_outline),
              label: Text(_saving ? '保存中…' : '保存'),
            ),
          ),
        ),
      ),
      body: SafeArea(
        child: AbsorbPointer(
          absorbing: _saving,
          child: AnimatedPageBody(
            padding: const EdgeInsets.all(SpacingTokens.lg),
            children: [
              ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '每日参与目标',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.xs),
                    Text(
                      '选择希望计入每日目标的练习类型。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    Wrap(
                      spacing: SpacingTokens.sm,
                      runSpacing: SpacingTokens.xs,
                      children: [
                        for (final activity in DailyGoalActivity.values)
                          FilterChip(
                            label: Text(activity.label),
                            selected: _dailyGoalTypes.contains(activity),
                            onSelected: (selected) {
                              setState(() {
                                if (selected) {
                                  _dailyGoalTypes.add(activity);
                                } else if (_dailyGoalTypes.length > 1) {
                                  _dailyGoalTypes.remove(activity);
                                }
                              });
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
              ColoredCard(
                key: const ValueKey('daily-practice-goals'),
                color: theme.colorScheme.primary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '每日练习量',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    ..._buildSelectedGoalControls(theme),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildSelectedGoalControls(ThemeData theme) {
    final controls = <Widget>[];
    void add(Widget control) {
      if (controls.isNotEmpty) {
        controls.add(const Divider(height: SpacingTokens.xl));
      }
      controls.add(control);
    }

    if (_dailyGoalTypes.contains(DailyGoalActivity.poem)) {
      add(
        _buildGoalControl(
          theme: theme,
          title: '诗词',
          description: '完成背诵后计入目标',
          value: _poemGoal,
          min: _poemMin,
          max: _poemMax,
          unit: '首',
          valueKey: const ValueKey('daily-poem-goal'),
          onChanged: (value) => setState(() => _poemGoal = value),
        ),
      );
    }
    if (_dailyGoalTypes.contains(DailyGoalActivity.math)) {
      add(
        _buildGoalControl(
          theme: theme,
          title: '口算',
          description: '完成一整组后计数',
          value: _mathGroupGoal,
          min: _mathMin,
          max: _mathMax,
          unit: '组',
          valueKey: const ValueKey('daily-math-group-goal'),
          onChanged: (value) => setState(() => _mathGroupGoal = value),
        ),
      );
    }
    if (_dailyGoalTypes.contains(DailyGoalActivity.wordProblem)) {
      add(
        _buildGoalControl(
          theme: theme,
          title: '应用题',
          description: '完整做完一轮计 1 次',
          value: _wordProblemGoal,
          min: _otherGoalMin,
          max: _otherGoalMax,
          unit: '次',
          valueKey: const ValueKey('daily-word-problem-goal'),
          onChanged: (value) => setState(() => _wordProblemGoal = value),
        ),
      );
    }
    final hasPictureStoryGoal = _dailyGoalTypes.contains(
      DailyGoalActivity.pictureStoryExpression,
    );
    final inlineReviewControlFits =
        MediaQuery.sizeOf(context).width >= 400 &&
        MediaQuery.textScalerOf(context).scale(1) <= 1.5;
    if (hasPictureStoryGoal) {
      if (!inlineReviewControlFits) {
        add(_buildPictureStoryAiReviewControl(theme));
      }
      add(
        _buildGoalControl(
          theme: theme,
          title: '看图表达',
          description: '相同内容按现有间隔规则计次',
          value: _pictureStoryGoal,
          min: _otherGoalMin,
          max: _otherGoalMax,
          unit: '次',
          valueKey: const ValueKey('daily-picture-story-goal'),
          onChanged: (value) => setState(() => _pictureStoryGoal = value),
          countPrefix: inlineReviewControlFits
              ? _buildPictureStoryAiReviewInlineControl(theme)
              : null,
        ),
      );
    }
    if (!hasPictureStoryGoal) {
      add(_buildPictureStoryAiReviewControl(theme));
    }
    return controls;
  }

  Widget _buildPictureStoryAiReviewSwitch() => Semantics(
    key: const ValueKey('picture-story-ai-review-setting'),
    label: '看图说话完成练习需要 AI 评审',
    hint: '开启后，完成看图说话练习时请求 AI 点评',
    child: Switch(
      value: _pictureStoryAiReviewEnabled,
      onChanged: (value) =>
          setState(() => _pictureStoryAiReviewEnabled = value),
    ),
  );

  Widget _buildPictureStoryAiReviewInlineControl(ThemeData theme) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '看图说话评审',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      _buildPictureStoryAiReviewSwitch(),
    ],
  );

  Widget _buildPictureStoryAiReviewControl(ThemeData theme) => AppTile(
    flat: true,
    icon: Icons.rate_review_outlined,
    iconColor: theme.colorScheme.primary,
    title: '看图说话完成需要 AI 评审',
    subtitle: '开启后完成练习时使用看图说话点评模型，关闭后直接完成',
    trailing: _buildPictureStoryAiReviewSwitch(),
    allowTapWithTrailing: true,
    onTap: () => setState(
      () => _pictureStoryAiReviewEnabled = !_pictureStoryAiReviewEnabled,
    ),
  );

  Widget _buildGoalControl({
    required ThemeData theme,
    required String title,
    required String description,
    required int value,
    required int min,
    required int max,
    required String unit,
    required Key valueKey,
    required ValueChanged<int> onChanged,
    Widget? countPrefix,
  }) {
    final color = theme.colorScheme.primary;
    const buttonConstraints = BoxConstraints.tightFor(
      width: SpacingTokens.xl,
      height: SpacingTokens.xl,
    );
    const buttonStyle = ButtonStyle(
      tapTargetSize: MaterialTapTargetSize.padded,
    );
    return Row(
      key: valueKey,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: theme.textTheme.titleSmall),
              Text(
                description,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (countPrefix == null) const SizedBox(width: SpacingTokens.xs),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (countPrefix != null) countPrefix,
            IconButton.filled(
              tooltip: '减少$title目标',
              onPressed: value > min ? () => onChanged(value - 1) : null,
              constraints: buttonConstraints,
              style: buttonStyle,
              padding: EdgeInsets.zero,
              iconSize: 16,
              icon: const Icon(Icons.remove),
            ),
            const SizedBox(width: SpacingTokens.xs),
            Text(
              '$value $unit',
              maxLines: 1,
              softWrap: false,
              style: theme.textTheme.bodySmall?.copyWith(
                color: color,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: SpacingTokens.xs),
            IconButton.filled(
              tooltip: '增加$title目标',
              onPressed: value < max ? () => onChanged(value + 1) : null,
              constraints: buttonConstraints,
              style: buttonStyle,
              padding: EdgeInsets.zero,
              iconSize: 16,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
      ],
    );
  }
}
