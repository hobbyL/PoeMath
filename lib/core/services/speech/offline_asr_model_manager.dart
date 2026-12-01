import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:poemath/core/services/speech/offline_asr_native_bridge.dart';

enum OfflineAsrModelPhase {
  unknown,
  missing,
  downloading,
  verifying,
  installing,
  deleting,
  ready,
  cancelled,
  failed,
}

final class OfflineAsrModelState {
  const OfflineAsrModelState({
    required this.phase,
    this.receivedBytes = 0,
    this.totalBytes = TencentOfflineAsrModelManager.modelSize,
    this.errorMessage,
  });

  final OfflineAsrModelPhase phase;
  final int receivedBytes;
  final int totalBytes;
  final String? errorMessage;

  double get progress =>
      totalBytes == 0 ? 0 : (receivedBytes / totalBytes).clamp(0, 1);
}

final class OfflineAsrModelException implements Exception {
  const OfflineAsrModelException(this.message);

  final String message;

  @override
  String toString() => 'OfflineAsrModelException: $message';
}

typedef SupportDirectoryProvider = Future<Directory> Function();
typedef HttpClientFactory = http.Client Function();

abstract interface class OfflineAsrModelManager {
  OfflineAsrModelState get state;

  Stream<OfflineAsrModelState> get stateChanges;

  Future<String> get modelDirectoryPath;

  Future<bool> isReady();

  Future<void> downloadAndInstall();

  Future<void> deleteModel();

  Future<void> cancelDownload();

  Future<void> dispose();
}

/// Installs the pinned Tencent model directly from its public CDN. The app
/// never proxies, mirrors, or bundles this package.
final class TencentOfflineAsrModelManager implements OfflineAsrModelManager {
  TencentOfflineAsrModelManager({
    required this._bridge,
    SupportDirectoryProvider? supportDirectoryProvider,
    HttpClientFactory? httpClientFactory,
    Uri? modelUri,
    int? expectedSize,
    String? expectedSha256,
  }) : _supportDirectoryProvider =
           supportDirectoryProvider ?? getApplicationSupportDirectory,
       _httpClientFactory = httpClientFactory ?? http.Client.new,
       _modelUri = modelUri ?? Uri.parse(modelUrl),
       _expectedSize = expectedSize ?? modelSize,
       _expectedSha256 = expectedSha256 ?? modelSha256;

  static const String modelVersion = '20260710220526250';
  static const String modelUrl =
      'https://download.z.weixin.qq.com/publish_words/v1/ime_asr_decoder_model/20260710220526250_ime_asr_decoder_model.apk';
  static const int modelSize = 102920639;
  static const String modelSha256 =
      'b3729fbe928b25740cc9cd781537175b1db4a445bd78bf464267c0c4633e0863';

  final OfflineAsrNativeBridge _bridge;
  final SupportDirectoryProvider _supportDirectoryProvider;
  final HttpClientFactory _httpClientFactory;
  final Uri _modelUri;
  final int _expectedSize;
  final String _expectedSha256;
  final StreamController<OfflineAsrModelState> _states =
      StreamController.broadcast();

  OfflineAsrModelState _state = const OfflineAsrModelState(
    phase: OfflineAsrModelPhase.unknown,
  );
  http.Client? _activeClient;
  bool _cancelRequested = false;
  bool _disposed = false;

  @override
  OfflineAsrModelState get state => _state;

  @override
  Stream<OfflineAsrModelState> get stateChanges => _states.stream;

  @override
  Future<String> get modelDirectoryPath async =>
      (await _paths()).modelDirectory.path;

  @override
  Future<bool> isReady() async {
    _ensureNotDisposed();
    if (_state.phase == OfflineAsrModelPhase.deleting) return false;
    try {
      await _bridge.initialize();
      final paths = await _paths();
      final ready = await _bridge.modelReady(paths.modelDirectory.path);
      _setState(
        OfflineAsrModelState(
          phase: ready
              ? OfflineAsrModelPhase.ready
              : OfflineAsrModelPhase.missing,
        ),
      );
      return ready;
    } on Object {
      _setState(
        const OfflineAsrModelState(
          phase: OfflineAsrModelPhase.failed,
          errorMessage: '无法检查离线模型，请重试',
        ),
      );
      rethrow;
    }
  }

  @override
  Future<void> downloadAndInstall() async {
    _ensureNotDisposed();
    if (_state.phase == OfflineAsrModelPhase.downloading ||
        _state.phase == OfflineAsrModelPhase.verifying ||
        _state.phase == OfflineAsrModelPhase.installing ||
        _state.phase == OfflineAsrModelPhase.deleting) {
      return;
    }
    _cancelRequested = false;
    final client = _httpClientFactory();
    _activeClient = client;
    var archivePath = '';
    try {
      final paths = await _paths();
      await paths.modelRoot.create(recursive: true);
      final partial = paths.archiveFile;
      archivePath = partial.path;
      await _download(client, partial);
      _throwIfCancelled();

      _setState(
        const OfflineAsrModelState(phase: OfflineAsrModelPhase.verifying),
      );
      final actualSize = await partial.length();
      if (actualSize != _expectedSize) {
        throw const OfflineAsrModelException('模型下载大小不符，请重试');
      }
      final digest = await sha256.bind(partial.openRead()).first;
      if (digest.toString() != _expectedSha256) {
        await partial.delete();
        throw const OfflineAsrModelException('模型校验失败，下载文件已清除');
      }

      _throwIfCancelled();
      _setState(
        const OfflineAsrModelState(phase: OfflineAsrModelPhase.installing),
      );
      await _bridge.initialize();
      await _bridge.installModel(partial.path, paths.modelDirectory.path);
      _throwIfCancelled();
      if (!await _bridge.modelReady(paths.modelDirectory.path)) {
        throw const OfflineAsrModelException('模型安装检查失败，请重新下载');
      }
      await partial.delete();
      _setState(const OfflineAsrModelState(phase: OfflineAsrModelPhase.ready));
    } on OfflineAsrModelException catch (error) {
      _setState(
        OfflineAsrModelState(
          phase: _cancelRequested
              ? OfflineAsrModelPhase.cancelled
              : OfflineAsrModelPhase.failed,
          errorMessage: error.message,
        ),
      );
      rethrow;
    } on Object catch (error) {
      final cancelled = _cancelRequested;
      final message = cancelled
          ? '下载已取消，可稍后继续'
          : error is FileSystemException
          ? '下载或安装失败，请检查存储空间后重试'
          : '模型下载或安装失败，请检查网络后重试';
      if (!cancelled && archivePath.isNotEmpty) {
        final archive = File(archivePath);
        if (await archive.exists() && await archive.length() == _expectedSize) {
          await archive.delete();
        }
      }
      _setState(
        OfflineAsrModelState(
          phase: cancelled
              ? OfflineAsrModelPhase.cancelled
              : OfflineAsrModelPhase.failed,
          errorMessage: message,
        ),
      );
      throw OfflineAsrModelException(message);
    } finally {
      if (identical(_activeClient, client)) _activeClient = null;
      client.close();
    }
  }

  @override
  Future<void> deleteModel() async {
    _ensureNotDisposed();
    if (_state.phase != OfflineAsrModelPhase.ready) {
      throw const OfflineAsrModelException('离线模型尚未就绪，无法删除');
    }

    _setState(const OfflineAsrModelState(phase: OfflineAsrModelPhase.deleting));
    try {
      final paths = await _paths();
      if (await paths.modelRoot.exists()) {
        await paths.modelRoot.delete(recursive: true);
      }
      // The native model is memory-mapped and cached. Probing the now-missing
      // directory also releases the cache's strong reference; active sessions
      // keep their own reference until they finish.
      await _bridge.modelReady(paths.modelDirectory.path);
      _setState(
        const OfflineAsrModelState(phase: OfflineAsrModelPhase.missing),
      );
    } on Object {
      const message = '删除离线模型失败，请重试';
      _setState(
        const OfflineAsrModelState(
          phase: OfflineAsrModelPhase.failed,
          errorMessage: message,
        ),
      );
      throw const OfflineAsrModelException(message);
    }
  }

  @override
  Future<void> cancelDownload() async {
    _cancelRequested = true;
    _activeClient?.close();
  }

  Future<void> _download(http.Client client, File partial) async {
    var offset = await partial.exists() ? await partial.length() : 0;
    if (offset > _expectedSize) {
      await partial.delete();
      offset = 0;
    }
    if (offset == _expectedSize) {
      _setState(
        OfflineAsrModelState(
          phase: OfflineAsrModelPhase.downloading,
          receivedBytes: offset,
        ),
      );
      return;
    }

    final request = http.Request('GET', _modelUri);
    if (offset > 0) request.headers['range'] = 'bytes=$offset-';
    var response = await client.send(request);
    var append = offset > 0 && response.statusCode == 206;
    if (offset > 0 && response.statusCode == 416) {
      await response.stream.drain<void>();
      await partial.delete();
      offset = 0;
      response = await client.send(http.Request('GET', _modelUri));
      append = false;
    }
    if (append) {
      final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
          .firstMatch(response.headers['content-range'] ?? '');
      if (range == null ||
          int.parse(range.group(1)!) != offset ||
          int.parse(range.group(3)!) != _expectedSize) {
        await response.stream.drain<void>();
        throw const OfflineAsrModelException('模型续传响应无效，请重试');
      }
    } else if (response.statusCode != 200) {
      await response.stream.drain<void>();
      throw const OfflineAsrModelException('腾讯模型源暂时无法下载，请稍后重试');
    }

    final startingOffset = append ? offset : 0;
    var received = startingOffset;
    _setState(
      OfflineAsrModelState(
        phase: OfflineAsrModelPhase.downloading,
        receivedBytes: received,
      ),
    );
    final sink = partial.openWrite(
      mode: append ? FileMode.append : FileMode.writeOnly,
    );
    try {
      await for (final chunk in response.stream) {
        _throwIfCancelled();
        received += chunk.length;
        if (received > _expectedSize) {
          throw const OfflineAsrModelException('下载文件超过预期大小');
        }
        sink.add(chunk);
        _setState(
          OfflineAsrModelState(
            phase: OfflineAsrModelPhase.downloading,
            receivedBytes: received,
          ),
        );
      }
    } finally {
      await sink.close();
    }
    if (received != _expectedSize) {
      throw const OfflineAsrModelException('下载中断，可重试继续下载');
    }
  }

  void _throwIfCancelled() {
    if (_cancelRequested) {
      throw const OfflineAsrModelException('下载已取消，可稍后继续');
    }
  }

  Future<_ModelPaths> _paths() async {
    final supportDirectory = await _supportDirectoryProvider();
    final root = Directory('${supportDirectory.path}/offline_asr');
    final modelRoot = Directory('${root.path}/$modelVersion');
    return _ModelPaths(
      modelRoot: modelRoot,
      modelDirectory: Directory('${modelRoot.path}/model'),
      archiveFile: File('${modelRoot.path}/model.apk.part'),
    );
  }

  void _setState(OfflineAsrModelState state) {
    _state = state;
    if (!_states.isClosed) _states.add(state);
  }

  void _ensureNotDisposed() {
    if (_disposed) throw StateError('离线模型管理器已关闭');
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await cancelDownload();
    await _states.close();
  }
}

final class _ModelPaths {
  const _ModelPaths({
    required this.modelRoot,
    required this.modelDirectory,
    required this.archiveFile,
  });

  final Directory modelRoot;
  final Directory modelDirectory;
  final File archiveFile;
}
