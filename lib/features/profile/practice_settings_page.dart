// lib/features/profile/practice_settings_page.dart
//
// 层级：features/profile
// 职责：练习设置子页面 — 每组题数、练习难度、每日目标。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/domain/math_check_in_eligibility.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/core/utils/logger.dart';

class PracticeSettingsPage extends ConsumerStatefulWidget {
  const PracticeSettingsPage({super.key});

  @override
  ConsumerState<PracticeSettingsPage> createState() =>
      _PracticeSettingsPageState();
}

class _PracticeSettingsPageState extends ConsumerState<PracticeSettingsPage> {
  late int _poemGoal;
  late int _mathGroupGoal;
  late int _mathCheckInAccuracyPercent;
  late Set<DailyGoalActivity> _dailyGoalTypes;
  late int _batchSize;
  late DifficultyLevel _difficulty;
  late PracticeModes? _practiceModes;
  OperationCounts? _operationCounts;
  String? _selectionNotice;
  bool _saving = false;
  bool _initialized = false;

  static const int _poemMin = 1;
  static const int _poemMax = 10;
  static const int _mathMin = 1;
  static const int _mathMax = 100;
  static const int _mathStep = 1;
  static const int _mathCheckInAccuracyMinPercent =
      MathCheckInEligibility.minimumConfigurableAccuracyPercent;
  static const int _mathCheckInAccuracyMaxPercent =
      MathCheckInEligibility.maximumConfigurableAccuracyPercent;
  static const _batchOptions = [5, 10, 15, 20, 30, 50, 100];
  static const _modeOptions = <(ProblemMode?, String, IconData)>[
    (null, '综合', Icons.shuffle_rounded),
    (ProblemMode.findResult, '直接计算', Icons.calculate_outlined),
    (ProblemMode.findMissing, '求未知', Icons.help_outline_rounded),
    (ProblemMode.compare, '比大小', Icons.compare_arrows_rounded),
    (ProblemMode.chain, '连续运算', Icons.link_rounded),
    (ProblemMode.withBrackets, '带括号', Icons.data_array_rounded),
    (ProblemMode.mixedArithmetic, '无括号混合运算', Icons.calculate_outlined),
    (ProblemMode.bracketArithmetic, '带括号混合运算', Icons.data_array_rounded),
    (ProblemMode.tableFill, '表内乘除法填空', Icons.help_outline_rounded),
    (ProblemMode.tableCompare, '表内乘除算式比大小', Icons.compare_arrows_rounded),
    (ProblemMode.maxMissing, '乘除法最大填几', Icons.arrow_upward_rounded),
    (ProblemMode.minMissing, '乘除法最小填几', Icons.arrow_downward_rounded),
  ];

  OperationCounts? get _effectiveOperationCounts =>
      OperationCounts.configurableForModes(_practiceModes).isEmpty
      ? null
      : _operationCounts;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      final settings = ref.read(settingsRepositoryProvider);
      _poemGoal = ref.read(dailyPoemGoalProvider);
      _mathGroupGoal = ref.read(dailyMathGroupGoalProvider);
      _mathCheckInAccuracyPercent = settings.mathCheckInAccuracyPercent;
      _dailyGoalTypes = Set.of(ref.read(dailyGoalTypesProvider));
      _batchSize = settings.mathBatchSize;
      _difficulty = _parseDifficulty(settings.mathDifficulty);
      _practiceModes = ref.read(mathPracticeModesProvider);
      _operationCounts = settings.mathOperationCounts;
      _reconcileSelection();
      _initialized = true;
    }
  }

  DifficultyLevel _parseDifficulty(String name) {
    return DifficultyLevel.values.firstWhere(
      (d) => d.name == name,
      orElse: () => DifficultyLevel.medium,
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    _reconcileSelection();
    setState(() => _saving = true);
    final settings = ref.read(settingsRepositoryProvider);
    try {
      await settings.setDailyPoemGoal(_poemGoal);
      await settings.setDailyMathGroupGoal(_mathGroupGoal);
      await settings.setDailyGoalTypes(_dailyGoalTypes);
      await settings.setMathBatchSize(_batchSize);
      await settings.setMathCheckInAccuracyPercent(_mathCheckInAccuracyPercent);
      await settings.setMathDifficulty(_difficulty.name);
      await settings.setMathPracticeModes(_practiceModes);
      await settings.setMathOperationCounts(_effectiveOperationCounts);
      if (!mounted) return;

      ref.read(mathDifficultyProvider.notifier).state = _difficulty;
      ref.read(mathPracticeModeProvider.notifier).state =
          _practiceModes?.singleMode;
      ref.invalidate(settingsRepositoryProvider);
      ref.invalidate(dailyPoemGoalProvider);
      ref.invalidate(dailyMathGroupGoalProvider);
      ref.invalidate(dailyGoalTypesProvider);
      Navigator.pop(context);
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '练习设置保存失败',
        tag: 'PracticeSettings',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AppScaffold(
      appBar: AppBar(title: const Text('练习设置')),
      body: SafeArea(
        child: AbsorbPointer(
          absorbing: _saving,
          child: AnimatedPageBody(
            padding: const EdgeInsets.all(SpacingTokens.lg),
            children: [
              // ============ 每组题数 ============
              ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.format_list_numbered_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Text(
                          '每组题数',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    Wrap(
                      spacing: SpacingTokens.sm,
                      children: _batchOptions.map((n) {
                        return ChoiceChip(
                          label: Text('$n 题'),
                          selected: _batchSize == n,
                          onSelected: (_) => setState(() => _batchSize = n),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),

              // ============ 练习模式 ============
              _buildModeCard(theme),
              if (OperationCounts.configurableForModes(_practiceModes)
                  .isNotEmpty) ...[
                const SizedBox(height: SpacingTokens.md),
                _buildOperationCountCard(theme),
              ],
              const SizedBox(height: SpacingTokens.md),

              // ============ 练习难度 ============
              ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.speed_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Text(
                          '练习难度',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    Wrap(
                      spacing: SpacingTokens.sm,
                      children: DifficultyLevel.values.map((d) {
                        return ChoiceChip(
                          avatar: Icon(_difficultyIcon(d), size: 16),
                          label: Text(d.label),
                          selected: _difficulty == d,
                          onSelected: (_) => setState(() {
                            _difficulty = d;
                            _reconcileSelection();
                          }),
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: SpacingTokens.xs),
                    Text(
                      _difficulty.desc,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),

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

              // ============ 每日诗词目标 ============
              ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.menu_book_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Text(
                          '每日诗词背诵',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    _buildCounter(
                      theme: theme,
                      value: _poemGoal,
                      min: _poemMin,
                      max: _poemMax,
                      step: 1,
                      unit: '首',
                      color: theme.colorScheme.primary,
                      onChanged: (v) => setState(() => _poemGoal = v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: SpacingTokens.md),

              // ============ 每日口算目标 ============
              ColoredCard(
                key: const ValueKey('daily-math-group-goal'),
                color: theme.colorScheme.primary,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.calculate_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Text(
                          '每日口算组数',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SpacingTokens.md),
                    _buildCounter(
                      theme: theme,
                      value: _mathGroupGoal,
                      min: _mathMin,
                      max: _mathMax,
                      step: _mathStep,
                      unit: '组',
                      color: theme.colorScheme.primary,
                      onChanged: (v) => setState(() => _mathGroupGoal = v),
                    ),
                    const SizedBox(height: SpacingTokens.sm),
                    Text(
                      '每天 $_mathGroupGoal 组，每组 $_batchSize 题，共 ${_mathGroupGoal * _batchSize} 题。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: SpacingTokens.xs),
                    Text(
                      '完整做完一组才计数；完成一次有作答的挑战也计 1 组。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: SpacingTokens.md),

              // ============ 口算打卡正确率 ==========
              ColoredCard(
                color: theme.colorScheme.primary,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.verified_outlined,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Expanded(
                          child: Text(
                            '口算打卡正确率',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Text(
                          '$_mathCheckInAccuracyPercent%',
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: SpacingTokens.xs),
                    Text(
                      '普通口算或挑战达到此正确率后，才计入口算打卡。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    Slider(
                      key: const ValueKey('math-check-in-accuracy-slider'),
                      min: _mathCheckInAccuracyMinPercent.toDouble(),
                      max: _mathCheckInAccuracyMaxPercent.toDouble(),
                      divisions:
                          _mathCheckInAccuracyMaxPercent -
                          _mathCheckInAccuracyMinPercent,
                      value: _mathCheckInAccuracyPercent.toDouble(),
                      label: '$_mathCheckInAccuracyPercent%',
                      semanticFormatterCallback: (value) =>
                          '口算打卡正确率至少 ${value.round()}%',
                      onChanged: (value) => setState(
                        () => _mathCheckInAccuracyPercent = value.round(),
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '$_mathCheckInAccuracyMinPercent%',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        Text(
                          '$_mathCheckInAccuracyMaxPercent%',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              const SizedBox(height: SpacingTokens.xl),

              // 保存按钮
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(_saving ? '保存中…' : '保存'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildModeCard(ThemeData theme) {
    return ColoredCard(
      key: const ValueKey('practice-modes'),
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.gamepad_outlined,
                color: theme.colorScheme.primary,
                size: 20,
              ),
              const SizedBox(width: SpacingTokens.sm),
              Text(
                '普通方案题型',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: SpacingTokens.md),
          Wrap(
            spacing: SpacingTokens.sm,
            runSpacing: SpacingTokens.xs,
            children: _modeOptions.map((m) {
              final (mode, label, icon) = m;
              return FilterChip(
                avatar: Icon(icon, size: 16),
                label: Text(label),
                selected: mode == null
                    ? _practiceModes == null
                    : (_practiceModes?.contains(mode) ?? false),
                onSelected: mode == null || _supportedModes.contains(mode)
                    ? (selected) => setState(() {
                        if (mode == null) {
                          _practiceModes = null;
                        } else {
                          final values =
                              _practiceModes?.values.toSet() ?? <ProblemMode>{};
                          if (selected) {
                            values.add(mode);
                          } else {
                            values.remove(mode);
                          }
                          _practiceModes = values.isEmpty
                              ? null
                              : PracticeModes(values);
                        }
                        _reconcileSelection();
                      })
                    : null,
              );
            }).toList(),
          ),
          const SizedBox(height: SpacingTokens.xs),
          Text(
            '题型可多选，所选题型均匀混合；综合按年级学期和难度自动出题，竖式通过独立入口练习',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_practiceModes?.values.any(
                (mode) => OperationCounts.supportedForMode(mode).length == 1,
              ) ??
              false) ...[
            const SizedBox(height: SpacingTokens.xs),
            Text('固定题型按自身规则出题，不受计算步数影响。', style: theme.textTheme.bodySmall),
          ],
          if (_practiceModes?.values.any((mode) => mode.isExtremum) ??
              false) ...[
            const SizedBox(height: SpacingTokens.xs),
            Text('空格与除法的商都填正整数；除法必须整除', style: theme.textTheme.bodySmall),
          ],
          if (_selectionNotice != null &&
              OperationCounts.configurableForModes(_practiceModes).isEmpty) ...[
            const SizedBox(height: SpacingTokens.sm),
            Text(_selectionNotice!, style: theme.textTheme.bodySmall),
          ],
        ],
      ),
    );
  }

  Set<ProblemMode> get _supportedModes => MathEngine.supportedModes(
    grade: ref.read(mathGradeProvider),
    semester: ref.read(mathSemesterProvider),
    difficulty: _difficulty,
    explicitOperationCounts: _effectiveOperationCounts != null,
  );

  void _reconcileSelection() {
    _selectionNotice = null;
    final kept = _practiceModes?.retaining(_supportedModes);
    if (kept != _practiceModes) {
      _practiceModes = kept;
      _selectionNotice = kept == null
          ? '当前年级或难度不支持原题型，已调整为综合练习'
          : '已移除当前年级或难度不支持的题型';
    }
    if (OperationCounts.configurableForModes(_practiceModes).isEmpty) return;
    final adjusted = _operationCounts?.forModes(_practiceModes);
    if (adjusted != _operationCounts) {
      _operationCounts = adjusted;
      _selectionNotice =
          '当前题型支持${(OperationCounts.configurableForModes(_practiceModes).toList()..sort()).join('、')}步计算，已调整为${adjusted!.values.join('、')}步';
    }
  }

  Widget _buildOperationCountCard(ThemeData theme) {
    final supported = OperationCounts.configurableForModes(_practiceModes);
    final applicableModes = _modeOptions
        .where((option) {
          final mode = option.$1;
          return mode != null &&
              (_practiceModes?.contains(mode) ?? false) &&
              OperationCounts.supportedForMode(mode).length > 1;
        })
        .map((option) => option.$2)
        .join('、');
    return ColoredCard(
      key: const ValueKey('practice-calculation-steps'),
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '计算步数',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: SpacingTokens.sm),
          Wrap(
            spacing: SpacingTokens.sm,
            runSpacing: SpacingTokens.xs,
            children: [
              ChoiceChip(
                label: const Text('自动'),
                selected: _operationCounts == null,
                onSelected: (_) => setState(() {
                  _operationCounts = null;
                  _reconcileSelection();
                }),
              ),
              for (final count in [1, 2, 3].where(supported.contains))
                FilterChip(
                  label: Text('$count 步'),
                  selected: _operationCounts?.contains(count) ?? false,
                  onSelected: (selected) {
                    final values = _operationCounts?.values.toSet() ?? <int>{};
                    if (selected) {
                      values.add(count);
                    } else if (values.length > 1) {
                      values.remove(count);
                    } else {
                      setState(() => _selectionNotice = '至少保留一种计算步数');
                      return;
                    }
                    setState(() {
                      _operationCounts = OperationCounts(values);
                      _reconcileSelection();
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: SpacingTokens.sm),
          Text(
            _practiceModes == null
                ? '适用于综合方案中的可变步数题型。'
                : '适用：$applicableModes。固定题型按自身规则出题。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: SpacingTokens.xs),
          Text(
            _operationCounts == null
                ? '按题型和难度自动安排计算步数。'
                : '按${_operationCounts!.values.join('、')}步均匀出题；组合题使用整数。',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: SpacingTokens.xs),
          Text(
            '2 步：8 + 5 − 3\n3 步：8 + 5 − 3 + 2',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_selectionNotice != null) ...[
            const SizedBox(height: SpacingTokens.sm),
            Text(_selectionNotice!, style: theme.textTheme.bodySmall),
          ],
        ],
      ),
    );
  }

  IconData _difficultyIcon(DifficultyLevel d) {
    return switch (d) {
      DifficultyLevel.easy => Icons.sentiment_satisfied_outlined,
      DifficultyLevel.medium => Icons.sentiment_neutral_outlined,
      DifficultyLevel.hard => Icons.local_fire_department_outlined,
    };
  }

  Widget _buildCounter({
    required ThemeData theme,
    required int value,
    required int min,
    required int max,
    required int step,
    required String unit,
    required Color color,
    required ValueChanged<int> onChanged,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton.filled(
          onPressed: value > min
              ? () => onChanged((value - step).clamp(min, max))
              : null,
          icon: const Icon(Icons.remove),
          style: IconButton.styleFrom(
            backgroundColor: color.withValues(alpha: 0.12),
            foregroundColor: color,
            disabledBackgroundColor: theme.colorScheme.onSurface.withValues(
              alpha: 0.05,
            ),
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: SpacingTokens.xs,
            children: [
              Text(
                '$value',
                style: theme.textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
              Text(unit, style: theme.textTheme.titleMedium),
            ],
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        IconButton.filled(
          onPressed: value < max
              ? () => onChanged((value + step).clamp(min, max))
              : null,
          icon: const Icon(Icons.add),
          style: IconButton.styleFrom(
            backgroundColor: color.withValues(alpha: 0.12),
            foregroundColor: color,
            disabledBackgroundColor: theme.colorScheme.onSurface.withValues(
              alpha: 0.05,
            ),
          ),
        ),
      ],
    );
  }
}
