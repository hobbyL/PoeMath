import 'dart:math' as math;
import 'dart:ui';

/// A horizontal trip to a screen edge, followed by an optional vertical leg.
/// Return along the same segments; never cut diagonally across the page.
class PetTravelPath {
  PetTravelPath._(List<Offset> points, this.extent, this.gap)
    : points = List.unmodifiable(points);

  final List<Offset> points;
  final double extent, gap;
  late final double distance = [
    for (var i = 1; i < points.length; i++)
      (points[i] - points[i - 1]).distance,
  ].fold(0, (sum, length) => sum + length);

  Offset offsetAt(double progress) => sampleAt(progress).offset;

  /// Position and heading come from the same leg, including the return trip.
  ({Offset offset, Offset direction}) sampleAt(double progress) {
    if (progress <= 0 || progress >= 1) {
      return (offset: Offset.zero, direction: Offset.zero);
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
      final sweep = (points[i - 1] & Size.square(extent)).expandToInclude(
        points[i] & Size.square(extent),
      );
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
    return points.length > 1 ? PetTravelPath._(points, extent, gap) : null;
  }

  final edges = origin.dx - bounds.left < maxX - origin.dx
      ? [bounds.left, maxX]
      : [maxX, bounds.left];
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
