import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_travel_animation.dart';
import 'package:poemath/features/pet/pet_travel_path.dart';

enum PetPlaybackResult {
  started,
  queued,
  disabled,
  missingPack,
  unavailable,
  cancelled,
  failed;

  bool get accepted => this == started || this == queued;
}

/// Only the small pet painter listens to frame changes, never the route tree.
/// One decode in flight; cache accounting includes the displayed image.
class PetAnimationController extends ChangeNotifier {
  PetAnimationController({
    required TickerProvider vsync,
    this.memoryBudget = 4 * 1024 * 1024,
    this.frameSize = 160,
  }) {
    _ticker = vsync.createTicker(_tick);
  }
  final int memoryBudget;
  final int frameSize;
  bool _saving = false;
  int get _decodeSize => _saving && frameSize > 160 ? 160 : frameSize;
  int get _budget => _saving && memoryBudget > 4 * 1024 * 1024
      ? 4 * 1024 * 1024
      : memoryBudget;

  void setSaving(bool saving) {
    if (_saving == saving) return;
    _saving = saving;
    releaseMemory();
  }

  late final Ticker _ticker;
  final _images = <String, ui.Image>{};
  InstalledPetPack? _installed;
  String? _identity;
  PetAnimationPlan? _plan;
  PetTravelAnimation? _travelAnimation;
  PetPose? _pose;
  PetPose? _wanted;
  ({String action, PetTravelPath? path})? _queuedAction;
  Future<void>? _decoding;
  int _generation = 0;
  int? _failedGeneration;
  bool _disposed = false;
  bool enabled = true;
  String state = 'idle';
  ui.Image? image;
  ui.Rect? source;
  int _lastTickMs = -100;
  int get cacheBytes =>
      _images.values.fold(0, (total, im) => total + im.width * im.height * 4);
  bool get isAnimating => _ticker.isActive;
  bool get isBusy => activeAction != null;
  double progress = 0;
  String? activeAction;
  void Function()? onCompleted;
  void Function(ui.Offset offset)? onTravelCompleted;
  void Function(String action)? onInterrupted;
  void Function(Object)? onError;
  bool get hasPack => _installed != null;
  bool canPlay(String action) =>
      _installed?.pack.plan(_identity!, action, state) != null;
  PetPose? get displayedPose => _pose;
  bool get hasDirectionalMovement =>
      _directionalPlan('moveFront')?.cycle.isNotEmpty == true &&
      _directionalPlan('moveBack')?.cycle.isNotEmpty == true;
  ui.Offset travelOffset = ui.Offset.zero;
  bool travelFlipX = false;
  PetAnimationPlan? _directionalPlan(String action) =>
      _installed?.pack.plan(_identity!, action, 'idle');

  void attach(InstalledPetPack? pack, String identity) {
    if (_installed?.directory == pack?.directory && _identity == identity) {
      // A cancelled decode may still be draining after a quality/lifecycle
      // change. Queue the replacement pose through that same decoder.
      if (image == null && pack != null && !isBusy) {
        final pose = state == 'idle'
            ? pack.pack.identities[identity]?.preview
            : pack.pack
                  .plan(
                    identity,
                    state == 'resting'
                        ? 'lieDown'
                        : state == 'sleeping'
                        ? 'sleep'
                        : 'expression',
                    'idle',
                  )
                  ?.endpoint;
        if (pose != null) unawaited(_show(pose));
      }
      return;
    }
    final previousSpecies = _identity?.split('/').first;
    final nextState = previousSpecies == identity.split('/').first
        ? state
        : 'idle';
    cancel();
    _installed = pack;
    _identity = identity;
    state = nextState;
    _releaseImages();
    notifyListeners();
    final preview = state == 'idle'
        ? pack?.pack.identities[identity]?.preview
        : pack?.pack
              .plan(
                identity,
                state == 'resting'
                    ? 'lieDown'
                    : state == 'sleeping'
                    ? 'sleep'
                    : 'expression',
                'idle',
              )
              ?.endpoint;
    if (preview != null) unawaited(_show(preview));
  }

  Future<bool> play(String action, {PetTravelPath? travelPath}) async =>
      (await playAction(action, travelPath: travelPath)).accepted;

  Future<PetPlaybackResult> playAction(
    String action, {
    PetTravelPath? travelPath,
  }) async {
    if (_disposed) return PetPlaybackResult.cancelled;
    if (!enabled) return PetPlaybackResult.disabled;
    if (_installed == null) return PetPlaybackResult.missingPack;
    // Loading and endpoint decoding own the action just as the ticker does.
    // Validate a queued request against the state it will actually start in.
    final fromState = isBusy ? _stableState(_plan!.endState) : state;
    final plan = _installed!.pack.plan(_identity!, action, fromState);
    if (plan == null) return PetPlaybackResult.unavailable;
    if (action == 'move' && travelPath != null && plan.cycle.isEmpty) {
      return PetPlaybackResult.unavailable;
    }
    if (isBusy) {
      _queuedAction = (action: action, path: travelPath);
      return PetPlaybackResult.queued;
    }
    _plan = plan;
    _travelAnimation = action == 'move' && travelPath != null
        ? PetTravelAnimation(
            path: travelPath,
            side: plan,
            front: _directionalPlan('moveFront'),
            back: _directionalPlan('moveBack'),
            turn: _directionalPlan('turn'),
          )
        : null;
    activeAction = action;
    progress = 0;
    travelOffset = ui.Offset.zero;
    travelFlipX = _travelAnimation?.sampleAt(0).flipX ?? false;
    final generation = ++_generation;
    _pose = null;
    await _show(plan.frames.first);
    if (_failedGeneration == generation) return PetPlaybackResult.failed;
    if (_disposed || generation != _generation || !enabled || image == null) {
      return PetPlaybackResult.cancelled;
    }
    _lastTickMs = -100;
    _ticker.start();
    return PetPlaybackResult.started;
  }

  String _stableState(String value) =>
      const {'resting', 'sleeping', 'sad'}.contains(value) ? value : 'idle';

  void _tick(Duration elapsed) {
    final plan = _plan;
    if (plan == null || !enabled) {
      cancel();
      return;
    }
    final ms = elapsed.inMilliseconds;
    final duration = _travelAnimation?.durationMs ?? plan.durationMs;
    if (ms - _lastTickMs <
            1000 ~/
                (_saving
                    ? 12
                    : frameSize <= 160
                    ? 16
                    : 24) &&
        ms < duration) {
      return;
    }
    _lastTickMs = ms;
    progress = (ms / duration).clamp(0, 1);
    final travel = _travelAnimation?.sampleAt(ms);
    travelOffset = travel?.offset ?? ui.Offset.zero;
    travelFlipX = travel?.flipX ?? false;
    if (ms >= duration) {
      _ticker.stop();
      state = _stableState(plan.endState);
      final generation = _generation;
      unawaited(
        _show(plan.endpoint).then((_) {
          if (_disposed || generation != _generation) return;
          final next = _queuedAction;
          _queuedAction = null;
          activeAction = null;
          _plan = null;
          _travelAnimation = null;
          if (travel != null) onTravelCompleted?.call(travel.offset);
          if (_disposed || generation != _generation) return;
          onCompleted?.call();
          if (next != null && generation == _generation && !isBusy) {
            unawaited(play(next.action, travelPath: next.path));
          }
        }),
      );
    } else {
      unawaited(_show(travel?.pose ?? plan.poseAt(ms)));
    }
  }

  Future<void> _show(PetPose pose) async {
    if (_disposed) return;
    _wanted = pose;
    if (_decoding != null) {
      await _decoding;
      return;
    }
    final task = _drain();
    _decoding = task;
    try {
      await task;
    } finally {
      _decoding = null;
    }
    if (_wanted != null && !_disposed) await _show(_wanted!);
  }

  Future<void> _drain() async {
    while (_wanted != null && !_disposed) {
      final requested = _wanted!;
      _wanted = null;
      final installed = _installed;
      if (installed == null) continue;
      if (_pose?.sameFrame(requested) == true) {
        // Position may advance while the same planted-paw pose is displayed.
        if (_travelAnimation != null) notifyListeners();
        continue;
      }
      final generation = _generation;
      final sheet = installed.pack.sheets[requested.sheet]!;
      final chunk = sheet.chunkFor(requested.frame);
      try {
        final decoded = await _decode(installed, sheet, chunk, generation);
        if (decoded == null || _disposed || generation != _generation) continue;
        final localFrame = requested.frame - chunk.firstFrame;
        final tile = decoded.width / chunk.columns;
        image = decoded;
        source = ui.Rect.fromLTWH(
          (localFrame % chunk.columns) * tile,
          (localFrame ~/ chunk.columns) * tile,
          tile,
          tile,
        );
        _pose = requested;
        notifyListeners();
        // At most the next chunk; it shares this one decoder and memory budget.
        // Pending visible poses take priority over optional prefetch.
        if (!_saving && _wanted == null && _plan != null) {
          final frames = _travelAnimation?.poses ?? _plan!.frames;
          final index = frames.indexWhere((p) => p.sameFrame(requested));
          for (var i = index + 1; index >= 0 && i < frames.length; i++) {
            final nextSheet = installed.pack.sheets[frames[i].sheet]!;
            final nextChunk = nextSheet.chunkFor(frames[i].frame);
            if (nextChunk.path == chunk.path) continue;
            await _decode(installed, nextSheet, nextChunk, generation);
            break;
          }
        }
      } on Object catch (error, stack) {
        if (_disposed || generation != _generation) continue;
        _failedGeneration = generation;
        cancel();
        _releaseImages();
        notifyListeners();
        AppLogger.e(
          '伙伴动画播放失败',
          tag: 'PetAnimation',
          error: error,
          stackTrace: stack,
        );
        onError?.call(error);
      }
    }
  }

  Future<ui.Image?> _decode(
    InstalledPetPack installed,
    PetAtlasSheet sheet,
    PetAtlasChunk chunk,
    int generation,
  ) async {
    if (_disposed || generation != _generation) return null;
    final key = '${installed.directory}/${chunk.path}';
    var decoded = _images.remove(key);
    if (decoded != null) {
      _images[key] = decoded;
      return decoded;
    }
    final width = (chunk.width * _decodeSize / sheet.frameSize).round();
    final height = (chunk.height * _decodeSize / sheet.frameSize).round();
    _makeRoom(width * height * 4);
    final bytes = await installed.image(chunk).readAsBytes();
    if (_disposed || generation != _generation) return null;
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: width,
      targetHeight: height,
      allowUpscaling: false,
    );
    try {
      if (codec.frameCount != 1) throw const FormatException('图集必须为静态 WebP');
      decoded = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    if (_disposed || generation != _generation) {
      decoded.dispose();
      return null;
    }
    if (decoded.width != width || decoded.height != height) {
      decoded.dispose();
      throw const FormatException('图集实际尺寸不匹配');
    }
    _images[key] = decoded;
    return decoded;
  }

  void _makeRoom(int reservation) {
    for (final key in _images.keys.toList()) {
      if (cacheBytes + reservation <= _budget) break;
      final candidate = _images[key]!;
      if (identical(candidate, image)) continue;
      _images.remove(key)!.dispose();
    }
    if (cacheBytes + reservation > _budget) {
      throw const PetAssetException('动画超出内存预算');
    }
  }

  void cancel() {
    final interrupted = activeAction;
    _generation++;
    _ticker.stop();
    _queuedAction = null;
    _wanted = null;
    _plan = null;
    _travelAnimation = null;
    travelOffset = ui.Offset.zero;
    travelFlipX = false;
    activeAction = null;
    progress = 0;
    if (!_disposed && interrupted != null) onInterrupted?.call(interrupted);
  }

  void pause() {
    final endpoint = _plan?.endpoint;
    final endState = _plan?.endState;
    cancel();
    if (endState != null) {
      state = _stableState(endState);
    }
    if (endpoint != null) unawaited(_show(endpoint));
  }

  void releaseMemory() {
    cancel();
    _releaseImages();
    notifyListeners();
  }

  void _releaseImages() {
    image = null;
    source = null;
    _pose = null;
    for (final im in _images.values) {
      im.dispose();
    }
    _images.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    cancel();
    _ticker.dispose();
    _releaseImages();
    super.dispose();
  }
}
