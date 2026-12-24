import 'dart:convert';

import 'package:hive/hive.dart';
import 'package:poemath/core/services/backup/backup_content_validation.dart'
    as backup_content;
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/textbook_course.dart';

const String _textbookReadingPrefix = backup_content.textbookReadingPrefix;
const String _textbookRecognitionPrefix =
    backup_content.textbookRecognitionPrefix;
const String _textbookWritingPrefix = backup_content.textbookWritingPrefix;
const String _textbookExercisePrefix = backup_content.textbookExercisePrefix;
const String _textbookMathPrefix = backup_content.textbookMathPrefix;
const String _textbookEnglishPrefix = backup_content.textbookEnglishPrefix;

/// 教材进度的可迁移备份映射与 Hive 读写；每次调用读取当前 Box。
///
/// 主服务负责完整校验、版本兼容决策、授权和恢复事务。英语录音仅复用
/// 内容完全匹配的本机记录；失败补偿所需的本机原始快照仍由主服务保存。
class BackupTextbookTransfer {
  BackupTextbookTransfer._();

  static int englishVersion(Map<String, String> learning) =>
      learning.entries.any(
        (e) =>
            e.key.startsWith(_textbookEnglishPrefix) &&
            EnglishProgress.fromJson(jsonDecode(e.value)).version == 2,
      )
      ? 2
      : 1;

  static Map<String, String> exportLearning() => {
    ..._exportTextbookProgressValues(HiveBoxes.settings, const [
      _textbookReadingPrefix,
      _textbookRecognitionPrefix,
      _textbookWritingPrefix,
      _textbookExercisePrefix,
      _textbookMathPrefix,
    ]),
    for (final key in HiveBoxes.settings.keys.whereType<String>())
      if (key.startsWith(_textbookEnglishPrefix))
        key: jsonEncode(
          EnglishProgress.fromJson(
            jsonDecode(HiveBoxes.settings.get(key) as String),
          ).toJson(portable: true),
        ),
  };

  static Map<String, String> _exportTextbookProgressValues(
    Box<dynamic> box,
    List<String> prefixes,
  ) => {
    for (final key in box.keys)
      if (key is String &&
          prefixes.any(key.startsWith) &&
          box.get(key) is String)
        key: box.get(key) as String,
  };

  static Future<int> restoreLearning(
    Map<String, dynamic> data, {
    required bool replaceMath,
    required bool replaceEnglish,
  }) async {
    final settings = Map<String, String>.from(data);
    // 同机恢复保留完全相同文字记录的本机录音关联；备份本身不携带这些标识。
    for (final key
        in settings.keys
            .where((key) => key.startsWith(_textbookEnglishPrefix))
            .toList()) {
      final raw = HiveBoxes.settings.get(key);
      if (raw is! String) continue;
      try {
        final old = EnglishProgress.fromJson(jsonDecode(raw));
        final restored = EnglishProgress.fromJson(jsonDecode(settings[key]!));
        final attempts = restored.attempts.map((attempt) {
          final local = old.attempts
              .where((a) => a.id == attempt.id)
              .firstOrNull;
          return local != null &&
                  textbookContentDigest(local.toJson(portable: true)) ==
                      textbookContentDigest(attempt.toJson(portable: true))
              ? local
              : attempt;
        }).toList();
        settings[key] = jsonEncode({
          ...restored.toJson(),
          'attempts': attempts.map((a) => a.toJson()).toList(),
        });
      } on Object {
        /* 损坏的本机记录不能阻止有效备份恢复。 */
      }
    }
    final progressPrefixes = [
      _textbookReadingPrefix,
      _textbookRecognitionPrefix,
      _textbookWritingPrefix,
      _textbookExercisePrefix,
      if (replaceMath) _textbookMathPrefix,
      if (replaceEnglish) _textbookEnglishPrefix,
    ];
    final oldSettingsKeys = HiveBoxes.settings.keys
        .whereType<String>()
        .where((key) => progressPrefixes.any(key.startsWith))
        .toList();
    await HiveBoxes.settings.deleteAll(oldSettingsKeys);
    await HiveBoxes.settings.putAll(settings);
    return settings.length;
  }
}
