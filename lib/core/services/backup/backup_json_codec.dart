import 'dart:convert';

import 'package:poemath/core/services/backup/backup_content_validation.dart'
    as content;
import 'package:poemath/core/services/backup/backup_field_validation.dart'
    as fields;
import 'package:poemath/core/services/backup/backup_record_validation.dart'
    as records;
import 'package:poemath/core/services/cloud_usage_service.dart';
import 'package:poemath/core/services/picture_story_catalog_backup.dart';
import 'package:poemath/data/models/math_adventure_progress.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';

/// 备份明文 JSON 编码与完整结构校验；调用者负责存储、加解密和恢复事务。
class BackupJsonCodec {
  BackupJsonCodec._();

  static const int version = 1;

  /// 编码调用者组装的可序列化导出快照，保留原有缩进与字段顺序。
  static String encode(Map<String, dynamic> snapshot) =>
      const JsonEncoder.withIndent('  ').convert(snapshot);

  /// 只校验传入数据；题库节点转换为已验证对象，供恢复复用解码后的图片。
  /// 返回值可能含 PictureStoryCatalogBackup，不可直接作为 encode 的导出快照。
  static Map<String, dynamic> decodeAndValidate(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      throw const FormatException('无效的备份文件格式');
    }

    if (decoded is! Map<Object?, Object?>) {
      throw const FormatException('备份文件顶层必须是 JSON 对象');
    }

    final data = <String, dynamic>{};
    for (final entry in decoded.entries) {
      if (entry.key is! String) {
        throw const FormatException('备份文件包含无效的顶层键');
      }
      data[entry.key as String] = entry.value;
    }

    if (['format', 'kdf', 'ciphertext'].any(data.containsKey)) {
      throw const FormatException('请先验证并解密整包加密备份');
    }
    final version = data['version'];
    if (version != null && (version is! int || version < 0)) {
      throw const FormatException('备份文件版本号无效');
    }
    if (version is int && version > BackupJsonCodec.version) {
      throw FormatException('备份文件版本 ($version) 高于当前支持版本');
    }
    fields.validateOptionalDate(data, 'exportedAt', 'top-level');

    fields.validateList(data, 'poemProgress', records.validatePoemProgress);
    fields.validateList(data, 'poemFavorites', records.validatePoemFavorite);
    fields.validateList(
      data,
      'reviewSchedules',
      records.validateReviewSchedule,
    );
    fields.validateList(data, 'mathMistakes', records.validateMathMistake);
    fields.validateList(data, 'mathSessions', records.validateMathSession);
    final adventureKeys = <String>{};
    fields.validateList(data, 'mathAdventureProgress', (item, path) {
      final progress = MathAdventureProgress.fromJson(item);
      if (!adventureKeys.add(progress.key)) fields.invalidField(path, '探险路线重复');
    });
    fields.validateList(
      data,
      'formulaFavorites',
      records.validateFormulaFavorite,
    );
    fields.validateList(data, 'achievements', records.validateAchievement);
    fields.validateList(data, 'checkIns', records.validateCheckIn);
    fields.validateList(data, 'userStats', records.validateUserStats);
    fields.validateList(
      data,
      'challengeRecords',
      records.validateChallengeRecord,
    );
    fields.validateList(
      data,
      'learningActivities',
      records.validateLearningActivity,
    );
    content.validateTextbookLearning(data);
    content.validatePictureStoryPractice(data);
    fields.validateList(data, 'llmProblems', records.validateLlmProblem);
    content.validateAssistantData(data);
    records.validateUniqueLearningActivityIds(data);
    _validateActivitySettlements(data);
    _validateCloudUsage(data);
    if (data.containsKey(PictureStoryCatalogBackup.jsonKey)) {
      // 下游只消费已经验证的类型，图片不会重复解码分配。
      data[PictureStoryCatalogBackup.jsonKey] =
          PictureStoryCatalogBackup.fromJson(
            data[PictureStoryCatalogBackup.jsonKey],
          );
    }

    if (data.containsKey('settings')) {
      final settings = data['settings'];
      if (settings is! Map<Object?, Object?>) {
        fields.invalidField('settings', '必须是 JSON 对象');
      }
      fields.validateJsonObject(settings, 'settings');
    }

    if (data.containsKey('credentials')) {
      final credentials = data['credentials'];
      if (credentials is! Map<Object?, Object?>) {
        fields.invalidField('credentials', '必须是 JSON 对象');
      }
    }

    return data;
  }

  /// 探测备份 JSON 是否含 `credentials` 节（决定导入/下载前是否弹口令框）。
  static bool jsonHasCredentials(String jsonString) {
    try {
      final decoded = jsonDecode(jsonString);
      return decoded is Map && decoded.containsKey('credentials');
    } on FormatException {
      return false;
    }
  }

  /// 读取备份顶层 `exportedAt`（导出时刻），供跨设备冲突检测比对。
  ///
  /// 返回 null 表示**无法判定**：JSON 非法、顶层不是对象、字段缺失或不是
  /// 合法 ISO 字符串。老版本备份没有该字段，旧备份与新备份混用时也会落到
  /// null —— 调用方应把 null 当作「无时间线可比」，**不得**据此判定冲突，
  /// 否则换机首次恢复会被无谓拦截。
  static DateTime? exportedAt(String jsonString) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonString);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final value = decoded['exportedAt'];
    if (value is! String) return null;
    return DateTime.tryParse(value);
  }

  static void _validateActivitySettlements(Map<String, dynamic> data) {
    if (!data.containsKey('activitySettlements')) return;
    final value = data['activitySettlements'];
    if (value is! List<Object?>) {
      fields.invalidField('activitySettlements', '必须是 JSON 数组');
    }

    final keys = <String>{};
    for (var index = 0; index < value.length; index++) {
      final key = value[index];
      if (key is! String || !ActivitySettlementLedger.isSettlementKey(key)) {
        fields.invalidField('activitySettlements[$index]', '不是有效的活动结算标记');
      }
      if (!keys.add(key)) {
        fields.invalidField('activitySettlements[$index]', '活动结算标记重复');
      }
    }
  }

  /// 云用量计数节：`{ "cloud_usage:YYYY-MM-DD:<kind>": 次数 }`。
  ///
  /// 非法条目在这里就拒掉（而不是恢复时静默跳过），因为它是**数字**契约：
  /// 负数或非整数说明备份被改过，此时拒绝整份备份比带着坏数据恢复更安全。
  static void _validateCloudUsage(Map<String, dynamic> data) {
    if (!data.containsKey('cloudUsage')) return;
    final value = data['cloudUsage'];
    if (value is! Map<String, dynamic>) {
      fields.invalidField('cloudUsage', '必须是 JSON 对象');
    }
    for (final entry in value.entries) {
      final key = entry.key;
      if (!key.startsWith('cloud_usage:')) {
        fields.invalidField('cloudUsage.$key', '不是有效的云用量键');
      }
      final count = entry.value;
      if (count is! int || count < 0) {
        fields.invalidField('cloudUsage.$key', '次数必须是非负整数');
      }
      final parts = key.split(':');
      if (parts.length != 3 || DateTime.tryParse(parts[1]) == null) {
        fields.invalidField('cloudUsage.$key', '日期段不是有效的 YYYY-MM-DD');
      }
      if (!CloudUsageKind.values.any((kind) => kind.key == parts[2])) {
        fields.invalidField('cloudUsage.$key', '不是受支持的用量类别');
      }
    }
  }
}
