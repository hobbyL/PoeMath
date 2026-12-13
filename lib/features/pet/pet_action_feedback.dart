import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/widgets/app_feedback.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_performance.dart';
import 'package:poemath/features/pet/pet_providers.dart';

/// Both explicit action entrances report the same reason and recovery option.
/// Lifecycle/identity cancellation is deliberate and must remain silent.
void showPetActionFeedback(
  BuildContext context,
  WidgetRef ref,
  PetAssetIdentity identity,
  PetPlaybackResult result,
) {
  if (!context.mounted ||
      result.accepted ||
      result == PetPlaybackResult.cancelled) {
    return;
  }
  final ownerContext = ref.context;
  final download = ref.read(petDownloadProvider(identity.packId));
  final assets = ref.read(petAssetServiceProvider);
  final service = assets.valueOrNull;
  final installed = ref
      .read(installedPetPackProvider(identity.packId))
      .valueOrNull;
  final updateAvailable =
      installed != null &&
      service != null &&
      installed.pack.version != service.manifest.version;
  final message = switch (result) {
    PetPlaybackResult.disabled =>
      ref.read(petPreferencesProvider).motion == PetMotionMode.still
          ? '已使用静态展示，可在“我的伙伴”中开启动画'
          : MediaQuery.disableAnimationsOf(context)
          ? '系统已开启减少动画，当前使用静态展示'
          : ref.read(petPerformanceProvider).quality == PetRuntimeQuality.still
          ? '动画暂时暂停，稍后再试'
          : '动画已暂停，请稍后再试',
    PetPlaybackResult.missingPack =>
      download.busy || assets.isLoading
          ? '动画正在准备中，请稍候再试'
          : assets.hasError
          ? '动画资源暂时不可用，请稍后重试'
          : service?.canDownload != true
          ? '动画下载尚未开放，当前可使用静态形象'
          : '下载动画后就能互动',
    PetPlaybackResult.unavailable =>
      updateAvailable && service.canDownload
          ? '当前动画不支持这个动作，可更新后再试'
          : '当前伙伴暂不支持这个动作',
    PetPlaybackResult.failed => '动画暂时无法播放，请重试',
    _ => throw StateError('已处理的播放结果'),
  };
  final canDownload =
      !download.busy &&
      service?.canDownload == true &&
      (result == PetPlaybackResult.missingPack ||
          result == PetPlaybackResult.unavailable && updateAvailable);
  final kind = switch (result) {
    PetPlaybackResult.failed => AppFeedbackKind.error,
    PetPlaybackResult.unavailable => AppFeedbackKind.warning,
    PetPlaybackResult.missingPack =>
      assets.hasError ? AppFeedbackKind.warning : AppFeedbackKind.info,
    PetPlaybackResult.disabled => AppFeedbackKind.info,
    _ => AppFeedbackKind.info,
  };
  AppFeedback.show(
    ownerContext,
    message,
    kind: kind,
    action: canDownload
        ? AppFeedbackAction(
            label: updateAvailable ? '更新' : '下载',
            onPressed: () async {
              if (!ownerContext.mounted) return;
              await ref
                  .read(petDownloadProvider(identity.packId).notifier)
                  .start();
              if (!ownerContext.mounted) return;
              final state = ref.read(petDownloadProvider(identity.packId));
              if (state.error != null) {
                AppFeedback.show(
                  ownerContext,
                  state.error!,
                  kind: AppFeedbackKind.error,
                );
              } else if (state.progress == 1) {
                AppFeedback.show(
                  ownerContext,
                  '动画已准备好，请再试一次',
                  kind: AppFeedbackKind.success,
                );
              }
            },
          )
        : null,
  );
}
