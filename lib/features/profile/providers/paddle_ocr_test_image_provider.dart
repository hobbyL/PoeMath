import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import 'package:poemath/core/services/bounded_image.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/features/profile/providers/profile_avatar_providers.dart';

typedef PaddleOcrTestImagePicker = Future<Uint8List?> Function(
  ImageSource source,
);

/// 与头像、题图共用系统选图请求的互斥和缓存保护。测试不保存或恢复选图草稿。
final paddleOcrTestImagePickerProvider = Provider<PaddleOcrTestImagePicker>((
  ref,
) {
  final camera = ref.watch(profileAvatarCameraServiceProvider);
  const maxEdge = 2048;
  return (source) => camera.withRecovery(() async {
    final image = await ImagePicker().pickImage(
      source: source,
      maxWidth: maxEdge.toDouble(),
      maxHeight: maxEdge.toDouble(),
      requestFullMetadata: false,
    );
    if (image == null) return null;
    final bytes = await BoundedImage.readFile(image.path);
    return BoundedImage.encodePng(
      bytes,
      dimensionLimit: maxEdge,
      byteLimit: PaddleOcrClient.maxImageBytes,
    );
  });
});
