import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/features/poem/widgets/poem_handwriting_pad.dart';

typedef PoemHandwritingImageRenderer = Future<Uint8List> Function(
  List<PoemHandwrittenChar> characters,
);

final poemHandwritingImageRendererProvider =
    Provider<PoemHandwritingImageRenderer>(
      (ref) => PoemHandwritingImage.renderSentence,
    );

/// Renders only captured ink in reading order, without answer text or app UI.
class PoemHandwritingImage {
  const PoemHandwritingImage._();

  static const double _cellSide = 224;
  static const double _cellInset = 14;
  static const double _cellGap = 24;
  static const int _charactersPerRow = 12;
  static const int _maxCharacters = 99;

  static Future<Uint8List> renderSentence(
    List<PoemHandwrittenChar> characters,
  ) async {
    if (characters.isEmpty || characters.length > _maxCharacters) {
      throw ArgumentError.value(characters.length, 'characters');
    }
    if (characters.any((character) => character.strokes.isEmpty)) {
      throw ArgumentError('不能上传包含空笔迹的句子');
    }

    final rowCount = (characters.length / _charactersPerRow).ceil();
    final longestRow = characters.length.clamp(1, _charactersPerRow);
    final width = (_cellSide * longestRow + _cellGap * (longestRow - 1)).ceil();
    final height = (_cellSide * rowCount + _cellGap * (rowCount - 1)).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = Colors.white,
    );

    for (var charIndex = 0; charIndex < characters.length; charIndex++) {
      final character = characters[charIndex];
      final column = charIndex % _charactersPerRow;
      final row = charIndex ~/ _charactersPerRow;
      final originX = column * (_cellSide + _cellGap);
      final originY = row * (_cellSide + _cellGap);
      final drawableSide = _cellSide - _cellInset * 2;
      final scale = drawableSide / character.side;
      canvas.save();
      canvas.clipRect(Rect.fromLTWH(originX, originY, _cellSide, _cellSide));
      final paint = Paint()
        ..color = const Color(0xff181818)
        ..strokeWidth = 3 * scale
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      for (final stroke in character.strokes) {
        if (stroke.isEmpty) continue;
        final points = [
          for (final point in stroke)
            Offset(
              originX + _cellInset + point.dx * scale,
              originY + _cellInset + point.dy * scale,
            ),
        ];
        if (points.length == 1) {
          canvas.drawCircle(
            points.single,
            paint.strokeWidth / 2,
            Paint()..color = paint.color,
          );
        } else {
          final path = Path()..moveTo(points.first.dx, points.first.dy);
          for (final point in points.skip(1)) {
            path.lineTo(point.dx, point.dy);
          }
          canvas.drawPath(path, paint);
        }
      }
      canvas.restore();
    }

    final picture = recorder.endRecording();
    final image = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw StateError('PNG 编码失败');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }
}
