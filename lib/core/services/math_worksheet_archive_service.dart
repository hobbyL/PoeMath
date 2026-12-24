import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:poemath/core/services/backup_payload_cipher.dart';
import 'package:poemath/core/services/math_worksheet_image_store.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/math_worksheet.dart';

/// 练习卷归档。归档外层是 ZIP，内部保留旧 JSON 备份和练习卷专属清单。
/// 原图按页放入 `images/`，恢复时仍写回应用私有目录。
class MathWorksheetArchiveService {
  MathWorksheetArchiveService({
    MathWorksheetImageStore? images,
    Future<Directory> Function()? temporaryDirectoryProvider,
    DateTime Function()? now,
  }) : _images = images ?? MathWorksheetImageStore(),
       _temporaryDirectoryProvider =
           temporaryDirectoryProvider ?? (() async => Directory.systemTemp),
       _now = now ?? DateTime.now;

  static const archiveVersion = 1;
  static const _manifestName = 'worksheet-manifest.json';
  static const _backupName = 'backup.json';

  final MathWorksheetImageStore _images;
  final Future<Directory> Function() _temporaryDirectoryProvider;
  final DateTime Function() _now;
  int _sequence = 0;

  Future<Uint8List> exportArchive({
    required String backupJson,
    String? passphrase,
  }) async {
    final archiveFile = await exportArchiveToFile(
      backupJson: backupJson,
      passphrase: passphrase,
    );
    try {
      return await archiveFile.readAsBytes();
    } finally {
      await archiveFile.parent.delete(recursive: true);
    }
  }

  /// 生成临时归档文件并交由调用方清理，供支持文件流的传输通路使用。
  Future<File> exportArchiveToFile({
    required String backupJson,
    String? passphrase,
  }) async {
    final worksheets = HiveBoxes.mathWorksheets.values
        .where((item) => item.profileId == ProfileScope.currentId)
        .toList(growable: false);
    final pages = HiveBoxes.mathWorksheetPages.values
        .where((item) => item.profileId == ProfileScope.currentId)
        .toList(growable: false);
    final questions = HiveBoxes.mathWorksheetQuestions.values
        .where((item) => item.profileId == ProfileScope.currentId)
        .toList(growable: false);
    final manifest = <String, Object?>{
      'version': archiveVersion,
      'exportedAt': _now().toIso8601String(),
      'worksheets': worksheets.map((item) => item.toJson()).toList(),
      'pages': [
        for (final page in pages)
          {...page.toJson(), 'archiveImage': 'images/${page.id}'},
      ],
      'questions': questions.map((item) => item.toJson()).toList(),
    };
    final entryCipher = passphrase?.trim().isNotEmpty == true
        ? await BackupArchiveEntryCipher.create(passphrase!)
        : null;
    final temporaryRoot = await _temporaryDirectoryProvider();
    final temporaryDirectory = await temporaryRoot.createTemp(
      'worksheet-archive-',
    );
    final archiveFile = File('${temporaryDirectory.path}/backup.zip');
    final output = OutputFileStream(archiveFile.path);
    var complete = false;
    try {
      final encoder = ZipEncoder();
      encoder.startEncode(output);
      final backupBytes = utf8.encode(backupJson);
      encoder.add(
        ArchiveFile.noCompress(_backupName, backupBytes.length, backupBytes),
      );
      final manifestBytes = utf8.encode(jsonEncode(manifest));
      final manifestEntryBytes = entryCipher == null
          ? manifestBytes
          : await entryCipher.encrypt(manifestBytes);
      encoder.add(
        ArchiveFile.noCompress(
          _manifestName,
          manifestEntryBytes.length,
          manifestEntryBytes,
        ),
      );
      for (final page in pages) {
        final bytes = await _images.read(page.imageRelativePath);
        if (bytes.length > MathWorksheetImageStore.maxImageBytes) {
          throw const FormatException('练习卷原图超过 20 MiB');
        }
        final entryBytes = entryCipher == null
            ? bytes
            : await entryCipher.encrypt(bytes);
        encoder.add(
          ArchiveFile.noCompress(
            'images/${page.id}',
            entryBytes.length,
            entryBytes,
          ),
        );
      }
      encoder.endEncode();
      await output.close();
      complete = true;
      return archiveFile;
    } finally {
      await output.close();
      if (!complete) await temporaryDirectory.delete(recursive: true);
    }
  }

  Future<String> readBackupJson(Uint8List bytes) async {
    return _readBackupJson(_decodeArchive(bytes));
  }

  Future<String> readBackupJsonFile(String filePath) async {
    final opened = _decodeArchiveFile(filePath);
    try {
      return _readBackupJson(opened.archive);
    } finally {
      await opened.input.close();
    }
  }

  String _readBackupJson(Archive archive) {
    final file = archive.findFile(_backupName);
    if (file == null) throw const FormatException('练习卷归档缺少备份数据');
    if (archive.findFile(_manifestName) == null) {
      throw const FormatException('练习卷归档缺少练习卷清单');
    }
    return utf8.decode(file.readBytes()!);
  }

  Future<void> validateArchive(Uint8List bytes, {String? passphrase}) async {
    final archive = _decodeArchive(bytes);
    await _validateArchive(archive, passphrase: passphrase);
  }

  Future<void> validateArchiveFile(
    String filePath, {
    String? passphrase,
  }) async {
    final opened = _decodeArchiveFile(filePath);
    try {
      await _validateArchive(opened.archive, passphrase: passphrase);
    } finally {
      await opened.input.close();
    }
  }

  Future<void> _validateArchive(Archive archive, {String? passphrase}) async {
    if (archive.findFile(_backupName) == null) {
      throw const FormatException('练习卷归档缺少备份数据');
    }
    final manifestFile = archive.findFile(_manifestName);
    if (manifestFile == null) throw const FormatException('练习卷归档缺少清单');
    final manifestBytes = manifestFile.readBytes()!;
    final entryCipher = await _entryCipher(manifestBytes, passphrase);
    final manifest = jsonDecode(
      utf8.decode(await _decodeEntry(manifestBytes, entryCipher)),
    );
    if (manifest is! Map<String, dynamic> ||
        manifest['version'] != archiveVersion ||
        manifest['worksheets'] is! List ||
        manifest['pages'] is! List ||
        manifest['questions'] is! List) {
      throw const FormatException('练习卷归档清单无效');
    }
    final worksheets = (manifest['worksheets'] as List)
        .map((item) => MathWorksheet.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    final worksheetIds = worksheets.map((item) => item.id).toSet();
    if (worksheetIds.length != worksheets.length) {
      throw const FormatException('归档试卷标识重复');
    }
    final pages = (manifest['pages'] as List)
        .map((item) => _pageManifest(item as Map<String, dynamic>))
        .toList(growable: false);
    final pageIds = pages.map((item) => item.page.id).toSet();
    if (pageIds.length != pages.length) {
      throw const FormatException('归档页面标识重复');
    }
    final expectedEntries = <String>{
      _backupName,
      _manifestName,
      for (final page in pages) page.archiveImage,
    };
    if (archive
            .map((file) => file.name)
            .toSet()
            .difference(expectedEntries)
            .isNotEmpty ||
        expectedEntries
            .difference(archive.map((file) => file.name).toSet())
            .isNotEmpty) {
      throw const FormatException('归档包含多余或缺失的文件');
    }
    for (final item in pages) {
      if (!worksheetIds.contains(item.page.worksheetId) ||
          item.archiveImage != 'images/${item.page.id}') {
        throw const FormatException('归档页面关系无效');
      }
      final file = archive.findFile(item.archiveImage);
      if (file == null) throw const FormatException('归档缺少页面原图');
      final image = await _decodeEntry(file.readBytes()!, entryCipher);
      if (image.length > MathWorksheetImageStore.maxImageBytes ||
          image.length != item.page.imageBytes ||
          sha256.convert(image).toString() != item.page.imageSha256) {
        throw const FormatException('归档页面原图校验失败');
      }
    }
    final questions = (manifest['questions'] as List)
        .map(
          (item) =>
              MathWorksheetQuestion.fromJson(item as Map<String, dynamic>),
        )
        .toList(growable: false);
    final questionIds = questions.map((item) => item.id).toSet();
    if (questionIds.length != questions.length) {
      throw const FormatException('归档题目标识重复');
    }
    for (final question in questions) {
      if (!worksheetIds.contains(question.worksheetId) ||
          !pageIds.contains(question.pageId) ||
          pages
                  .firstWhere((item) => item.page.id == question.pageId)
                  .page
                  .worksheetId !=
              question.worksheetId) {
        throw const FormatException('归档题目关系无效');
      }
    }
    for (final page in pages) {
      if (!page.page.questionIds.every(questionIds.contains)) {
        throw const FormatException('归档页面题目索引无效');
      }
    }
  }

  Future<int> importArchive(
    Uint8List bytes, {
    String? passphrase,
    List<String>? importedWorksheetIds,
  }) async {
    final archive = _decodeArchive(bytes);
    await _validateArchive(archive, passphrase: passphrase);
    return _importArchiveValidated(
      archive,
      passphrase: passphrase,
      importedWorksheetIds: importedWorksheetIds,
    );
  }

  Future<int> importArchiveFile(
    String filePath, {
    String? passphrase,
    List<String>? importedWorksheetIds,
  }) async {
    final opened = _decodeArchiveFile(filePath);
    try {
      await _validateArchive(opened.archive, passphrase: passphrase);
      return await _importArchiveValidated(
        opened.archive,
        passphrase: passphrase,
        importedWorksheetIds: importedWorksheetIds,
      );
    } finally {
      await opened.input.close();
    }
  }

  Future<int> _importArchiveValidated(
    Archive archive, {
    String? passphrase,
    List<String>? importedWorksheetIds,
  }) async {
    final manifestFile = archive.findFile(_manifestName);
    if (manifestFile == null) throw const FormatException('练习卷归档缺少清单');
    final manifestBytes = manifestFile.readBytes()!;
    final entryCipher = await _entryCipher(manifestBytes, passphrase);
    final raw = jsonDecode(
      utf8.decode(await _decodeEntry(manifestBytes, entryCipher)),
    );
    if (raw is! Map<String, dynamic> || raw['version'] != archiveVersion) {
      throw const FormatException('练习卷归档版本不支持');
    }
    final rawWorksheets = raw['worksheets'];
    final rawPages = raw['pages'];
    final rawQuestions = raw['questions'];
    if (rawWorksheets is! List || rawPages is! List || rawQuestions is! List) {
      throw const FormatException('练习卷归档清单无效');
    }
    final oldWorksheets = rawWorksheets
        .map((item) => MathWorksheet.fromJson(item as Map<String, dynamic>))
        .toList(growable: false);
    final oldPages = rawPages
        .map((item) => _pageManifest(item as Map<String, dynamic>))
        .toList(growable: false);
    final oldQuestions = rawQuestions
        .map(
          (item) =>
              MathWorksheetQuestion.fromJson(item as Map<String, dynamic>),
        )
        .toList(growable: false);
    final worksheetIds = <String, String>{};
    final pageIds = <String, String>{};
    final questionIds = <String, String>{};
    final createdImages = <String>[];
    final createdWorksheets = <String>[];
    final createdPages = <String>[];
    final createdQuestions = <String>[];
    try {
      for (final old in oldWorksheets) {
        final id = _id('worksheet');
        worksheetIds[old.id] = id;
        await HiveBoxes.mathWorksheets.put(
          ProfileScope.key(id),
          MathWorksheet(
            id: id,
            profileId: ProfileScope.currentId,
            title: old.title,
            createdAt: old.createdAt,
            updatedAt: old.updatedAt,
            status: old.status,
            sourceType: old.sourceType,
          ),
        );
        createdWorksheets.add(id);
      }
      for (final old in oldPages) {
        final worksheetId = worksheetIds[old.page.worksheetId];
        if (worksheetId == null) throw const FormatException('页面所属试卷不存在');
        final archiveImage = archive.findFile(old.archiveImage);
        if (archiveImage == null) throw const FormatException('归档缺少页面原图');
        final image = await _decodeEntry(
          archiveImage.readBytes()!,
          entryCipher,
        );
        if (image.length > MathWorksheetImageStore.maxImageBytes) {
          throw const FormatException('归档页面原图超过 20 MiB');
        }
        if (image.length != old.page.imageBytes ||
            sha256.convert(image).toString() != old.page.imageSha256) {
          throw const FormatException('归档页面原图校验失败');
        }
        final id = _id('page');
        final stored = await _images.importBytes(bytes: image, imageId: id);
        createdImages.add(stored.relativePath);
        pageIds[old.page.id] = id;
        await HiveBoxes.mathWorksheetPages.put(
          ProfileScope.key(id),
          MathWorksheetPage(
            id: id,
            profileId: ProfileScope.currentId,
            worksheetId: worksheetId,
            position: old.page.position,
            imageRelativePath: stored.relativePath,
            imageBytes: stored.bytes,
            imageSha256: stored.sha256,
            updatedAt: old.page.updatedAt,
            status: old.page.status == MathWorksheetPageStatus.recognizing
                ? MathWorksheetPageStatus.interrupted
                : old.page.status,
            errorMessage: old.page.status == MathWorksheetPageStatus.recognizing
                ? '恢复后需手动继续识别'
                : old.page.errorMessage,
            ocrText: old.page.ocrText,
            ocrBlocksJson: old.page.ocrBlocksJson,
            width: old.page.width,
            height: old.page.height,
          ),
        );
        createdPages.add(id);
      }
      for (final old in oldQuestions) {
        final worksheetId = worksheetIds[old.worksheetId];
        final pageId = pageIds[old.pageId];
        if (worksheetId == null || pageId == null) {
          throw const FormatException('题目所属页面不存在');
        }
        final id = _id('question');
        questionIds[old.id] = id;
        await HiveBoxes.mathWorksheetQuestions.put(
          ProfileScope.key(id),
          MathWorksheetQuestion(
            id: id,
            profileId: ProfileScope.currentId,
            worksheetId: worksheetId,
            pageId: pageId,
            position: old.position,
            originalText: old.originalText,
            updatedAt: old.updatedAt,
            editedText: old.editedText,
            questionType: old.questionType,
            answerText: old.answerText,
            answerConfirmed: old.answerConfirmed,
            reviewStatus: old.reviewStatus,
            childAnswer: old.childAnswer,
            drawingJson: old.drawingJson,
            sourceRectJson: old.sourceRectJson,
            isInMistakeBook: old.isInMistakeBook,
          ),
        );
        createdQuestions.add(id);
      }
      for (final old in oldPages) {
        final newPageId = pageIds[old.page.id]!;
        final page = HiveBoxes.mathWorksheetPages.get(
          ProfileScope.key(newPageId),
        );
        if (page == null) continue;
        final ids = old.page.questionIds
            .map((id) => questionIds[id])
            .whereType<String>()
            .toList();
        page.questionIdsJson = jsonEncode(ids);
        await HiveBoxes.mathWorksheetPages.put(
          ProfileScope.key(newPageId),
          page,
        );
      }
      importedWorksheetIds?.addAll(createdWorksheets);
      return createdWorksheets.length;
    } on Object {
      for (final id in createdQuestions) {
        await HiveBoxes.mathWorksheetQuestions.delete(ProfileScope.key(id));
      }
      for (final id in createdPages) {
        await HiveBoxes.mathWorksheetPages.delete(ProfileScope.key(id));
      }
      for (final id in createdWorksheets) {
        await HiveBoxes.mathWorksheets.delete(ProfileScope.key(id));
      }
      for (final path in createdImages) {
        await _images.delete(path);
      }
      rethrow;
    }
  }

  Future<void> deleteImportedWorksheets(Iterable<String> worksheetIds) async {
    final ids = worksheetIds.toSet();
    final pages = HiveBoxes.mathWorksheetPages.values
        .where((item) => ids.contains(item.worksheetId))
        .toList(growable: false);
    for (final page in pages) {
      await _images.delete(page.imageRelativePath);
    }
    for (final question
        in HiveBoxes.mathWorksheetQuestions.values
            .where((item) => ids.contains(item.worksheetId))
            .toList(growable: false)) {
      await HiveBoxes.mathWorksheetQuestions.delete(
        ProfileScope.key(question.id),
      );
    }
    for (final page in pages) {
      await HiveBoxes.mathWorksheetPages.delete(ProfileScope.key(page.id));
    }
    for (final id in ids) {
      await HiveBoxes.mathWorksheets.delete(ProfileScope.key(id));
    }
  }

  /// 为完整归档恢复腾出当前档案空间。旧图片先保留为可回滚文件，
  /// 只有归档与 JSON 数据都恢复成功后才删除。
  Future<MathWorksheetArchiveSnapshot>
  removeCurrentProfileWorksheetsKeepImages() async {
    final profileId = ProfileScope.currentId;
    final snapshot = MathWorksheetArchiveSnapshot(
      worksheets: HiveBoxes.mathWorksheets.values
          .where((item) => item.profileId == profileId)
          .map((item) => item.toJson())
          .toList(growable: false),
      pages: HiveBoxes.mathWorksheetPages.values
          .where((item) => item.profileId == profileId)
          .map((item) => item.toJson())
          .toList(growable: false),
      questions: HiveBoxes.mathWorksheetQuestions.values
          .where((item) => item.profileId == profileId)
          .map((item) => item.toJson())
          .toList(growable: false),
    );
    try {
      for (final question in snapshot.questions) {
        await HiveBoxes.mathWorksheetQuestions.delete(
          ProfileScope.key(question['id']! as String),
        );
      }
      for (final page in snapshot.pages) {
        await HiveBoxes.mathWorksheetPages.delete(
          ProfileScope.key(page['id']! as String),
        );
      }
      for (final worksheet in snapshot.worksheets) {
        await HiveBoxes.mathWorksheets.delete(
          ProfileScope.key(worksheet['id']! as String),
        );
      }
      return snapshot;
    } on Object {
      await restoreProfileWorksheets(snapshot);
      rethrow;
    }
  }

  Future<void> restoreProfileWorksheets(
    MathWorksheetArchiveSnapshot snapshot,
  ) async {
    for (final worksheet in snapshot.worksheets) {
      final item = MathWorksheet.fromJson(Map<String, dynamic>.from(worksheet));
      await HiveBoxes.mathWorksheets.put(ProfileScope.key(item.id), item);
    }
    for (final page in snapshot.pages) {
      final item = MathWorksheetPage.fromJson(Map<String, dynamic>.from(page));
      await HiveBoxes.mathWorksheetPages.put(ProfileScope.key(item.id), item);
    }
    for (final question in snapshot.questions) {
      final item = MathWorksheetQuestion.fromJson(
        Map<String, dynamic>.from(question),
      );
      await HiveBoxes.mathWorksheetQuestions.put(
        ProfileScope.key(item.id),
        item,
      );
    }
  }

  Future<List<String>> deleteSnapshotImages(
    MathWorksheetArchiveSnapshot snapshot,
  ) async {
    final referenced = HiveBoxes.mathWorksheetPages.values
        .map((page) => page.imageRelativePath)
        .toSet();
    final failures = <String>[];
    for (final page in snapshot.pages) {
      final path = page['imageRelativePath']! as String;
      if (referenced.contains(path)) continue;
      try {
        await _images.delete(path);
      } on Object {
        failures.add(path);
      }
    }
    return failures;
  }

  String _id(String prefix) =>
      '$prefix-${_now().microsecondsSinceEpoch}-${_sequence++}';

  _PageManifest _pageManifest(Map<String, dynamic> json) {
    final archiveImage = json['archiveImage'];
    final page = MathWorksheetPage.fromJson(json);
    if (archiveImage is! String ||
        !archiveImage.startsWith('images/') ||
        archiveImage.contains('..') ||
        !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(page.id) ||
        archiveImage != 'images/${page.id}') {
      throw const FormatException('归档页面图片路径无效');
    }
    return _PageManifest(page: page, archiveImage: archiveImage);
  }

  Archive _decodeArchive(Uint8List bytes) {
    return _validateArchiveEntries(ZipDecoder().decodeBytes(bytes));
  }

  _OpenedArchive _decodeArchiveFile(String filePath) {
    final input = InputFileStream(filePath);
    try {
      return _OpenedArchive(
        archive: _validateArchiveEntries(ZipDecoder().decodeStream(input)),
        input: input,
      );
    } on Object {
      input.closeSync();
      rethrow;
    }
  }

  Archive _validateArchiveEntries(Archive archive) {
    final names = <String>{};
    for (final file in archive) {
      if (!file.isFile ||
          file.isSymbolicLink ||
          file.name.startsWith('/') ||
          file.name.contains('\\') ||
          file.name.split('/').any((segment) => segment == '..') ||
          !names.add(file.name)) {
        throw const FormatException('练习卷归档条目无效');
      }
      if (file.name != _manifestName &&
          file.name != _backupName &&
          !file.name.startsWith('images/')) {
        throw const FormatException('练习卷归档包含未知文件');
      }
      if (file.name.startsWith('images/') &&
          file.size > MathWorksheetImageStore.maxImageBytes + 48) {
        throw const FormatException('归档页面原图超过 20 MiB');
      }
    }
    return archive;
  }

  Future<BackupArchiveEntryCipher?> _entryCipher(
    List<int> bytes,
    String? passphrase,
  ) async {
    if (!isEncryptedArchiveEntry(bytes)) return null;
    final password = passphrase?.trim() ?? '';
    if (password.isEmpty) throw const FormatException('请输入备份加密口令');
    return BackupArchiveEntryCipher.fromEncryptedEntry(
      bytes,
      passphrase: password,
    );
  }

  Future<Uint8List> _decodeEntry(
    List<int> bytes,
    BackupArchiveEntryCipher? cipher,
  ) async {
    if (cipher == null) {
      if (isEncryptedArchiveEntry(bytes)) {
        throw const FormatException('归档条目加密状态不一致');
      }
      return Uint8List.fromList(bytes);
    }
    if (!isEncryptedArchiveEntry(bytes)) {
      throw const FormatException('归档条目加密状态不一致');
    }
    return cipher.decrypt(bytes);
  }
}

class _PageManifest {
  const _PageManifest({required this.page, required this.archiveImage});

  final MathWorksheetPage page;
  final String archiveImage;
}

class MathWorksheetArchiveSnapshot {
  const MathWorksheetArchiveSnapshot({
    required this.worksheets,
    required this.pages,
    required this.questions,
  });

  final List<Map<String, Object?>> worksheets;
  final List<Map<String, Object?>> pages;
  final List<Map<String, Object?>> questions;
}

class _OpenedArchive {
  const _OpenedArchive({required this.archive, required this.input});

  final Archive archive;
  final InputFileStream input;
}
