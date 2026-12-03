import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/data/repositories/pet_settings_repository.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_animation_controller.dart';
import 'package:poemath/features/pet/pet_providers.dart';
import 'package:poemath/features/pet/pet_performance.dart';
import 'package:poemath/core/widgets/floating_companion_scope.dart';

class PetCharacter extends ConsumerStatefulWidget {
  const PetCharacter({
    super.key,
    required this.identity,
    this.size = 240,
    this.controllerReady,
    this.onTap,
    this.enabled = true,
    this.compact = false,
    this.controller,
    this.allowModal = false,
  });
  final PetAssetIdentity identity;
  final double size;
  final bool enabled, compact;
  final bool allowModal;
  final PetAnimationController? controller;
  final ValueChanged<PetAnimationController>? controllerReady;
  final VoidCallback? onTap;

  @override
  ConsumerState<PetCharacter> createState() => _PetCharacterState();
}

class _PetCharacterState extends ConsumerState<PetCharacter>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late PetAnimationController _controller;
  bool _resumed = true;
  FloatingCompanionCoordinator? _visibility;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = context
        .dependOnInheritedWidgetOfExactType<FloatingCompanionRegionScope>()
        ?.coordinator;
    if (next != _visibility) {
      _visibility?.removeListener(_visibilityChanged);
      _visibility = next;
      _visibility?.addListener(_visibilityChanged);
    }
  }

  void _visibilityChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _controller =
        widget.controller ??
        PetAnimationController(
          vsync: this,
          frameSize: widget.compact ? 160 : 256,
          memoryBudget: (widget.compact ? 4 : 8) * 1024 * 1024,
        );
    widget.controllerReady?.call(_controller);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    if (!_resumed) _controller.pause();
    if (mounted) setState(() {});
  }

  @override
  void didHaveMemoryPressure() {
    _controller.releaseMemory();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _visibility?.removeListener(_visibilityChanged);
    if (widget.controller == null) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preferences = ref.watch(petPreferencesProvider);
    final quality = ref.watch(petPerformanceProvider).quality;
    _controller.setSaving(
      preferences.motion == PetMotionMode.saving ||
          quality != PetRuntimeQuality.normal,
    );
    final enabled =
        widget.enabled &&
        _resumed &&
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context) &&
        (widget.allowModal || _visibility?.modalVisible != true) &&
        quality != PetRuntimeQuality.still &&
        preferences.motion != PetMotionMode.still;
    if (_controller.enabled && !enabled) _controller.pause();
    _controller.enabled = enabled;
    final pack = ref
        .watch(installedPetPackProvider(widget.identity.packId))
        .valueOrNull;
    _controller.attach(pack, widget.identity.key);
    return RepaintBoundary(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: SizedBox.square(
          dimension: widget.size,
          child: CustomPaint(
            foregroundPainter: _PetPainter(_controller),
            child: AnimatedBuilder(
              animation: _controller,
              // Static fallback is removed as soon as a real pose is ready.
              builder: (_, child) => Visibility(
                visible: _controller.image == null,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: child!,
              ),
              child: PetPreview(identity: widget.identity, size: widget.size),
            ),
          ),
        ),
      ),
    );
  }
}

class PetPreview extends ConsumerWidget {
  const PetPreview({super.key, required this.identity, this.size = 144});
  final PetAssetIdentity identity;
  final double size;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final file = ref.watch(petPreviewFileProvider(identity)).valueOrNull;
    return file != null
        ? Image.file(
            file,
            key: ValueKey('${identity.key}:${file.path}'),
            width: size,
            height: size,
            fit: BoxFit.contain,
            cacheWidth: 256,
            cacheHeight: 256,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => _genericPreview(size),
          )
        : Image.asset(
            identity.previewAsset,
            key: ValueKey(identity.key),
            width: size,
            height: size,
            fit: BoxFit.contain,
            cacheWidth: 256,
            cacheHeight: 256,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => _genericPreview(size),
          );
  }

  Widget _genericPreview(double size) => SizedBox.square(
    dimension: size,
    child: const Center(child: Icon(Icons.pets_outlined)),
  );
}

class _PetPainter extends CustomPainter {
  _PetPainter(this.controller) : super(repaint: controller);
  final PetAnimationController controller;
  @override
  void paint(Canvas canvas, Size size) {
    final image = controller.image, source = controller.source;
    if (image != null && source != null) {
      canvas.drawImageRect(
        image,
        source,
        Offset.zero & size,
        Paint()..filterQuality = ui.FilterQuality.medium,
      );
    }
  }

  @override
  bool shouldRepaint(_PetPainter oldDelegate) =>
      oldDelegate.controller != controller;
}

void respondToPet(
  PetAnimationController? controller,
  PetAssetIdentity identity,
) {
  if (controller == null) return;
  final action = identity.skinId == 'base'
      ? 'eggWiggle'
      : switch (controller.state) {
          'sleeping' => 'wake',
          'sad' => 'soothe',
          _ => 'greet',
        };
  unawaited(controller.play(action));
}
