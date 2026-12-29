import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:poemath/core/services/cache_activity.dart';
import 'package:poemath/core/services/cache_file_storage.dart';
import 'package:poemath/core/services/textbook_content_cache.dart';
import 'package:poemath/core/services/textbook_cover_cache.dart';
import 'package:poemath/core/services/tts/narration_audio_cache.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_catalog.dart';

class TextbookFileException implements Exception {
  const TextbookFileException(this.message);
  final String message;
  @override
  String toString() => message;
}

class TextbookImportCancelled extends TextbookFileException {
  const TextbookImportCancelled() : super('已取消导入');
}

class TextbookDownloadCancelled extends TextbookFileException {
  const TextbookDownloadCancelled() : super('已取消下载');
}

class TextbookImportToken {
  TextbookImportToken({this._authorize});
  final void Function()? _authorize;
  bool _cancelled = false;
  bool _preservePartialOnCancel = false;
  final _abort = Completer<void>();
  Future<void> get abortTrigger => _abort.future;
  void cancel({bool preservePartial = false}) {
    if (_cancelled) return;
    _preservePartialOnCancel = preservePartial;
    _cancelled = true;
    if (!_abort.isCompleted) _abort.complete();
  }

  void check() {
    if (_cancelled) throw const TextbookImportCancelled();
    _authorize?.call();
  }
}

typedef TextbookPdfValidator = Future<int> Function(String path);
typedef TextbookImportProgress = void Function(int copied, int total);

class ImportedTextbookFile {
  const ImportedTextbookFile({
    required this.sha256,
    required this.pageCount,
    required this.size,
  });
  final String sha256;
  final int pageCount;
  final int size;
}

/// 一本书在本机的存储分布。
///
/// [pdfBytes] 与 [courseBytes] 是用户数据：原书需要重新导入/下载，
/// 课程内容（读一读/认一认/写一写）需要重新审核，二者都不属于缓存。
/// 其余字段均由原书派生，可随时重建。
class TextbookStorageUsage {
  const TextbookStorageUsage({
    required this.pdfBytes,
    required this.coverBytes,
    required this.contentBytes,
    required this.contentFiles,
    required this.audioBytes,
    required this.audioFiles,
    required this.courseBytes,
  });

  final int pdfBytes;

  /// 封面 PNG/WebP（与目录提取同目录）。
  final int coverBytes;

  /// 目录、逐页文字、版面 JSON 与学习配图 PNG。
  final int contentBytes;
  final int contentFiles;

  /// 朗读音频缓存。
  final int audioBytes;
  final int audioFiles;

  /// 课程数据 `<textbooks>/courses/<sha>.json`。
  final int courseBytes;

  int get derivedBytes => coverBytes + contentBytes + audioBytes;

  bool get hasDerived => coverBytes > 0 || contentBytes > 0 || audioBytes > 0;
}

/// 大文件始终流式读取；文件名只从 SHA 派生，不信任来源文件名。
class TextbookFileService {
  TextbookFileService({
    Future<Directory> Function()? directoryProvider,
    Future<Directory?> Function()? pickerCacheDirectoryProvider,
    NarrationAudioCache? narrationAudioCache,
    TextbookPdfValidator? validator,
    http.Client Function()? clientFactory,
    this._requestTimeout = const Duration(seconds: 30),
    this.maxFileSize = 250 * 1024 * 1024,
  }) : narrationCache =
           narrationAudioCache ??
           NarrationAudioCache(
             directoryProvider: directoryProvider ?? getTemporaryDirectory,
           ),
       _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _pickerCacheDirectoryProvider =
           pickerCacheDirectoryProvider ?? _pickerCacheDirectory,
       _validator = validator ?? _validatePdf,
       _clientFactory = clientFactory ?? http.Client.new;
  final Future<Directory> Function() _directoryProvider;
  final Future<Directory?> Function() _pickerCacheDirectoryProvider;
  final TextbookPdfValidator _validator;
  final http.Client Function() _clientFactory;
  final Duration _requestTimeout;
  final int maxFileSize;
  Future<void> _operations = Future<void>.value();
  final _contentCaches = <String, TextbookContentCache>{};
  final NarrationAudioCache narrationCache;

  TextbookContentCache contentCache(Textbook book) =>
      _contentCaches.putIfAbsent(
        book.pdfSha256,
        () => TextbookContentCache(
          book: book,
          directoryProvider: _directoryProvider,
        ),
      );

  static Future<Directory?> _pickerCacheDirectory() async {
    if (!Platform.isAndroid) return null;
    return Directory('${(await getTemporaryDirectory()).path}/file_picker');
  }

  /// 只清理 Android picker 本次选择的缓存副本，不删除用户原文件。
  Future<void> discardPickerCopy(String sourcePath) async {
    final cache = await _pickerCacheDirectoryProvider();
    final source = File(sourcePath);
    if (cache == null || !await cache.exists() || !await source.exists()) {
      return;
    }
    final cachePath = await cache.resolveSymbolicLinks();
    final sourceResolved = await source.resolveSymbolicLinks();
    if (sourceResolved.startsWith('$cachePath${Platform.pathSeparator}')) {
      await source.delete();
    }
  }

  static Future<int> _validatePdf(String path) async {
    await pdfrxFlutterInitialize();
    final document = await PdfDocument.openFile(path);
    try {
      if (document.isEncrypted) {
        throw const TextbookFileException('请先移除 PDF 的密码保护，再导入');
      }
      return document.pages.length;
    } finally {
      await document.dispose();
    }
  }

  Future<Directory> _directory() async {
    final base = await _directoryProvider();
    return Directory('${base.path}/textbooks').create(recursive: true);
  }

  Future<File> _file(String id) async {
    if (!Textbook.isValidId(id)) throw const TextbookFileException('教材身份无效');
    return File('${(await _directory()).path}/$id.pdf');
  }

  /// Probe availability without invalidating caches during a derived-data read.
  Future<String?> peekInstalledPath(Textbook book) async {
    final file = await _file(book.pdfSha256);
    if (await file.exists() && await file.length() == book.fileSize) {
      return file.path;
    }
    return null;
  }

  Future<String?> installedPath(Textbook book) async {
    final path = await peekInstalledPath(book);
    if (path != null) return path;
    final file = await _file(book.pdfSha256);
    const TextbookCoverCache().forget(file.path);
    await contentCache(book).clear();
    return null;
  }

  Future<ImportedTextbookFile> importPdf({
    required String sourcePath,
    required TextbookImportToken token,
    TextbookImportProgress? onProgress,
  }) {
    final result = _operations.then(
      (_) => CacheActivity.use(
        TemporaryCacheKind.pickers,
        () => _importPdf(sourcePath, token, onProgress),
      ),
    );
    _operations = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<ImportedTextbookFile> _importPdf(
    String sourcePath,
    TextbookImportToken token,
    TextbookImportProgress? onProgress,
  ) async {
    token.check();
    try {
      final source = File(sourcePath);
      return await _storePdf(
        stream: source.openRead(),
        expectedSize: await source.length(),
        token: token,
        onProgress: onProgress,
      );
    } on TextbookFileException {
      rethrow;
    } on Exception {
      throw const TextbookFileException('PDF 无法导入，请检查文件是否损坏、加密或存储空间不足');
    }
  }

  Future<ImportedTextbookFile> downloadPdf({
    required TextbookCatalogEntry entry,
    required TextbookImportToken token,
    TextbookImportProgress? onProgress,
  }) {
    final result = _operations.then((_) async {
      try {
        try {
          return await _downloadPdfFromUrl(
            entry,
            entry.downloadUrl,
            token,
            onProgress,
          );
        } on TextbookDownloadCancelled {
          rethrow;
        } on TextbookFileException {
          final fallback = entry.fallbackDownloadUrl;
          if (fallback == null) rethrow;
          return await _downloadPdfFromUrl(
            entry,
            fallback,
            token,
            onProgress,
            fallback: true,
          );
        }
      } on TextbookDownloadCancelled {
        if (!token._preservePartialOnCancel) {
          await _discardDownload(entry.book.pdfSha256);
        }
        rethrow;
      }
    });
    _operations = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  Future<void> _discardDownload(String id) async {
    if (!Textbook.isValidId(id)) return;
    final base = await _directoryProvider();
    final partial = File('${base.path}/textbooks/$id.download.pending');
    if (await partial.exists()) await partial.delete();
  }

  Future<ImportedTextbookFile> _downloadPdfFromUrl(
    TextbookCatalogEntry entry,
    Uri url,
    TextbookImportToken token,
    TextbookImportProgress? onProgress, {
    bool fallback = false,
  }) async {
    final abort = Completer<void>();
    http.Client? client;
    try {
      token.check();
      if (url.scheme != 'https' || !Textbook.isValidId(entry.book.pdfSha256)) {
        throw const TextbookFileException('教材下载地址或校验信息无效');
      }
      if (entry.book.fileSize < 5 || entry.book.fileSize > maxFileSize) {
        throw const TextbookFileException('PDF 超过大小上限');
      }
      final base = await _directoryProvider();
      final partial = File(
        '${base.path}/textbooks/${entry.book.pdfSha256}.download.pending',
      );
      var offset = await partial.exists() ? await partial.length() : 0;
      if (offset > entry.book.fileSize) {
        await partial.delete();
        offset = 0;
      }
      token.check();
      onProgress?.call(offset, entry.book.fileSize);
      // 退出可能发生在文件已收齐、尚未校验/登记时，无需再次联网。
      if (offset == entry.book.fileSize) {
        return await _storePdf(
          stream: const Stream.empty(),
          expectedSize: entry.book.fileSize,
          expectedSha: entry.book.pdfSha256,
          expectedPages: entry.book.pageCount,
          token: token,
          onProgress: onProgress,
          downloadPartial: partial,
          resumeOffset: offset,
        );
      }
      client = _clientFactory();
      final request = http.AbortableRequest(
        'GET',
        url,
        abortTrigger: Future.any([token.abortTrigger, abort.future]),
      )..followRedirects = false;
      request.headers['Accept-Encoding'] = 'identity';
      if (offset > 0) request.headers['Range'] = 'bytes=$offset-';
      if (fallback) {
        request.headers['Accept'] = 'application/vnd.github.raw+json';
      }
      final response = await client.send(request).timeout(_requestTimeout);
      token.check();
      if (response.statusCode != 200 && response.statusCode != 206) {
        throw TextbookFileException('教材来源暂时无法下载（${response.statusCode}），请稍后重试');
      }
      if (response.statusCode == 206) {
        final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
            .firstMatch(response.headers['content-range'] ?? '');
        if (range == null ||
            int.parse(range[1]!) != offset ||
            int.parse(range[2]!) != entry.book.fileSize - 1 ||
            int.parse(range[3]!) != entry.book.fileSize) {
          throw const TextbookFileException('教材续传位置与目录不一致，请稍后重试');
        }
      } else {
        // 来源不支持 Range 时，从完整响应重新写入，绝不能追加成重复内容。
        if (offset > 0) onProgress?.call(0, entry.book.fileSize);
        offset = 0;
      }
      if (response.contentLength != null &&
          response.contentLength != entry.book.fileSize - offset) {
        throw const TextbookFileException('教材文件大小与目录不一致，请稍后重试');
      }
      return await _storePdf(
        stream: response.stream.timeout(_requestTimeout),
        expectedSize: entry.book.fileSize,
        expectedSha: entry.book.pdfSha256,
        expectedPages: entry.book.pageCount,
        token: token,
        onProgress: onProgress,
        downloadPartial: partial,
        resumeOffset: offset,
      );
    } on TextbookImportCancelled {
      throw const TextbookDownloadCancelled();
    } on http.RequestAbortedException {
      if (token._cancelled) throw const TextbookDownloadCancelled();
      throw const TextbookFileException('教材下载已中断，请重试');
    } on TimeoutException {
      throw const TextbookFileException('教材下载超时，请检查网络后重试');
    } on TextbookFileException {
      rethrow;
    } on SocketException {
      throw const TextbookFileException('无法连接教材来源，请检查网络后重试');
    } on http.ClientException {
      throw const TextbookFileException('教材下载中断，请检查网络后重试');
    } on Exception {
      throw const TextbookFileException('教材无法保存，请检查文件或存储空间后重试');
    } finally {
      if (!abort.isCompleted) abort.complete();
      client?.close();
    }
  }

  Future<ImportedTextbookFile> _storePdf({
    required Stream<List<int>> stream,
    required int expectedSize,
    required TextbookImportToken token,
    String? expectedSha,
    int? expectedPages,
    TextbookImportProgress? onProgress,
    File? downloadPartial,
    int resumeOffset = 0,
  }) async {
    File? pending;
    RandomAccessFile? output;
    var invalidPartial = false;
    try {
      token.check();
      if (expectedSize < 5 || expectedSize > maxFileSize) {
        throw const TextbookFileException('请选择有效 PDF，文件不能超过 250 MB');
      }
      final directory = await _directory();
      pending =
          downloadPartial ??
          File(
            '${directory.path}/${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 32)}.pending',
          );
      output = await pending.open(
        mode: resumeOffset > 0 ? FileMode.writeOnlyAppend : FileMode.writeOnly,
      );
      var copied = resumeOffset;
      final header = <int>[];
      if (resumeOffset > 0) {
        await for (final bytes in pending.openRead(0, min(5, resumeOffset))) {
          header.addAll(bytes);
        }
      }
      await for (final bytes in stream) {
        token.check();
        copied += bytes.length;
        if (copied > maxFileSize || copied > expectedSize) {
          invalidPartial = true;
          throw const TextbookFileException('PDF 超过大小上限');
        }
        if (header.length < 5) header.addAll(bytes.take(5 - header.length));
        if (header.length == 5 && String.fromCharCodes(header) != '%PDF-') {
          invalidPartial = true;
          throw const TextbookFileException('文件不是完整的 PDF，请重新选择');
        }
        await output.writeFrom(bytes);
        onProgress?.call(copied, expectedSize);
      }
      await output.flush();
      await output.close();
      output = null;
      token.check();
      if (copied != expectedSize) {
        throw const TextbookFileException('文件不是完整的 PDF，请重新选择');
      }
      if (String.fromCharCodes(header) != '%PDF-') {
        invalidPartial = true;
        throw const TextbookFileException('文件不是完整的 PDF，请重新选择');
      }
      final digest = (await sha256.bind(pending.openRead()).first).toString();
      token.check();
      if (expectedSha != null && digest != expectedSha) {
        invalidPartial = true;
        throw const TextbookFileException('教材文件校验失败，请重新下载');
      }
      final int pages;
      try {
        pages = await _validator(pending.path);
      } on Object {
        invalidPartial = true;
        rethrow;
      }
      if (pages < 1 || pages > 5000) {
        invalidPartial = true;
        throw const TextbookFileException('PDF 页数无效或超过 5000 页');
      }
      if (expectedPages != null && pages != expectedPages) {
        invalidPartial = true;
        throw const TextbookFileException('教材页数与目录不一致，请重新下载');
      }
      token.check();
      final target = await _file(digest);
      token.check();
      // 原子发布已验证副本。崩溃或取消永远不替换为半份文件。
      await pending.rename(target.path);
      pending = null;
      return ImportedTextbookFile(
        sha256: digest,
        pageCount: pages,
        size: copied,
      );
    } on TextbookFileException {
      rethrow;
    } finally {
      await output?.close();
      if (pending != null && await pending.exists()) {
        final length = await pending.length();
        final retain =
            downloadPartial != null &&
            !invalidPartial &&
            (!token._cancelled || token._preservePartialOnCancel) &&
            length > 0 &&
            length <= expectedSize;
        if (!retain) await pending.delete();
      }
    }
  }

  /// 统计一本书的存储占用；只读，不触发任何提取或渲染。
  Future<TextbookStorageUsage> storageUsage(Textbook book) async {
    final id = book.pdfSha256;
    if (!Textbook.isValidId(id)) {
      throw const TextbookFileException('教材身份无效');
    }
    final textbooks = '${(await _directoryProvider()).path}/textbooks';

    var pdfBytes = 0;
    final pdf = File('$textbooks/$id.pdf');
    if (await pdf.exists()) pdfBytes = await pdf.length();

    var coverBytes = 0;
    var contentBytes = 0;
    var contentFiles = 0;
    final cacheDirectory = Directory('$textbooks/cache/$id');
    if (await cacheDirectory.exists()) {
      await for (final entity in cacheDirectory.list(followLinks: false)) {
        if (entity is! File) continue;
        final size = await entity.length();
        if (TextbookCoverCache.isCoverFile(entity.path)) {
          coverBytes += size;
        } else {
          contentBytes += size;
          contentFiles++;
        }
      }
    }

    final audio = await narrationCache.bookUsage(id);
    var courseBytes = 0;
    final folder = book.subject == TextbookSubject.english
        ? 'english-courses'
        : 'courses';
    final course = File('$textbooks/$folder/$id.json');
    if (await course.exists()) courseBytes = await course.length();

    return TextbookStorageUsage(
      pdfBytes: pdfBytes,
      coverBytes: coverBytes,
      contentBytes: contentBytes,
      contentFiles: contentFiles,
      audioBytes: audio.bytes,
      audioFiles: audio.files,
      courseBytes: courseBytes,
    );
  }

  Future<List<File>> _cacheFiles() async => CacheFileStorage.files(
    Directory('${(await _directoryProvider()).path}/textbooks/cache'),
  );

  /// 应用范围的派生缓存清单；包含未登记书目的遗留缓存，不读取原书。
  Future<({CacheUsage covers, CacheUsage content})> cacheUsage() async {
    final files = await _cacheFiles();
    return (
      covers: await CacheFileStorage.usage(
        files.where((file) => TextbookCoverCache.isCoverFile(file.path)),
      ),
      content: await CacheFileStorage.usage(
        files.where((file) => !TextbookCoverCache.isCoverFile(file.path)),
      ),
    );
  }

  Future<void> clearAllCovers({required void Function() authorize}) async {
    authorize();
    final base = '${(await _directoryProvider()).path}/textbooks';
    final files = await _cacheFiles();
    final paths = <String>{
      for (final path in TextbookCoverCache.trackedPaths)
        if (File(path).parent.path == base) path,
    };
    final orphanFiles = <File>[];
    for (final file in files.where(
      (file) => TextbookCoverCache.isCoverFile(file.path),
    )) {
      final relative = file.path.substring('$base/cache/'.length);
      final id = relative.split(Platform.pathSeparator).first;
      if (Textbook.isValidId(id)) {
        paths.add('$base/$id.pdf');
      } else {
        orphanFiles.add(file);
      }
    }
    await Future.wait([
      for (final path in paths)
        const TextbookCoverCache().clear(path, authorize: authorize),
    ]);
    await CacheFileStorage.clear(orphanFiles, authorize: authorize);
  }

  Future<void> clearAllExtractedContent({
    required void Function() authorize,
  }) async {
    authorize();
    final base = '${(await _directoryProvider()).path}/textbooks/cache/';
    // 先同步递增现有缓存的代次，随后等待写队列，晚到提取结果不复活。
    final caches = Map<String, TextbookContentCache>.from(_contentCaches);
    await Future.wait([
      for (final cache in caches.values)
        cache.clearExtracted(authorize: authorize),
    ]);
    final files = await _cacheFiles();
    final orphanFiles = files.where((file) {
      final id = file.path
          .substring(base.length)
          .split(Platform.pathSeparator)
          .first;
      return !caches.containsKey(id) &&
          !TextbookCoverCache.isCoverFile(file.path);
    });
    await CacheFileStorage.clear(orphanFiles, authorize: authorize);
  }

  /// 只删封面 PNG/WebP；目录缓存与朗读音频保留。
  Future<void> clearCover(Textbook book) async {
    final file = await _file(book.pdfSha256);
    await const TextbookCoverCache().clear(file.path, authorize: () {});
  }

  /// 清目录与逐页提取结果，保留封面（重新渲染封面比重新提取更贵）。
  Future<void> clearExtractedContent(Textbook book) =>
      contentCache(book).clearExtracted();

  Future<void> clearNarration(Textbook book) =>
      narrationCache.clearBook(book.pdfSha256);

  /// 清理全部可重建派生数据；原书与课程数据保留。
  Future<void> clearDerived(Textbook book) async {
    final file = await _file(book.pdfSha256);
    const TextbookCoverCache().forget(file.path);
    await contentCache(book).clear();
    await narrationCache.clearBook(book.pdfSha256);
  }

  /// 删除原书及派生缓存，书目/阅读记录由仓储保留。
  Future<void> removePdf(String id) {
    final result = _operations.then((_) async {
      final file = await _file(id);
      const TextbookCoverCache().forget(file.path);
      await narrationCache.clearBook(id);
      final cache = _contentCaches[id];
      if (cache != null) {
        await cache.clear();
      } else {
        final directory = Directory('${(await _directory()).path}/cache/$id');
        if (await directory.exists()) await directory.delete(recursive: true);
      }
      if (await file.exists()) await file.delete();
    });
    _operations = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }
}
