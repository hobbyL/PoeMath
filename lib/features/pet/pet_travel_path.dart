import 'dart:math' as math;
import 'dart:ui';

import 'package:poemath/domain/pet/pet_actions.dart';

/// Ground travel follows screen edges. Flight uses a bounded pair of arcs.
class PetTravelPath {
  PetTravelPath._(
    List<Offset> points,
    this.extent,
    this.gap, {
    this.movementStyle = PetMovementStyle.ground,
    this.arcHeight = 0,
  }) : points = List.unmodifiable(points);

  final List<Offset> points;
  final double extent, gap;
  final PetMovementStyle movementStyle;
  final double arcHeight;
  bool get airborne => arcHeight != 0;
  late final List<Offset> roundTrip = List.unmodifiable([
    ...points,
    ...points.reversed.skip(1),
  ]);
  // Nominal travel speed only selects a whole number of authored cycles.
  // The original pose timings remain intact, including short journeys.
  double get targetSpeed => switch (movementStyle) {
    PetMovementStyle.flight => 96,
    PetMovementStyle.slither => 48,
    _ => 72,
  };

  Offset positionOnLeg(int leg, double progress) {
    final position =
        roundTrip[leg] + (roundTrip[leg + 1] - roundTrip[leg]) * progress;
    if (!airborne || progress <= 0 || progress >= 1) return position;
    final height = leg == 0 ? arcHeight : arcHeight * .4;
    return position + Offset(0, height * math.sin(math.pi * progress));
  }

  double legDistance(int leg) {
    if (!airborne) return (roundTrip[leg + 1] - roundTrip[leg]).distance;
    var length = 0.0;
    var previous = roundTrip[leg];
    for (var i = 1; i <= 32; i++) {
      final point = positionOnLeg(leg, i / 32);
      length += (point - previous).distance;
      previous = point;
    }
    return length;
  }

  late final double distance = [
    for (var i = 1; i < points.length; i++) legDistance(i - 1),
  ].fold(0, (sum, length) => sum + length);

  Offset offsetAt(double progress) => sampleAt(progress).offset;

  /// Position and heading come from the same leg, including the return trip.
  ({Offset offset, Offset direction}) sampleAt(double progress) {
    if (progress <= 0 || progress >= 1) {
      return (offset: Offset.zero, direction: Offset.zero);
    }
    if (airborne) {
      final leg = progress < .5 ? 0 : 1;
      final phase = progress * 2 - leg;
      final delta = roundTrip[leg + 1] - roundTrip[leg];
      final height = leg == 0 ? arcHeight : arcHeight * .4;
      final tangent =
          delta + Offset(0, height * math.pi * math.cos(math.pi * phase));
      return (
        offset: positionOnLeg(leg, phase) - points.first,
        direction: tangent / tangent.distance,
      );
    }
    var remaining = distance * math.sin(math.pi * progress);
    final returning = progress >= .5;
    for (var i = 1; i < points.length; i++) {
      final delta = points[i] - points[i - 1];
      final length = delta.distance;
      if (remaining < length ||
          remaining == length && returning ||
          i == points.length - 1) {
        return (
          offset: points[i - 1] + delta * (remaining / length) - points.first,
          direction: delta / length * (returning ? -1 : 1),
        );
      }
      remaining -= length;
    }
    return (offset: Offset.zero, direction: Offset.zero);
  }

  bool isClear(Rect bounds, List<Rect> obstacles) {
    for (var i = 1; i < points.length; i++) {
      var sweep = (points[i - 1] & Size.square(extent)).expandToInclude(
        points[i] & Size.square(extent),
      );
      if (airborne) {
        // The full arc envelope contains both curves and the whole sprite.
        // This is conservative even between sampled animation frames.
        sweep = sweep.expandToInclude(sweep.shift(Offset(0, arcHeight)));
      }
      if (sweep.left < bounds.left ||
          sweep.top < bounds.top ||
          sweep.right > bounds.right ||
          sweep.bottom > bounds.bottom ||
          obstacles.any((r) => r.inflate(gap).overlaps(sweep))) {
        return false;
      }
    }
    return true;
  }
}

PetTravelPath? planPetTravel({
  required Offset origin,
  required Rect bounds,
  required double extent,
  required List<Rect> obstacles,
  double edgeDistance = 112,
  double gap = 8,
  PetMovementStyle movementStyle = PetMovementStyle.ground,
}) {
  final maxX = bounds.right - extent, maxY = bounds.bottom - extent;
  final occupied = obstacles.map((r) => r.inflate(gap)).toList();
  final body = origin & Size.square(extent);
  if (extent <= 0 ||
      edgeDistance < 0 ||
      origin.dx < bounds.left ||
      origin.dx > maxX ||
      origin.dy < bounds.top ||
      origin.dy > maxY ||
      occupied.any((r) => r.overlaps(body))) {
    return null;
  }

  // Stop at the first obstacle along a single axis, keeping the full pet clear.
  Offset advance(Offset start, Offset target) {
    var x = target.dx, y = target.dy;
    for (final r in occupied) {
      if (start.dy < r.bottom && start.dy + extent > r.top) {
        if (target.dx > start.dx && r.left >= start.dx + extent) {
          x = math.min(x, r.left - extent);
        } else if (target.dx < start.dx && r.right <= start.dx) {
          x = math.max(x, r.right);
        }
      }
      if (start.dx < r.right && start.dx + extent > r.left) {
        if (target.dy > start.dy && r.top >= start.dy + extent) {
          y = math.min(y, r.top - extent);
        } else if (target.dy < start.dy && r.bottom <= start.dy) {
          y = math.max(y, r.bottom);
        }
      }
    }
    return Offset(x, y);
  }

  PetTravelPath? pathTo(List<Offset> stops) {
    final points = <Offset>[origin];
    for (final stop in stops) {
      if (stop != points.last) points.add(stop);
    }
    return points.length > 1
        ? PetTravelPath._(points, extent, gap, movementStyle: movementStyle)
        : null;
  }

  final edges = origin.dx - bounds.left < maxX - origin.dx
      ? [bounds.left, maxX]
      : [maxX, bounds.left];
  if (movementStyle == PetMovementStyle.flight ||
      movementStyle == PetMovementStyle.shortFlight) {
    final maximumHeight = movementStyle == PetMovementStyle.flight
        ? extent * 1.4
        : extent * .45;
    for (final x in edges) {
      final end = advance(origin, Offset(x, origin.dy));
      if ((end - origin).distance < extent * .5) continue;
      for (final verticalRoom in [bounds.top - origin.dy, maxY - origin.dy]) {
        var height = math.min(maximumHeight, verticalRoom.abs());
        while (height >= extent * .2) {
          final path = PetTravelPath._(
            [origin, end],
            extent,
            gap,
            movementStyle: movementStyle,
            arcHeight: height * verticalRoom.sign,
          );
          if (path.isClear(bounds, obstacles)) return path;
          height /= 2;
        }
      }
    }
    return null;
  }
  PetTravelPath? fallback;
  for (final x in edges) {
    final edge = Offset(x, origin.dy);
    final horizontalEnd = advance(origin, edge);
    if (horizontalEnd == edge) {
      final up = advance(
        edge,
        Offset(x, math.max(bounds.top, origin.dy - edgeDistance)),
      );
      final down = advance(
        edge,
        Offset(x, math.min(maxY, origin.dy + edgeDistance)),
      );
      final verticalEnd = (up - edge).distance >= (down - edge).distance
          ? up
          : down;
      final path = pathTo([edge, verticalEnd]);
      if (path != null) return path;
    } else {
      // An obstacle is not a screen edge: keep this fallback horizontal.
      final path = pathTo([horizontalEnd]);
      if (path != null &&
          (fallback == null || path.distance > fallback.distance)) {
        fallback = path;
      }
    }
  }
  return fallback;
}
