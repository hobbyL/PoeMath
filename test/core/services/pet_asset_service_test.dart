import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/domain/pet/pet_assets.dart';

import '../../helpers/pet_asset_fixture.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('pet-assets-test-');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  PetAssetService service(
    PetAssetFixture fixture, {
    List<int>? response,
    int status = 200,
    String url = 'https://assets.example/version/',
  }) => PetAssetService(
    manifest: fixture.manifest,
    baseUrl: url,
    directoryProvider: () async => directory,
    authorizeClear: () {},
    clientFactory: () => MockClient((request) async {
      expect(
        request.url.toString(),
        'https://assets.example/version/packs/tiger.zip',
      );
      return http.Response.bytes(response ?? fixture.bytes, status);
    }),
  );

  Future<void> download(PetAssetService service) => service.download(
    PetAssetFixture.id,
    token: PetDownloadToken(),
    onProgress: (_, _) {},
  );

  test('真实 ZIP 下载校验、重启后离线读取、显式清理', () async {
    final fixture = PetAssetFixture();
    final assets = service(fixture);
    addTearDown(assets.dispose);
    final updates = <(int, int)>[];
    await assets.download(
      PetAssetFixture.id,
      token: PetDownloadToken(),
      onProgress: (n, total) => updates.add((n, total)),
    );
    expect(updates.last, (fixture.bytes.length, fixture.bytes.length));
    final installed = (await assets.installed(PetAssetFixture.id))!;
    expect(installed.pack.version, 'test-v1');
    expect(installed.pack.identities.keys, [PetAssetFixture.identity]);
    final offline = service(fixture, url: '');
    addTearDown(offline.dispose);
    expect(
      (await offline.installed(PetAssetFixture.id))!.pack
          .plan(PetAssetFixture.identity, 'move', 'idle')!
          .durationMs,
      180,
    );
    await offline.clear(PetAssetFixture.id);
    expect(await offline.installed(PetAssetFixture.id), isNull);
    expect(
      await Directory('${directory.path}/pet-assets').list().toList(),
      isEmpty,
    );
  });

  test('预览按需下载、摘要校验并按内容摘要离线缓存', () async {
    final fixture = PetAssetFixture();
    final image = File('assets/pets/previews/tiger-juvenile-adventure.webp')
        .readAsBytesSync();
    final requests = <String>[];
    final assets = PetAssetService(
      manifest: fixture.manifest,
      baseUrl: 'https://assets.example/generations/1/',
      directoryProvider: () async => directory,
      clientFactory: () => MockClient((request) async {
        requests.add(request.url.toString());
        return http.Response.bytes(image, 200);
      }),
    );
    addTearDown(assets.dispose);
    final identity = PetAssetIdentity.parse('tiger/juvenile/adventure');
    final preview = await assets.preview(identity);
    expect(preview, isNotNull);
    expect(await preview!.readAsBytes(), image);
    expect(requests, [
      'https://assets.example/generations/1/previews/tiger.webp',
    ]);

    final offline = PetAssetService(
      manifest: fixture.manifest,
      baseUrl: '',
      directoryProvider: () async => directory,
    );
    addTearDown(offline.dispose);
    expect((await offline.preview(identity))!.path, preview.path);
  });

  test('损坏的预览摘要不落盘且显示层可使用静态回退', () async {
    final fixture = PetAssetFixture();
    final assets = PetAssetService(
      manifest: fixture.manifest,
      baseUrl: 'https://assets.example/generations/1/',
      directoryProvider: () async => directory,
      clientFactory: () =>
          MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
    );
    addTearDown(assets.dispose);
    final preview = await assets.preview(
      PetAssetIdentity.parse('tiger/juvenile/adventure'),
    );
    expect(preview, isNull);
    expect(
      await Directory('${directory.path}/pet-assets/previews').exists(),
      isTrue,
    );
    expect(
      await Directory('${directory.path}/pet-assets/previews').list().toList(),
      isEmpty,
    );
  });

  test('不完整响应不安装；版本升级下载失败仍可离线使用旧版', () async {
    final old = service(PetAssetFixture());
    addTearDown(old.dispose);
    await download(old);
    final fixture = PetAssetFixture(version: 'test-v2');
    final next = service(fixture, response: fixture.bytes.sublist(0, 50));
    addTearDown(next.dispose);
    await expectLater(download(next), throwsA(isA<PetAssetException>()));
    expect((await next.installed(PetAssetFixture.id))!.pack.version, 'test-v1');
    expect(
      (await Directory('${directory.path}/pet-assets').list().toList()).length,
      1,
    );
  });

  test('清理必须通过家长授权；拒绝时已下载动画仍可离线使用', () async {
    final fixture = PetAssetFixture();
    final assets = service(fixture);
    addTearDown(assets.dispose);
    await download(assets);
    final protected = PetAssetService(
      manifest: fixture.manifest,
      baseUrl: '',
      directoryProvider: () async => directory,
      authorizeClear: () => throw StateError('parent locked'),
    );
    addTearDown(protected.dispose);
    await expectLater(protected.clear(PetAssetFixture.id), throwsStateError);
    expect(await protected.installed(PetAssetFixture.id), isNotNull);
  });

  test('ZIP 路径穿越即使整个压缩包校验正确也必须拒绝', () async {
    final assets = service(PetAssetFixture(extraPath: '../escaped.txt'));
    addTearDown(assets.dispose);
    await expectLater(download(assets), throwsFormatException);
    expect(await File('${directory.path}/escaped.txt').exists(), false);
    expect(await assets.installed(PetAssetFixture.id), isNull);
  });

  test('每张图集单独校验；坏图不留下半安装目录', () async {
    final assets = service(PetAssetFixture(badChunkHash: true));
    addTearDown(assets.dispose);
    await expectLater(download(assets), throwsA(isA<PetAssetException>()));
    expect(
      await Directory('${directory.path}/pet-assets').list().toList(),
      isEmpty,
    );
  });

  test('取消不安装，也不让后续下载队列失效', () async {
    final assets = service(PetAssetFixture());
    addTearDown(assets.dispose);
    final token = PetDownloadToken();
    await expectLater(
      assets.download(
        PetAssetFixture.id,
        token: token,
        onProgress: (_, _) => token.cancel(),
      ),
      throwsA(isA<PetDownloadCancelled>()),
    );
    expect(await assets.installed(PetAssetFixture.id), isNull);
    await download(assets);
    expect(
      (await assets.installed(PetAssetFixture.id))!.pack.id,
      PetAssetFixture.id,
    );
  });

  test('应用目录之外的 URL 与 HTTP 地址不被使用', () async {
    final assets = service(
      PetAssetFixture(),
      url: 'http://assets.example/version/',
    );
    addTearDown(assets.dispose);
    await expectLater(download(assets), throwsA(isA<PetAssetException>()));
    expect(await assets.installed(PetAssetFixture.id), isNull);
  });

  test('磁盘损坏重启后不播放；可重新下载修复', () async {
    final fixture = PetAssetFixture();
    final assets = service(fixture);
    addTearDown(assets.dispose);
    await download(assets);
    final installed = (await assets.installed(PetAssetFixture.id))!;
    await installed.image(installed.pack.chunks.first).writeAsString('damaged');
    final reopened = service(fixture);
    addTearDown(reopened.dispose);
    expect(await reopened.installed(PetAssetFixture.id), isNull);
    await download(reopened);
    expect(
      (await reopened.installed(PetAssetFixture.id))!.pack.version,
      fixture.version,
    );
  });
}
