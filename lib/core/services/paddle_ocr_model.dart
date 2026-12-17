/// 百度 AI Studio 异步 OCR 接口的 model 参数。
/// https://ai.baidu.com/ai-doc/AISTUDIO/fml7mozw5
enum PaddleOcrModel {
  vl18('PaddleOCR-VL-1.8'),
  vl16('PaddleOCR-VL-1.6'),
  vl15('PaddleOCR-VL-1.5'),
  vl('PaddleOCR-VL'),
  ppOcrV5('PP-OCRv5'),
  ppStructureV4('PP-StructureV4'),
  ppStructureV3('PP-StructureV3');

  const PaddleOcrModel(this.id);

  final String id;

  static const defaultModel = vl18;

  bool get isVisionLanguage => switch (this) {
    vl18 || vl16 || vl15 || vl => true,
    ppOcrV5 || ppStructureV4 || ppStructureV3 => false,
  };

  static PaddleOcrModel fromId(Object? id) =>
      values.firstWhere((model) => model.id == id, orElse: () => defaultModel);
}
