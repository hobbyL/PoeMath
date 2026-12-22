import 'dart:typed_data';
import 'dart:ui' as ui;

class MathWorksheetCropRect {
  const MathWorksheetCropRect({
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;

  bool get isValid =>
      [left, top, right, bottom].every((value) => value.isFinite) &&
      left >= 0 &&
      top >= 0 &&
      right <= 1 &&
      bottom <= 1 &&
      right - left >= 0.01 &&
      bottom - top >= 0.01;
}

/// Produces the image that will be stored and used for worksheet recognition.
class MathWorksheetImageCropper {
  const MathWorksheetImageCropper();

  Future<Uint8List?> crop(
    Uint8List imageBytes, {
    required MathWorksheetCropRect cropRect,
  }) async {
    if (!cropRect.isValid) {
      throw const FormatException('试卷裁剪区域无效');
    }
    final codec = await ui.instantiateImageCodec(imageBytes);
    ui.Image? image;
    ui.Image? croppedImage;
    try {
      final frame = await codec.getNextFrame();
      image = frame.image;
      final source = ui.Rect.fromLTRB(
        cropRect.left * image.width,
        cropRect.top * image.height,
        cropRect.right * image.width,
        cropRect.bottom * image.height,
      );
      final cropLeft = source.left.round().clamp(0, image.width - 1).toInt();
      final cropTop = source.top.round().clamp(0, image.height - 1).toInt();
      final cropRight = source.right
          .round()
          .clamp(cropLeft + 1, image.width)
          .toInt();
      final cropBottom = source.bottom
          .round()
          .clamp(cropTop + 1, image.height)
          .toInt();
      final cropWidth = cropRight - cropLeft;
      final cropHeight = cropBottom - cropTop;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        image,
        ui.Rect.fromLTRB(
          cropLeft.toDouble(),
          cropTop.toDouble(),
          cropRight.toDouble(),
          cropBottom.toDouble(),
        ),
        ui.Rect.fromLTWH(0, 0, cropWidth.toDouble(), cropHeight.toDouble()),
        ui.Paint()..filterQuality = ui.FilterQuality.high,
      );
      final picture = recorder.endRecording();
      try {
        croppedImage = await picture.toImage(cropWidth, cropHeight);
      } finally {
        picture.dispose();
      }
      final data = await croppedImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (data == null) throw const FormatException('无法生成裁剪后的图片');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      croppedImage?.dispose();
      image?.dispose();
      codec.dispose();
    }
  }
}
