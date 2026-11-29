// lib/features/profile/ai_settings_page.dart
//
// 层级：features/profile
// 职责：AI 设置枢纽页 —— 设置→「AI 设置」的落地页。AI 助手开关及四个入口：
//       供应商设置（厂商配置与生效切换）、使用场景设置（场景绑定厂商）、
//       图片生成设置、提示词设置（生图、出题、讲解与助手人设自定义）。
//       深链 AppRoutes.llmSettings 直达供应商设置（诗词/口算/出题页的
//       「去设置」入口），不经过本页。

import 'package:flutter/material.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/routing/page_transitions.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/assistant/assistant_enabled_provider.dart';
import 'package:poemath/features/profile/llm_provider_settings_page.dart';
import 'package:poemath/features/profile/llm_scenario_settings_page.dart';
import 'package:poemath/features/profile/prompt_settings_page.dart';

class AiSettingsPage extends ConsumerStatefulWidget {
  const AiSettingsPage({super.key});

  @override
  ConsumerState<AiSettingsPage> createState() => _AiSettingsPageState();
}

class _AiSettingsPageState extends ConsumerState<AiSettingsPage> {
  late final _imageConfigChanges = HiveBoxes.settings
      .watch()
      .where(
        (event) =>
            event.key == ImageGenerationProviderConfig.settingsKey ||
            event.key == ImageGenerationProviderConfig.providersSettingsKey ||
            event.key ==
                ImageGenerationProviderConfig.activeProviderSettingsKey,
      )
      .listen((_) {
        if (mounted) setState(() {});
      });

  @override
  void initState() {
    super.initState();
    _imageConfigChanges;
  }

  @override
  void dispose() {
    _imageConfigChanges.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settingsRepo = ref.watch(settingsRepositoryProvider);
    final providerCount = settingsRepo.llmProviders.length;
    final assistantEnabled = ref.watch(assistantEnabledProvider);

    return AppScaffold(
      appBar: AppBar(title: const Text('AI 设置')),
      body: ListView(
        padding: const EdgeInsets.all(SpacingTokens.md),
        children: [
          AppTileGroup(
            children: [
              AppTile(
                icon: Icons.smart_toy_outlined,
                iconColor: theme.colorScheme.primary,
                title: 'AI 助手',
                subtitle: assistantEnabled ? '悬浮入口已开启' : '悬浮入口已关闭',
                trailing: Switch(
                  value: assistantEnabled,
                  onChanged: (value) => ref
                      .read(assistantEnabledProvider.notifier)
                      .setEnabled(value),
                ),
              ),
              AppTile(
                icon: Icons.dns_outlined,
                iconColor: theme.colorScheme.primary,
                title: '供应商设置',
                subtitle: providerCount == 0 ? '未配置' : '已配置 $providerCount 个服务',
                onTap: () => Navigator.push<void>(
                  context,
                  fadeSlideRoute(
                    builder: (_) => const ParentAccessBoundary(
                      child: LlmProviderSettingsPage(),
                    ),
                  ),
                ),
              ),
              AppTile(
                icon: Icons.alt_route_outlined,
                iconColor: theme.colorScheme.primary,
                title: '使用场景设置',
                subtitle: providerCount == 0 ? '请先配置供应商' : '为各功能指定厂商',
                onTap: () => Navigator.push<void>(
                  context,
                  fadeSlideRoute(
                    builder: (_) => const ParentAccessBoundary(
                      child: LlmScenarioSettingsPage(),
                    ),
                  ),
                ),
              ),
              AppTile(
                icon: Icons.image_outlined,
                iconColor: theme.colorScheme.primary,
                title: '图片生成设置',
                subtitle:
                    settingsRepo.imageGenerationProvider?.model ??
                    '为看图说话单独配置生图服务',
                onTap: () => context.push(AppRoutes.imageGenerationSettings),
              ),
              AppTile(
                icon: Icons.edit_note_outlined,
                iconColor: theme.colorScheme.primary,
                title: '提示词设置',
                subtitle: '生图、出题、英语短语、讲解与助手人设',
                onTap: () => Navigator.push<void>(
                  context,
                  fadeSlideRoute(
                    builder: (_) =>
                        const ParentAccessBoundary(child: PromptSettingsPage()),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
