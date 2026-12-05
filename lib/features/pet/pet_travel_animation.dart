import 'dart:math' as math;
import 'dart:ui';

import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_travel_path.dart';

/// Upright turn poses play at each corner before the next walking leg starts.
class PetTravelAnimation {
  PetTravelAnimation({
    required PetTravelPath path,
    required PetAnimationPlan side,
    PetAnimationPlan? idleSide,
    PetAnimationPlan? front,
    PetAnimationPlan? back,
    PetAnimationPlan? turn,
  }) {
    final points = path.roundTrip;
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
      final nextView = path.airborne
          ? 'side'
          : delta.dy < 0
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
      } else if (view == 'side' && flipped != nextFlipped) {
        if (front != null && !path.airborne) {
          hold(front.enter, flipped);
          hold(front.exit, nextFlipped);
        } else {
          // Older packs have no directional locomotion. Finish the stride or
          // landing before using their authored turn, then enter the new leg.
          // Never mirror a half-finished running or wingbeat cycle.
          hold(side.exit, flipped);
          hold(turn?.frames ?? [side.endpoint], flipped);
          // Only the first departure may contain a wake/rise/recovery prefix.
          hold(
            idleSide?.enter ?? (side.fromState == 'idle' ? side.enter : []),
            nextFlipped,
          );
        }
      }
      view = nextView;
      flipped = nextFlipped;
      final cycle = (directional(view) ?? side).cycle;
      if (cycle.isEmpty) throw ArgumentError('Walking cycle must not be empty');
      final cycleMs = cycle.fold(0, (sum, pose) => sum + pose.ms);
      final cycles = math.max(
        1,
        (path.legDistance(i - 1) * 1000 / path.targetSpeed / cycleMs).ceil(),
      );
      final duration = cycleMs * cycles;
      var elapsed = 0;
      for (var repeat = 0; repeat < cycles; repeat++) {
        for (final pose in cycle) {
          final start = elapsed / duration;
          elapsed += pose.ms;
          final end = elapsed / duration;
          _frames.add(
            _TravelFrame(
              pose,
              path.positionOnLeg(i - 1, start) - origin,
              path.positionOnLeg(i - 1, end) - origin,
              flipped,
              path: path.airborne ? path : null,
              leg: i - 1,
              start: start,
              end: end,
            ),
          );
        }
      }
      position = points[i] - origin;
    }
    if (view != 'side') hold(directional(view)!.exit, flipped);
    if (flipped && front != null && !path.airborne) {
      hold(front.enter, flipped);
      hold(front.exit, false);
      flipped = false;
    }
    hold(side.exit, flipped);
    if (flipped && turn != null) {
      hold(turn.frames, flipped);
    }
    // Restore the dock orientation only after coming to rest.
    hold([side.endpoint], false);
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
          offset: frame.offsetAt(remaining / frame.pose.ms),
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
  const _TravelFrame(
    this.pose,
    this.from,
    this.to,
    this.flipX, {
    this.path,
    this.leg = 0,
    this.start = 0,
    this.end = 1,
  });
  final PetPose pose;
  final Offset from, to;
  final bool flipX;
  final PetTravelPath? path;
  final int leg;
  final double start, end;

  Offset offsetAt(double progress) => path == null
      ? Offset.lerp(from, to, progress)!
      : path!.positionOnLeg(leg, start + (end - start) * progress) -
            path!.points.first;
}
