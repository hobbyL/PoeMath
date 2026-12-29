import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:poemath/core/services/bounded_http_client.dart';
import 'package:poemath/core/services/textbook_cover_cache.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_catalog.dart';

/// Verified remote catalog covers, stored beside derived local textbook data.
class TextbookRemoteCoverCache {
  TextbookRemoteCoverCache({
    Future<Directory> Function()? directoryProvider,
    http.Client Function()? clientFactory,
    this.timeout = const Duration(seconds: 15),
  }) : _directoryProvider = directoryProvider ?? getApplicationSupportDirectory,
       _clientFactory = clientFactory ?? http.Client.new;

  static const formatVersion = 1;
  static const maxCoverBytes = 2 * 1024 * 1024;

  final Future<Directory> Function() _directoryProvider;
  final http.Client Function() _clientFactory;
  final Duration timeout;

  Future<File?> fileFor(TextbookCatalogEntry entry) async {
    final id = entry.book.pdfSha256;
    if (!Textbook.isValidId(id) || entry.coverUrl == null) return null;
    final support = await _directoryProvider();
    return File(
      '${support.path}${Platform.pathSeparator}textbooks'
      '${Platform.pathSeparator}cache${Platform.pathSeparator}$id'
      '${Platform.pathSeparator}cover-v$formatVersion.webp',
    );
  }

  Future<File?> getOrFetch(TextbookCatalogEntry entry) async {
    final uri = entry.coverUrl;
    final expectedSha = entry.coverSha256;
    if (uri == null ||
        !_validSource(uri) ||
        expectedSha == null ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(expectedSha)) {
      return null;
    }

    try {
      final target = await fileFor(entry);
      if (target == null) return null;
      final pdfPath =
          '${target.parent.parent.parent.path}${Platform.pathSeparator}'
          '${entry.book.pdfSha256}.pdf';
      const coverCache = TextbookCoverCache();
      return await coverCache.exclusive(pdfPath, (generation) async {
        if (await target.exists()) {
          final length = await target.length();
          if (length > 0 &&
              length <= maxCoverBytes &&
              sha256.convert(await target.readAsBytes()).toString() ==
                  expectedSha) {
            return target;
          }
          await target.delete();
        }

        final inner = _clientFactory();
        final client = BoundedHttpClient(
          inner,
          timeout: timeout,
          maxResponseBytes: maxCoverBytes,
        );
        try {
          final response = await client.request(
            'GET',
            uri,
            followRedirects: false,
            deadline: timeout,
          );
          if (response.statusCode != 200 ||
              response.bodyBytes.isEmpty ||
              sha256.convert(response.bodyBytes).toString() != expectedSha ||
              generation != coverCache.diskRevision(pdfPath)) {
            return null;
          }

          await target.parent.create(recursive: true);
          final pending = File(
            '${target.path}.${DateTime.now().microsecondsSinceEpoch}.pending',
          );
          try {
            await pending.writeAsBytes(response.bodyBytes, flush: true);
            if (generation != coverCache.diskRevision(pdfPath)) return null;
            await pending.rename(target.path);
          } finally {
            if (await pending.exists()) await pending.delete();
          }
          return target;
        } finally {
          client.close();
          inner.close();
        }
      });
    } on Object catch (error) {
      AppLogger.w('教材远程封面读取失败：$error', tag: 'TextbookCover');
      return null;
    }
  }

  bool _validSource(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == 'raw.githubusercontent.com' &&
      !uri.hasPort &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment;
}
