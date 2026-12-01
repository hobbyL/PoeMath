import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/offline_asr_native_bridge.dart';

final class _Bridge implements OfflineAsrNativeBridge {
  bool ready = false;
  int installCalls = 0;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> modelReady(String modelDirectory) async =>
      ready && await Directory(modelDirectory).exists();

  @override
  Future<void> installModel(String archivePath, String targetDirectory) async {
    installCalls++;
    await Directory(targetDirectory).create(recursive: true);
    await File('$targetDirectory/model.xnet').writeAsBytes([1, 2, 3]);
    ready = true;
  }

  @override
  Future<Object> createSession(String modelDirectory) async => Object();

  @override
  Future<String?> pushPcm(Object session, List<int> samples) async => null;

  @override
  Future<String> finishSession(Object session) async => '';

  @override
  Future<void> cancelSession(Object session) async {}
}

void main() {
  test('resumes from a partial file and installs only after SHA-256 verification', () async {
    final support = await Directory.systemTemp.createTemp('poemath-asr-');
    final bridge = _Bridge();
    final payload = <int>[11, 22, 33, 44, 55, 66, 77, 88];
    final manager = TencentOfflineAsrModelManager(
      bridge: bridge,
      supportDirectoryProvider: () async => support,
      modelUri: Uri.https('download.z.weixin.qq.com', '/model'),
      expectedSize: payload.length,
      expectedSha256: sha256.convert(payload).toString(),
      httpClientFactory: () => MockClient((request) async {
        expect(request.headers['range'], 'bytes=3-');
        return http.Response.bytes(
          payload.sublist(3),
          206,
          headers: {'content-range': 'bytes 3-7/8'},
        );
      }),
    );

    try {
      final archive = File(
        '${support.path}/offline_asr/${TencentOfflineAsrModelManager.modelVersion}/model.apk.part',
      );
      await archive.parent.create(recursive: true);
      await archive.writeAsBytes(payload.sublist(0, 3));

      await manager.downloadAndInstall();

      expect(bridge.installCalls, 1);
      expect(manager.state.phase, OfflineAsrModelPhase.ready);
      expect(await archive.exists(), isFalse);
    } finally {
      await manager.dispose();
      await support.delete(recursive: true);
    }
  });

  test('a digest mismatch clears the archive and never calls the native installer', () async {
    final support = await Directory.systemTemp.createTemp('poemath-asr-');
    final bridge = _Bridge();
    final manager = TencentOfflineAsrModelManager(
      bridge: bridge,
      supportDirectoryProvider: () async => support,
      modelUri: Uri.https('download.z.weixin.qq.com', '/model'),
      expectedSize: 4,
      expectedSha256: List<String>.filled(64, '0').join(),
      httpClientFactory: () =>
          MockClient((_) async => http.Response.bytes([1, 2, 3, 4], 200)),
    );

    try {
      await expectLater(
        manager.downloadAndInstall(),
        throwsA(isA<OfflineAsrModelException>()),
      );
      expect(bridge.installCalls, 0);
      expect(manager.state.phase, OfflineAsrModelPhase.failed);
      expect(
        await File(
          '${support.path}/offline_asr/${TencentOfflineAsrModelManager.modelVersion}/model.apk.part',
        ).exists(),
        isFalse,
      );
    } finally {
      await manager.dispose();
      await support.delete(recursive: true);
    }
  });

  test('deletes only the ready model version and preserves other support data', () async {
    final support = await Directory.systemTemp.createTemp('poemath-asr-');
    final bridge = _Bridge();
    final payload = <int>[7, 8, 9, 10];
    final manager = TencentOfflineAsrModelManager(
      bridge: bridge,
      supportDirectoryProvider: () async => support,
      modelUri: Uri.https('download.z.weixin.qq.com', '/model'),
      expectedSize: payload.length,
      expectedSha256: sha256.convert(payload).toString(),
      httpClientFactory: () =>
          MockClient((_) async => http.Response.bytes(payload, 200)),
    );
    final modelRoot = Directory(
      '${support.path}/offline_asr/${TencentOfflineAsrModelManager.modelVersion}',
    );
    final otherVersion = Directory('${support.path}/offline_asr/other-version');

    try {
      await otherVersion.create(recursive: true);
      await File('${otherVersion.path}/keep.txt').writeAsString('keep');
      await expectLater(
        manager.deleteModel(),
        throwsA(isA<OfflineAsrModelException>()),
      );

      await manager.downloadAndInstall();
      expect(manager.state.phase, OfflineAsrModelPhase.ready);

      await manager.deleteModel();

      expect(manager.state.phase, OfflineAsrModelPhase.missing);
      expect(await modelRoot.exists(), isFalse);
      expect(
        await File('${otherVersion.path}/keep.txt').readAsString(),
        'keep',
      );
      expect(await manager.isReady(), isFalse);
    } finally {
      await manager.dispose();
      await support.delete(recursive: true);
    }
  });
}
