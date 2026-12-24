import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/math_worksheet_image_cropper.dart';

Future<Uint8List> _sampleImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 8, 4),
    ui.Paint()..color = const ui.Color(0xFFFF0000),
  );
  canvas.drawRect(
    const ui.Rect.fromLTWH(4, 0, 4, 4),
    ui.Paint()..color = const ui.Color(0xFF0000FF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(8, 4);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG encoding failed');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<Uint8List> _verticalSampleImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 2),
    ui.Paint()..color = const ui.Color(0xFFFF0000),
  );
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 2, 4, 2),
    ui.Paint()..color = const ui.Color(0xFF0000FF),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(4, 4);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG encoding failed');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('裁剪结果只包含选中像素，尺寸对应裁剪区域', () async {
    final source = await _sampleImage();
    final cropped = await const MathWorksheetImageCropper().crop(
      source,
      cropRect: const MathWorksheetCropRect(
        left: 0.625,
        top: 0,
        right: 1,
        bottom: 1,
      ),
    );
    expect(cropped, isNotNull);

    final codec = await ui.instantiateImageCodec(cropped!);
    try {
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 3);
      expect(frame.image.height, 4);
      final pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      expect(pixels, isNotNull);
      expect(pixels!.getUint8(0), 0);
      expect(pixels.getUint8(1), 0);
      expect(pixels.getUint8(2), 255);
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('顺时针旋转后按旋转后的方向裁剪并保存', () async {
    final source = await _sampleImage();
    final rotated = await const MathWorksheetImageCropper().crop(
      source,
      cropRect: const MathWorksheetCropRect(
        left: 0,
        top: 0,
        right: 1,
        bottom: 1,
      ),
      transforms: const [MathWorksheetImageTransform.rotateClockwise],
    );
    expect(rotated, isNotNull);

    final codec = await ui.instantiateImageCodec(rotated!);
    try {
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 4);
      expect(frame.image.height, 8);
      final pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      expect(pixels, isNotNull);
      // 顺时针旋转后，原图左侧红色区域位于图片上半部分。
      expect(pixels!.getUint8(0), 255);
      expect(pixels.getUint8(1), 0);
      expect(pixels.getUint8(2), 0);
      final bottomLeftOffset = (7 * frame.image.width) * 4;
      expect(pixels.getUint8(bottomLeftOffset), 0);
      expect(pixels.getUint8(bottomLeftOffset + 1), 0);
      expect(pixels.getUint8(bottomLeftOffset + 2), 255);
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('旋转后选取上半区域会裁切到旋转后的像素', () async {
    final source = await _sampleImage();
    final cropped = await const MathWorksheetImageCropper().crop(
      source,
      cropRect: const MathWorksheetCropRect(
        left: 0,
        top: 0,
        right: 1,
        bottom: 0.5,
      ),
      transforms: const [MathWorksheetImageTransform.rotateClockwise],
    );
    expect(cropped, isNotNull);

    final codec = await ui.instantiateImageCodec(cropped!);
    try {
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 4);
      expect(frame.image.height, 4);
      final pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      expect(pixels, isNotNull);
      expect(pixels!.getUint8(0), 255);
      expect(pixels.getUint8(1), 0);
      expect(pixels.getUint8(2), 0);
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('水平翻转后裁切读取镜像方向的像素', () async {
    final source = await _sampleImage();
    final flipped = await const MathWorksheetImageCropper().crop(
      source,
      cropRect: const MathWorksheetCropRect(
        left: 0,
        top: 0,
        right: 1,
        bottom: 1,
      ),
      transforms: const [MathWorksheetImageTransform.flipHorizontally],
    );
    expect(flipped, isNotNull);

    final codec = await ui.instantiateImageCodec(flipped!);
    try {
      final frame = await codec.getNextFrame();
      final pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      expect(pixels, isNotNull);
      expect(pixels!.getUint8(0), 0);
      expect(pixels.getUint8(1), 0);
      expect(pixels.getUint8(2), 255);
      final rightPixelOffset = (frame.image.width - 1) * 4;
      expect(pixels.getUint8(rightPixelOffset), 255);
      expect(pixels.getUint8(rightPixelOffset + 1), 0);
      expect(pixels.getUint8(rightPixelOffset + 2), 0);
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('垂直翻转后裁切读取镜像方向的像素', () async {
    final source = await _verticalSampleImage();
    final flipped = await const MathWorksheetImageCropper().crop(
      source,
      cropRect: const MathWorksheetCropRect(
        left: 0,
        top: 0,
        right: 1,
        bottom: 1,
      ),
      transforms: const [MathWorksheetImageTransform.flipVertically],
    );
    expect(flipped, isNotNull);

    final codec = await ui.instantiateImageCodec(flipped!);
    try {
      final frame = await codec.getNextFrame();
      final pixels = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      expect(pixels, isNotNull);
      expect(pixels!.getUint8(0), 0);
      expect(pixels.getUint8(1), 0);
      expect(pixels.getUint8(2), 255);
      final bottomPixelOffset =
          (frame.image.height - 1) * frame.image.width * 4;
      expect(pixels.getUint8(bottomPixelOffset), 255);
      expect(pixels.getUint8(bottomPixelOffset + 1), 0);
      expect(pixels.getUint8(bottomPixelOffset + 2), 0);
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
  });

  test('无效或极小的裁剪范围被拒绝', () async {
    final source = await _sampleImage();
    await expectLater(
      const MathWorksheetImageCropper().crop(
        source,
        cropRect: const MathWorksheetCropRect(
          left: 0.8,
          top: 0.8,
          right: 0.2,
          bottom: 0.2,
        ),
      ),
      throwsFormatException,
    );
  });
}
