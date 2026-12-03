import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/domain/pet/pet_assets.dart';

class PetAssetException implements Exception {
  const PetAssetException(this.message);
  final String message;
  @override
  String toString() => message;
}

class PetDownloadCancelled extends PetAssetException {
  const PetDownloadCancelled() : super('已取消下载');
}

class PetDownloadToken {
  bool _cancelled = false;
  void Function()? _abort;
  void cancel() {
    _cancelled = true;
    _abort?.call();
  }

  void check() {
    if (_cancelled) throw const PetDownloadCancelled();
  }
}

class InstalledPetPack {
  const InstalledPetPack(this.directory, this.pack);
  final String directory;
  final PetAnimationPack pack;
  File image(PetAtlasChunk chunk) => File('$directory/${chunk.path}');
}

/// Asset files are device-local, independent of the wallet and backup data.
/// Version directories become visible only after verification and atomic rename.
class PetAssetService {
  PetAssetService({
    required this.manifest,
    required this.baseUrl,
    Future<Directory> Function()? directoryProvider,
    http.Client Function()? clientFactory,
    this.allowLocalHttp = false,
    void Function()? authorizeClear,
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _clientFactory = clientFactory ?? http.Client.new,
       _authorizeClear =
           authorizeClear ?? ParentAccessService.instance.assertAllowed;

  static const configuredBaseUrl = String.fromEnvironment('PET_ASSET_BASE_URL');
  final PetAssetManifest manifest;
  final String baseUrl;
  final bool allowLocalHttp;
  final Future<Directory> Function() _directoryProvider;
  final http.Client Function() _clientFactory;
  final void Function() _authorizeClear;
  final _loaded = <String, InstalledPetPack>{};
  Future<void> _operations = Future<void>.value();
  Future<void> _diskOperations = Future<void>.value();
  bool _disposed = false;
  final _tokens = <PetDownloadToken>{};
  final revision = ValueNotifier<int>(0);

  static Future<PetAssetManifest> loadBundledManifest() async {
    final data = await rootBundle.load(PetAssetManifest.assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (sha256.convert(bytes).toString() != PetAssetManifest.bundledSha256) {
      throw const PetAssetException('伙伴资源清单校验失败');
    }
    return PetAssetManifest.decode(utf8.decode(bytes));
  }

  bool get canDownload => baseUrl.trim().isNotEmpty;

  Future<Directory> _root() async =>
      Directory('${(await _directoryProvider()).path}/pet-assets');

  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _operations.then((_) {
      if (_disposed) throw const PetAssetException('资源服务已关闭');
      return action();
    });
    _operations = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return next;
  }

  // Reads share only the short publication/cleanup lock, never a network wait.
  Future<T> _diskSerial<T>(Future<T> Function() action) {
    final next = _diskOperations.then((_) {
      if (_disposed) throw const PetAssetException('资源服务已关闭');
      return action();
    });
    _diskOperations = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return next;
  }

  Future<InstalledPetPack?> installed(String id) => _diskSerial(() async {
    if (_loaded.containsKey(id)) return _loaded[id];
    final descriptor = manifest.packs[id];
    final root = await _root();
    final exact = descriptor == null
        ? null
        : Directory('${root.path}/${descriptor.sha256}');
    final paths = <String>[];
    if (exact != null && await exact.exists()) paths.add(exact.path);
    // A newer app may use a different manifest. Retain the previous verified
    // installation offline until the replacement has been installed.
    if (await root.exists()) {
      await for (final entry in root.list(followLinks: false)) {
        if (entry is Directory &&
            entry.path != exact?.path &&
            RegExp(r'/[0-9a-f]{64}$').hasMatch(entry.path)) {
          paths.add(entry.path);
        }
      }
    }
    for (final path in paths) {
      try {
        final result = await _loadInstalledInIsolate(path, id);
        if (result != null) {
          _loaded[id] = result;
          return result;
        }
      } on Object catch (error, stack) {
        AppLogger.e(
          '伙伴动画校验失败，保留静态形象',
          tag: 'PetAssets',
          error: error,
          stackTrace: stack,
        );
      }
    }
    return null;
  });

  /// Preview images are fetched only when a card asks for them, then retained
  /// by content hash so rollback and offline rendering remain deterministic.
  Future<File?> preview(PetAssetIdentity identity) => _diskSerial(() async {
    final descriptor = manifest.previews[identity.key];
    if (descriptor == null) return null;
    final root = await _root();
    final previewRoot = Directory('${root.path}/previews');
    await previewRoot.create(recursive: true);
    final target = File('${previewRoot.path}/${descriptor.sha256}.webp');
    if (await target.exists()) {
      try {
        final length = await target.length();
        if (length == descriptor.bytes &&
            sha256.convert(await target.readAsBytes()).toString() ==
                descriptor.sha256) {
          return target;
        }
      } on Object {
        // A corrupt cache entry is removed below and may be downloaded again.
      }
      await target.delete();
    }
    if (!canDownload) return null;
    final uri = _previewSource(descriptor);
    final pending = File(
      '${target.path}.pending-${DateTime.now().microsecondsSinceEpoch}',
    );
    final client = _clientFactory();
    try {
      final response = await client
          .send(http.Request('GET', uri)..followRedirects = false)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200 ||
          response.contentLength != null &&
              response.contentLength != descriptor.bytes) {
        return null;
      }
      final sink = pending.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 30),
        )) {
          received += chunk.length;
          if (received > descriptor.bytes) {
            throw const PetAssetException('伙伴预览超出大小限制');
          }
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if (received != descriptor.bytes ||
          sha256.convert(await pending.readAsBytes()).toString() !=
              descriptor.sha256) {
        throw const PetAssetException('伙伴预览校验失败');
      }
      await pending.rename(target.path);
      revision.value++;
      return target;
    } on Object catch (error) {
      AppLogger.w('伙伴预览下载失败，尝试使用内置图片：$error', tag: 'PetAssets');
      return null;
    } finally {
      client.close();
      if (await pending.exists()) await pending.delete();
    }
  });

  Uri _previewSource(PetAssetFile descriptor) {
    final base = Uri.tryParse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/');
    if (base == null ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        !(base.scheme == 'https' ||
            allowLocalHttp &&
                base.scheme == 'http' &&
                const {
                  'localhost',
                  '127.0.0.1',
                  '10.0.2.2',
                }.contains(base.host))) {
      throw const PetAssetException('伙伴预览地址无效');
    }
    return base.resolve(descriptor.path);
  }

  Future<void> download(
    String id, {
    required PetDownloadToken token,
    required void Function(int received, int total) onProgress,
  }) {
    _tokens.add(token);
    return _serial(() async {
      try {
        final descriptor = manifest.packs[id];
        if (descriptor == null) throw const PetAssetException('找不到伙伴资源');
        final descriptors = [
          ...descriptor.dependencies.map((e) => manifest.packs[e]!),
          descriptor,
        ];
        final total = descriptors.fold<int>(0, (n, d) => n + d.bytes);
        var completed = 0;
        for (final item in descriptors) {
          token.check();
          await _downloadOne(
            item,
            token,
            (received) => onProgress(completed + received, total),
          );
          completed += item.bytes;
          onProgress(completed, total);
        }
      } finally {
        _tokens.remove(token);
      }
    });
  }

  Uri _source(PetPackDescriptor descriptor) {
    if (!canDownload) throw const PetAssetException('动画下载尚未开放，当前可使用静态形象');
    final base = Uri.tryParse(baseUrl.endsWith('/') ? baseUrl : '$baseUrl/');
    if (base == null ||
        base.host.isEmpty ||
        base.userInfo.isNotEmpty ||
        base.hasQuery ||
        base.hasFragment ||
        !(base.scheme == 'https' ||
            allowLocalHttp &&
                base.scheme == 'http' &&
                const {
                  'localhost',
                  '127.0.0.1',
                  '10.0.2.2',
                }.contains(base.host))) {
      throw const PetAssetException('动画下载地址无效');
    }
    // All paths come from the app-pinned manifest, never from the server.
    return base.resolve(descriptor.path);
  }

  Future<void> _downloadOne(
    PetPackDescriptor descriptor,
    PetDownloadToken token,
    void Function(int) progress,
  ) async {
    final root = await _root();
    await root.create(recursive: true);
    final target = Directory('${root.path}/${descriptor.sha256}');
    if (await target.exists()) {
      try {
        final valid = await _loadInstalledInIsolate(target.path, descriptor.id);
        if (valid != null && valid.pack.version == manifest.version) {
          _loaded[descriptor.id] = valid;
          return;
        }
      } on Object catch (error, stack) {
        AppLogger.e(
          '重新获取损坏的伙伴动画',
          tag: 'PetAssets',
          error: error,
          stackTrace: stack,
        );
      }
    }
    final uri = _source(descriptor);
    token.check();
    final pending = await root.createTemp('.pending-');
    final zip = File('${pending.path}/download.zip');
    final unpacked = Directory('${pending.path}/unpacked');
    final client = _clientFactory();
    token._abort = client.close;
    IOSink? sink;
    try {
      final response = await client
          .send(http.Request('GET', uri)..followRedirects = false)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200 ||
          response.contentLength != null &&
              response.contentLength != descriptor.bytes) {
        throw const PetAssetException('动画下载失败，请稍后重试');
      }
      sink = zip.openWrite();
      var received = 0;
      await for (final bytes in response.stream.timeout(
        const Duration(seconds: 30),
      )) {
        token.check();
        received += bytes.length;
        if (received > descriptor.bytes) {
          throw const PetAssetException('动画文件大小不匹配');
        }
        sink.add(bytes);
        // Apply disk backpressure so a fast server cannot buffer the entire ZIP.
        await sink.flush();
        progress(received);
      }
      await sink.close();
      sink = null;
      token.check();
      if (received != descriptor.bytes) {
        throw const PetAssetException('动画文件下载不完整');
      }
      final version = manifest.version;
      final pack = await _installInIsolate(
        zip.path,
        unpacked.path,
        descriptor,
        version,
      );
      token.check();
      await _diskSerial(() async {
        token.check();
        // A damaged current directory is replaced only after the new one passes.
        Directory? previous;
        if (await target.exists()) {
          previous = await target.rename('${pending.path}/previous');
        }
        try {
          await unpacked.rename(target.path);
        } on Object {
          if (previous != null) await previous.rename(target.path);
          rethrow;
        }
        _loaded[descriptor.id] = InstalledPetPack(target.path, pack);
        if (!_disposed) revision.value++;
      });
    } on Object {
      token.check();
      rethrow;
    } finally {
      token._abort = null;
      client.close();
      if (sink != null) await sink.close();
      // Only this operation's private staging directory is disposable.
      if (await pending.exists()) await pending.delete(recursive: true);
    }
  }

  /// Explicit UI action only; persistent packs are never evicted by image LRU.
  Future<void> clear(String id) => _serial(
    () => _diskSerial(() async {
      _authorizeClear();
      final root = await _root();
      if (!await root.exists()) return;
      final paths = <Directory>[];
      await for (final entry in root.list(followLinks: false)) {
        if (entry is! Directory ||
            !RegExp(r'/[0-9a-f]{64}$').hasMatch(entry.path)) {
          continue;
        }
        final receipt = File('${entry.path}/receipt.json');
        if (!await receipt.exists()) continue;
        final data = jsonDecode(await receipt.readAsString());
        if (data is Map<String, dynamic> && data['id'] == id) paths.add(entry);
      }
      _loaded.remove(id);
      if (!_disposed) revision.value++;
      for (final path in paths) {
        _authorizeClear();
        await path.delete(recursive: true);
      }
    }),
  );

  void dispose() {
    _disposed = true;
    for (final token in _tokens) {
      token.cancel();
    }
    revision.dispose();
  }
}

// Keep isolate closures outside service methods; captured async write queues,
// clients and listeners cannot cross an isolate boundary.
Future<InstalledPetPack?> _loadInstalledInIsolate(String path, String id) =>
    Isolate.run(() => _readInstalled(path, id));

Future<PetAnimationPack> _installInIsolate(
  String zip,
  String path,
  PetPackDescriptor descriptor,
  String version,
) => Isolate.run(() => _installZip(zip, path, descriptor, version));

PetAnimationPack _installZip(
  String zipPath,
  String destination,
  PetPackDescriptor descriptor,
  String version,
) {
  final raw = File(zipPath);
  if (raw.lengthSync() != descriptor.bytes ||
      sha256.convert(raw.readAsBytesSync()).toString() != descriptor.sha256) {
    throw const PetAssetException('动画文件校验失败');
  }
  final input = InputFileStream(zipPath);
  try {
    final decoder = ZipDecoder();
    final archive = decoder.decodeStream(input);
    final headers = decoder.directory.fileHeaders;
    if (headers.length != descriptor.entryCount ||
        archive.length != descriptor.entryCount) {
      throw const PetAssetException('动画资源条目不匹配');
    }
    var expanded = 0;
    final names = <String>{};
    for (final entry in archive) {
      safePetAssetPath(entry.name);
      expanded += entry.size;
      if (!entry.isFile ||
          entry.isSymbolicLink ||
          !names.add(entry.name) ||
          entry.size > 2 * 1024 * 1024 ||
          expanded > descriptor.expandedBytes) {
        throw const PetAssetException('动画资源内容不安全');
      }
    }
    if (expanded != descriptor.expandedBytes ||
        expanded > descriptor.bytes * 100) {
      throw const PetAssetException('动画资源展开大小不匹配');
    }
    final metadata = archive.findFile('pack.json');
    if (metadata == null) throw const PetAssetException('缺少动画资源清单');
    final metadataBytes = metadata.readBytes()!;
    final pack = PetAnimationPack.decode(
      utf8.decode(metadataBytes),
      id: descriptor.id,
      version: version,
    );
    if (pack.identities.length != descriptor.identities.length ||
        !descriptor.identities.every(pack.identities.containsKey) ||
        names.length != pack.chunks.length + 1) {
      throw const PetAssetException('动画资源身份不匹配');
    }
    Directory(destination).createSync(recursive: true);
    File('$destination/pack.json').writeAsBytesSync(metadataBytes, flush: true);
    for (final chunk in pack.chunks) {
      final entry = archive.findFile(chunk.path);
      if (entry == null || entry.size != chunk.bytes) {
        throw const PetAssetException('动画图集缺失');
      }
      final bytes = entry.readBytes()!;
      if (bytes.length != chunk.bytes ||
          sha256.convert(bytes).toString() != chunk.sha256 ||
          bytes.length < 12 ||
          ascii.decode(bytes.sublist(0, 4), allowInvalid: true) != 'RIFF' ||
          ascii.decode(bytes.sublist(8, 12), allowInvalid: true) != 'WEBP') {
        throw const PetAssetException('动画图集校验失败');
      }
      final file = File('$destination/${chunk.path}');
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(bytes, flush: true);
      entry.clear();
    }
    File('$destination/receipt.json').writeAsStringSync(
      jsonEncode({
        'id': descriptor.id,
        'version': version,
        'zipSha256': descriptor.sha256,
        'metadataSha256': sha256.convert(metadataBytes).toString(),
      }),
      flush: true,
    );
    return pack;
  } finally {
    input.closeSync();
  }
}

InstalledPetPack? _readInstalled(String path, String id) {
  final receipt = File('$path/receipt.json');
  if (!receipt.existsSync() || receipt.lengthSync() > 4096) return null;
  final data = jsonDecode(receipt.readAsStringSync()) as Map<String, dynamic>;
  if (data['id'] != id) return null;
  if (!path.endsWith('/${data['zipSha256']}')) {
    throw const FormatException('资源目录不匹配');
  }
  final metadata = File('$path/pack.json');
  if (metadata.lengthSync() > 2 * 1024 * 1024) {
    throw const FormatException('资源清单过大');
  }
  final bytes = metadata.readAsBytesSync();
  if (sha256.convert(bytes).toString() != data['metadataSha256']) {
    throw const FormatException('资源清单损坏');
  }
  final pack = PetAnimationPack.decode(
    utf8.decode(bytes),
    id: id,
    version: data['version'] as String,
  );
  for (final chunk in pack.chunks) {
    final file = File('$path/${chunk.path}');
    if (!file.existsSync() ||
        file.lengthSync() != chunk.bytes ||
        sha256.convert(file.readAsBytesSync()).toString() != chunk.sha256) {
      throw const FormatException('资源图集损坏');
    }
  }
  return InstalledPetPack(path, pack);
}
