import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/routing/app_router.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/floating_companion_scope.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_catalog.dart';
import 'package:poemath/domain/pet/pet_collection_state.dart';
import 'package:poemath/domain/pet/pet_progress.dart';
import 'package:poemath/features/pet/pet_action_feedback.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_character.dart';
import 'package:poemath/features/pet/pet_idle_behavior.dart';
import 'package:poemath/features/pet/pet_pages.dart';
import 'package:poemath/features/pet/pet_performance.dart';
import 'package:poemath/features/pet/pet_providers.dart';
import 'package:poemath/features/pet/pet_travel_path.dart';

const _stationaryTravel = (offset: Offset.zero, flipX: false);

class PetOverlayHost extends ConsumerStatefulWidget {
  const PetOverlayHost({super.key, required this.child, this.idleRandom});
  final Widget child;
  final math.Random? idleRandom;
  @override
  ConsumerState<PetOverlayHost> createState() => _PetOverlayHostState();
}

class _PetOverlayHostState extends ConsumerState<PetOverlayHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const extent = 80.0;
  bool _resumed = true;
  Offset? _dragPosition;
  Offset? _dock;
  Rect? _bounds;
  PetAnimationController? _animation;
  late final PetAnimationController _ownedAnimation;
  late final PetIdleBehavior _idle;
  bool _idleAllowed = false, _automaticAction = false;
  bool _idleSyncScheduled = false;
  final _pointers = <int>{};
  bool _menuOpen = false;
  PetCompanionState? _hatching;
  bool _hatchStarted = false;
  String? _lastRequested;
  String? _visibleIdentity;
  final _travel = ValueNotifier(_stationaryTravel);
  PetTravelPath? _travelPath;
  int _menuGeneration = 0;
  int _dragGeneration = 0;

  @override
  void initState() {
    super.initState();
    _ownedAnimation = PetAnimationController(vsync: this);
    _idle = PetIdleBehavior(
      random: widget.idleRandom,
      onAction: (action) => unawaited(_playAutomatic(action)),
    );
    _track(_ownedAnimation);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _idle.dispose();
    _ownedAnimation.dispose();
    _travel.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) {
      _idle.pause();
      _automaticAction = false;
      _pointers.clear();
      _menuGeneration++;
      _travel.value = _stationaryTravel;
    }
    if (mounted) setState(() {});
  }

  void _track(PetAnimationController animation) {
    _animation = animation;
    animation.addListener(() {
      if (!mounted || !identical(_animation, animation)) return;
      _travel.value = animation.activeAction == 'move'
          ? (offset: animation.travelOffset, flipX: animation.travelFlipX)
          : _stationaryTravel;
      _syncIdle();
    });
    animation.onTravelCompleted = (offset) {
      final dock = _dock;
      if (!mounted || dock == null) return;
      // Adopt the destination before clearing travel or starting a queued
      // response. The next build must not briefly restore the departure dock.
      _dragGeneration++;
      setState(() {
        _dock = dock + offset;
        _dragPosition = _dock;
        _travelPath = null;
        _travel.value = _stationaryTravel;
      });
      unawaited(_saveDock());
    };
    animation.onCompleted = () {
      _automaticAction = false;
      if (mounted) _travel.value = _stationaryTravel;
      if (mounted && _hatchStarted) {
        setState(() {
          _hatching = null;
          _hatchStarted = false;
        });
      }
      _syncIdle();
    };
    animation.onInterrupted = (action) {
      if (action != 'hatch' || !_hatchStarted) return;
      final interruptedPet = _hatching;
      // Memory pressure, quality changes and child rebuilds may cancel during
      // build. Finish the transient stage on the next frame without setState
      // during build, and never clear a newer hatch.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_hatchStarted || _hatching != interruptedPet) return;
        setState(() {
          _hatching = null;
          _hatchStarted = false;
        });
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    };
  }

  void _syncIdle() {
    if (!mounted) return;
    final animation = _ownedAnimation;
    if (animation.activeAction == null) _automaticAction = false;
    final pet = ref.read(petCollectionResultProvider).valueOrNull?.activePet;
    if (!_idleAllowed ||
        !_resumed ||
        _menuOpen ||
        _pointers.isNotEmpty ||
        _dragPosition != null ||
        _hatching != null ||
        pet == null ||
        _visibleIdentity != petIdentity(pet).key ||
        !animation.enabled ||
        !animation.hasPack ||
        animation.image == null ||
        animation.activeAction != null ||
        _automaticAction) {
      _idle.pause();
      return;
    }
    final product = ref
        .read(petCatalogProvider)
        .valueOrNull
        ?.speciesById[pet.speciesId];
    if (product == null && PetCatalog.findSpecies(pet.speciesId) == null) {
      _idle.pause();
      return;
    }
    final allowed =
        PetProgress.stageForExperience(pet.experience) == PetStage.egg
        ? {'eggWiggle'}
        : {
            'wake',
            'stand',
            'soothe',
            ...PetActionCatalog.availableActions(
              speciesId: pet.speciesId,
              experience: pet.experience,
              product: product,
            ).map((action) => action.id.name),
          };
    _idle.update(
      identity: _visibleIdentity!,
      state: animation.state,
      actions: allowed.where(animation.canPlay),
    );
  }

  void _syncIdleAfterBuild() {
    if (_idleSyncScheduled) return;
    _idleSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _idleSyncScheduled = false;
      if (mounted) _syncIdle();
    });
  }

  Future<void> _playAutomatic(String action) async {
    final animation = _ownedAnimation;
    final coordinator = ref.read(floatingCompanionCoordinatorProvider);
    if (!mounted ||
        !_idleAllowed ||
        !_resumed ||
        _menuOpen ||
        _pointers.isNotEmpty ||
        _dragPosition != null ||
        _hatching != null ||
        coordinator.hidden ||
        coordinator.modalVisible ||
        !animation.enabled ||
        animation.activeAction != null) {
      return;
    }
    if (action == 'move') {
      _prepareTravel();
      if (_travelPath == null) {
        _syncIdle();
        return;
      }
    }
    _automaticAction = true;
    final played = await animation.play(
      action,
      travelPath: action == 'move' ? _travelPath : null,
    );
    if (!mounted) return;
    if (!played) _automaticAction = false;
    _syncIdle();
  }

  void _respond(PetCompanionState pet) {
    _idle.pause();
    // Reach the walking destination before the queued response. Other spontaneous
    // actions yield immediately, including sleep -> wake on a tap.
    if (_automaticAction && _ownedAnimation.activeAction != 'move') {
      _ownedAnimation.pause();
    }
    _automaticAction = false;
    respondToPet(_animation, petIdentity(pet));
    _syncIdle();
  }

  @override
  Widget build(BuildContext context) {
    final coordinator = ref.watch(floatingCompanionCoordinatorProvider);
    final collection = ref.watch(petCollectionResultProvider).valueOrNull;
    final preferences = ref.watch(petPreferencesProvider);
    final quality = ref.watch(petPerformanceProvider).quality;
    final pet = collection?.activePet;
    ref.listen(petCollectionResultProvider, (previous, next) {
      final before = previous?.valueOrNull?.activePet;
      final after = next.valueOrNull?.activePet;
      if (_hatching != null && _hatching!.speciesId != after?.speciesId) {
        setState(() {
          _hatching = null;
          _hatchStarted = false;
        });
      }
      if (before == null ||
          after == null ||
          before.speciesId != after.speciesId ||
          before.experience >= PetProgress.hatchExperience ||
          after.experience < PetProgress.hatchExperience) {
        return;
      }
      if (_ownedAnimation.hasPack && _ownedAnimation.state != 'sleeping') {
        setState(() {
          _hatching = before;
          _hatchStarted = false;
        });
      }
    });
    if (pet != null) {
      final key = petIdentity(pet).key;
      if (_lastRequested != key) {
        _lastRequested = key;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _lastRequested == key) {
            unawaited(
              ref
                  .read(petDownloadProvider(petIdentity(pet).packId).notifier)
                  .start(),
            );
          }
        });
      }
    }
    return FloatingCompanionRegionScope(
      coordinator: coordinator,
      child: ListenableBuilder(
        listenable: coordinator,
        child: widget.child,
        builder: (context, child) {
          final media = MediaQuery.of(context);
          final canShow =
              pet != null &&
              preferences.visible &&
              _resumed &&
              !coordinator.hidden &&
              media.viewInsets.bottom == 0;
          _idleAllowed =
              canShow &&
              !coordinator.modalVisible &&
              preferences.motion == PetMotionMode.automatic &&
              quality == PetRuntimeQuality.normal &&
              TickerMode.valuesOf(context).enabled &&
              !media.disableAnimations;
          if (!_idleAllowed) _idle.pause();
          _syncIdleAfterBuild();
          if (!canShow) {
            _automaticAction = false;
            _pointers.clear();
            _visibleIdentity = null;
            if (_hatchStarted) {
              _hatching = null;
              _hatchStarted = false;
            }
            if (!_menuOpen) _menuGeneration++;
            if (_ownedAnimation.image != null || _ownedAnimation.isBusy) {
              _ownedAnimation.pause();
              _ownedAnimation.releaseMemory();
            }
            return Stack(fit: StackFit.expand, children: [child!]);
          }
          // Let the sprite canvas reach the top of the app's viewport. Its
          // transparent headroom must not be added to the status-bar inset:
          // that keeps short resting/sleeping poses below the app bar.
          // Side/bottom safe insets and explicit control obstacles still apply.
          final bounds = Rect.fromLTRB(
            media.padding.left + SpacingTokens.sm,
            0,
            media.size.width - media.padding.right - SpacingTokens.sm,
            media.size.height - media.padding.bottom - SpacingTokens.sm,
          );
          final preferred =
              _dragPosition ??
              Offset(
                bounds.left +
                    (bounds.width - extent) * preferences.widthFraction,
                bounds.top +
                    (bounds.height - extent) * preferences.heightFraction,
              );
          final dock = resolveCompanionPosition(
            preferred: preferred,
            bounds: bounds,
            extent: extent,
            obstacles: _dragPosition == null ? coordinator.obstacles : [],
          );
          if (dock == null) {
            _idleAllowed = false;
            _idle.pause();
            _animation?.pause();
            _hatching = null;
            _hatchStarted = false;
            return Stack(fit: StackFit.expand, children: [child!]);
          }
          if (_bounds != bounds ||
              _dock != dock ||
              _travelPath?.isClear(bounds, coordinator.obstacles) == false) {
            if (_hatchStarted) {
              // The reward already committed the new stage. Interruption must
              // reveal it even when no animation completion callback fires.
              _hatching = null;
              _hatchStarted = false;
            }
            _animation?.pause();
            _automaticAction = false;
            _travelPath = null;
            _travel.value = _stationaryTravel;
          }
          _bounds = bounds;
          _dock = dock;
          final displayPet = _hatching?.speciesId == pet.speciesId
              ? _hatching!
              : pet;
          final identity = petIdentity(displayPet);
          _visibleIdentity = identity.key;
          if (_hatching != null && !_hatchStarted) {
            _hatchStarted = true;
            WidgetsBinding.instance.addPostFrameCallback((_) async {
              if (!mounted ||
                  _hatching == null ||
                  _visibleIdentity != identity.key) {
                return;
              }
              // A tap response may still be playing when the learning reward
              // arrives. Hatching replaces it instead of entering its queue.
              _ownedAnimation.cancel();
              final played = await _ownedAnimation.play('hatch');
              if (!played && mounted) {
                setState(() {
                  _hatching = null;
                  _hatchStarted = false;
                });
              }
            });
          }
          return Stack(
            fit: StackFit.expand,
            children: [
              child!,
              ValueListenableBuilder<({Offset offset, bool flipX})>(
                valueListenable: _travel,
                builder: (context, movement, character) => Positioned(
                  left: dock.dx + movement.offset.dx,
                  top: dock.dy + movement.offset.dy,
                  width: extent,
                  height: extent,
                  // Front/rear walking uses real upright poses. Only mirror
                  // left/right; rotating a side view makes the animal lie down.
                  child: Transform.flip(
                    flipX: movement.flipX,
                    transformHitTests: false,
                    child: character!,
                  ),
                ),
                child: Semantics(
                  container: true,
                  label: '${petName(pet)}，轻点互动，长按打开伙伴菜单',
                  button: true,
                  onTap: () => _respond(displayPet),
                  onLongPress: () => _menu(pet),
                  child: Listener(
                    onPointerDown: (event) {
                      _pointers.add(event.pointer);
                      _idle.pause();
                    },
                    onPointerUp: (event) {
                      _pointers.remove(event.pointer);
                      _syncIdle();
                    },
                    onPointerCancel: (event) {
                      _pointers.remove(event.pointer);
                      _syncIdle();
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _respond(displayPet),
                      onLongPress: () => _menu(pet),
                      onPanStart: (_) => setState(() {
                        _dragGeneration++;
                        _idle.pause();
                        _automaticAction = false;
                        _dragPosition = dock + _travel.value.offset;
                        _animation?.pause();
                        _travelPath = null;
                        _travel.value = _stationaryTravel;
                      }),
                      onPanUpdate: (details) => setState(() {
                        _dragPosition = (_dragPosition ?? dock) + details.delta;
                      }),
                      onPanEnd: (_) => _saveDock(),
                      onPanCancel: () {
                        _dragGeneration++;
                        setState(() => _dragPosition = null);
                      },
                      child: PetCharacter(
                        key: ValueKey('floating-${identity.key}'),
                        identity: identity,
                        compact: true,
                        size: extent,
                        controller: _ownedAnimation,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _saveDock() async {
    final requested = _dragPosition ?? _dock, bounds = _bounds;
    if (requested == null || bounds == null) return;
    final generation = _dragGeneration;
    final dock = resolveCompanionPosition(
      preferred: requested,
      bounds: bounds,
      extent: extent,
      obstacles: ref.read(floatingCompanionCoordinatorProvider).obstacles,
    );
    if (dock == null) {
      setState(() => _dragPosition = null);
      return;
    }
    setState(() => _dragPosition = dock);
    final height = (dock.dy - bounds.top) / math.max(1, bounds.height - extent);
    final width = (dock.dx - bounds.left) / math.max(1, bounds.width - extent);
    try {
      await ref
          .read(petSettingsRepositoryProvider)
          .setPosition(width: width, height: height);
    } on Object catch (error, stack) {
      AppLogger.e('伙伴位置保存失败', tag: 'Pet', error: error, stackTrace: stack);
    } finally {
      if (mounted && generation == _dragGeneration) {
        setState(() => _dragPosition = null);
      }
    }
  }

  Future<void> _menu(PetCompanionState pet) async {
    final router = ref.read(appRouterProvider);
    final navigatorContext = router.routerDelegate.navigatorKey.currentContext;
    if (navigatorContext == null) return;
    _menuOpen = true;
    _idle.pause();
    final identity = petIdentity(pet).key;
    final product = ref
        .read(petCatalogProvider)
        .valueOrNull
        ?.speciesById[pet.speciesId];
    final choice = await AppSelectionSheet.show<String>(
      context: navigatorContext,
      title: petName(pet),
      builder: (context) {
        final theme = Theme.of(context);
        final actions = [
          if (PetProgress.stageForExperience(pet.experience) == PetStage.egg)
            (id: 'eggWiggle', label: '轻轻碰一碰', icon: Icons.egg_alt_outlined),
          for (final action
              in product == null &&
                      PetCatalog.findSpecies(pet.speciesId) == null
                  ? const <PetActionDefinition>[]
                  : PetActionCatalog.availableActions(
                      speciesId: pet.speciesId,
                      experience: pet.experience,
                      product: product,
                    ))
            (
              id: action.id.name,
              label: action.label,
              icon: _actionIcon(action.id, pet.speciesId, product),
            ),
        ];
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.md),
          child: ResponsiveCardGrid(
            preferredTileWidth: ResponsiveLayout.compactCardWidth,
            children: [
              for (final action in actions)
                Semantics(
                  button: true,
                  child: ColoredCard(
                    color: theme.colorScheme.primary,
                    onTap: () => Navigator.pop(context, action.id),
                    constraints: const BoxConstraints(
                      minHeight: SpacingTokens.minTapTarget,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          action.icon,
                          color: theme.colorScheme.primary,
                          size: SpacingTokens.lg,
                        ),
                        const SizedBox(height: SpacingTokens.sm),
                        Text(
                          action.label,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (!mounted || choice == null) {
      _menuOpen = false;
      _syncIdle();
      return;
    }
    // The modal must leave the navigator before the floating player is mounted.
    final generation = ++_menuGeneration;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _menuOpen = false;
    if (!mounted ||
        !navigatorContext.mounted ||
        generation != _menuGeneration ||
        _visibleIdentity != identity ||
        ref.read(floatingCompanionCoordinatorProvider).hidden ||
        !_resumed) {
      return;
    }
    if (choice == 'move') _prepareTravel();
    if (choice == 'move' &&
        _travelPath == null &&
        _ownedAnimation.enabled &&
        _ownedAnimation.canPlay(choice)) {
      AppFeedback.show(
        navigatorContext,
        '这里空间不足，换个位置再试吧',
        kind: AppFeedbackKind.info,
      );
      _syncIdle();
      return;
    }
    final result = await _ownedAnimation.playAction(
      choice,
      travelPath: choice == 'move' ? _travelPath : null,
    );
    if (!mounted ||
        !navigatorContext.mounted ||
        generation != _menuGeneration ||
        _visibleIdentity != identity ||
        !_resumed) {
      return;
    }
    showPetActionFeedback(navigatorContext, ref, petIdentity(pet), result);
    _syncIdle();
  }

  IconData _actionIcon(
    PetActionId action,
    String speciesId,
    PetSpeciesProduct? product,
  ) => switch (action) {
    PetActionId.greet => Icons.waving_hand_outlined,
    PetActionId.affection => Icons.favorite_border_rounded,
    PetActionId.move => switch (PetActionCatalog.movementStyle(
      speciesId,
      product: product,
    )) {
      PetMovementStyle.ground => Icons.directions_run_rounded,
      PetMovementStyle.flight => Icons.air_rounded,
      PetMovementStyle.shortFlight => Icons.flutter_dash_rounded,
      PetMovementStyle.slither => Icons.gesture_rounded,
    },
    PetActionId.sit => Icons.self_improvement_rounded,
    PetActionId.lieDown => Icons.weekend_outlined,
    PetActionId.yawn => Icons.sentiment_neutral_rounded,
    PetActionId.sleep => Icons.bedtime_outlined,
    PetActionId.expression => Icons.sentiment_satisfied_alt_rounded,
    PetActionId.jump => Icons.arrow_upward_rounded,
    PetActionId.roll => Icons.rotate_right_rounded,
    PetActionId.turn => Icons.turn_right_rounded,
    PetActionId.celebrate => Icons.celebration_outlined,
  };

  void _prepareTravel() {
    final bounds = _bounds, dock = _dock;
    _travelPath = null;
    if (bounds == null || dock == null) return;
    final pet = ref.read(petCollectionResultProvider).valueOrNull?.activePet;
    if (pet == null) return;
    final product = ref
        .read(petCatalogProvider)
        .valueOrNull
        ?.speciesById[pet.speciesId];
    if (product == null && PetCatalog.findSpecies(pet.speciesId) == null) {
      return;
    }
    _travelPath = planPetTravel(
      origin: dock,
      bounds: bounds,
      extent: extent,
      obstacles: ref.read(floatingCompanionCoordinatorProvider).obstacles,
      edgeDistance: _animation?.hasDirectionalMovement == true ? 112 : 0,
      gap: SpacingTokens.sm,
      movementStyle: PetActionCatalog.movementStyle(
        pet.speciesId,
        product: product,
      ),
    );
  }
}
