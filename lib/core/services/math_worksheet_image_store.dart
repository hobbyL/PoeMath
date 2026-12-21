import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:poemath/core/services/cache_file_storage.dart';

class MathWorksheetImageLimitException implements Exception {
  const MathWorksheetImageLimitException(this.bytes);

  final int bytes;

  @override
  String toString() => '试卷图片超过 20 MiB 限制（$bytes bytes）';
}

class MathWorksheetImageStoreException implements Exception {
  const MathWorksheetImageStoreException(
    this.message, [
    this.cause,
    this.insufficientSpace = false,
  ]);

  final String message;
  final Object? cause;
  final bool insufficientSpace;

  @override
  String toString() => message;
}

class MathWorksheetStoredImage {
  const MathWorksheetStoredImage({
    required this.relativePath,
    required this.bytes,
    required this.sha256,
  });

  final String relativePath;
  final int bytes;
  final String sha256;
}

class _DigestCollector implements Sink<Digest> {
  final events = <Digest>[];

  @override
  void add(Digest event) => events.add(event);

  @override
  void close() {}
}

/// 试卷原图的持久存储。原图不重编码，按页复制并以内容摘要作为校验。
class MathWorksheetImageStore {
  MathWorksheetImageStore({Future<Directory> Function()? directoryProvider})
    : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory;

  static const maxImageBytes = 20 * 1024 * 1024;
  static const _relativeRoot = 'worksheets/images';
  final Future<Directory> Function() _directoryProvider;

  static bool isInsufficientSpaceError(Object error) {
    if (error is! FileSystemException) return false;
    final code = error.osError?.errorCode;
    if (code == 28 || code == 112) return true;
    final message = '${error.message} ${error.osError?.message}'.toLowerCase();
    return message.contains('no space left') ||
        message.contains('not enough space') ||
        message.contains('disk full');
  }

  Future<Directory> _root({required bool create}) async {
    final support = await _directoryProvider();
    final directory = Directory('${support.path}/$_relativeRoot');
    if (create) await directory.create(recursive: true);
    return directory;
  }

  Future<MathWorksheetStoredImage> importFile({
    required File source,
    required String imageId,
  }) async {
    final stat = await source.stat();
    if (stat.type != FileSystemEntityType.file) {
      throw const MathWorksheetImageStoreException('试卷图片文件无法读取');
    }
    if (stat.size <= 0) {
      throw const MathWorksheetImageStoreException('试卷图片为空');
    }
    if (stat.size > maxImageBytes) {
      throw MathWorksheetImageLimitException(stat.size);
    }
    final target = await _target(imageId, create: true);
    return _copyAndHash(source.openRead(), target, stat.size);
  }

  Future<MathWorksheetStoredImage> importBytes({
    required Uint8List bytes,
    required String imageId,
  }) async {
    if (bytes.isEmpty) {
      throw const MathWorksheetImageStoreException('试卷图片为空');
    }
    if (bytes.length > maxImageBytes) {
      throw MathWorksheetImageLimitException(bytes.length);
    }
    final target = await _target(imageId, create: true);
    return _copyAndHash(Stream<List<int>>.value(bytes), target, bytes.length);
  }

  Future<MathWorksheetStoredImage> _copyAndHash(
    Stream<List<int>> source,
    File target,
    int expectedBytes,
  ) async {
    final pending = File(
      '${target.path}.pending-${DateTime.now().microsecondsSinceEpoch}',
    );
    final sink = pending.openWrite();
    final digestSink = _DigestCollector();
    final digestInput = sha256.startChunkedConversion(digestSink);
    var bytes = 0;
    try {
      await for (final chunk in source) {
        bytes += chunk.length;
        if (bytes > maxImageBytes) {
          throw MathWorksheetImageLimitException(bytes);
        }
        digestInput.add(chunk);
        sink.add(chunk);
      }
      digestInput.close();
      await sink.flush();
      await sink.close();
      if (bytes != expectedBytes || bytes == 0) {
        throw const MathWorksheetImageStoreException('试卷图片读取不完整');
      }
      await pending.rename(target.path);
      return MathWorksheetStoredImage(
        relativePath: '$_relativeRoot/${target.uri.pathSegments.last}',
        bytes: bytes,
        sha256: digestSink.events.single.toString(),
      );
    } on Object catch (error) {
      await sink.close().catchError((_) {});
      try {
        if (await pending.exists()) await pending.delete();
      } on Object {
        // 清理失败不掩盖原始复制错误，管理入口会再次扫描孤立文件。
      }
      if (error is MathWorksheetImageLimitException ||
          error is MathWorksheetImageStoreException) {
        rethrow;
      }
      final insufficientSpace = isInsufficientSpaceError(error);
      throw MathWorksheetImageStoreException(
        insufficientSpace ? '本机存储空间不足' : '试卷图片保存失败',
        error,
        insufficientSpace,
      );
    }
  }

  Future<File> _target(String imageId, {required bool create}) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{8,128}$').hasMatch(imageId)) {
      throw const MathWorksheetImageStoreException('试卷图片标识无效');
    }
    final root = await _root(create: create);
    return File('${root.path}/$imageId.img');
  }

  Future<Uint8List> read(String relativePath) async {
    final file = await resolve(relativePath);
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty || bytes.length > maxImageBytes) {
      throw const MathWorksheetImageStoreException('试卷图片大小无效');
    }
    return bytes;
  }

  Future<File> resolve(String relativePath) async {
    if (!relativePath.startsWith('$_relativeRoot/') ||
        relativePath.contains('..') ||
        relativePath.contains('/') && relativePath.split('/').length != 3) {
      throw const MathWorksheetImageStoreException('试卷图片路径无效');
    }
    final root = await _root(create: false);
    final path = relativePath.substring('$_relativeRoot/'.length);
    return File('${root.path}/$path');
  }

  Future<void> delete(String relativePath) async {
    final file = await resolve(relativePath);
    if (await file.exists()) await file.delete();
  }

  Future<CacheUsage> usage() async => CacheFileStorage.usage(
    await CacheFileStorage.files(await _root(create: false)),
  );

  Future<List<File>> orphaned(Iterable<String> referencedPaths) async {
    final referenced = referencedPaths.toSet();
    final root = await _root(create: false);
    final files = await CacheFileStorage.files(root);
    return files
        .where((file) {
          final relative = '$_relativeRoot/${file.uri.pathSegments.last}';
          return !referenced.contains(relative) &&
              !file.path.contains('.pending-');
        })
        .toList(growable: false);
  }
}
