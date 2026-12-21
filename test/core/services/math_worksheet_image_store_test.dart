import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';

void main() {
  late Directory root;
  late MathWorksheetImageStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('worksheet_images_');
    store = MathWorksheetImageStore(directoryProvider: () async => root);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('按页复制原图并计算摘要，读取保持原始字节', () async {
    final input = File('${root.path}/input.jpg');
    final bytes = Uint8List.fromList(List<int>.generate(4096, (i) => i % 251));
    await input.writeAsBytes(bytes);

    final stored = await store.importFile(source: input, imageId: 'page-1234');

    expect(stored.relativePath, 'worksheets/images/page-1234.img');
    expect(stored.bytes, bytes.length);
    expect(stored.sha256.length, 64);
    expect(await store.read(stored.relativePath), bytes);
    expect((await store.usage()).bytes, bytes.length);
  });

  test('拒绝超过 20 MiB 的图片，且不创建成品文件', () async {
    final bytes = Uint8List(MathWorksheetImageStore.maxImageBytes + 1);

    expect(
      () => store.importBytes(bytes: bytes, imageId: 'page-1234'),
      throwsA(isA<MathWorksheetImageLimitException>()),
    );
    expect((await store.usage()).entries, 0);
  });

  test('路径校验拒绝目录穿越', () async {
    expect(
      () => store.resolve('worksheets/images/../secret.img'),
      throwsA(isA<MathWorksheetImageStoreException>()),
    );
  });

  test('识别系统报告的空间耗尽并区分其他文件错误', () {
    expect(
      MathWorksheetImageStore.isInsufficientSpaceError(
        const FileSystemException(
          'write failed',
          null,
          OSError('No space left on device', 28),
        ),
      ),
      isTrue,
    );
    expect(
      MathWorksheetImageStore.isInsufficientSpaceError(
        const FileSystemException(
          'write failed',
          null,
          OSError('Permission denied', 13),
        ),
      ),
      isFalse,
    );
  });
}
