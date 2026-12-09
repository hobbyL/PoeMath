import 'dart:convert';

/// Versioned, app-owned vector document stored inside practice drafts/history.
/// Coordinates are logical world units; the viewport transform is independent.
class MathScratchpadDocument {
  MathScratchpadDocument({
    this.version = currentVersion,
    List<MathScratchpadStroke> strokes = const [],
    this.scale = 1,
    this.translateX = 0,
    this.translateY = 0,
  }) : strokes = List.unmodifiable(strokes);

  const MathScratchpadDocument.empty()
    : version = currentVersion,
      strokes = const [],
      scale = 1,
      translateX = 0,
      translateY = 0;

  static const currentVersion = 1;
  static const maxEncodedBytes = 512 * 1024;
  static const maxStrokes = 4000;
  static const maxPoints = 16000;
  static const minScale = 0.2;
  static const maxScale = 8.0;
  static const maxCoordinate = 10000000.0;

  final int version;
  final List<MathScratchpadStroke> strokes;
  final double scale;
  final double translateX;
  final double translateY;

  bool get isEmpty => strokes.isEmpty;
  int get pointCount =>
      strokes.fold<int>(0, (total, stroke) => total + stroke.points.length);

  MathScratchpadDocument copyWith({
    List<MathScratchpadStroke>? strokes,
    double? scale,
    double? translateX,
    double? translateY,
  }) => MathScratchpadDocument(
    version: version,
    strokes: strokes ?? this.strokes,
    scale: scale ?? this.scale,
    translateX: translateX ?? this.translateX,
    translateY: translateY ?? this.translateY,
  );

  Map<String, dynamic> toJson() {
    if (version != currentVersion ||
        !scale.isFinite ||
        scale < minScale ||
        scale > maxScale ||
        !translateX.isFinite ||
        !translateY.isFinite ||
        translateX.abs() > maxCoordinate ||
        translateY.abs() > maxCoordinate ||
        strokes.length > maxStrokes ||
        pointCount > maxPoints) {
      throw const FormatException('草稿画布超出有效范围');
    }
    for (final stroke in strokes) {
      if (stroke.id.isEmpty ||
          stroke.id.length > 64 ||
          stroke.color != 'ink' ||
          !stroke.width.isFinite ||
          stroke.width < 0.5 ||
          stroke.width > 24 ||
          stroke.points.isEmpty) {
        throw const FormatException('草稿笔画超出有效范围');
      }
      for (final point in stroke.points) {
        if (!point.x.isFinite ||
            !point.y.isFinite ||
            point.x.abs() > maxCoordinate ||
            point.y.abs() > maxCoordinate) {
          throw const FormatException('草稿采样坐标超出有效范围');
        }
      }
    }
    final json = <String, dynamic>{
      'version': version,
      'scale': _rounded(scale, 4),
      'translateX': _rounded(translateX, 2),
      'translateY': _rounded(translateY, 2),
      'strokes': strokes.map((stroke) => stroke.toJson()).toList(),
    };
    _validateJsonSize(json);
    return json;
  }

  factory MathScratchpadDocument.fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('草稿文档必须为对象');
    }
    _validateJsonSize(raw);
    final version = raw['version'];
    if (version is! int || version != currentVersion) {
      throw const FormatException('不支持的草稿版本');
    }
    final scale = _finiteNumber(raw['scale'], 'scale');
    final translateX = _finiteNumber(raw['translateX'], 'translateX');
    final translateY = _finiteNumber(raw['translateY'], 'translateY');
    if (scale < minScale || scale > maxScale) {
      throw const FormatException('草稿缩放范围无效');
    }
    if (translateX.abs() > maxCoordinate || translateY.abs() > maxCoordinate) {
      throw const FormatException('草稿视口位置无效');
    }
    final rawStrokes = raw['strokes'];
    if (rawStrokes is! List<dynamic> || rawStrokes.length > maxStrokes) {
      throw const FormatException('草稿笔画数量无效');
    }
    final strokes = rawStrokes
        .map(MathScratchpadStroke.fromJson)
        .toList(growable: false);
    final doc = MathScratchpadDocument(
      version: version,
      strokes: strokes,
      scale: scale,
      translateX: translateX,
      translateY: translateY,
    );
    if (doc.pointCount > maxPoints) {
      throw const FormatException('草稿采样点数量超出限制');
    }
    return doc;
  }
}

class MathScratchpadStroke {
  MathScratchpadStroke({
    required this.id,
    required List<MathScratchpadPoint> points,
    this.color = 'ink',
    this.width = 3,
  }) : points = List.unmodifiable(points);

  final String id;
  final String color;
  final double width;
  final List<MathScratchpadPoint> points;

  Map<String, dynamic> toJson() => {
    'id': id,
    'color': color,
    'width': _rounded(width, 2),
    'points': points
        .map((point) => [_rounded(point.x, 2), _rounded(point.y, 2)])
        .toList(),
  };

  factory MathScratchpadStroke.fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('草稿笔画必须为对象');
    }
    final id = raw['id'];
    final color = raw['color'];
    final width = _finiteNumber(raw['width'], 'width');
    final rawPoints = raw['points'];
    if (id is! String || id.isEmpty || id.length > 64) {
      throw const FormatException('草稿笔画标识无效');
    }
    if (color != 'ink') throw const FormatException('草稿笔色无效');
    if (width < 0.5 || width > 24) throw const FormatException('笔宽无效');
    if (rawPoints is! List<dynamic> ||
        rawPoints.isEmpty ||
        rawPoints.length > MathScratchpadDocument.maxPoints) {
      throw const FormatException('草稿笔画采样点无效');
    }
    final points = rawPoints.map(MathScratchpadPoint.fromJson).toList();
    return MathScratchpadStroke(
      id: id,
      color: color as String,
      width: width,
      points: points,
    );
  }
}

class MathScratchpadPoint {
  const MathScratchpadPoint(this.x, this.y);

  final double x;
  final double y;

  factory MathScratchpadPoint.fromJson(Object? raw) {
    if (raw is! List<dynamic> || raw.length != 2) {
      throw const FormatException('草稿坐标无效');
    }
    final x = _finiteNumber(raw[0], 'x');
    final y = _finiteNumber(raw[1], 'y');
    if (x.abs() > MathScratchpadDocument.maxCoordinate ||
        y.abs() > MathScratchpadDocument.maxCoordinate) {
      throw const FormatException('草稿坐标超出范围');
    }
    return MathScratchpadPoint(x, y);
  }
}

double _finiteNumber(Object? value, String field) {
  if (value is! num || !value.toDouble().isFinite) {
    throw FormatException('草稿 $field 必须为有限数值');
  }
  return value.toDouble();
}

double _rounded(double value, int decimals) {
  final factor = decimals == 2 ? 100.0 : 10000.0;
  return (value * factor).roundToDouble() / factor;
}

void _validateJsonSize(Map<String, dynamic> value) {
  final int bytes;
  try {
    bytes = utf8.encode(jsonEncode(value)).length;
  } on Object {
    throw const FormatException('草稿数据格式无效');
  }
  if (bytes > MathScratchpadDocument.maxEncodedBytes) {
    throw const FormatException('草稿数据超出容量限制');
  }
}
