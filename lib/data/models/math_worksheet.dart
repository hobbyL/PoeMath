import 'dart:convert';

import 'package:hive/hive.dart';

/// 数学试卷的生命周期状态。
enum MathWorksheetStatus {
  draft,
  importing,
  reviewing,
  ready,
  archived;

  static MathWorksheetStatus fromId(Object? value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => MathWorksheetStatus.draft,
  );
}

/// 一份试卷的结构化索引。图片和题目分别保存在独立记录中，避免单个
/// Hive 值随着页数增长而变成不可控的大对象。
class MathWorksheet extends HiveObject {
  MathWorksheet({
    required this.id,
    required this.profileId,
    required this.title,
    DateTime? createdAt,
    DateTime? updatedAt,
    this.status = MathWorksheetStatus.draft,
    this.sourceType = 'photo',
  }) : createdAt = createdAt ?? DateTime.now(),
       updatedAt = updatedAt ?? createdAt ?? DateTime.now();

  String id;
  final String profileId;
  String title;
  final DateTime createdAt;
  DateTime updatedAt;
  MathWorksheetStatus status;
  String sourceType;

  Map<String, Object?> toJson() => {
    'id': id,
    'profileId': profileId,
    'title': title,
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt.toIso8601String(),
    'status': status.name,
    'sourceType': sourceType,
  };

  factory MathWorksheet.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final profileId = json['profileId'];
    final title = json['title'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 128 ||
        profileId is! String ||
        profileId.isEmpty ||
        profileId.length > 128 ||
        title is! String ||
        title.trim().isEmpty ||
        title.length > 300) {
      throw const FormatException('试卷基本信息无效');
    }
    DateTime parseDate(Object? value, String name) {
      if (value is! String) throw FormatException('$name 无效');
      final result = DateTime.tryParse(value);
      if (result == null) throw FormatException('$name 无效');
      return result;
    }

    return MathWorksheet(
      id: id,
      profileId: profileId,
      title: title,
      createdAt: parseDate(json['createdAt'], '创建时间'),
      updatedAt: parseDate(json['updatedAt'], '更新时间'),
      status: MathWorksheetStatus.fromId(json['status']),
      sourceType: json['sourceType'] as String? ?? 'photo',
    );
  }
}

class MathWorksheetAdapter extends TypeAdapter<MathWorksheet> {
  @override
  final int typeId = 23;

  @override
  MathWorksheet read(BinaryReader reader) {
    final count = reader.readByte();
    final fields = <int, dynamic>{
      for (var i = 0; i < count; i++) reader.readByte(): reader.read(),
    };
    return MathWorksheet(
      id: fields[0] as String,
      profileId: fields[1] as String,
      title: fields[2] as String,
      createdAt: fields[3] as DateTime,
      updatedAt: fields[4] as DateTime,
      status: MathWorksheetStatus.fromId(fields[5]),
      sourceType: fields[6] as String? ?? 'photo',
    );
  }

  @override
  void write(BinaryWriter writer, MathWorksheet obj) {
    writer
      ..writeByte(7)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.profileId)
      ..writeByte(2)
      ..write(obj.title)
      ..writeByte(3)
      ..write(obj.createdAt)
      ..writeByte(4)
      ..write(obj.updatedAt)
      ..writeByte(5)
      ..write(obj.status.name)
      ..writeByte(6)
      ..write(obj.sourceType);
  }
}

/// 单页状态。`recognizing` 在进程恢复时必须转换为 interrupted。
enum MathWorksheetPageStatus {
  pending,
  recognizing,
  completed,
  failed,
  interrupted;

  static MathWorksheetPageStatus fromId(Object? value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => MathWorksheetPageStatus.pending,
  );
}

class MathWorksheetPage extends HiveObject {
  MathWorksheetPage({
    required this.id,
    required this.profileId,
    required this.worksheetId,
    required this.position,
    required this.imageRelativePath,
    required this.imageBytes,
    required this.imageSha256,
    DateTime? updatedAt,
    this.status = MathWorksheetPageStatus.pending,
    this.errorMessage,
    this.ocrText = '',
    this.ocrBlocksJson = '[]',
    this.questionIdsJson = '[]',
    this.width,
    this.height,
  }) : updatedAt = updatedAt ?? DateTime.now();

  String id;
  final String profileId;
  final String worksheetId;
  int position;
  final String imageRelativePath;
  final int imageBytes;
  final String imageSha256;
  DateTime updatedAt;
  MathWorksheetPageStatus status;
  String? errorMessage;
  String ocrText;
  String ocrBlocksJson;
  String questionIdsJson;
  int? width;
  int? height;

  List<String> get questionIds => _stringList(questionIdsJson);

  static List<String> _stringList(String value) {
    final raw = jsonDecode(value);
    if (raw is! List) throw const FormatException('试卷题目索引无效');
    return raw.whereType<String>().toList(growable: false);
  }

  Map<String, Object?> toJson() => {
    'id': id,
    'profileId': profileId,
    'worksheetId': worksheetId,
    'position': position,
    'imageRelativePath': imageRelativePath,
    'imageBytes': imageBytes,
    'imageSha256': imageSha256,
    'updatedAt': updatedAt.toIso8601String(),
    'status': status.name,
    'errorMessage': errorMessage,
    'ocrText': ocrText,
    'ocrBlocksJson': ocrBlocksJson,
    'questionIdsJson': questionIdsJson,
    'width': width,
    'height': height,
  };

  factory MathWorksheetPage.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final profileId = json['profileId'];
    final worksheetId = json['worksheetId'];
    final path = json['imageRelativePath'];
    final sha = json['imageSha256'];
    final bytes = json['imageBytes'];
    if (id is! String ||
        id.isEmpty ||
        profileId is! String ||
        worksheetId is! String ||
        path is! String ||
        path.isEmpty ||
        sha is! String ||
        sha.length != 64 ||
        bytes is! int ||
        bytes <= 0) {
      throw const FormatException('试卷页面信息无效');
    }
    final updatedAt = DateTime.tryParse(json['updatedAt'] as String? ?? '');
    if (updatedAt == null) throw const FormatException('页面更新时间无效');
    final questionIdsJson = json['questionIdsJson'] as String? ?? '[]';
    _stringList(questionIdsJson);
    return MathWorksheetPage(
      id: id,
      profileId: profileId,
      worksheetId: worksheetId,
      position: (json['position'] as num?)?.toInt() ?? 0,
      imageRelativePath: path,
      imageBytes: bytes,
      imageSha256: sha,
      updatedAt: updatedAt,
      status: MathWorksheetPageStatus.fromId(json['status']),
      errorMessage: json['errorMessage'] as String?,
      ocrText: json['ocrText'] as String? ?? '',
      ocrBlocksJson: json['ocrBlocksJson'] as String? ?? '[]',
      questionIdsJson: questionIdsJson,
      width: (json['width'] as num?)?.toInt(),
      height: (json['height'] as num?)?.toInt(),
    );
  }
}

class MathWorksheetPageAdapter extends TypeAdapter<MathWorksheetPage> {
  @override
  final int typeId = 24;

  @override
  MathWorksheetPage read(BinaryReader reader) {
    final count = reader.readByte();
    final fields = <int, dynamic>{
      for (var i = 0; i < count; i++) reader.readByte(): reader.read(),
    };
    return MathWorksheetPage(
      id: fields[0] as String,
      profileId: fields[1] as String,
      worksheetId: fields[2] as String,
      position: fields[3] as int,
      imageRelativePath: fields[4] as String,
      imageBytes: fields[5] as int,
      imageSha256: fields[6] as String,
      updatedAt: fields[7] as DateTime,
      status: MathWorksheetPageStatus.fromId(fields[8]),
      errorMessage: fields[9] as String?,
      ocrText: fields[10] as String? ?? '',
      ocrBlocksJson: fields[11] as String? ?? '[]',
      questionIdsJson: fields[12] as String? ?? '[]',
      width: fields[13] as int?,
      height: fields[14] as int?,
    );
  }

  @override
  void write(BinaryWriter writer, MathWorksheetPage obj) {
    writer
      ..writeByte(15)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.profileId)
      ..writeByte(2)
      ..write(obj.worksheetId)
      ..writeByte(3)
      ..write(obj.position)
      ..writeByte(4)
      ..write(obj.imageRelativePath)
      ..writeByte(5)
      ..write(obj.imageBytes)
      ..writeByte(6)
      ..write(obj.imageSha256)
      ..writeByte(7)
      ..write(obj.updatedAt)
      ..writeByte(8)
      ..write(obj.status.name)
      ..writeByte(9)
      ..write(obj.errorMessage)
      ..writeByte(10)
      ..write(obj.ocrText)
      ..writeByte(11)
      ..write(obj.ocrBlocksJson)
      ..writeByte(12)
      ..write(obj.questionIdsJson)
      ..writeByte(13)
      ..write(obj.width)
      ..writeByte(14)
      ..write(obj.height);
  }
}

enum MathWorksheetQuestionType {
  calculation,
  choice,
  wordProblem,
  geometry,
  other;

  static MathWorksheetQuestionType fromId(Object? value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => MathWorksheetQuestionType.other,
  );
}

enum MathWorksheetReviewStatus {
  pending,
  questionConfirmed,
  answerConfirmed,
  manuallyCorrect,
  manuallyWrong,
  pendingManualReview;

  static MathWorksheetReviewStatus fromId(Object? value) => values.firstWhere(
    (item) => item.name == value,
    orElse: () => MathWorksheetReviewStatus.pending,
  );
}

class MathWorksheetQuestion extends HiveObject {
  MathWorksheetQuestion({
    required this.id,
    required this.profileId,
    required this.worksheetId,
    required this.pageId,
    required this.position,
    required this.originalText,
    DateTime? updatedAt,
    this.editedText,
    this.questionType = MathWorksheetQuestionType.other,
    this.answerText = '',
    this.answerConfirmed = false,
    this.reviewStatus = MathWorksheetReviewStatus.pending,
    this.childAnswer = '',
    this.drawingJson,
    this.sourceRectJson,
    this.isInMistakeBook = false,
  }) : updatedAt = updatedAt ?? DateTime.now();

  String id;
  final String profileId;
  final String worksheetId;
  final String pageId;
  int position;
  final String originalText;
  String? editedText;
  MathWorksheetQuestionType questionType;
  String answerText;
  bool answerConfirmed;
  MathWorksheetReviewStatus reviewStatus;
  String childAnswer;
  String? drawingJson;
  String? sourceRectJson;
  DateTime updatedAt;
  bool isInMistakeBook;

  String get displayText => editedText ?? originalText;
  bool get hasChildResponse {
    if (childAnswer.trim().isNotEmpty) return true;
    final encodedDrawing = drawingJson?.trim();
    if (encodedDrawing == null || encodedDrawing.isEmpty) return false;
    try {
      final document = jsonDecode(encodedDrawing);
      return document is Map<String, dynamic> &&
          document['strokes'] is List &&
          (document['strokes'] as List).isNotEmpty;
    } on FormatException {
      return false;
    }
  }

  bool get canAutoGrade =>
      answerConfirmed &&
      answerText.trim().isNotEmpty &&
      (questionType == MathWorksheetQuestionType.calculation ||
          questionType == MathWorksheetQuestionType.choice ||
          questionType == MathWorksheetQuestionType.wordProblem);

  Map<String, Object?> toJson() => {
    'id': id,
    'profileId': profileId,
    'worksheetId': worksheetId,
    'pageId': pageId,
    'position': position,
    'originalText': originalText,
    'editedText': editedText,
    'questionType': questionType.name,
    'answerText': answerText,
    'answerConfirmed': answerConfirmed,
    'reviewStatus': reviewStatus.name,
    'childAnswer': childAnswer,
    'drawingJson': drawingJson,
    'sourceRectJson': sourceRectJson,
    'updatedAt': updatedAt.toIso8601String(),
    'isInMistakeBook': isInMistakeBook,
  };

  factory MathWorksheetQuestion.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final profileId = json['profileId'];
    final worksheetId = json['worksheetId'];
    final pageId = json['pageId'];
    final originalText = json['originalText'];
    if (id is! String ||
        id.isEmpty ||
        profileId is! String ||
        worksheetId is! String ||
        pageId is! String ||
        originalText is! String) {
      throw const FormatException('试卷题目信息无效');
    }
    final updatedAt = DateTime.tryParse(json['updatedAt'] as String? ?? '');
    if (updatedAt == null) throw const FormatException('题目更新时间无效');
    return MathWorksheetQuestion(
      id: id,
      profileId: profileId,
      worksheetId: worksheetId,
      pageId: pageId,
      position: (json['position'] as num?)?.toInt() ?? 0,
      originalText: originalText,
      editedText: json['editedText'] as String?,
      questionType: MathWorksheetQuestionType.fromId(json['questionType']),
      answerText: json['answerText'] as String? ?? '',
      answerConfirmed: json['answerConfirmed'] as bool? ?? false,
      reviewStatus: MathWorksheetReviewStatus.fromId(json['reviewStatus']),
      childAnswer: json['childAnswer'] as String? ?? '',
      drawingJson: json['drawingJson'] as String?,
      sourceRectJson: json['sourceRectJson'] as String?,
      updatedAt: updatedAt,
      isInMistakeBook: json['isInMistakeBook'] as bool? ?? false,
    );
  }
}

class MathWorksheetQuestionAdapter extends TypeAdapter<MathWorksheetQuestion> {
  @override
  final int typeId = 25;

  @override
  MathWorksheetQuestion read(BinaryReader reader) {
    final count = reader.readByte();
    final fields = <int, dynamic>{
      for (var i = 0; i < count; i++) reader.readByte(): reader.read(),
    };
    return MathWorksheetQuestion(
      id: fields[0] as String,
      profileId: fields[1] as String,
      worksheetId: fields[2] as String,
      pageId: fields[3] as String,
      position: fields[4] as int,
      originalText: fields[5] as String,
      editedText: fields[6] as String?,
      questionType: MathWorksheetQuestionType.fromId(fields[7]),
      answerText: fields[8] as String? ?? '',
      answerConfirmed: fields[9] as bool? ?? false,
      reviewStatus: MathWorksheetReviewStatus.fromId(fields[10]),
      childAnswer: fields[11] as String? ?? '',
      drawingJson: fields[12] as String?,
      sourceRectJson: fields[13] as String?,
      updatedAt: fields[14] as DateTime,
      isInMistakeBook: fields[15] as bool? ?? false,
    );
  }

  @override
  void write(BinaryWriter writer, MathWorksheetQuestion obj) {
    writer
      ..writeByte(16)
      ..writeByte(0)
      ..write(obj.id)
      ..writeByte(1)
      ..write(obj.profileId)
      ..writeByte(2)
      ..write(obj.worksheetId)
      ..writeByte(3)
      ..write(obj.pageId)
      ..writeByte(4)
      ..write(obj.position)
      ..writeByte(5)
      ..write(obj.originalText)
      ..writeByte(6)
      ..write(obj.editedText)
      ..writeByte(7)
      ..write(obj.questionType.name)
      ..writeByte(8)
      ..write(obj.answerText)
      ..writeByte(9)
      ..write(obj.answerConfirmed)
      ..writeByte(10)
      ..write(obj.reviewStatus.name)
      ..writeByte(11)
      ..write(obj.childAnswer)
      ..writeByte(12)
      ..write(obj.drawingJson)
      ..writeByte(13)
      ..write(obj.sourceRectJson)
      ..writeByte(14)
      ..write(obj.updatedAt)
      ..writeByte(15)
      ..write(obj.isInMistakeBook);
  }
}
