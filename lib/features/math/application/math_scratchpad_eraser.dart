import 'dart:math' as math;

import 'package:poemath/data/models/math_scratchpad.dart';

/// Cuts vector strokes along the capsule swept between two eraser positions.
/// Keeps the existing document format, including disconnected surviving pieces.
class MathScratchpadEraser {
  const MathScratchpadEraser._();

  /// Radius in screen logical pixels; convert to world units before clipping.
  static const screenRadius = 14.0;

  static MathScratchpadDocument erase({
    required MathScratchpadDocument document,
    required MathScratchpadPoint from,
    required MathScratchpadPoint to,
    required String Function() nextStrokeId,
  }) {
    final strokes = <MathScratchpadStroke>[];
    var changed = false;
    for (final stroke in document.strokes) {
      // Account for round stroke caps, so a cut leaves no ink in the eraser.
      final sweep = _EraserSweep(
        from,
        to,
        screenRadius / document.scale + stroke.width / 2,
      );
      final fragments = sweep.cut(stroke.points);
      if (fragments == null) {
        strokes.add(stroke);
        continue;
      }
      changed = true;
      for (var i = 0; i < fragments.length; i++) {
        strokes.add(
          MathScratchpadStroke(
            id: i == 0 ? stroke.id : nextStrokeId(),
            color: stroke.color,
            width: stroke.width,
            points: fragments[i],
          ),
        );
      }
    }
    return changed ? document.copyWith(strokes: strokes) : document;
  }
}

const _epsilon = 1e-9;

class _EraserSweep {
  _EraserSweep(this.from, this.to, this.radius)
    : length = math.sqrt(
        math.pow(to.x - from.x, 2) + math.pow(to.y - from.y, 2),
      );

  final MathScratchpadPoint from;
  final MathScratchpadPoint to;
  final double radius;
  final double length;

  /// Null means untouched; an empty list means completely erased.
  List<List<MathScratchpadPoint>>? cut(List<MathScratchpadPoint> points) {
    if (points.length == 1) {
      return _intersection(points.single, points.single) == null ? null : [];
    }
    final fragments = <List<MathScratchpadPoint>>[];
    var current = <MathScratchpadPoint>[];
    var changed = false;

    void append(MathScratchpadPoint point) {
      if (current.isEmpty ||
          (current.last.x - point.x).abs() > _epsilon ||
          (current.last.y - point.y).abs() > _epsilon) {
        current.add(point);
      }
    }

    void finish() {
      if (current.isNotEmpty) fragments.add(current);
      current = [];
    }

    for (var i = 1; i < points.length; i++) {
      final start = points[i - 1];
      final end = points[i];
      final erased = _intersection(start, end);
      if (erased == null) {
        append(start);
        append(end);
        continue;
      }
      changed = true;
      if (erased.$1 > _epsilon) {
        append(start);
        append(_between(start, end, erased.$1));
      }
      finish();
      if (erased.$2 < 1 - _epsilon) {
        append(_between(start, end, erased.$2));
        append(end);
      }
    }
    finish();
    return changed ? fragments : null;
  }

  (double, double)? _intersection(
    MathScratchpadPoint start,
    MathScratchpadPoint end,
  ) {
    // Most strokes are far from this small sweep. Skip their exact geometry.
    if (math.max(start.x, end.x) < math.min(from.x, to.x) - radius ||
        math.min(start.x, end.x) > math.max(from.x, to.x) + radius ||
        math.max(start.y, end.y) < math.min(from.y, to.y) - radius ||
        math.min(start.y, end.y) > math.max(from.y, to.y) + radius) {
      return null;
    }
    final intervals = <(double, double)>[];
    final first = _circleInterval(start, end, from);
    if (first != null) intervals.add(first);
    if (length > _epsilon) {
      final last = _circleInterval(start, end, to);
      if (last != null) intervals.add(last);
      final ux = (to.x - from.x) / length;
      final uy = (to.y - from.y) / length;
      final dx = end.x - start.x;
      final dy = end.y - start.y;
      final sx = start.x - from.x;
      final sy = start.y - from.y;
      final along = _bandInterval(
        sx * ux + sy * uy,
        dx * ux + dy * uy,
        0,
        length,
      );
      final across = _bandInterval(
        -sx * uy + sy * ux,
        -dx * uy + dy * ux,
        -radius,
        radius,
      );
      if (along != null && across != null) {
        final lo = math.max(along.$1, across.$1);
        final hi = math.min(along.$2, across.$2);
        if (hi - lo > _epsilon) intervals.add((lo, hi));
      }
    }
    if (intervals.isEmpty) return null;
    // A capsule is convex; the circle/rectangle intervals form one interval.
    return (
      intervals.map((range) => range.$1).reduce(math.min),
      intervals.map((range) => range.$2).reduce(math.max),
    );
  }

  (double, double)? _circleInterval(
    MathScratchpadPoint start,
    MathScratchpadPoint end,
    MathScratchpadPoint center,
  ) {
    final dx = end.x - start.x;
    final dy = end.y - start.y;
    final sx = start.x - center.x;
    final sy = start.y - center.y;
    final a = dx * dx + dy * dy;
    final c = sx * sx + sy * sy - radius * radius;
    if (a <= _epsilon) return c < 0 ? (0, 1) : null;
    final b = sx * dx + sy * dy;
    final discriminant = b * b - a * c;
    if (discriminant <= 0) return null;
    final root = math.sqrt(discriminant);
    final lo = ((-b - root) / a).clamp(0.0, 1.0);
    final hi = ((-b + root) / a).clamp(0.0, 1.0);
    return hi - lo > _epsilon ? (lo, hi) : null;
  }

  (double, double)? _bandInterval(
    double start,
    double delta,
    double low,
    double high,
  ) {
    if (delta.abs() <= _epsilon) {
      return start >= low && start <= high ? (0, 1) : null;
    }
    final a = (low - start) / delta;
    final b = (high - start) / delta;
    final lo = math.max(0.0, math.min(a, b));
    final hi = math.min(1.0, math.max(a, b));
    return hi - lo > _epsilon ? (lo, hi) : null;
  }
}

MathScratchpadPoint _between(
  MathScratchpadPoint from,
  MathScratchpadPoint to,
  double t,
) => MathScratchpadPoint(
  from.x + (to.x - from.x) * t,
  from.y + (to.y - from.y) * t,
);
