import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:poemath/core/services/pet_asset_service.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/domain/pet/pet_catalog_snapshot.dart';
import 'package:poemath/domain/pet/pet_json.dart';

class PetCatalogException implements Exception {
  const PetCatalogException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Loads the bundled bootstrap first, then accepts only signed, monotonic,
/// content-addressed catalog snapshots. A failed refresh never replaces cache.
class PetCatalogRepository {
  PetCatalogRepository({
    required this.baseUrl,
    required this.publicKeyHex,
    Future<Directory> Function()? directoryProvider,
    http.Client Function()? clientFactory,
    this.allowLocalHttp = false,
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _clientFactory = clientFactory ?? http.Client.new;

  static const configuredBaseUrl = String.fromEnvironment('PET_ASSET_BASE_URL');
  static const configuredPublicKeyHex = String.fromEnvironment(
    'PET_CATALOG_PUBLIC_KEY',
  );
  static const _cacheFileName = 'active-catalog.json';
  static const _maxPointerBytes = 32 * 1024;
  static const _maxCatalogBytes = 1024 * 1024;
  static const _maxManifestBytes = 4 * 1024 * 1024;
  static const _maxCacheBytes =
      _maxPointerBytes + _maxCatalogBytes + _maxManifestBytes + 4096;

  final String baseUrl;
  final String publicKeyHex;
  final bool allowLocalHttp;
  final Future<Directory> Function() _directoryProvider;
  final http.Client Function() _clientFactory;
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  PetCatalogSnapshot? _current;
  String? _assetBaseUrl;
  String? _pointerPayload;
  String? _catalogHash;
  String? _manifestHash;
  Future<void>? _refreshing;
  bool _disposed = false;

  PetCatalogSnapshot? get current => _current;

  String get assetBaseUrl => _assetBaseUrl ?? baseUrl;

  Future<PetCatalogSnapshot> load() async {
    if (_disposed) throw const PetCatalogException('伙伴目录服务已关闭');
    if (_current != null) return _current!;
    final bootstrapManifest = await PetAssetService.loadBundledManifest();
    var selected = PetCatalogSnapshot.bootstrap(bootstrapManifest);
    // Bootstrap pack and preview paths were published under the immutable
    // manifest version before generation-based catalogs existed.
    var selectedAssetBase = _bootstrapAssetBase(bootstrapManifest.version);
    try {
      final cached = await _readCache();
      if (cached != null && cached.snapshot.generation > selected.generation) {
        selected = cached.snapshot;
        selectedAssetBase = cached.assetBaseUrl;
        _pointerPayload = cached.pointerPayload;
        _catalogHash = cached.catalogHash;
        _manifestHash = cached.manifestHash;
      }
    } on Object catch (error, stack) {
      AppLogger.e(
        '伙伴目录缓存无效，使用内置目录',
        tag: 'PetCatalog',
        error: error,
        stackTrace: stack,
      );
    }
    _current = selected;
    _assetBaseUrl = selectedAssetBase;
    return selected;
  }

  Future<PetCatalogSnapshot> refresh() async {
    await load();
    if (_disposed || !_canRefresh) return _current!;
    final pending = _refreshing;
    if (pending != null) {
      await pending;
      return _current!;
    }
    final completer = Completer<void>();
    _refreshing = completer.future;
    try {
      await _refreshOnce();
    } on Object catch (error) {
      AppLogger.w('伙伴目录刷新失败，继续使用最近验证过的目录：$error', tag: 'PetCatalog');
    } finally {
      completer.complete();
      _refreshing = null;
    }
    return _current!;
  }

  bool get _canRefresh =>
      baseUrl.trim().isNotEmpty &&
      RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(publicKeyHex);

  Future<void> _refreshOnce() async {
    final root = _validatedBaseUri();
    final client = _clientFactory();
    try {
      final pointerBytes = await _get(
        client,
        root.resolve('catalog/pointer.json'),
        _maxPointerBytes,
      );
      final signedPointer = await _verifyPointer(pointerBytes);
      final current = _current!;
      if (signedPointer.generation < current.generation) {
        throw const PetCatalogException('伙伴目录指针发生代次回退');
      }
      if (signedPointer.generation == current.generation) {
        if (_pointerPayload == signedPointer.payloadBase64 &&
            _catalogHash == signedPointer.catalogHash &&
            _manifestHash == signedPointer.manifestHash) {
          return;
        }
        throw const PetCatalogException('伙伴目录代次重复但内容不同');
      }

      final generationPath = 'catalog/generations/${signedPointer.generation}/';
      final catalogBytes = await _get(
        client,
        root.resolve('${generationPath}catalog.json'),
        _maxCatalogBytes,
      );
      final manifestBytes = await _get(
        client,
        root.resolve('${generationPath}manifest.json'),
        _maxManifestBytes,
      );
      final catalogHash = sha256.convert(catalogBytes).toString();
      final manifestHash = sha256.convert(manifestBytes).toString();
      if (catalogHash != signedPointer.catalogHash ||
          manifestHash != signedPointer.manifestHash) {
        throw const PetCatalogException('伙伴目录文件摘要与签名指针不匹配');
      }
      final snapshot = PetCatalogSnapshot.decode(
        catalogJson: utf8.decode(catalogBytes, allowMalformed: false),
        assetManifestJson: utf8.decode(manifestBytes, allowMalformed: false),
        expectedGeneration: signedPointer.generation,
      );
      _validateContinuity(current, snapshot);
      final assetBaseUrl = root.resolve(generationPath).toString();
      await _writeCache(
        pointerBytes: pointerBytes,
        pointerPayload: signedPointer.payloadBase64,
        catalogBytes: catalogBytes,
        manifestBytes: manifestBytes,
      );
      _current = snapshot;
      _assetBaseUrl = assetBaseUrl;
      _pointerPayload = signedPointer.payloadBase64;
      _catalogHash = catalogHash;
      _manifestHash = manifestHash;
      revision.value++;
    } finally {
      client.close();
    }
  }

  void _validateContinuity(
    PetCatalogSnapshot previous,
    PetCatalogSnapshot next,
  ) {
    if (!next.speciesById.keys.toSet().containsAll(previous.speciesById.keys) ||
        !next.skinsById.keys.toSet().containsAll(previous.skinsById.keys)) {
      throw const PetCatalogException('伙伴目录不能删除或复用历史商品 ID');
    }
  }

  Uri _validatedBaseUri() {
    final trimmed = baseUrl.trim();
    final uri = Uri.tryParse(trimmed.endsWith('/') ? trimmed : '$trimmed/');
    final localHosts = const {'localhost', '127.0.0.1', '10.0.2.2'};
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !(uri.scheme == 'https' ||
            allowLocalHttp &&
                uri.scheme == 'http' &&
                localHosts.contains(uri.host))) {
      throw const PetCatalogException('伙伴目录地址无效');
    }
    return uri;
  }

  Future<_SignedPointer> _verifyPointer(List<int> bytes) async {
    final envelope = _jsonMap(utf8.decode(bytes, allowMalformed: false));
    _exactKeys(envelope, const {'payload', 'signature'});
    final payloadBase64 = _requiredText(envelope['payload']);
    final signatureBase64 = _requiredText(envelope['signature']);
    final payloadBytes = _decodeBase64Url(payloadBase64);
    final signatureBytes = _decodeBase64Url(signatureBase64);
    final publicBytes = _decodeHex(publicKeyHex);
    if (payloadBytes.length > 4096 ||
        signatureBytes.length != 64 ||
        publicBytes.length != 32) {
      throw const PetCatalogException('伙伴目录签名格式无效');
    }
    final verified = await Ed25519().verify(
      payloadBytes,
      signature: Signature(
        signatureBytes,
        publicKey: SimplePublicKey(publicBytes, type: KeyPairType.ed25519),
      ),
    );
    if (!verified) throw const PetCatalogException('伙伴目录签名校验失败');
    final payload = _jsonMap(utf8.decode(payloadBytes, allowMalformed: false));
    _exactKeys(payload, const {
      'schemaVersion',
      'generation',
      'catalogSha256',
      'manifestSha256',
    });
    if (payload['schemaVersion'] != 1) {
      throw const PetCatalogException('不支持的伙伴目录指针版本');
    }
    final generation = payload['generation'];
    if (generation is! int || generation < 1 || generation > (1 << 62)) {
      throw const PetCatalogException('伙伴目录代次无效');
    }
    final catalogHash = _requiredHash(payload['catalogSha256']);
    final manifestHash = _requiredHash(payload['manifestSha256']);
    return _SignedPointer(
      payloadBase64: payloadBase64,
      generation: generation,
      catalogHash: catalogHash,
      manifestHash: manifestHash,
    );
  }

  Future<_CachedSnapshot?> _readCache() async {
    final file = await _cacheFile();
    if (!await file.exists() || await file.length() > _maxCacheBytes) {
      return null;
    }
    final data = _jsonMap(await file.readAsString());
    _exactKeys(data, const {'pointer', 'catalog', 'manifest'});
    final pointer = _requiredText(data['pointer']);
    final catalog = _requiredText(data['catalog']);
    final manifest = _requiredText(data['manifest']);
    final pointerBytes = utf8.encode(pointer);
    final signed = await _verifyPointer(pointerBytes);
    final catalogBytes = utf8.encode(catalog);
    final manifestBytes = utf8.encode(manifest);
    if (catalogBytes.length > _maxCatalogBytes ||
        manifestBytes.length > _maxManifestBytes ||
        sha256.convert(catalogBytes).toString() != signed.catalogHash ||
        sha256.convert(manifestBytes).toString() != signed.manifestHash) {
      throw const PetCatalogException('伙伴目录缓存摘要无效');
    }
    final snapshot = PetCatalogSnapshot.decode(
      catalogJson: catalog,
      assetManifestJson: manifest,
      expectedGeneration: signed.generation,
    );
    return _CachedSnapshot(
      snapshot: snapshot,
      pointerPayload: signed.payloadBase64,
      catalogHash: signed.catalogHash,
      manifestHash: signed.manifestHash,
      assetBaseUrl: _cachedAssetBase(signed.generation),
    );
  }

  Future<void> _writeCache({
    required List<int> pointerBytes,
    required String pointerPayload,
    required List<int> catalogBytes,
    required List<int> manifestBytes,
  }) async {
    final file = await _cacheFile();
    await file.parent.create(recursive: true);
    final temporary = File(
      '${file.path}.pending-${DateTime.now().microsecondsSinceEpoch}',
    );
    final value = jsonEncode({
      'pointer': utf8.decode(pointerBytes),
      'catalog': utf8.decode(catalogBytes),
      'manifest': utf8.decode(manifestBytes),
    });
    await temporary.writeAsString(value, flush: true);
    try {
      await temporary.rename(file.path);
    } on Object {
      if (await file.exists()) await file.delete();
      await temporary.rename(file.path);
    }
  }

  Future<File> _cacheFile() async =>
      File('${(await _directoryProvider()).path}/pet-catalog/$_cacheFileName');

  String _cachedAssetBase(int generation) {
    try {
      return _validatedBaseUri()
          .resolve('catalog/generations/$generation/')
          .toString();
    } on Object {
      return '';
    }
  }

  String _bootstrapAssetBase(String manifestVersion) {
    try {
      return _validatedBaseUri().resolve('$manifestVersion/').toString();
    } on Object {
      return '';
    }
  }

  Future<List<int>> _get(http.Client client, Uri uri, int maximumBytes) async {
    final response = await client
        .send(http.Request('GET', uri)..followRedirects = false)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200 ||
        response.contentLength != null &&
            response.contentLength! > maximumBytes) {
      throw PetCatalogException('伙伴目录下载失败（HTTP ${response.statusCode}）');
    }
    final bytes = BytesBuilder(copy: false);
    var size = 0;
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 30),
    )) {
      size += chunk.length;
      if (size > maximumBytes) {
        throw const PetCatalogException('伙伴目录文件超出大小限制');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  void dispose() {
    _disposed = true;
    revision.dispose();
  }
}

class _SignedPointer {
  const _SignedPointer({
    required this.payloadBase64,
    required this.generation,
    required this.catalogHash,
    required this.manifestHash,
  });
  final String payloadBase64;
  final int generation;
  final String catalogHash;
  final String manifestHash;
}

class _CachedSnapshot {
  const _CachedSnapshot({
    required this.snapshot,
    required this.pointerPayload,
    required this.catalogHash,
    required this.manifestHash,
    required this.assetBaseUrl,
  });
  final PetCatalogSnapshot snapshot;
  final String pointerPayload;
  final String catalogHash;
  final String manifestHash;
  final String assetBaseUrl;
}

Map<String, dynamic> _jsonMap(String source) {
  final value = decodePetJson(source);
  if (value is! Map) throw const PetCatalogException('伙伴目录 JSON 根节点无效');
  return {for (final entry in value.entries) entry.key as String: entry.value};
}

void _exactKeys(Map<String, dynamic> value, Set<String> expected) {
  if (value.keys.toSet().difference(expected).isNotEmpty ||
      expected.difference(value.keys.toSet()).isNotEmpty) {
    throw const PetCatalogException('伙伴目录字段不完整或包含未知字段');
  }
}

String _requiredText(Object? value) {
  if (value is! String || value.isEmpty) {
    throw const PetCatalogException('伙伴目录字段无效');
  }
  return value;
}

String _requiredHash(Object? value) {
  if (value is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(value)) {
    throw const PetCatalogException('伙伴目录摘要格式无效');
  }
  return value;
}

List<int> _decodeBase64Url(String value) {
  try {
    return base64Url.decode(base64Url.normalize(value));
  } on FormatException {
    throw const PetCatalogException('伙伴目录签名编码无效');
  }
}

List<int> _decodeHex(String value) {
  if (!RegExp(r'^(?:[0-9a-fA-F]{2})+$').hasMatch(value)) {
    throw const PetCatalogException('伙伴目录公钥编码无效');
  }
  return [
    for (var i = 0; i < value.length; i += 2)
      int.parse(value.substring(i, i + 2), radix: 16),
  ];
}
