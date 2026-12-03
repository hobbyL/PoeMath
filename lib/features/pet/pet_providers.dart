import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/constants/hive_keys.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/services/pet_catalog_repository.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/repositories/pet_collection_repository.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_assets.dart';

final petRepositoryProvider = Provider((ref) => PetCollectionRepository());
final petSettingsRepositoryProvider = Provider(
  (ref) => PetSettingsRepository(),
);

final petCollectionProvider = Provider<PetCollectionState>((ref) {
  if (!Hive.isBoxOpen(HiveKeys.userStatsBox)) return PetCollectionState.empty();
  final profile = ProfileScope.changes.listen((_) => ref.invalidateSelf());
  final updates = HiveBoxes.userStats.watch().listen(
    (_) => ref.invalidateSelf(),
  );
  ref.onDispose(profile.cancel);
  ref.onDispose(updates.cancel);
  return ref.watch(petRepositoryProvider).getState();
});

final petCatalogRepositoryProvider = Provider((ref) {
  final repository = PetCatalogRepository(
    baseUrl: PetCatalogRepository.configuredBaseUrl,
    publicKeyHex: PetCatalogRepository.configuredPublicKeyHex,
    allowLocalHttp: kDebugMode,
  );
  ref.onDispose(repository.dispose);
  return repository;
});

final petCatalogProvider = FutureProvider<PetCatalogSnapshot>((ref) async {
  final repository = ref.watch(petCatalogRepositoryProvider);
  void changed() => ref.invalidateSelf();
  repository.revision.addListener(changed);
  ref.onDispose(() => repository.revision.removeListener(changed));
  final snapshot = await repository.load();
  unawaited(repository.refresh());
  return snapshot;
});

final petAvailableStarsProvider = Provider<int>((ref) {
  ref.watch(petCollectionProvider);
  return ref.watch(petRepositoryProvider).availableStars;
});

/// Isolate optional companion failures without replacing the stored data.
final petCollectionResultProvider = Provider<AsyncValue<PetCollectionState>>((
  ref,
) {
  try {
    return AsyncData(ref.watch(petCollectionProvider));
  } on Object catch (error, stack) {
    AppLogger.e('伙伴数据暂时无法读取', tag: 'Pet', error: error, stackTrace: stack);
    return AsyncError(error, stack);
  }
});

final petPreferencesProvider = Provider<PetPreferences>((ref) {
  if (!Hive.isBoxOpen(HiveKeys.settingsBox)) return const PetPreferences();
  final subscription = HiveBoxes.settings
      .watch()
      .where((e) => e.key.toString().startsWith('pet_'))
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(subscription.cancel);
  return ref.watch(petSettingsRepositoryProvider).get();
});

final petAssetServiceProvider = FutureProvider<PetAssetService>((ref) async {
  var disposed = false;
  PetAssetService? service;
  ref.onDispose(() {
    disposed = true;
    service?.dispose();
  });
  final catalog = await ref.watch(petCatalogProvider.future);
  final repository = ref.watch(petCatalogRepositoryProvider);
  if (disposed) throw const PetAssetException('资源服务已关闭');
  service = PetAssetService(
    manifest: catalog.assets,
    baseUrl: repository.assetBaseUrl,
    allowLocalHttp: kDebugMode,
  );
  return service;
});

final petPreviewFileProvider = FutureProvider.family<File?, PetAssetIdentity>((
  ref,
  identity,
) async {
  final service = await ref.watch(petAssetServiceProvider.future);
  ref.watch(_assetRevisionProvider(service));
  return service.preview(identity);
});

final _assetRevisionProvider = Provider.family<int, PetAssetService>((
  ref,
  service,
) {
  void changed() => ref.invalidateSelf();
  service.revision.addListener(changed);
  ref.onDispose(() => service.revision.removeListener(changed));
  return service.revision.value;
});

final installedPetPackProvider =
    FutureProvider.family<InstalledPetPack?, String>((ref, id) async {
      final service = await ref.watch(petAssetServiceProvider.future);
      ref.watch(_assetRevisionProvider(service));
      return service.installed(id);
    });

class PetDownloadState {
  const PetDownloadState({this.busy = false, this.progress = 0, this.error});
  final bool busy;
  final double progress;
  final String? error;
}

final petDownloadProvider =
    StateNotifierProvider.family<
      PetDownloadController,
      PetDownloadState,
      String
    >(
      (ref, id) => PetDownloadController(
        () => ref.read(petAssetServiceProvider.future),
        id,
      ),
    );

class PetDownloadController extends StateNotifier<PetDownloadState> {
  PetDownloadController(this.service, this.id)
    : super(const PetDownloadState());
  final Future<PetAssetService> Function() service;
  final String id;
  PetDownloadToken? _token;

  Future<void> start() async {
    if (state.busy) return;
    final token = PetDownloadToken();
    _token = token;
    state = const PetDownloadState(busy: true);
    var lastProgress = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      final assets = await service();
      token.check();
      await assets.download(
        id,
        token: token,
        onProgress: (received, total) {
          if (!mounted || _token != token) return;
          final now = DateTime.now();
          if (received != total &&
              now.difference(lastProgress).inMilliseconds < 100) {
            return;
          }
          lastProgress = now;
          state = PetDownloadState(busy: true, progress: received / total);
        },
      );
      if (mounted && _token == token) {
        state = const PetDownloadState(progress: 1);
      }
    } on PetDownloadCancelled {
      if (mounted && _token == token) state = const PetDownloadState();
    } on Object catch (error, stack) {
      AppLogger.e(
        '伙伴动画下载未完成',
        tag: 'PetAssets',
        error: error,
        stackTrace: stack,
      );
      if (mounted && _token == token) {
        state = PetDownloadState(
          error: error is PetAssetException ? error.message : '动画下载失败，请重试',
        );
      }
    } finally {
      if (_token == token) _token = null;
    }
  }

  void cancel() => _token?.cancel();
  @override
  void dispose() {
    cancel();
    super.dispose();
  }
}
