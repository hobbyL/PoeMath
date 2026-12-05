import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/features/pet/pet_travel_path.dart';

void main() {
  const bounds = Rect.fromLTRB(8, 56, 382, 836);
  PetTravelPath? plan(Offset origin, {List<Rect> obstacles = const []}) =>
      planPetTravel(
        origin: origin,
        bounds: bounds,
        extent: 80,
        obstacles: obstacles,
      );

  test('飞行使用高低不同的弧线闭环，侧视素材也能升降且整个身体不越界', () {
    for (final origin in [
      const Offset(160, 300),
      const Offset(8, 56),
      const Offset(302, 756),
    ]) {
      final flight = planPetTravel(
        origin: origin,
        bounds: bounds,
        extent: 80,
        obstacles: [],
        movementStyle: PetMovementStyle.flight,
        edgeDistance: 0,
      )!;
      expect(flight.airborne, isTrue);
      expect(flight.offsetAt(.25).dy.abs(), greaterThan(20));
      expect(flight.offsetAt(.75).dy, isNot(flight.offsetAt(.25).dy));
      expect(flight.offsetAt(.25).dx, closeTo(flight.offsetAt(.75).dx, 1e-8));
      for (var i = 0; i <= 100; i++) {
        final point = origin + flight.offsetAt(i / 100);
        expect(point.dx, inInclusiveRange(bounds.left, bounds.right - 80));
        expect(point.dy, inInclusiveRange(bounds.top, bounds.bottom - 80));
      }
      expect(flight.offsetAt(1), Offset.zero);
    }
  });

  test('飞行弧线避让障碍，空间不足不偷偷退回直线移动', () {
    const origin = Offset(160, 300);
    const obstacle = Rect.fromLTWH(255, 190, 40, 80);
    final flight = planPetTravel(
      origin: origin,
      bounds: bounds,
      extent: 80,
      obstacles: [obstacle],
      movementStyle: PetMovementStyle.flight,
    )!;
    expect(flight.isClear(bounds, [obstacle]), isTrue);
    for (var i = 0; i <= 100; i++) {
      final body = (origin + flight.offsetAt(i / 100)) & const Size.square(80);
      expect(body.overlaps(obstacle.inflate(8)), isFalse);
    }
    expect(flight.isClear(bounds, [bounds]), isFalse);
    expect(
      planPetTravel(
        origin: const Offset(8, 56),
        bounds: const Rect.fromLTWH(8, 56, 374, 80),
        extent: 80,
        obstacles: [],
        movementStyle: PetMovementStyle.flight,
      ),
      isNull,
    );
  });

  test('中间位置先左右走到屏幕边缘，只有贴边段才上下移动并沿原路返回', () {
    for (final origin in [const Offset(140, 300), const Offset(160, 300)]) {
      final path = plan(origin)!;
      final x = origin.dx == 140 ? 8.0 : 302.0;
      expect(path.points, [origin, Offset(x, 300), Offset(x, 188)]);
      expect(path.offsetAt(0), Offset.zero);
      final first = origin + path.offsetAt(.1);
      expect(first.dy, origin.dy);
      expect(first.dx, inExclusiveRange(8, 302));
      final turn = origin + path.offsetAt(.4);
      expect(turn.dx, x);
      expect(turn.dy, inExclusiveRange(188, 300));
      expect(origin + path.offsetAt(.5), Offset(x, 188));
      expect(
        (path.offsetAt(.75) - path.offsetAt(.25)).distance,
        lessThan(.0001),
      );
      expect(path.offsetAt(1), Offset.zero);
      expect(path.isClear(bounds, []), isTrue);
    }
  });

  test('已经在边缘时沿边缘上下移动，顶部和底部均不越界', () {
    expect(plan(const Offset(8, 56))!.points, [
      const Offset(8, 56),
      const Offset(8, 168),
    ]);
    expect(plan(const Offset(302, 756))!.points, [
      const Offset(302, 756),
      const Offset(302, 644),
    ]);
  });

  test('朝向跟随当前水平或竖直路段，折返时反向，结束后复位', () {
    final path = plan(const Offset(160, 300))!;
    expect(path.sampleAt(0).direction, Offset.zero);
    expect(path.sampleAt(.1).direction, const Offset(1, 0));
    expect(path.sampleAt(.4).direction, const Offset(0, -1));
    expect(path.sampleAt(.6).direction, const Offset(0, 1));
    expect(path.sampleAt(.9).direction, const Offset(-1, 0));
    expect(path.sampleAt(1).direction, Offset.zero);
    for (final progress in [.1, .4, .6, .9]) {
      final movement = path.offsetAt(progress + .001) - path.offsetAt(progress);
      final heading = path.sampleAt(progress).direction;
      expect((movement / movement.distance - heading).distance, lessThan(1e-9));
    }
  });

  test('左侧先朝左再朝上；位于顶部边缘时先朝下再朝上', () {
    final left = plan(const Offset(140, 300))!;
    expect(left.sampleAt(.1).direction, const Offset(-1, 0));
    expect(left.sampleAt(.4).direction, const Offset(0, -1));
    expect(left.sampleAt(.6).direction, const Offset(0, 1));
    expect(left.sampleAt(.9).direction, const Offset(1, 0));
    final top = plan(const Offset(8, 56))!;
    expect(top.sampleAt(.25).direction, const Offset(0, 1));
    expect(top.sampleAt(.75).direction, const Offset(0, -1));
  });

  test('近侧被挡改走另一侧，不能穿过助手', () {
    const obstacle = Rect.fromLTWH(272, 280, 56, 56);
    final path = plan(const Offset(160, 300), obstacles: [obstacle])!;
    expect(path.points, [
      const Offset(160, 300),
      const Offset(8, 300),
      const Offset(8, 188),
    ]);
    expect(path.isClear(bounds, [obstacle]), isTrue);
  });

  test('左右都被挡时只在安全水平范围内往返，不在中间改成上下漂移', () {
    const obstacles = [
      Rect.fromLTWH(50, 280, 40, 100),
      Rect.fromLTWH(280, 280, 40, 100),
    ];
    final path = plan(const Offset(160, 300), obstacles: obstacles)!;
    expect(path.points, [const Offset(160, 300), const Offset(98, 300)]);
    for (var i = 0; i <= 100; i++) {
      final point = path.points.first + path.offsetAt(i / 100);
      expect(point.dy, 300);
      expect(point.dx, inInclusiveRange(98, 160));
    }
    expect(path.isClear(bounds, obstacles), isTrue);
  });

  test('边缘上行被挡时下行，新增障碍和屏幕变化会让旧路线失效', () {
    const obstacle = Rect.fromLTWH(302, 210, 56, 50);
    final path = plan(const Offset(160, 300), obstacles: [obstacle])!;
    expect(path.points, [
      const Offset(160, 300),
      const Offset(302, 300),
      const Offset(302, 412),
    ]);
    expect(path.isClear(bounds, [obstacle]), isTrue);
    expect(
      path.isClear(bounds, [obstacle, const Rect.fromLTWH(260, 300, 40, 40)]),
      isFalse,
    );
    expect(path.isClear(const Rect.fromLTRB(8, 56, 300, 836), []), isFalse);
  });

  test('空间不足或初始位置被覆盖时保持原位', () {
    expect(plan(const Offset(160, 300), obstacles: [bounds]), isNull);
    expect(
      planPetTravel(
        origin: Offset.zero,
        bounds: const Rect.fromLTWH(0, 0, 70, 70),
        extent: 80,
        obstacles: [],
      ),
      isNull,
    );
  });
}
