import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final floatingCompanionCoordinatorProvider = Provider((ref) {
  final coordinator = FloatingCompanionCoordinator();
  ref.onDispose(coordinator.dispose);
  return coordinator;
});

/// Global logical coordinates shared by the pet, assistant and fixed actions.
class FloatingCompanionCoordinator extends ChangeNotifier {
  final _rects = <Object, Rect>{};
  final _hidden = <Object>{};
  final _modals = <Object>{};
  bool _scheduled = false, _disposed = false;
  List<Rect> get obstacles => List.unmodifiable(_rects.values);
  bool get hidden => _hidden.isNotEmpty;
  bool get modalVisible => _modals.isNotEmpty;
  void setModal(Object owner, bool visible) {
    final changed = visible ? _modals.add(owner) : _modals.remove(owner);
    if (changed) _notify();
  }

  void setRect(Object owner, Rect? rect) {
    if (_rects[owner] == rect) return;
    if (rect == null) {
      _rects.remove(owner);
    } else {
      _rects[owner] = rect;
    }
    _notify();
  }

  void setHidden(Object owner, bool hidden) {
    final changed = hidden ? _hidden.add(owner) : _hidden.remove(owner);
    if (changed) _notify();
  }

  void _notify() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!_disposed) notifyListeners();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class FloatingCompanionObserver extends NavigatorObserver {
  FloatingCompanionObserver(this.coordinator);
  final FloatingCompanionCoordinator coordinator;
  final _routes = <Route<dynamic>>[];
  void _update() {
    coordinator.setModal(this, _routes.any((r) => r is PopupRoute));
    coordinator.setHidden(
      this,
      _routes.any((r) => r is PopupRoute) ||
          (_routes.isNotEmpty &&
              (_routes.last.settings.name?.startsWith('pet-') ?? false)),
    );
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
    _update();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _update();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _update();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (index >= 0) {
      if (newRoute == null) {
        _routes.removeAt(index);
      } else {
        _routes[index] = newRoute;
      }
    } else if (newRoute != null) {
      _routes.add(newRoute);
    }
    _update();
  }
}

/// Dedicated writing/recording surfaces can suspend the companion explicitly.
class FloatingCompanionHidden extends ConsumerStatefulWidget {
  const FloatingCompanionHidden({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<FloatingCompanionHidden> createState() => _HiddenState();
}

class _HiddenState extends ConsumerState<FloatingCompanionHidden> {
  late FloatingCompanionCoordinator _coordinator;
  @override
  void initState() {
    super.initState();
    _coordinator = ref.read(floatingCompanionCoordinatorProvider);
    _coordinator.setHidden(this, true);
  }

  @override
  void dispose() {
    _coordinator.setHidden(this, false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Reports the actual painted position, including an animated assistant drag.
class FloatingCompanionRegionScope extends InheritedWidget {
  const FloatingCompanionRegionScope({
    super.key,
    required this.coordinator,
    required super.child,
  });
  final FloatingCompanionCoordinator coordinator;
  @override
  bool updateShouldNotify(FloatingCompanionRegionScope oldWidget) =>
      oldWidget.coordinator != coordinator;
}

class FloatingCompanionObstacle extends StatelessWidget {
  const FloatingCompanionObstacle({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<FloatingCompanionRegionScope>();
    return scope == null
        ? child
        : _Obstacle(coordinator: scope.coordinator, child: child);
  }
}

class _Obstacle extends SingleChildRenderObjectWidget {
  const _Obstacle({required this.coordinator, required super.child});
  final FloatingCompanionCoordinator coordinator;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ObstacleRender(coordinator);
}

class _ObstacleRender extends RenderProxyBox {
  _ObstacleRender(this.coordinator);
  final FloatingCompanionCoordinator coordinator;
  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    coordinator.setRect(this, localToGlobal(Offset.zero) & size);
  }

  @override
  void detach() {
    coordinator.setRect(this, null);
    super.detach();
  }
}

/// Keep the requested position; only move to the nearest free spot if blocked.
Offset? resolveCompanionPosition({
  required Offset preferred,
  required Rect bounds,
  required double extent,
  required List<Rect> obstacles,
  double gap = 8,
}) {
  if (bounds.width < extent || bounds.height < extent) return null;
  final minX = bounds.left, maxX = bounds.right - extent;
  final minY = bounds.top, maxY = bounds.bottom - extent;
  final origin = Offset(
    preferred.dx.clamp(minX, maxX),
    preferred.dy.clamp(minY, maxY),
  );
  bool isFree(Offset position) => !obstacles.any(
    (r) => r.inflate(gap).overlaps(position & Size.square(extent)),
  );
  if (isFree(origin)) return origin;
  final xs = <double>{origin.dx, minX, maxX};
  final ys = <double>{origin.dy, minY, maxY};
  for (final obstacle in obstacles) {
    xs.add((obstacle.left - extent - gap).clamp(minX, maxX));
    xs.add((obstacle.right + gap).clamp(minX, maxX));
    ys.add((obstacle.top - extent - gap).clamp(minY, maxY));
    ys.add((obstacle.bottom + gap).clamp(minY, maxY));
  }
  final candidates =
      [
        for (final x in xs)
          for (final y in ys) Offset(x, y),
      ]..sort(
        (a, b) => (a - origin).distanceSquared.compareTo(
          (b - origin).distanceSquared,
        ),
      );
  for (final position in candidates) {
    if (isFree(position)) return position;
  }
  return null;
}
