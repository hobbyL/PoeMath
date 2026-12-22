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
