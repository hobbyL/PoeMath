import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/providers/daily_practice_providers.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_providers.dart';

String petName(PetCompanionState pet) => pet.nickname.isNotEmpty
    ? pet.nickname
    : PetCatalog.findSpecies(pet.speciesId)?.displayName ?? pet.speciesId;
String petStageName(PetStage stage) => switch (stage) {
  PetStage.egg => '孵化中',
  PetStage.juvenile => '幼年期',
  PetStage.growing => '成长期',
  PetStage.adult => '成年期',
};
PetAssetIdentity petIdentity(PetCompanionState pet) =>
    PetAssetIdentity.forExperience(
      pet.speciesId,
      pet.experience,
      pet.equippedSkinId,
    );

// Selection introduces the animal; growth labels retain its real progress.
PetAssetIdentity _selectionIdentity(String speciesId, PetCompanionState? pet) {
  final stage = PetProgress.stageForExperience(pet?.experience ?? 0);
  return PetAssetIdentity(
    speciesId,
    stage == PetStage.egg ? PetStage.juvenile : stage,
    pet?.equippedSkinId ?? 'adventure',
  );
}

String _selectionStatus(PetCompanionState? pet) {
  if (pet == null) return '未领养 · 从蛋开始';
  final stage = PetProgress.stageForExperience(pet.experience);
  if (stage == PetStage.egg) {
    return '孵化中 · ${pet.experience}/${PetProgress.hatchExperience} 经验';
  }
  return '${petStageName(stage)} · Lv.${PetProgress.levelForExperience(pet.experience)}';
}

class PetHomePage extends ConsumerStatefulWidget {
  const PetHomePage({super.key});
  @override
  ConsumerState<PetHomePage> createState() => _PetHomePageState();
}

class _PetHomePageState extends ConsumerState<PetHomePage>
    with SingleTickerProviderStateMixin {
  late final PetAnimationController _animation;

  @override
  void initState() {
    super.initState();
    _animation = PetAnimationController(
      vsync: this,
      frameSize: 256,
      memoryBudget: 8 * 1024 * 1024,
    );
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  Future<void> _rename(PetCompanionState pet) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _PetRenameDialog(initialName: petName(pet)),
    );
    if (result == null || !mounted) return;
    await _save(
      () => ref
          .read(petRepositoryProvider)
          .renamePet(speciesId: pet.speciesId, nickname: result),
    );
  }

  Future<void> _save(Future<Object?> Function() action) async {
    try {
      await action();
    } on Object catch (error, stack) {
      AppLogger.e('保存伙伴设置失败', tag: 'Pet', error: error, stackTrace: stack);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('未能保存，请重试')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = ref.watch(petCollectionResultProvider);
    if (result.hasError) return const _PetReadErrorPage();
    final collection = result.requireValue;
    final pet = collection.activePet;
    if (pet == null) return const PetSelectionPage();
    final theme = Theme.of(context);
    final identity = petIdentity(pet);
    final preferences = ref.watch(petPreferencesProvider);
    final today = ref.watch(dayKeyProvider);
    final level = PetProgress.levelForExperience(pet.experience);
    final remaining = PetProgress.experienceToNextLevel(pet.experience);
    final speciesProduct = ref
        .watch(petCatalogProvider)
        .valueOrNull
        ?.speciesById[pet.speciesId];
    final actions =
        PetCatalog.findSpecies(pet.speciesId) == null && speciesProduct == null
        ? const <PetActionDefinition>[]
        : PetActionCatalog.availableActions(
            speciesId: pet.speciesId,
            experience: pet.experience,
            product: speciesProduct,
          );
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final portrait = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          label: '${petName(pet)}，轻点互动',
          button: true,
          child: PetCharacter(
            key: ValueKey(identity.key),
            identity: identity,
            size: landscape ? 180 : 240,
            controller: _animation,
            onTap: () => respondToPet(_animation, identity),
          ),
        ),
        Text(
          '${petStageName(identity.stage)} · Lv.$level',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: SpacingTokens.md),
      ],
    );
    final growth = ColoredCard(
      color: theme.colorScheme.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('升级进度', style: theme.textTheme.titleMedium)),
              Text(
                '今日 ${collection.experienceQuotaUsed(today)}/${PetRewardPolicy.dailyExperienceLimit}',
                style: theme.textTheme.labelLarge,
              ),
            ],
          ),
          const SizedBox(height: SpacingTokens.sm),
          LinearProgressIndicator(
            value: PetProgress.levelProgress(pet.experience),
          ),
          const SizedBox(height: SpacingTokens.sm),
          Text(
            identity.stage == PetStage.egg
                ? '再获得 ${PetProgress.hatchExperience - pet.experience} 经验就能孵化'
                : remaining == 0
                ? '已满级，继续一起学习吧'
                : '距离下一级还需 $remaining 经验',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    return AppScaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(petName(pet)),
        actions: [
          IconButton(
            tooltip: '修改昵称',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _rename(pet),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            if (landscape)
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: portrait),
                  const SizedBox(width: SpacingTokens.md),
                  Expanded(child: growth),
                ],
              )
            else ...[
              portrait,
              growth,
            ],
            const SizedBox(height: SpacingTokens.md),
            Wrap(
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.sm,
              children: [
                if (identity.stage == PetStage.egg)
                  OutlinedButton(
                    onPressed: () => respondToPet(_animation, identity),
                    child: const Text('轻轻碰一碰'),
                  ),
                for (final action in actions)
                  OutlinedButton(
                    onPressed: () => _play(action.id.name, identity),
                    child: Text(action.label),
                  ),
              ],
            ),
            const SizedBox(height: SpacingTokens.md),
            AppTileGroup(
              children: [
                if (identity.stage != PetStage.egg)
                  AppTile(
                    icon: Icons.checkroom_outlined,
                    iconColor: theme.colorScheme.primary,
                    title: '换装',
                    subtitle: '${ref.watch(petAvailableStarsProvider)} 颗星星可用',
                    onTap: () => context.push(AppRoutes.petWardrobe),
                  ),
                AppTile(
                  icon: Icons.pets_outlined,
                  iconColor: theme.colorScheme.primary,
                  title: '更换伙伴',
                  subtitle: '',
                  onTap: () => context.push(AppRoutes.petSelection),
                ),
                AppTile(
                  icon: Icons.visibility_outlined,
                  iconColor: theme.colorScheme.primary,
                  title: '全局陪伴',
                  subtitle: '',
                  trailing: Switch(
                    value: preferences.visible,
                    onChanged: (value) => _save(
                      () => ref
                          .read(petSettingsRepositoryProvider)
                          .setVisible(value),
                    ),
                  ),
                ),
                AppTile(
                  icon: Icons.animation_outlined,
                  iconColor: theme.colorScheme.primary,
                  title: '动画',
                  subtitle: motionLabel(preferences.motion),
                  onTap: () => _motionSheet(preferences.motion),
                ),
              ],
            ),
            const SizedBox(height: SpacingTokens.md),
            PetDownloadTile(packId: identity.packId),
          ],
        ),
      ),
    );
  }

  Future<void> _play(String action, PetAssetIdentity identity) async {
    final played = await _animation.play(action);
    if (!mounted || played) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ref.read(petPreferencesProvider).motion == PetMotionMode.still ||
                  MediaQuery.disableAnimationsOf(context)
              ? '已使用静态展示'
              : '下载动画后就能互动',
        ),
        action: SnackBarAction(
          label: '下载',
          onPressed: () => unawaited(
            ref.read(petDownloadProvider(identity.packId).notifier).start(),
          ),
        ),
      ),
    );
  }

  Future<void> _motionSheet(PetMotionMode selected) async {
    final choice = await AppSelectionSheet.show<PetMotionMode>(
      context: context,
      title: '动画',
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final mode in PetMotionMode.values)
            AppTile(
              flat: true,
              icon: mode == selected ? Icons.check_rounded : null,
              iconColor: Theme.of(context).colorScheme.primary,
              title: motionLabel(mode),
              subtitle: '',
              onTap: () => Navigator.pop(context, mode),
            ),
        ],
      ),
    );
    if (choice != null && mounted) {
      await _save(
        () => ref.read(petSettingsRepositoryProvider).setMotion(choice),
      );
    }
  }
}

String motionLabel(PetMotionMode mode) => switch (mode) {
  PetMotionMode.automatic => '自动',
  PetMotionMode.saving => '省电',
  PetMotionMode.still => '静态',
};

class _PetRenameDialog extends StatefulWidget {
  const _PetRenameDialog({required this.initialName});
  final String initialName;
  @override
  State<_PetRenameDialog> createState() => _PetRenameDialogState();
}

class _PetRenameDialogState extends State<_PetRenameDialog> {
  late final _input = TextEditingController(text: widget.initialName);
  String? _error;
  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _input.text.trim();
    if (name.isEmpty || name.runes.length > 20) {
      setState(() => _error = '请输入 1～20 字的昵称');
      return;
    }
    Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('伙伴昵称'),
    content: TextField(
      controller: _input,
      autofocus: true,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(labelText: '昵称', errorText: _error),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('保存')),
    ],
  );
}

class PetSelectionPage extends ConsumerWidget {
  const PetSelectionPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(petCollectionResultProvider);
    if (result.hasError) return const _PetReadErrorPage();
    final collection = result.requireValue;
    final catalogResult = ref.watch(petCatalogProvider);
    if (!catalogResult.hasValue) {
      return AppScaffold(
        appBar: AppBar(centerTitle: true, title: const Text('选择伙伴')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final catalog = catalogResult.requireValue;
    final theme = Theme.of(context);
    return AppScaffold(
      appBar: AppBar(centerTitle: true, title: const Text('选择伙伴')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          key: const PageStorageKey('pet-selection'),
          padding: const EdgeInsets.all(SpacingTokens.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '每只伙伴独立成长，未孵化时展示孵化后的模样。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: SpacingTokens.md),
              ResponsiveCardGrid(
                preferredTileWidth: ResponsiveLayout.compactCardWidth,
                children: [
                  for (final species in catalog.species.where(
                    (product) =>
                        product.isListed ||
                        collection.companions.containsKey(product.id),
                  ))
                    Builder(
                      builder: (context) {
                        final companion = collection.companions[species.id];
                        final identity = _selectionIdentity(
                          species.id,
                          companion,
                        );
                        final selected = collection.activePetId == species.id;
                        return ColoredCard(
                          color: theme.colorScheme.primary,
                          onTap: () => _preview(context, ref, species),
                          child: Column(
                            children: [
                              PetPreview(identity: identity),
                              const SizedBox(height: SpacingTokens.sm),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Flexible(
                                    child: Text(
                                      species.displayName,
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.titleMedium,
                                    ),
                                  ),
                                  if (selected) ...[
                                    const SizedBox(width: SpacingTokens.xs),
                                    Icon(
                                      Icons.check_rounded,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: SpacingTokens.xs),
                              Text(
                                companion != null
                                    ? _selectionStatus(companion)
                                    : collection.freeClaimedSpeciesId == null
                                    ? '可免费领取 · 永久保留'
                                    : '${species.priceInStars} 颗星星',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _preview(
    BuildContext context,
    WidgetRef ref,
    PetSpeciesProduct species,
  ) async {
    final chosen = await AppSelectionSheet.show<bool>(
      context: context,
      title: species.displayName,
      builder: (_) => _PetChoiceSheet(speciesId: species.id),
    );
    if (chosen == true &&
        context.mounted &&
        GoRouterState.of(context).uri.path == AppRoutes.petSelection) {
      context.pop();
    }
  }
}

class PetWardrobePage extends ConsumerWidget {
  const PetWardrobePage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final result = ref.watch(petCollectionResultProvider);
    if (result.hasError) return const _PetReadErrorPage();
    final collection = result.requireValue;
    final catalogResult = ref.watch(petCatalogProvider);
    if (!catalogResult.hasValue) {
      return AppScaffold(
        appBar: AppBar(centerTitle: true, title: const Text('伙伴衣橱')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final catalog = catalogResult.requireValue;
    final pet = collection.activePet;
    final theme = Theme.of(context);
    final stage = pet == null
        ? PetStage.egg
        : PetProgress.stageForExperience(pet.experience);
    return AppScaffold(
      appBar: AppBar(centerTitle: true, title: const Text('伙伴衣橱')),
      body: SafeArea(
        top: false,
        child: pet == null || stage == PetStage.egg
            ? const AppEmptyState(icon: Icons.egg_outlined, title: '孵化后就能换装')
            : ListView(
                padding: const EdgeInsets.all(SpacingTokens.md),
                children: [
                  Text(
                    '${ref.watch(petAvailableStarsProvider)} 颗星星可用',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: SpacingTokens.md),
                  ResponsiveCardGrid(
                    preferredTileWidth: ResponsiveLayout.compactCardWidth,
                    children: [
                      for (final skin in catalog.skins.where(
                        (product) =>
                            product.isListed ||
                            collection.ownsSkin(pet.speciesId, product.id),
                      ))
                        ColoredCard(
                          color: theme.colorScheme.primary,
                          onTap: () => AppSelectionSheet.show<bool>(
                            context: context,
                            title: skin.displayName,
                            builder: (_) => _PetChoiceSheet(
                              speciesId: pet.speciesId,
                              skinId: skin.id,
                            ),
                          ),
                          child: Column(
                            children: [
                              PetPreview(
                                identity: PetAssetIdentity(
                                  pet.speciesId,
                                  stage,
                                  skin.id,
                                ),
                              ),
                              const SizedBox(height: SpacingTokens.sm),
                              Text(
                                skin.displayName,
                                style: theme.textTheme.titleMedium,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: SpacingTokens.xs),
                              Text(
                                pet.equippedSkinId == skin.id
                                    ? '正在穿戴'
                                    : collection.ownsSkin(
                                        pet.speciesId,
                                        skin.id,
                                      )
                                    ? '已拥有'
                                    : '${skin.priceInStars} 颗星星',
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

class _PetChoiceSheet extends ConsumerStatefulWidget {
  const _PetChoiceSheet({required this.speciesId, this.skinId});
  final String speciesId;
  final String? skinId;
  @override
  ConsumerState<_PetChoiceSheet> createState() => _PetChoiceSheetState();
}

class _PetChoiceSheetState extends ConsumerState<_PetChoiceSheet> {
  bool _busy = false;
  String? _error;
  PetAnimationController? _previewAnimation;
  PetStage? _previewStage;
  late final String _operation =
      'pet-skin-${DateTime.now().microsecondsSinceEpoch}';
  @override
  Widget build(BuildContext context) {
    final result = ref.watch(petCollectionResultProvider);
    if (result.hasError) {
      return const AppEmptyState(
        icon: Icons.error_outline,
        title: '伙伴数据暂时无法读取',
        description: '已有记录已保留，请返回后重试。',
      );
    }
    final collection = result.requireValue;
    final catalogResult = ref.watch(petCatalogProvider);
    if (!catalogResult.hasValue) {
      return const Padding(
        padding: EdgeInsets.all(SpacingTokens.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final catalog = catalogResult.requireValue;
    final pet = collection.companions[widget.speciesId];
    final speciesProduct = catalog.speciesById[widget.speciesId];
    final skin = widget.skinId == null
        ? null
        : catalog.skinsById[widget.skinId];
    if (speciesProduct == null || widget.skinId != null && skin == null) {
      return const AppEmptyState(icon: Icons.pets_outlined, title: '商品目录暂不可用');
    }
    final owned = skin == null
        ? pet != null
        : collection.ownsSkin(widget.speciesId, skin.id);
    final canClaimFree =
        skin == null && !owned && collection.freeClaimedSpeciesId == null;
    final price = skin?.priceInStars ?? speciesProduct.priceInStars;
    final balance = ref.watch(petAvailableStarsProvider);
    final hatchPreview =
        skin == null &&
        PetProgress.stageForExperience(pet?.experience ?? 0) == PetStage.egg;
    final currentIdentity = skin == null
        ? _selectionIdentity(widget.speciesId, pet)
        : PetAssetIdentity(
            widget.speciesId,
            PetProgress.stageForExperience(pet!.experience),
            skin.id,
          );
    final identity = skin == null
        ? currentIdentity
        : PetAssetIdentity(
            widget.speciesId,
            _previewStage ?? currentIdentity.stage,
            skin.id,
          );
    return Padding(
      padding: const EdgeInsets.all(SpacingTokens.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: hatchPreview
                ? PetPreview(identity: identity, size: 200)
                : PetCharacter(
                    key: ValueKey(identity.key),
                    identity: identity,
                    size: 200,
                    allowModal: true,
                    controllerReady: (value) => _previewAnimation = value,
                    onTap: () => respondToPet(_previewAnimation, identity),
                  ),
          ),
          if (hatchPreview) ...[
            const SizedBox(height: SpacingTokens.xs),
            Text(
              '孵化后模样',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (skin != null)
            Wrap(
              alignment: WrapAlignment.center,
              spacing: SpacingTokens.sm,
              runSpacing: SpacingTokens.xs,
              children: [
                for (final stage in [
                  PetStage.juvenile,
                  PetStage.growing,
                  PetStage.adult,
                ])
                  ChoiceChip(
                    label: Text(petStageName(stage)),
                    selected: identity.stage == stage,
                    onSelected: (_) => setState(() => _previewStage = stage),
                  ),
              ],
            ),
          const SizedBox(height: SpacingTokens.sm),
          if (skin == null) ...[
            Text(
              _selectionStatus(pet),
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: SpacingTokens.sm),
          ],
          Text(
            skin == null
                ? (pet == null
                      ? canClaimFree
                            ? '可任选一只伙伴免费领取，领取后永久保留。'
                            : '${speciesProduct.priceInStars} 颗星星 · 当前可用 $balance'
                      : hatchPreview
                      ? '再获得 ${PetProgress.hatchExperience - pet.experience} 经验就能孵化，已有成长会保留。'
                      : '成长与换装会继续保留')
                : owned
                ? '已拥有'
                : '${skin.priceInStars} 颗星星 · 当前可用 $balance',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          if (_error != null) ...[
            const SizedBox(height: SpacingTokens.sm),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
              textAlign: TextAlign.center,
            ),
          ],
          const SizedBox(height: SpacingTokens.md),
          FilledButton(
            onPressed: _busy || !owned && !canClaimFree && balance < price
                ? null
                : _confirm,
            child: Text(
              _busy
                  ? '正在保存…'
                  : skin == null
                  ? owned
                        ? '切换到这只伙伴'
                        : canClaimFree
                        ? '免费领取并开始培养'
                        : balance < price
                        ? '还需 ${price - balance} 颗星星'
                        : '花费 $price 颗星星购买'
                  : owned
                  ? '穿上它'
                  : balance < price
                  ? '还需 ${price - balance} 颗星星'
                  : '兑换并穿戴',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirm() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final repository = ref.read(petRepositoryProvider);
    try {
      final skin = widget.skinId;
      if (skin == null) {
        final catalog = await ref.read(petCatalogProvider.future);
        final collection = repository.getState();
        if (collection.companions.containsKey(widget.speciesId)) {
          await repository.selectPet(widget.speciesId);
        } else if (collection.freeClaimedSpeciesId == null) {
          await repository.claimFreeSpecies(
            speciesId: widget.speciesId,
            catalog: catalog,
          );
        } else {
          final result = await repository.purchaseSpecies(
            speciesId: widget.speciesId,
            operationId: _operation,
            catalog: catalog,
          );
          if (result.status == PetPurchaseStatus.insufficientStars) {
            if (mounted) {
              setState(() => _error = '星星不足，还需 ${result.starsNeeded} 颗');
            }
            return;
          }
        }
      } else {
        final catalog = await ref.read(petCatalogProvider.future);
        if (!repository.getState().ownsSkin(widget.speciesId, skin)) {
          final result = await repository.purchaseSkin(
            speciesId: widget.speciesId,
            skinId: skin,
            operationId: _operation,
            catalog: catalog,
          );
          if (result.status == PetPurchaseStatus.insufficientStars) {
            if (mounted) {
              setState(() => _error = '星星不足，还需 ${result.starsNeeded} 颗');
            }
            return;
          }
        }
        await repository.equipSkin(speciesId: widget.speciesId, skinId: skin);
      }
      if (!mounted) return;
      final pet = repository.getState().companions[widget.speciesId]!;
      unawaited(
        ref.read(petDownloadProvider(petIdentity(pet).packId).notifier).start(),
      );
      Navigator.pop(context, true);
    } on Object catch (error, stack) {
      AppLogger.e('选择伙伴或换装失败', tag: 'Pet', error: error, stackTrace: stack);
      if (mounted) setState(() => _error = '未能保存，请重试；已兑换的皮肤不会重复扣星');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

class PetDownloadTile extends ConsumerWidget {
  const PetDownloadTile({super.key, required this.packId});
  final String packId;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final download = ref.watch(petDownloadProvider(packId));
    final installed = ref.watch(installedPetPackProvider(packId)).valueOrNull;
    final service = ref.watch(petAssetServiceProvider).valueOrNull;
    final configured = service?.canDownload == true;
    final updateAvailable =
        installed != null &&
        service != null &&
        installed.pack.version != service.manifest.version;
    final theme = Theme.of(context);
    return AppTile(
      icon: Icons.downloading_outlined,
      iconColor: theme.colorScheme.primary,
      title: download.busy
          ? '下载动画 ${(download.progress * 100).round()}%'
          : updateAvailable
          ? '动画可更新'
          : installed != null
          ? '动画已下载'
          : '伙伴动画',
      subtitle:
          download.error ??
          (download.busy
              ? '完成后可离线使用'
              : installed != null
              ? '离线可用'
              : configured
              ? '下载后可互动'
              : '当前使用静态形象'),
      trailingIcon: Icons.delete_outline_rounded,
      trailingTooltip: '清理动画',
      onTrailingTap: !download.busy && installed != null
          ? () => _clear(context, ref)
          : null,
      trailingPrefix: !download.busy && updateAvailable
          ? TextButton(
              onPressed: configured
                  ? () => ref.read(petDownloadProvider(packId).notifier).start()
                  : null,
              child: const Text('更新'),
            )
          : null,
      trailing: download.busy
          ? TextButton(
              onPressed: () =>
                  ref.read(petDownloadProvider(packId).notifier).cancel(),
              child: const Text('取消'),
            )
          : installed == null
          ? TextButton(
              onPressed: configured
                  ? () => ref.read(petDownloadProvider(packId).notifier).start()
                  : null,
              child: const Text('下载'),
            )
          : null,
    );
  }

  Future<void> _clear(BuildContext context, WidgetRef ref) async {
    if (!await ensureParentAccess(context) || !context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清理动画？'),
        content: const Text('成长和已拥有的皮肤会保留，动画可以重新下载。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清理动画'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      assertParentAccess(context);
      await (await ref.read(petAssetServiceProvider.future)).clear(packId);
    } on Object catch (error, stack) {
      AppLogger.e(
        '清理伙伴动画失败',
        tag: 'PetAssets',
        error: error,
        stackTrace: stack,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('清理未完成，请重试')));
      }
    }
  }
}

class _PetReadErrorPage extends ConsumerWidget {
  const _PetReadErrorPage();
  @override
  Widget build(BuildContext context, WidgetRef ref) => AppScaffold(
    appBar: AppBar(title: const Text('我的伙伴')),
    body: AppEmptyState(
      icon: Icons.error_outline,
      title: '伙伴数据暂时无法读取',
      description: '已有记录已保留，你可以继续学习，或在设置中恢复备份。',
      actions: [
        TextButton(
          onPressed: () => ref.invalidate(petCollectionProvider),
          child: const Text('重试'),
        ),
      ],
    ),
  );
}
