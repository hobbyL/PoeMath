// lib/features/poem/poem_recite_mode_page.dart
//
// 背诵模式选择页：展示诗词元信息 + 练习模式卡片 + 诗文预览折叠区。

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/theme/poem_theme.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/features/poem/poem_practice_switch_dialog.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';

class PoemReciteModePage extends ConsumerWidget {
  const PoemReciteModePage({super.key, required this.poemId});

  final String poemId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final poem = ref.watch(poemByIdProvider(poemId));
    final theme = Theme.of(context);

    if (poem == null) {
      return AppScaffold(
        backgroundScene: PineInkScene.branch,
        appBar: AppBar(title: const Text('选择模式')),
        body: const AppEmptyState(
          icon: Icons.menu_book_outlined,
          title: '诗词未找到',
          description: '请返回诗词列表重新选择。',
        ),
      );
    }

    final gradeText = poem.grade != null ? '${poem.grade}年级' : '';
    final diffText = '难度 ${'★' * poem.difficulty}';

    return AppScaffold(
      backgroundScene: PineInkScene.branch,
      appBar: AppBar(title: const Text('选择练习模式')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(SpacingTokens.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部：诗词元信息
            ColoredCard(
              color: theme.colorScheme.primary,
              child: Column(
                children: [
                  Text(
                    poem.title,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: SpacingTokens.xs),
                  Text(
                    '〔${poem.dynasty}〕${poem.author}',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (gradeText.isNotEmpty) ...[
                    const SizedBox(height: SpacingTokens.xs),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _buildChip(context, gradeText),
                        const SizedBox(width: SpacingTokens.sm),
                        _buildChip(context, diffText),
                        if (poem.tags.isNotEmpty) ...[
                          const SizedBox(width: SpacingTokens.sm),
                          _buildChip(context, poem.tags.first),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: SpacingTokens.lg),

            // 中间：练习模式卡片
            Text(
              '选择练习方式',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: SpacingTokens.md),

            _ModeCard(
              icon: Icons.record_voice_over,
              iconColor: theme.colorScheme.primary,
              title: '渐进背诵',
              subtitle: '从全文显示到逐步遮挡，循序渐进掌握',
              onTap: () =>
                  _openPractice(context, ref, AppRoutes.poemReciteOf(poemId)),
            ),
            const SizedBox(height: SpacingTokens.sm),

            _ModeCard(
              icon: Icons.checklist,
              iconColor: theme.colorScheme.primary,
              title: '选择题',
              subtitle: '根据上句选择正确的下句、选作者、选朝代',
              onTap: () => _openPractice(
                context,
                ref,
                '${AppRoutes.poemQuizOf(poemId)}?type=choice',
              ),
            ),
            const SizedBox(height: SpacingTokens.sm),

            _ModeCard(
              icon: Icons.hearing_outlined,
              iconColor: theme.colorScheme.primary,
              title: '诗词听写',
              subtitle: '听一句，写一句',
              onTap: () => _openPractice(
                context,
                ref,
                AppRoutes.poemDictationOf(poemId),
              ),
            ),
            const SizedBox(height: SpacingTokens.lg),

            // 底部：诗文预览折叠区
            ColoredCard(
              color: theme.colorScheme.primary,
              backgroundOpacity: 0.06,
              width: double.infinity,
              padding: EdgeInsets.zero,
              child: Theme(
                data: theme.copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.md,
                  ),
                  childrenPadding: const EdgeInsets.only(
                    left: SpacingTokens.md,
                    right: SpacingTokens.md,
                    bottom: SpacingTokens.md,
                  ),
                  leading: Icon(
                    Icons.menu_book_outlined,
                    size: 20,
                    color: theme.colorScheme.primary,
                  ),
                  title: Text(
                    '诗文预览',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  shape: const Border(),
                  collapsedShape: const Border(),
                  children: [
                    Text(
                      poem.content,
                      style:
                          theme.extension<PoemThemeExt>()?.poemContent ??
                          theme.textTheme.bodyMedium?.copyWith(
                            height: 2,
                            letterSpacing: 1.5,
                          ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: SpacingTokens.md),

            // 学习贴士
            ColoredCard(
              color: theme.colorScheme.secondary,
              backgroundOpacity: 0.08,
              width: double.infinity,
              child: Row(
                children: [
                  Icon(
                    Icons.lightbulb_outline,
                    size: 20,
                    color: theme.semantic.secondaryForeground,
                  ),
                  const SizedBox(width: SpacingTokens.sm),
                  Expanded(
                    child: Text(
                      '建议先用「渐进背诵」熟悉诗文，再用「选择题」或「诗词听写」检查掌握情况',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: SpacingTokens.lg),
          ],
        ),
      ),
    );
  }

  Future<void> _openPractice(
    BuildContext context,
    WidgetRef ref,
    String route,
  ) async {
    final canOpen = await confirmPoemPracticeSwitch(
      context: context,
      ref: ref,
      poemId: poemId,
    );
    if (canOpen && context.mounted) context.push(route);
  }

  Widget _buildChip(BuildContext context, String label) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: SpacingTokens.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

/// 模式选择卡片。
class _ModeCard extends StatelessWidget {
  const _ModeCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppTile(
      icon: icon,
      iconColor: iconColor,
      title: title,
      subtitle: subtitle,
      onTap: onTap,
    );
  }
}
