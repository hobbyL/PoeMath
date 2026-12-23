import 'dart:math' as math;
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
    int quarterTurnsClockwise = 0,
  }) async {
    if (!cropRect.isValid) {
      throw const FormatException('试卷裁剪区域无效');
    }
    final codec = await ui.instantiateImageCodec(imageBytes);
    ui.Image? image;
    ui.Image? rotatedImage;
    ui.Image? croppedImage;
    try {
      final frame = await codec.getNextFrame();
      image = frame.image;
      final turns = ((quarterTurnsClockwise % 4) + 4) % 4;
      var cropSource = image;
      for (var turn = 0; turn < turns; turn++) {
        final nextImage = await _rotateClockwise(cropSource);
        if (rotatedImage != null) rotatedImage.dispose();
        rotatedImage = nextImage;
        cropSource = nextImage;
      }
      final source = ui.Rect.fromLTRB(
        cropRect.left * cropSource.width,
        cropRect.top * cropSource.height,
        cropRect.right * cropSource.width,
        cropRect.bottom * cropSource.height,
      );
      final cropLeft = source.left
          .round()
          .clamp(0, cropSource.width - 1)
          .toInt();
      final cropTop = source.top
          .round()
          .clamp(0, cropSource.height - 1)
          .toInt();
      final cropRight = source.right
          .round()
          .clamp(cropLeft + 1, cropSource.width)
          .toInt();
      final cropBottom = source.bottom
          .round()
          .clamp(cropTop + 1, cropSource.height)
          .toInt();
      final cropWidth = cropRight - cropLeft;
      final cropHeight = cropBottom - cropTop;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawImageRect(
        cropSource,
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
      rotatedImage?.dispose();
      image?.dispose();
      codec.dispose();
    }
  }

  Future<ui.Image> _rotateClockwise(ui.Image image) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas
      ..translate(image.height.toDouble(), 0)
      ..rotate(math.pi / 2)
      ..drawImage(image, ui.Offset.zero, ui.Paint());
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(image.height, image.width);
    } finally {
      picture.dispose();
    }
  }
}
