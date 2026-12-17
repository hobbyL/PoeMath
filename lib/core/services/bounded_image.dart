import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

final class ImagePreparationException implements Exception {
  const ImagePreparationException(this.message);

  final String message;
}

/// 按上限读取静态图片，保留完整画面并仅用像素重新编码，不复制原图元数据。
abstract final class BoundedImage {
  static const maxSourceBytes = 20 * 1024 * 1024;
  static const _maxSourcePixels = 40 * 1000 * 1000;

  static Future<Uint8List> readFile(String path) async {
    final source = File(path);
    final size = await source.length();
    if (size < 1 || size > maxSourceBytes) {
      throw const ImagePreparationException('请选择不超过 20 MiB 的图片');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in source.openRead(0, maxSourceBytes + 1)) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.length != size || bytes.length > maxSourceBytes) {
      throw const ImagePreparationException('图片读取不完整，请重新选择');
    }
    return bytes;
  }

  static Future<Uint8List> encodePng(
    Uint8List bytes, {
    required int dimensionLimit,
    required int byteLimit,
  }) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      if (width < 1 || height < 1 || width * height > _maxSourcePixels) {
        throw const ImagePreparationException('图片尺寸过大，请选择较小的图片');
      }
      final longest = math.max(width, height);
      var edge = math.min(longest, dimensionLimit);
      while (edge >= math.min(longest, 256)) {
        final ratio = edge / longest;
        final codec = await descriptor.instantiateCodec(
          targetWidth: math.max(1, (width * ratio).round()),
          targetHeight: math.max(1, (height * ratio).round()),
        );
        try {
          if (codec.frameCount != 1) {
            throw const ImagePreparationException('请选择静态图片');
          }
          final frame = await codec.getNextFrame();
          try {
            final encoded = await frame.image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            if (encoded != null && encoded.lengthInBytes <= byteLimit) {
              return Uint8List.fromList(
                encoded.buffer.asUint8List(
                  encoded.offsetInBytes,
                  encoded.lengthInBytes,
                ),
              );
            }
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
        edge = (edge * .75).floor();
      }
      throw const ImagePreparationException('图片压缩后仍过大，请选择较小的图片');
    } finally {
      descriptor?.dispose();
      buffer.dispose();
    }
  }
}
