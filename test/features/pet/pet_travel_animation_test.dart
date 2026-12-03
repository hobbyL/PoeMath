import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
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
      expect(directions, {'move', 'moveFront', 'moveBack'});
      expect(turningSamples, greaterThan(100));
      final end = animation.sampleAt(animation.durationMs);
      expect(end.offset, Offset.zero);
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
