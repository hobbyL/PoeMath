// lib/core/services/backup_service.dart
//
// 层级：core/services
// 职责：数据备份与恢复服务。
//       导出所有用户动态数据为 JSON，或从 JSON 恢复。
//       静态数据（诗词、作者、公式）由 asset 加载，不参与备份。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:poemath/core/services/backup/backup_content_validation.dart'
    as backup_content;
import 'package:poemath/core/services/backup/backup_json_codec.dart';
import 'package:poemath/core/services/backup/backup_endpoint_inspector.dart';
import 'package:poemath/core/services/backup/backup_credential_transfer.dart';
import 'package:poemath/core/services/backup/backup_record_transfer.dart';
import 'package:poemath/core/services/backup/backup_textbook_transfer.dart';
import 'package:poemath/core/services/backup/backup_picture_story_transfer.dart';
import 'package:poemath/core/services/backup/backup_settings_policy.dart';
import 'package:poemath/core/services/backup_payload_cipher.dart';
import 'package:poemath/core/services/math_worksheet_archive_service.dart';
import 'package:poemath/core/services/cache_activity.dart';
import 'package:poemath/core/services/credential_configuration_access.dart';
import 'package:poemath/data/poem_identity.dart';
import 'package:poemath/data/hive/migrations/poem_identity_migration.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/assistant_conversation.dart';
import 'package:poemath/data/models/assistant_message.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/models/math_adventure_progress.dart';
import 'package:poemath/data/models/math_mistake.dart';
import 'package:poemath/data/repositories/today_plan_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/picture_story_catalog_backup.dart';
import 'package:poemath/core/services/picture_story_image_service.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';

export 'package:poemath/core/services/backup/backup_endpoint_inspector.dart'
    show LlmEndpointChange, LlmEndpointChangeSet;
export 'package:poemath/core/services/backup/backup_credential_transfer.dart'
    show BackupCredentialExportException;

/// 备份数据版本号，用于兼容性检查。
const int _backupVersion = BackupJsonCodec.version;

const String _textbookMathPrefix = backup_content.textbookMathPrefix;
const String _textbookEnglishPrefix = backup_content.textbookEnglishPrefix;

/// 导出、恢复和回滚共用的设置键及类型，由设置迁移策略维护。
const Map<String, String> _settingsValueType = BackupSettingsPolicy.valueTypes;

class BackupService {
  BackupService({
    SecureCredentialStore? secureStore,
    PictureStoryImageService? pictureStoryImages,
    this._pictureStoryRepository,
    MathWorksheetArchiveService? worksheetArchive,
  }) : _credentialTransfer = BackupCredentialTransfer(
         secureStore ?? SecureCredentialStore(),
       ),
       _pictureStoryImages =
           pictureStoryImages ?? PictureStoryImageService.instance,
       _worksheetArchive = worksheetArchive ?? MathWorksheetArchiveService();

  final BackupCredentialTransfer _credentialTransfer;
  final PictureStoryImageService _pictureStoryImages;
  final MathWorksheetArchiveService _worksheetArchive;
  final PictureStoryRepository? _pictureStoryRepository;

  // BackupService 可在 Hive 初始化前构造，仓储要等操作开始时再读取 boxes。
  PictureStoryRepository get _pictureStories =>
      _pictureStoryRepository ??
      PictureStoryRepository(images: _pictureStoryImages);

  /// 只读预览复用与提交相同的完整校验；固定原始内容，提交时不重读文件。
  BackupPreview inspectJson(String jsonString) {
    final data = BackupJsonCodec.decodeAndValidate(jsonString);
    final pictureStories =
        data[PictureStoryCatalogBackup.jsonKey] as PictureStoryCatalogBackup?;
    const labels = <String, String>{
      'poemProgress': '诗词进度',
      'poemFavorites': '诗词收藏',
      'reviewSchedules': '复习计划',
      'mathMistakes': '错题',
      'mathSessions': '数学练习',
      'mathAdventureProgress': '数学探险路线',
      'formulaFavorites': '公式收藏',
      'achievements': '成就',
      'checkIns': '每日记录',
      'userStats': '用户统计',
      'challengeRecords': '挑战记录',
      'learningActivities': '学习活动',
      'llmProblems': '应用题',
      'conversations': '助手会话',
      'messages': '助手消息',
      'pictureStoryPractice': '看图表达记录',
    };
    final textbookLearning = data['textbookLearning'];
    return BackupPreview(
      json: jsonString,
      exportedAt: exportedAt(jsonString),
      counts: Map.unmodifiable({
        for (final entry in labels.entries)
          entry.value: switch (data[entry.key]) {
            // 云用量是对象（日期桶 → 次数），其余都是数组。
            final Map<dynamic, dynamic> map => map.length,
            final List<dynamic> list => list.length,
            _ => 0,
          },
        if (textbookLearning is Map<String, dynamic>)
          '教材学习进度': _textbookLearningCount(textbookLearning),
        if (pictureStories != null) ...{
          '看图说话题目': pictureStories.promptCount,
          '题目图片': pictureStories.images.length,
          if (pictureStories.catalog.deletedIds.isNotEmpty)
            '已删除题目': pictureStories.catalog.deletedIds.length,
        },
      }),
      hasCredentials: data.containsKey('credentials'),
      endpointChanges: detectLlmEndpointChanges(jsonString),
    );
  }

  Future<void> validateRestoreCredentials(
    BackupPreview preview, {
    String? passphrase,
  }) async {
    final normalized = passphrase?.trim() ?? '';
    if (!preview.hasCredentials || normalized.isEmpty) return;
    final data = BackupJsonCodec.decodeAndValidate(preview.json);
    await BackupCredentialTransfer.decodeAndValidate(
      data['credentials'] as Map<String, dynamic>,
      normalized,
    );
  }

  /// 按同步清单导出可迁移的用户数据为 JSON 字符串。
  ///
  /// [passphrase] 非空且安全存储中存在凭据时，凭据以
  /// PBKDF2 + AES-256-GCM 加密写入 `credentials` 节；否则省略该节。
  ///
  /// 口令非空但读取凭据失败时抛 [BackupCredentialExportException]，
  /// **不再**静默产出缺凭据的备份（见该类文档）。
  Future<String> exportToJson({
    String? passphrase,
    bool encryptPayload = false,
    bool includeCredentials = true,
  }) => PictureStoryRepository.exclusive(
    () => CredentialConfigurationAccess.exclusive(
      () => _exportToJson(
        passphrase: passphrase,
        encryptPayload: encryptPayload,
        includeCredentials: includeCredentials,
      ),
    ),
  );

  /// 导出 ZIP 归档。归档内含原有 JSON 备份和数学练习卷原图、题目、作答草稿。
  Future<Uint8List> exportToArchive({
    String? passphrase,
    bool encryptPayload = false,
    bool includeCredentials = true,
  }) async {
    final json = await exportToJson(
      passphrase: passphrase,
      encryptPayload: encryptPayload,
      includeCredentials: includeCredentials,
    );
    return _worksheetArchive.exportArchive(
      backupJson: json,
      passphrase: encryptPayload ? passphrase : null,
    );
  }

  Future<File> exportToArchiveFile({
    String? passphrase,
    bool encryptPayload = false,
    bool includeCredentials = true,
  }) async {
    final json = await exportToJson(
      passphrase: passphrase,
      encryptPayload: encryptPayload,
      includeCredentials: includeCredentials,
    );
    return _worksheetArchive.exportArchiveToFile(
      backupJson: json,
      passphrase: encryptPayload ? passphrase : null,
    );
  }

  Future<String> readArchiveBackupJson(Uint8List bytes) =>
      _worksheetArchive.readBackupJson(bytes);

  Future<String> readArchiveBackupJsonFile(String filePath) =>
      _worksheetArchive.readBackupJsonFile(filePath);

  Future<void> validateArchive(Uint8List bytes, {String? archivePassphrase}) =>
      _worksheetArchive.validateArchive(bytes, passphrase: archivePassphrase);

  Future<void> validateArchiveFile(
    String filePath, {
    String? archivePassphrase,
  }) => _worksheetArchive.validateArchiveFile(
    filePath,
    passphrase: archivePassphrase,
  );

  Future<int> restoreFromArchive(
    Uint8List bytes, {
    String? passphrase,
    String? archivePassphrase,
    String? backupJsonOverride,
  }) async {
    final json = backupJsonOverride ?? await readArchiveBackupJson(bytes);
    await validateArchive(bytes, archivePassphrase: archivePassphrase);
    return _restoreArchiveContent(
      json: json,
      passphrase: passphrase,
      importWorksheets: (ids) => _worksheetArchive.importArchive(
        bytes,
        passphrase: archivePassphrase,
        importedWorksheetIds: ids,
      ),
    );
  }

  Future<int> restoreFromArchiveFile(
    String filePath, {
    String? passphrase,
    String? archivePassphrase,
    String? backupJsonOverride,
  }) async {
    final json =
        backupJsonOverride ?? await readArchiveBackupJsonFile(filePath);
    await validateArchiveFile(filePath, archivePassphrase: archivePassphrase);
    return _restoreArchiveContent(
      json: json,
      passphrase: passphrase,
      importWorksheets: (ids) => _worksheetArchive.importArchiveFile(
        filePath,
        passphrase: archivePassphrase,
        importedWorksheetIds: ids,
      ),
    );
  }

  Future<int> _restoreArchiveContent({
    required String json,
    required String? passphrase,
    required Future<int> Function(List<String> importedWorksheetIds)
    importWorksheets,
  }) async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    authorize();
    final payload = isEncryptedBackup(json)
        ? await decryptBackupPayload(json, passphrase: passphrase)
        : json;
    final preview = inspectJson(payload);
    await validateRestoreCredentials(preview, passphrase: passphrase);

    authorize();
    final oldWorksheets = await _worksheetArchive
        .removeCurrentProfileWorksheetsKeepImages();
    final importedWorksheets = <String>[];
    try {
      authorize();
      final worksheetCount = await importWorksheets(importedWorksheets);
      authorize();
      final count = await restoreFromJson(
        payload,
        passphrase: passphrase,
        includesWorksheetArchive: true,
      );
      final orphanedImages = await _worksheetArchive.deleteSnapshotImages(
        oldWorksheets,
      );
      if (orphanedImages.isNotEmpty) {
        AppLogger.w(
          '归档恢复成功，旧试卷图片清理失败 ${orphanedImages.length} 项',
          tag: 'Backup',
        );
      }
      return count + worksheetCount;
    } on Object catch (error, stackTrace) {
      final rollbackErrors = <Object>[];
      try {
        await _worksheetArchive.deleteImportedWorksheets(importedWorksheets);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        await _worksheetArchive.restoreProfileWorksheets(oldWorksheets);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      if (rollbackErrors.isNotEmpty) {
        throw BackupRestoreException(
          '归档恢复失败，且试卷数据回滚失败',
          cause: error,
          rollbackError: rollbackErrors,
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<String> _exportToJson({
    String? passphrase,
    bool encryptPayload = false,
    bool includeCredentials = true,
    bool includePictureStoryCatalog = true,
  }) async {
    final learning = BackupTextbookTransfer.exportLearning();
    final data = <String, dynamic>{
      'version': _backupVersion,
      'exportedAt': DateTime.now().toIso8601String(),
      'poemProgress': BackupRecordTransfer.exportPoemProgress(),
      'poemFavorites': BackupRecordTransfer.exportPoemFavorites(),
      'reviewSchedules': BackupRecordTransfer.exportReviewSchedules(),
      'mathMistakes': BackupRecordTransfer.exportMathMistakes(),
      'mathSessions': BackupRecordTransfer.exportMathSessions(),
      'mathAdventureProgress': [
        for (final progress in HiveBoxes.mathAdventureProgress.values)
          progress.toJson(),
      ],
      'formulaFavorites': BackupRecordTransfer.exportFormulaFavorites(),
      'achievements': BackupRecordTransfer.exportAchievements(),
      'checkIns': BackupRecordTransfer.exportCheckIns(),
      'userStats': BackupRecordTransfer.exportUserStats(),
      'challengeRecords': BackupRecordTransfer.exportChallengeRecords(),
      'learningActivities': BackupRecordTransfer.exportLearningActivities(),
      'textbookLearning': learning,
      'mathTextbookProgressVersion': 1,
      'englishProgressVersion': BackupTextbookTransfer.englishVersion(learning),
      'pictureStoryPractice': BackupPictureStoryTransfer.exportPractice(),
      'llmProblems': BackupRecordTransfer.exportLlmProblems(),
      'conversations': [
        for (final c in HiveBoxes.conversations.values)
          {
            'id': c.id,
            'profileId': c.profileId,
            'title': c.title,
            'createdAt': c.createdAt.toIso8601String(),
            'updatedAt': c.updatedAt.toIso8601String(),
            'contextBaseIndex': c.contextBaseIndex,
          },
      ],
      'messages': [
        for (final m in HiveBoxes.messages.values)
          {
            'id': m.id,
            'profileId': m.profileId,
            'conversationId': m.conversationId,
            'role': m.role.name,
            'content': m.content,
            'createdAt': m.createdAt.toIso8601String(),
            'toolName': m.toolName,
            'toolCallId': m.toolCallId,
          },
      ],
      'activitySettlements': ActivitySettlementLedger.completedKeys,
      'settings': _exportSettings(),
    };
    final credentials = includeCredentials
        ? await _credentialTransfer.exportCredentials(passphrase)
        : null;
    if (credentials != null) {
      data['credentials'] = credentials;
    }
    if (includePictureStoryCatalog) {
      data[PictureStoryCatalogBackup.jsonKey] =
          await PictureStoryCatalogBackup.export(
            repository: _pictureStories,
            images: _pictureStoryImages,
          );
    }
    final json = BackupJsonCodec.encode(data);
    return encryptPayload
        ? encryptBackupPayload(json, passphrase: passphrase)
        : json;
  }

  /// 探测凭据节；实际结构与口令验证在恢复前完成。
  static bool jsonHasCredentials(String jsonString) =>
      BackupJsonCodec.jsonHasCredentials(jsonString);

  /// 导出时刻无法判定时返回 null，保持旧备份的同步兼容语义。
  static DateTime? exportedAt(String jsonString) =>
      BackupJsonCodec.exportedAt(jsonString);

  /// 比对备份与本机的 LLM 端点差异，供恢复前确认框展示（P1 补偿控制）。
  ///
  /// 返回 null 表示**无法判定或无需确认**：JSON 非法、无 `settings` 节、
  /// 备份既无 `llm_providers` 也无 `llm_base_url`、厂商列表结构损坏或为空
  /// 且无 legacy 端点。调用方应把 null 与 `isEmpty` 一样对待 —— 直接继续
  /// 恢复，不弹框（不因预检失败阻断恢复）。
  ///
  /// 只有 `added` / `changed` 触发弹框；`removed`（本机有、备份无）不构成
  /// 外泄风险，仅为信息性字段。
  ///
  /// **必须同时覆盖 legacy 端点**：备份可以只带 `llm_base_url`
  /// （旧版本导出的单配置备份），此时若不比对即返回 null，攻击者只需给出
  /// `{'settings': {'llm_base_url': 'https://attacker.example.net'}}` 就能
  /// 绕过确认闸门 —— `SettingsRepository._doMigrateLegacyLlmConfig` 会在
  /// `llm_providers` 为空且 `llm_base_url` 非空时把它**升格为生效配置**并
  /// 关联本机 Key，构成完整的凭据外泄链路。
  static LlmEndpointChangeSet? detectLlmEndpointChanges(String jsonString) =>
      BackupEndpointInspector.detectChanges(jsonString);

  /// 从 JSON 字符串恢复数据。
  ///
  /// 返回恢复的记录总数。
  /// 如果版本不兼容，抛出 [FormatException]。
  /// 备份含 `credentials` 节时：口令留空跳过凭据、口令错误在写入前
  /// 抛 [FormatException]，均不影响其余数据；口令正确则在末尾把凭据
  /// 写入安全存储。
  /// 恢复失败时分别补偿 Hive 数据、设置键的存在状态及已写入凭据。
  /// 补偿失败会通过 [BackupRestoreException.rollbackFailed] 显式报告。
  Future<int> restoreFromJson(
    String jsonString, {
    String? passphrase,
    bool includesWorksheetArchive = false,
  }) async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    return PracticeDraftRepository.whileRestoring(
      () => PictureStoryRepository.exclusive(
        () => CredentialConfigurationAccess.exclusive(
          () => _restoreFromJson(
            jsonString,
            passphrase: passphrase,
            includesWorksheetArchive: includesWorksheetArchive,
            authorize: authorize,
          ),
        ),
      ),
    );
  }

  Future<int> _restoreFromJson(
    String jsonString, {
    String? passphrase,
    required bool includesWorksheetArchive,
    required void Function() authorize,
  }) async {
    authorize();
    if (isEncryptedBackup(jsonString)) {
      jsonString = await decryptBackupPayload(
        jsonString,
        passphrase: passphrase,
      );
    }
    final data = BackupJsonCodec.decodeAndValidate(jsonString);
    final pictureStories =
        data[PictureStoryCatalogBackup.jsonKey] as PictureStoryCatalogBackup?;
    final pictureRepository = _pictureStories;

    // 凭据解密在快照与任何写入之前完成：口令错误时数据零变更。
    Map<String, String>? plainCredentials;
    if (data.containsKey('credentials')) {
      final normalized = passphrase?.trim() ?? '';
      if (normalized.isNotEmpty) {
        plainCredentials = await BackupCredentialTransfer.decodeAndValidate(
          data['credentials'] as Map<String, dynamic>,
          normalized,
        );
        _credentialTransfer.validateLegacyLlmAssociation(
          data,
          plainCredentials,
          acceptedSettings: _acceptedSettings,
        );
      }
    }

    authorize();
    // 恢复前先快照当前数据（不含凭据节），失败时用于回滚
    // 题库补偿保留原始键和值，不能依赖旧图片可读或目录 JSON 有效。
    final snapshot = await _exportToJson(includePictureStoryCatalog: false);
    // 可携带的备份省略录音 ID；事务补偿另存本机原值，避免失败恢复断开录音关联。
    final englishLocalSnapshot = <String, dynamic>{
      for (final key in HiveBoxes.settings.keys.whereType<String>())
        if (key.startsWith(_textbookEnglishPrefix))
          key: HiveBoxes.settings.get(key),
    };
    final picturePracticeSnapshot = <dynamic, PictureStoryPracticeRecord>{
      for (final key in HiveBoxes.pictureStoryPractice.keys)
        if (HiveBoxes.pictureStoryPractice.get(key) case final record?)
          key: record.copy(),
    };
    final pictureSnapshot = pictureRepository.storageSnapshot();
    final settingsSnapshot = <String, dynamic>{
      for (final key in _settingsValueType.keys)
        if (HiveBoxes.settings.containsKey(key))
          key: HiveBoxes.settings.get(key),
    };
    final credentialUndo = <Future<void> Function()>[];
    final hadDraftEpoch = HiveBoxes.meta.containsKey('practice_draft_epoch');
    final oldDraftEpoch =
        HiveBoxes.meta.get('practice_draft_epoch', defaultValue: 0) as int;
    final preparedImages = pictureStories == null
        ? null
        : await _pictureStoryImages.prepareImages(pictureStories.images);
    var startedRestore = false;

    try {
      authorize();
      await preparedImages?.publish();
      startedRestore = true;
      // 先持久失效代次；若无法落盘则整次恢复失败，主体不会先被替换。
      await HiveBoxes.meta.put('practice_draft_epoch', oldDraftEpoch + 1);
      if (pictureStories != null) {
        await pictureRepository.replaceCatalogForRestore(
          pictureStories.catalog,
          pictureStories.enabledByProfile,
        );
      }
      final count = await _doRestore(
        data,
        preserveWorksheetSources: !includesWorksheetArchive,
      );
      if (plainCredentials != null) {
        await _credentialTransfer.restoreCredentials(
          plainCredentials,
          undo: credentialUndo,
        );
      }
      // 主体成功后再使本机缓存失效。清理故障不能把数据回滚成半套草稿。
      try {
        await PracticeDraftRepository.clearAll(advanceEpoch: false);
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '学习数据已恢复，练习缓存失效失败',
          tag: 'Backup',
          error: error,
          stackTrace: stackTrace,
        );
      }
      try {
        await TodayPlanRepository.clearForRestore();
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '学习数据已恢复，今日计划缓存清理失败',
          tag: 'Backup',
          error: error,
          stackTrace: stackTrace,
        );
      }
      return count + (pictureStories?.promptCount ?? 0);
    } on Object catch (error, stackTrace) {
      // 图片发布或授权检查失败时可见数据尚未变化，无需重写原有数据。
      if (!startedRestore) Error.throwWithStackTrace(error, stackTrace);
      // 恢复失败，回滚到快照
      final rollbackErrors = <Object>[];
      try {
        if (hadDraftEpoch) {
          await HiveBoxes.meta.put('practice_draft_epoch', oldDraftEpoch);
        } else {
          await HiveBoxes.meta.delete('practice_draft_epoch');
        }
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        final rollback = BackupJsonCodec.decodeAndValidate(snapshot);
        await _doRestore(rollback, canonicalize: false);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        final englishKeys = HiveBoxes.settings.keys
            .whereType<String>()
            .where((key) => key.startsWith(_textbookEnglishPrefix))
            .toList();
        await HiveBoxes.settings.deleteAll(englishKeys);
        await HiveBoxes.settings.putAll(englishLocalSnapshot);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      try {
        await HiveBoxes.pictureStoryPractice.clear();
        for (final entry in picturePracticeSnapshot.entries) {
          await HiveBoxes.pictureStoryPractice.put(entry.key, entry.value);
        }
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      // Hive 数据恢复失败也继续补偿设置和凭据；各存储独立尽力回滚。
      try {
        for (final key in _settingsValueType.keys) {
          if (!settingsSnapshot.containsKey(key)) {
            await HiveBoxes.settings.delete(key);
          }
        }
        await HiveBoxes.settings.putAll(settingsSnapshot);
      } on Object catch (rollbackError) {
        rollbackErrors.add(rollbackError);
      }
      if (pictureStories != null) {
        try {
          await pictureRepository.restoreStorageSnapshot(pictureSnapshot);
        } on Object catch (rollbackError) {
          rollbackErrors.add(rollbackError);
        }
      }
      for (final undo in credentialUndo.reversed) {
        try {
          await undo();
        } on Object catch (rollbackError) {
          rollbackErrors.add(rollbackError);
        }
      }
      if (rollbackErrors.isNotEmpty) {
        throw BackupRestoreException(
          '恢复失败，且回滚失败，请检查数据完整性',
          cause: error,
          rollbackError: rollbackErrors,
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      try {
        await preparedImages?.discard();
      } on Object catch (error, stackTrace) {
        AppLogger.e(
          '题库恢复临时图片清理失败',
          tag: 'Backup',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  /// 执行实际的数据恢复，返回记录总数。
  Future<int> _doRestore(
    Map<String, dynamic> data, {
    bool canonicalize = true,
    bool preserveWorksheetSources = false,
  }) async {
    var count = 0;
    final hasAliases =
        canonicalize &&
        (data['poemProgress'] as List? ?? []).any(
          (m) => PoemIdentity.aliases.containsKey((m as Map)['poemId']),
        );

    if (canonicalize) {
      data = Map<String, dynamic>.from(data);
      if (preserveWorksheetSources && !data.containsKey('worksheets')) {
        data['mathMistakes'] = _mergeLocalWorksheetMistakes(
          data['mathMistakes'] as List<dynamic>? ?? const [],
        );
      }
      for (final entry in {
        'poemProgress': 'progress',
        'poemFavorites': 'favorite',
        'reviewSchedules': 'review',
      }.entries) {
        data[entry.key] = PoemIdentity.merge(
          entry.value,
          data[entry.key] as List? ?? [],
        );
      }
    }

    count += await BackupRecordTransfer.restorePoemProgress(
      data['poemProgress'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restorePoemFavorites(
      data['poemFavorites'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreReviewSchedules(
      data['reviewSchedules'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreMathMistakes(
      data['mathMistakes'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreMathSessions(
      data['mathSessions'] as List<dynamic>? ?? [],
    );
    if (data.containsKey('mathAdventureProgress')) {
      final progress = (data['mathAdventureProgress'] as List<dynamic>)
          .map(
            (item) =>
                MathAdventureProgress.fromJson(item as Map<String, dynamic>),
          )
          .toList();
      await HiveBoxes.mathAdventureProgress.clear();
      await HiveBoxes.mathAdventureProgress.putAll({
        for (final p in progress) p.key: p,
      });
      count += progress.length;
    }
    count += await BackupRecordTransfer.restoreFormulaFavorites(
      data['formulaFavorites'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreAchievements(
      data['achievements'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreCheckIns(
      data['checkIns'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreUserStats(
      data['userStats'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreChallengeRecords(
      data['challengeRecords'] as List<dynamic>? ?? [],
    );
    count += await BackupRecordTransfer.restoreLearningActivities(
      data['learningActivities'] as List<dynamic>? ?? [],
      canonicalize: canonicalize,
    );
    if (data.containsKey('textbookLearning')) {
      count += await BackupTextbookTransfer.restoreLearning(
        data['textbookLearning'] as Map<String, dynamic>,
        replaceMath:
            data['mathTextbookProgressVersion'] == 1 ||
            (data['textbookLearning'] as Map<String, dynamic>).keys.any(
              (key) => key.startsWith(_textbookMathPrefix),
            ),
        replaceEnglish:
            [1, 2].contains(data['englishProgressVersion']) ||
            (data['textbookLearning'] as Map<String, dynamic>).keys.any(
              (key) => key.startsWith(_textbookEnglishPrefix),
            ),
      );
    }
    if (data.containsKey('pictureStoryPractice')) {
      count += await BackupPictureStoryTransfer.restorePractice(data);
    }
    count += await BackupRecordTransfer.restoreLlmProblems(
      data['llmProblems'] as List<dynamic>? ?? [],
    );
    // 旧备份未覆盖聊天数据，不能因恢复旧文件清掉本机新增会话。
    if (data.containsKey('conversations')) {
      await HiveBoxes.messages.clear();
      await HiveBoxes.conversations.clear();
      for (final m
          in (data['conversations'] as List).cast<Map<String, dynamic>>()) {
        final c = Conversation(
          id: m['id'] as String,
          profileId: m['profileId'] as String,
          title: m['title'] as String,
          createdAt: DateTime.parse(m['createdAt'] as String),
          updatedAt: DateTime.parse(m['updatedAt'] as String),
          contextBaseIndex: m['contextBaseIndex'] as int? ?? 0,
        );
        await HiveBoxes.conversations.put('${c.profileId}_${c.id}', c);
        count++;
      }
      for (final m in (data['messages'] as List).cast<Map<String, dynamic>>()) {
        final message = Message(
          id: m['id'] as String,
          profileId: m['profileId'] as String,
          conversationId: m['conversationId'] as String,
          role: MessageRole.values.byName(m['role'] as String),
          content: m['content'] as String,
          createdAt: DateTime.parse(m['createdAt'] as String),
          toolName: m['toolName'] as String?,
          toolCallId: m['toolCallId'] as String?,
        );
        await HiveBoxes.messages.put(
          '${message.profileId}_${message.id}',
          message,
        );
        count++;
      }
    }
    if (data.containsKey('activitySettlements')) {
      await ActivitySettlementLedger.replaceCompletedKeys(
        (data['activitySettlements'] as List<dynamic>).cast<String>(),
      );
    }
    // 云用量是本机消耗；包括旧备份在内均不导入或回滚它。
    if (data.containsKey('settings')) {
      await _restoreSettings(data['settings'] as Map<String, dynamic>);
    }

    if (hasAliases) await PoemIdentityMigration.refreshCounts();
    return count;
  }

  List<Map<String, dynamic>> _mergeLocalWorksheetMistakes(
    List<dynamic> incoming,
  ) {
    final rows = <Map<String, dynamic>>[
      for (final item in incoming) Map<String, dynamic>.from(item as Map),
    ];
    final rowIndexes = <String, int>{
      for (var index = 0; index < rows.length; index++)
        _mistakeKey(
          rows[index]['profileId'] as String,
          rows[index]['id'] as String,
        ): index,
    };

    for (final local in HiveBoxes.mathMistakes.values) {
      List<MathWorksheetMistakeSource> localSources;
      try {
        localSources = local.worksheetSources;
      } on FormatException {
        continue;
      }
      if (localSources.isEmpty) continue;
      final key = _mistakeKey(local.profileId, local.id);
      final index = rowIndexes[key];
      if (index == null) {
        rowIndexes[key] = rows.length;
        rows.add(BackupRecordTransfer.exportMathMistake(local));
        continue;
      }

      final row = rows[index];
      final sources = <String, MathWorksheetMistakeSource>{};
      final rawIncomingSources = row['worksheetSourcesJson'] as String? ?? '[]';
      final decodedIncomingSources = jsonDecode(rawIncomingSources);
      if (decodedIncomingSources is List) {
        for (final value in decodedIncomingSources) {
          final source = MathWorksheetMistakeSource.fromJson(value);
          sources[_worksheetSourceKey(source)] = source;
        }
      }
      for (final source in localSources) {
        sources[_worksheetSourceKey(source)] = source;
      }
      row['worksheetSourcesJson'] = jsonEncode(
        sources.values.map((source) => source.toJson()).toList(),
      );
      if (!local.answerConfirmed) {
        row['answerConfirmed'] = false;
        row['correctAnswer'] = local.correctAnswer;
      }
    }
    return rows;
  }

  String _mistakeKey(String profileId, String id) => '$profileId\u0000$id';

  String _worksheetSourceKey(MathWorksheetMistakeSource source) =>
      '${source.worksheetId}\u0000${source.questionId}';

  /// 从文件路径恢复。
  Future<int> restoreFromFile(String filePath, {String? passphrase}) async {
    final authorize = ParentAccessService.instance.captureAuthorization();
    return CacheActivity.use(
      TemporaryCacheKind.pickers,
      () => _restoreFromFile(
        filePath,
        passphrase: passphrase,
        authorize: authorize,
      ),
    );
  }

  Future<int> _restoreFromFile(
    String filePath, {
    String? passphrase,
    required void Function() authorize,
  }) async {
    authorize();
    final file = File(filePath);
    if (!file.existsSync()) {
      throw const FormatException('备份文件不存在');
    }
    final json = await readBackupFile(file);
    authorize();
    return restoreFromJson(json, passphrase: passphrase);
  }

  // ============ 导出 ============

  int _textbookLearningCount(Map<String, dynamic> learning) => learning.length;

  Map<String, dynamic> _exportSettings() {
    final box = HiveBoxes.settings;
    final result = <String, dynamic>{};
    // 只导白名单 key：排除 key（外部服务端点、凭据绑定状态）留在本机，
    // 备份文件干净且不误导「配置会同步」。
    for (final key in box.keys) {
      final name = key.toString();
      if (!_settingsValueType.containsKey(name)) continue;
      if (name == ImageGenerationProviderConfig.settingsKey ||
          name == ImageGenerationProviderConfig.providersSettingsKey ||
          name == ImageGenerationProviderConfig.activeProviderSettingsKey) {
        continue;
      }
      result[name] = box.get(key);
    }
    try {
      final providers = SettingsRepository.imageProvidersFromSettings({
        for (final key in const [
          ImageGenerationProviderConfig.settingsKey,
          ImageGenerationProviderConfig.providersSettingsKey,
        ])
          if (box.containsKey(key)) key: box.get(key),
      });
      if (providers != null) {
        final activeId = SettingsRepository().imageGenerationActiveProviderId;
        result[ImageGenerationProviderConfig.providersSettingsKey] =
            ImageGenerationProviderConfig.encodeProviders(providers);
        result[ImageGenerationProviderConfig.activeProviderSettingsKey] =
            activeId ?? '';
        final active = providers
            .where((config) => config.id == activeId)
            .firstOrNull;
        if (active != null) {
          result[ImageGenerationProviderConfig.settingsKey] =
              ImageGenerationProviderConfig.fromProvider(active).encode();
        }
      }
    } on FormatException {
      /* 无效配置不进入备份，不能冒充合法空列表。 */
    }
    return result;
  }

  // ============ 恢复 ============

  Map<String, Object> _acceptedSettings(Map<String, dynamic> items) =>
      BackupSettingsPolicy.acceptedSettings(
        items,
        readLocalMathBatchSize: () => SettingsRepository().mathBatchSize,
      );

  Future<void> _restoreSettings(Map<String, dynamic> items) async {
    final box = HiveBoxes.settings;
    final accepted = _acceptedSettings(items);

    // 只删「最终会被写入」的 key，而非遍历 items.keys 或全白名单：
    // - 遍历全白名单 → 旧备份会抹掉本机新纳入的 LLM 配置；
    // - 遍历 items.keys → 备份中结构不合格（如坏 llm_providers）或类型
    //   不符的 key 被删后无写回，本机原值丢失。
    // 语义：备份中**有效给出**的 key 以备份为准，其余保留本机。
    for (final key in accepted.keys) {
      await box.delete(key);
    }
    for (final entry in accepted.entries) {
      await box.put(entry.key, entry.value);
    }
  }
}

/// 恢复写入失败；[rollbackError] 非 null 表示回滚也失败。
class BackupPreview {
  const BackupPreview({
    required this.json,
    required this.exportedAt,
    required this.counts,
    required this.hasCredentials,
    required this.endpointChanges,
  });
  final String json;
  final DateTime? exportedAt;
  final Map<String, int> counts;
  final bool hasCredentials;
  final LlmEndpointChangeSet? endpointChanges;
}

class BackupRestoreException implements Exception {
  const BackupRestoreException(this.message, {this.cause, this.rollbackError});

  final String message;
  final Object? cause;
  final Object? rollbackError;

  bool get rollbackFailed => rollbackError != null;

  @override
  String toString() => 'BackupRestoreException: $message';
}
