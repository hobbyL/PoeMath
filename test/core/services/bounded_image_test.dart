import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/bounded_image.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';

import '../../helpers/picture_story_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('JPEG 相片只重新编码画面，不把原文件的注释带入 OCR 图片', () async {
    final jpeg = await BoundedImage.readFile(
      'assets/images/adventure_plain.jpg',
    );
    expect(jpeg.take(2), [0xff, 0xd8]);
    const comment = 'private-photo-comment';
    final photo = Uint8List.fromList([
      ...jpeg.take(2),
      0xff,
      0xfe,
      0,
      comment.length + 2,
      ...ascii.encode(comment),
      ...jpeg.skip(2),
    ]);
    final png = await BoundedImage.encodePng(
      photo,
      dimensionLimit: 2048,
      byteLimit: PaddleOcrClient.maxImageBytes,
    );
    expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    expect(latin1.decode(png), isNot(contains(comment)));
    expect(png.length, lessThanOrEqualTo(PaddleOcrClient.maxImageBytes));
  });

  test('大图按比例缩放，仍超出字节上限时拒绝上传', () async {
    final source = await pictureStoryPng(width: 3200, height: 800);
    final png = await BoundedImage.encodePng(
      source,
      dimensionLimit: 2048,
      byteLimit: PaddleOcrClient.maxImageBytes,
    );
    final header = ByteData.sublistView(png);
    expect(header.getUint32(16), 2048);
    expect(header.getUint32(20), 512);
    await expectLater(
      BoundedImage.encodePng(png, dimensionLimit: 2048, byteLimit: 1),
      throwsA(isA<ImagePreparationException>()),
    );
  });
}
