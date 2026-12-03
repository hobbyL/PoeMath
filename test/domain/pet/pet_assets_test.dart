import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/domain/pet/pet_assets.dart';

import '../../helpers/pet_asset_fixture.dart';

void main() {
  test('内置清单固定摘要；160 个独立预览均匹配并且只携带静态图', () {
    final raw = File(PetAssetManifest.assetPath).readAsBytesSync();
    expect(sha256.convert(raw).toString(), PetAssetManifest.bundledSha256);
    final manifest = PetAssetManifest.decode(utf8.decode(raw));
    expect(manifest.previews.length, 160);
    expect(manifest.packs.length, 64);
    for (final entry in manifest.previews.entries) {
      final identity = PetAssetIdentity.parse(entry.key);
      final image = File(identity.previewAsset).readAsBytesSync();
      expect(image.length, entry.value.bytes);
      expect(sha256.convert(image).toString(), entry.value.sha256);
    }
    expect(
      Directory('assets/pets')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.zip')),
      isEmpty,
    );
  });

  test('时间轴只播放一次进入退出；循环次数与最后静止姿态明确', () {
    final plan = PetAssetFixture().pack.plan(
      PetAssetFixture.identity,
      'move',
      'idle',
    )!;
    expect(plan.durationMs, 180);
    expect(
      [
        0,
        19,
        20,
        49,
        50,
        79,
        80,
        109,
        110,
        139,
        140,
        179,
        180,
        10000,
      ].map((ms) => plan.poseAt(ms).frame).toList(),
      [0, 0, 1, 1, 0, 0, 1, 1, 0, 0, 1, 1, 1, 1],
    );
  });

  test('跨物种和跨皮肤引用拒绝，不拼接其他动物的动作', () {
    final fixture = PetAssetFixture();
    final data =
        jsonDecode(jsonEncode(fixture.metadata)) as Map<String, dynamic>;
    final sheets = data['sheets'] as Map<String, dynamic>;
    sheets['rabbit/juvenile/adventure/move'] = sheets.remove(
      '${PetAssetFixture.identity}/move',
    );
    expect(
      () => PetAnimationPack.decode(
        jsonEncode(data),
        id: PetAssetFixture.id,
        version: fixture.version,
      ),
      throwsFormatException,
    );
  });
}
