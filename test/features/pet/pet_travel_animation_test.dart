import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_actions.dart';
import 'package:poemath/domain/pet/pet_assets.dart';
import 'package:poemath/features/pet/pet_travel_animation.dart';
import 'package:poemath/features/pet/pet_travel_path.dart';

import '../../helpers/pet_asset_fixture.dart';

void main() {
  final pack = PetAssetFixture(directionalMovement: true).pack;
  final side = pack.plan(PetAssetFixture.identity, 'move', 'idle')!;
  final front = pack.plan(PetAssetFixture.identity, 'moveFront', 'idle')!;
  final back = pack.plan(PetAssetFixture.identity, 'moveBack', 'idle')!;
  PetTravelPath path(Offset origin, {double edgeDistance = 112}) =>
      planPetTravel(
        origin: origin,
        bounds: const Rect.fromLTRB(8, 56, 382, 836),
        extent: 80,
        obstacles: [],
        edgeDistance: edgeDistance,
      )!;

  PetAnimationPlan distinctPlan(String action, {String fromState = 'idle'}) {
    Map<String, Object> pose(String section, int ms) => {
      'sheet': '$action/$section',
      'frame': 0,
      'ms': ms,
    };
    return PetAnimationPlan.fromJson({
      'identity': PetAssetFixture.identity,
      'action': action,
      'fromState': fromState,
      'endState': 'idle',
      'enter': [if (fromState != 'idle') pose('wake', 300), pose('enter', 90)],
      'cycle': [pose('cycle-a', 70), pose('cycle-b', 110)],
      'exit': [pose('exit', 130)],
      'endpoint': pose('exit', 130),
      'cycles': 1,
      'repeatable': true,
    });
  }

  test('单程动作的睡眠恢复前奏和进入段都只播放一次', () {
    final animation = PetTravelAnimation(
      path: path(const Offset(160, 300), edgeDistance: 0),
      side: distinctPlan('move', fromState: 'sleeping'),
      turn: distinctPlan('turn'),
    );
    expect(
      animation.poses.where((pose) => pose.sheet == 'move/wake'),
      hasLength(1),
    );
    expect(
      animation.poses.where((pose) => pose.sheet == 'move/enter'),
      hasLength(1),
    );
    expect(animation.poses.first.sheet, 'move/wake');
  });

  test('每段完整保留步态周期，旧包到达终点收步，不折返', () {
    final move = distinctPlan('move');
    final turn = distinctPlan('turn');
    final animation = PetTravelAnimation(
      path: path(const Offset(160, 300), edgeDistance: 0),
      side: move,
      turn: turn,
    );
    final poses = animation.poses;
    var cycleCount = 0;
    for (var i = 0; i < poses.length; i++) {
      if (poses[i].sheet == 'move/cycle-a') {
        expect(poses[i].ms, 70);
        expect(poses[i + 1].sheet, 'move/cycle-b');
        expect(poses[i + 1].ms, 110);
        cycleCount++;
      }
      if (poses[i].sheet == 'turn/enter') {
        expect(poses[i - 1].sheet, 'move/exit');
      }
    }
    expect(cycleCount, greaterThan(2));
    expect(poses.where((pose) => pose.sheet == 'turn/enter'), isEmpty);
    var previous = animation.sampleAt(0);
    for (var ms = 1; ms <= animation.durationMs; ms++) {
      final current = animation.sampleAt(ms);
      expect(
        current.offset.dx,
        greaterThanOrEqualTo(previous.offset.dx - 1e-8),
      );
      if (current.flipX != previous.flipX) {
        expect(current.offset, previous.offset);
        expect(current.pose.sheet, isNot(startsWith('move/cycle')));
      }
      previous = current;
    }
    expect(previous.offset, const Offset(142, 0));
    expect(previous.flipX, isFalse);
    expect(previous.pose.sameFrame(move.endpoint), isTrue);
  });

  test('飞行播放器沿单程弧线移动，保留完整拍翼并在终点落稳', () {
    final route = planPetTravel(
      origin: const Offset(160, 300),
      bounds: const Rect.fromLTRB(8, 56, 382, 836),
      extent: 80,
      obstacles: [],
      movementStyle: PetMovementStyle.flight,
    )!;
    final animation = PetTravelAnimation(
      path: route,
      side: distinctPlan('move'),
      turn: distinctPlan('turn'),
    );
    final highest = <bool, double>{false: 0, true: 0};
    var previous = animation.sampleAt(0);
    for (var ms = 1; ms <= animation.durationMs; ms += 10) {
      final current = animation.sampleAt(ms);
      expect(
        current.offset.dx,
        greaterThanOrEqualTo(previous.offset.dx - 1e-8),
      );
      if (current.offset.dy < highest[current.flipX]!) {
        highest[current.flipX] = current.offset.dy;
      }
      if (current.pose.sheet.startsWith('turn/')) {
        expect(current.offset.dy, 0);
        expect((current.offset - previous.offset).distance, lessThan(1e-8));
      }
      previous = current;
    }
    expect(highest[false], lessThan(-100));
    expect(highest[true], 0);
    final end = animation.sampleAt(animation.durationMs);
    expect(end.offset, const Offset(142, 0));
    expect(end.flipX, isFalse);
  });

  test('上行背面、下行正面、水平侧面；转身不位移，保留进入退出与原终点', () {
    for (final origin in [const Offset(160, 300), const Offset(140, 56)]) {
      final route = path(origin);
      final animation = PetTravelAnimation(
        path: route,
        side: side,
        front: front,
        back: back,
      );
      expect(animation.sampleAt(0).pose.sameFrame(side.enter.first), isTrue);
      var previous = animation.sampleAt(0);
      final directions = <String>{};
      var turningSamples = 0;
      for (var ms = 1; ms < animation.durationMs; ms++) {
        final sample = animation.sampleAt(ms);
        final delta = sample.offset - previous.offset;
        // At a frame boundary, the preceding frame supplied the displacement.
        if (sample.pose.sameFrame(previous.pose) && delta.distance > 1e-6) {
          final name = delta.dy < 0
              ? 'moveBack'
              : delta.dy > 0
              ? 'moveFront'
              : 'move';
          expect(sample.pose.sheet, '${PetAssetFixture.identity}/$name');
          expect(delta.dx.abs() < 1e-6 || delta.dy.abs() < 1e-6, isTrue);
          if (name == 'move') expect(sample.flipX, delta.dx < 0);
          directions.add(name);
        }
        if (delta.distance < 1e-6 &&
            sample.pose.sheet != '${PetAssetFixture.identity}/move') {
          turningSamples++;
        }
        final position = origin + sample.offset;
        expect(position.dx, inInclusiveRange(8, 302));
        expect(position.dy, inInclusiveRange(56, 756));
        previous = sample;
      }
      expect(directions, {'move', origin.dy == 56 ? 'moveFront' : 'moveBack'});
      expect(turningSamples, greaterThan(50));
      final end = animation.sampleAt(animation.durationMs);
      expect(end.offset, route.points.last - origin);
      expect(end.flipX, isFalse);
      expect(end.pose.sameFrame(side.endpoint), isTrue);
    }
  });

  test('已在边缘也先进入四足再转身，旧包只允许水平路径', () {
    final vertical = path(const Offset(8, 56));
    expect(
      () => PetTravelAnimation(path: vertical, side: side),
      throwsArgumentError,
    );
    final animation = PetTravelAnimation(
      path: vertical,
      side: side,
      front: front,
      back: back,
    );
    expect(animation.sampleAt(side.enter.first.ms - 1).offset, Offset.zero);
    final horizontal = PetTravelAnimation(
      path: path(const Offset(160, 300), edgeDistance: 0),
      side: side,
    );
    for (var ms = 0; ms <= horizontal.durationMs; ms += 20) {
      final sample = horizontal.sampleAt(ms);
      expect(sample.offset.dy, 0);
      expect(sample.pose.sheet, '${PetAssetFixture.identity}/move');
    }
  });
}
