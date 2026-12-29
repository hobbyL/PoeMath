import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:poemath/core/services/textbook_cover_cache.dart';
import 'package:poemath/core/services/textbook_remote_cover_cache.dart';
import 'package:poemath/data/models/textbook_catalog.dart';

import '../../helpers/textbook_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late List<int> imageBytes;
  late TextbookCatalogEntry entry;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('textbook-remote-cover-');
    imageBytes = [1, 2, 3, 4, 5, 6];
    final book = textbookFixture();
    entry = TextbookCatalogEntry(
      book: book,
      downloadUrl: Uri.parse(
        'https://raw.githubusercontent.com/library/books/${'b' * 40}/book.pdf',
      ),
      sourceRepository: 'library/books',
      sourceCommit: 'b' * 40,
      sourcePath: 'book.pdf',
      editionLabel: '测试版',
      evidencePdfPages: const [1],
      coverPath: 'covers/${book.pdfSha256}.webp',
      coverSha256: sha256.convert(imageBytes).toString(),
    );
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('首次从 HTTPS 获取并校验封面，重建服务后优先读本地缓存', () async {
    var requests = 0;
    final cache = TextbookRemoteCoverCache(
      directoryProvider: () async => root,
      clientFactory: () => MockClient((request) async {
        requests++;
        expect(request.url, entry.coverUrl);
        expect(request.followRedirects, isFalse);
        return http.Response.bytes(imageBytes, 200);
      }),
    );

    final downloaded = await cache.getOrFetch(entry);
    expect(downloaded, isNotNull);
    expect(await downloaded!.readAsBytes(), imageBytes);
    expect(downloaded.path, endsWith('/cover-v1.webp'));
    expect(requests, 1);

    final restarted = TextbookRemoteCoverCache(
      directoryProvider: () async => root,
      clientFactory: () => MockClient((_) async {
        requests++;
        throw StateError('有效缓存不能再次请求网络');
      }),
    );
    final cached = await restarted.getOrFetch(entry);
    expect(cached?.path, downloaded.path);
    expect(requests, 1);
  });

  test('损坏缓存会重新获取，摘要不匹配的响应不会落盘', () async {
    var requests = 0;
    final cache = TextbookRemoteCoverCache(
      directoryProvider: () async => root,
      clientFactory: () => MockClient((_) async {
        requests++;
        return http.Response.bytes(imageBytes, 200);
      }),
    );
    final target = await cache.fileFor(entry);
    await target!.parent.create(recursive: true);
    await target.writeAsBytes(const [0, 0, 0]);

    final downloaded = await cache.getOrFetch(entry);
    expect(downloaded, isNotNull);
    expect(await downloaded!.readAsBytes(), imageBytes);
    expect(requests, 1);

    final badEntry = TextbookCatalogEntry(
      book: entry.book,
      downloadUrl: entry.downloadUrl,
      sourceRepository: entry.sourceRepository,
      sourceCommit: entry.sourceCommit,
      sourcePath: entry.sourcePath,
      editionLabel: entry.editionLabel,
      evidencePdfPages: entry.evidencePdfPages,
      coverPath: entry.coverPath,
      coverSha256: 'c' * 64,
    );
    final replacement = TextbookRemoteCoverCache(
      directoryProvider: () async => Directory('${root.path}/replacement'),
      clientFactory: () => MockClient((_) async {
        requests++;
        return http.Response.bytes(imageBytes, 200);
      }),
    );
    expect(await replacement.getOrFetch(badEntry), isNull);
    expect(requests, 2);
    expect(
      await replacement.fileFor(badEntry).then((file) => file!.exists()),
      isFalse,
    );
  });

  test('清理期间完成的远程请求不会把封面缓存写回来', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final cache = TextbookRemoteCoverCache(
      directoryProvider: () async => root,
      clientFactory: () => MockClient((_) {
        if (!started.isCompleted) started.complete();
        return response.future;
      }),
    );
    final loading = cache.getOrFetch(entry);
    await started.future;
    final file = await cache.fileFor(entry);
    final pdfPath =
        '${file!.parent.parent.parent.path}/${entry.book.pdfSha256}.pdf';
    final clearing = const TextbookCoverCache().clear(
      pdfPath,
      authorize: () {},
    );
    response.complete(http.Response.bytes(imageBytes, 200));

    expect(await loading, isNull);
    await clearing;
    expect(await file.exists(), isFalse);
  });
}
