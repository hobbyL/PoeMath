import 'dart:math' as math;
import 'dart:ui';

import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_travel_path.dart';

/// Upright turn poses play at each corner before the next walking leg starts.
class PetTravelAnimation {
  PetTravelAnimation({
    required PetTravelPath path,
    required PetAnimationPlan side,
    PetAnimationPlan? front,
    PetAnimationPlan? back,
  }) {
    final points = [...path.points, ...path.points.reversed.skip(1)];
    final origin = points.first;
    var position = Offset.zero;
    var view = 'side';
    var flipped = points[1].dx < points[0].dx;
    PetAnimationPlan? directional(String name) => switch (name) {
      'front' => front,
      'back' => back,
      _ => null,
    };
    void hold(List<PetPose> poses, bool mirror) {
      for (final pose in poses) {
        _frames.add(_TravelFrame(pose, position, position, mirror));
      }
    }

    hold(side.enter, flipped);
    for (var i = 1; i < points.length; i++) {
      final delta = points[i] - points[i - 1];
      final nextView = delta.dy < 0
          ? 'back'
          : delta.dy > 0
          ? 'front'
          : 'side';
      final nextFlipped = nextView == 'side' ? delta.dx < 0 : flipped;
      if (nextView != 'side' && directional(nextView) == null) {
        throw ArgumentError('Vertical travel requires upright directional art');
      }
      if (view != nextView) {
        if (view != 'side') {
          hold(directional(view)!.exit, nextFlipped);
        }
        if (nextView != 'side') {
          hold(directional(nextView)!.enter, nextFlipped);
        }
      } else if (view == 'side' && flipped != nextFlipped && front != null) {
        // A horizontal-only round trip still turns on its feet at the end.
        hold(front.enter, flipped);
        hold(front.exit, nextFlipped);
      }
      view = nextView;
      flipped = nextFlipped;
      final cycle = (directional(view) ?? side).cycle;
      if (cycle.isEmpty) throw ArgumentError('Walking cycle must not be empty');
      final duration = math.max(1, (delta.distance * 1000 / 72).round());
      var elapsed = 0, phase = 0;
      while (elapsed < duration) {
        final source = cycle[phase++ % cycle.length];
        final ms = math.min(source.ms, duration - elapsed);
        final from = points[i - 1] - origin + delta * (elapsed / duration);
        elapsed += ms;
        final to = points[i - 1] - origin + delta * (elapsed / duration);
        _frames.add(
          _TravelFrame(
            PetPose(source.sheet, source.frame, ms),
            from,
            to,
            flipped,
          ),
        );
      }
      position = points[i] - origin;
    }
    if (view != 'side') hold(directional(view)!.exit, flipped);
    for (var i = 0; i < side.exit.length; i++) {
      _frames.add(
        _TravelFrame(
          side.exit[i],
          Offset.zero,
          Offset.zero,
          i == side.exit.length - 1 ? false : flipped,
        ),
      );
    }
    if (side.exit.isEmpty) {
      _frames.add(_TravelFrame(side.endpoint, Offset.zero, Offset.zero, false));
    }
  }

  final _frames = <_TravelFrame>[];
  late final List<PetPose> poses = List.unmodifiable(
    _frames.map((f) => f.pose),
  );
  late final int durationMs = _frames.fold(0, (sum, f) => sum + f.pose.ms);

  ({PetPose pose, Offset offset, bool flipX}) sampleAt(int milliseconds) {
    var remaining = math.max(0, milliseconds);
    for (final frame in _frames) {
      if (remaining < frame.pose.ms) {
        return (
          pose: frame.pose,
          offset: Offset.lerp(frame.from, frame.to, remaining / frame.pose.ms)!,
          flipX: frame.flipX,
        );
      }
      remaining -= frame.pose.ms;
    }
    final end = _frames.last;
    return (pose: end.pose, offset: end.to, flipX: end.flipX);
  }
}

class _TravelFrame {
  const _TravelFrame(this.pose, this.from, this.to, this.flipX);
  final PetPose pose;
  final Offset from, to;
  final bool flipX;
}
