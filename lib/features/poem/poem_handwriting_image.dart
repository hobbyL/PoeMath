import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/features/poem/widgets/poem_handwriting_pad.dart';

typedef PoemHandwritingImageRenderer = Future<Uint8List> Function(
  PoemHandwrittenChar ink,
);

final poemHandwritingImageRendererProvider =
    Provider<PoemHandwritingImageRenderer>(
      (ref) => PoemHandwritingImage.renderCharacter,
    );

/// 只绘制本次核对的单格笔迹，不包含格线、目标字或其他格的内容。
class PoemHandwritingImage {
  static const _side = 384;
  static const _inset = 32.0;

  static Future<Uint8List> renderCharacter(PoemHandwrittenChar ink) async {
    Rect? bounds;
    for (final point in ink.strokes.expand((stroke) => stroke)) {
      final dot = Rect.fromPoints(point, point);
      bounds = bounds?.expandToInclude(dot) ?? dot;
    }
    if (bounds == null) {
      throw ArgumentError('不能上传空笔迹');
    }
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawColor(Colors.white, BlendMode.src);
    // 去掉偏写时的大块留白，等比放大笔迹。限制放大倍数，避免把轻触放大成整格。
    final extent = math.max(bounds.longestSide, ink.side / 2);
    final scale = (_side - 2 * _inset) / extent;
    canvas.translate(_side / 2, _side / 2);
    canvas.scale(scale);
    canvas.translate(-bounds.center.dx, -bounds.center.dy);
    final paint = Paint()
      ..color = const Color(0xff181818)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (final stroke in ink.strokes) {
      if (stroke.isEmpty) continue;
      if (stroke.length == 1) {
        canvas.drawCircle(
          stroke.single,
          paint.strokeWidth / 2,
          Paint()..color = paint.color,
        );
        continue;
      }
      final path = Path()..moveTo(stroke.first.dx, stroke.first.dy);
      for (final point in stroke.skip(1)) {
        path.lineTo(point.dx, point.dy);
      }
      canvas.drawPath(path, paint);
    }

    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(_side, _side);
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw StateError('PNG 编码失败');
        return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}
