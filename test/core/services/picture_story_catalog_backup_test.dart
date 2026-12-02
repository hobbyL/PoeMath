import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:poemath/core/services/backup_history_service.dart';
import 'package:poemath/core/services/backup_payload_cipher.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/picture_story_catalog_backup.dart';
import 'package:poemath/core/services/picture_story_editor_service.dart';
import 'package:poemath/core/services/picture_story_image_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/picture_story_editor_draft.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/poem_favorite.dart';
import 'package:poemath/data/providers/provider_invalidation.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';
import 'package:poemath/features/chinese/expression/providers/picture_story_providers.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';
import '../../helpers/picture_story_fixture.dart';

class _FailingFavorites extends Fake implements Box<PoemFavorite> {
  _FailingFavorites(this.delegate, {required this.alwaysFail});
  final Box<PoemFavorite> delegate;
  final bool alwaysFail;
  var clearCalls = 0;

  @override
  Iterable<PoemFavorite> get values => delegate.values;
  @override
  Future<void> put(dynamic key, PoemFavorite value) => delegate.put(key, value);
  @override
  Future<int> clear() async {
    final result = await delegate.clear();
    clearCalls++;
    if (alwaysFail || clearCalls == 1) throw HiveError('模拟收藏写入后失败');
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PictureStoryImageService images;

  setUp(() async {
    ProfileScope.reset();
    await setUpHiveForTesting();
    await unlockParentForTesting();
    directory = await Directory.systemTemp.createTemp('picture_story_backup_');
    images = PictureStoryImageService(directoryProvider: () async => directory);
  });
  tearDown(() async {
    lockParentForTesting();
    ProfileScope.reset();
    await tearDownHiveForTesting();
    await directory.delete(recursive: true);
  });

  BackupService backup({PictureStoryImageService? imageService}) =>
      BackupService(pictureStoryImages: imageService ?? images);

  Future<PictureStoryImage> importImage(String name, int width) async {
    final source = File('${directory.path}/$name.png');
    await source.writeAsBytes(await pictureStoryPng(width: width, height: 7));
    return images.importPath(source.path);
  }

  Future<String> populatedBackup() async {
    final repository = PictureStoryRepository(images: images);
    final firstImage = await importImage('first', 11);
    final secondImage = await importImage('second', 13);
    final first = await repository.savePrompt(
      prompt: pictureStoryFixture(image: firstImage),
      profileId: 'default',
      enableForProfile: false,
    );
    await repository.savePrompt(
      prompt: first.copyWith(title: '小猫和窗外的小鸟', image: secondImage),
      original: first,
      profileId: 'default',
    );
    final builtin = PictureStoryCatalog.prompts.first;
    await HiveBoxes.settings.put(
      PictureStoryRepository.catalogKey,
      jsonEncode(
        PictureStoryCatalogState([
          ...repository.catalogState().versions,
          builtin,
        ]).toJson(),
      ),
    );
    await repository.savePrompt(
      prompt: builtin.copyWith(title: '我们一起放风筝', image: firstImage),
      original: builtin,
      profileId: 'default',
    );
    ProfileScope.switchTo('child-a');
    await repository.setEnabled(first.id, true);
    ProfileScope.switchTo('child-b');
    await repository.setEnabled(first.id, true);
    await repository.setEnabled(builtin.id, false);
    ProfileScope.reset();
    return backup().exportToJson();
  }

  test('题库版本、去重图片和各档案启用选择在新目录恢复，重启后离线一致', () async {
    final text = await populatedBackup();
    final sourceRepository = PictureStoryRepository(images: images);
    final catalog = sourceRepository.catalogState().toJson();
    final enabled = sourceRepository.enabledByProfile();
    final imageBytes = <String, Uint8List>{};
    for (final id in sourceRepository.catalogState().imageIds) {
      imageBytes[id] = await images.readImage(id);
    }
    expect(backup().inspectJson(text).counts['看图说话题目'], 2);
    expect(backup().inspectJson(text).counts['题目图片'], 2);
    await tearDownHiveForTesting();
    await setUpHiveForTesting();
    await unlockParentForTesting();
    final target = Directory('${directory.path}/new-device');
    final targetImages = PictureStoryImageService(
      directoryProvider: () async => target,
    );
    await backup(imageService: targetImages).restoreFromJson(text);
    await HiveBoxes.close();
    await HiveBoxes.init();
    final reopened = PictureStoryRepository(images: targetImages);
    expect(reopened.catalogState().toJson(), catalog);
    expect(reopened.enabledByProfile(), enabled);
    expect(reopened.findPrompt('local-fixture')!.version, 2);
    expect(reopened.findPrompt('local-fixture', version: 1)!.title, '窗前的小猫');
    expect(
      reopened.findPrompt('kite-in-the-park', version: 1)!.toJson(),
      PictureStoryCatalog.prompts.first.toJson(),
    );
    for (final entry in imageBytes.entries) {
      expect(await targetImages.readImage(entry.key), entry.value);
      expect(
        await File('${target.path}/picture_story/images/${entry.key}.png')
            .exists(),
        isTrue,
      );
    }
    expect(reopened.isEnabled('local-fixture'), isFalse);
    ProfileScope.switchTo('child-a');
    expect(reopened.isEnabled('local-fixture'), isTrue);
    ProfileScope.switchTo('child-b');
    expect(reopened.isEnabled('kite-in-the-park'), isFalse);
    expect(reopened.listPrompts().map((prompt) => prompt.id), [
      'kite-in-the-park',
      'local-fixture',
    ]);
  });

  test('已删除题目及历史图片在真实备份和新目录恢复后仍保留删除状态', () async {
    await populatedBackup();
    final repository = PictureStoryRepository(images: images);
    await repository.save(
      PictureStoryPracticeRecord(
        id: 'local-history',
        profileId: 'default',
        promptId: 'local-fixture',
        promptVersion: 1,
        startedAt: DateTime(2026),
        completedAt: DateTime(2026, 1, 1, 0, 5),
        status: 'completed',
        segmentsJson: '[]',
      ),
    );
    await repository.save(
      PictureStoryPracticeRecord(
        id: 'legacy-history',
        profileId: 'default',
        promptId: 'kite-in-the-park',
        promptVersion: 2,
        startedAt: DateTime(2026),
        completedAt: DateTime(2026, 1, 1, 0, 5),
        status: 'completed',
        segmentsJson: '[]',
      ),
    );
    final discardedId = repository.findPrompt('local-fixture')!.image.value;
    for (final id in ['local-fixture', 'kite-in-the-park']) {
      await repository.deletePrompt(
        prompt: repository.findPrompt(id)!,
        profileId: 'default',
      );
    }
    final catalog = repository.catalogState().toJson();
    final bytes = <String, Uint8List>{
      for (final id in repository.catalogState().imageIds)
        id: await images.readImage(id),
    };
    final text = await backup().exportToJson();
    final node = jsonDecode(text)['pictureStoryCatalog'] as Map;
    expect(node['schemaVersion'], 3);
    expect(await images.imagePath(discardedId), isNull);
    expect((node['deletedIds'] as List).toSet(), {
      'local-fixture',
      'kite-in-the-park',
    });
    final preview = backup().inspectJson(text);
    expect(preview.counts['看图说话题目'], 0);
    expect(preview.counts['已删除题目'], 2);
    expect(preview.counts['题目图片'], 1);
    await tearDownHiveForTesting();
    await setUpHiveForTesting();
    await unlockParentForTesting();
    final targetImages = PictureStoryImageService(
      directoryProvider: () async =>
          Directory('${directory.path}/restored-deletions'),
    );
    await backup(imageService: targetImages).restoreFromJson(text);
    await HiveBoxes.close();
    await HiveBoxes.init();
    final reopened = PictureStoryRepository(images: targetImages);
    expect(reopened.catalogState().toJson(), catalog);
    expect(reopened.listPrompts(), isEmpty);
    for (final id in ['local-fixture', 'kite-in-the-park']) {
      expect(reopened.findPrompt(id), isNull);
      expect(reopened.findPrompt(id, version: 1), isNotNull);
      expect(
        reopened.findPrompt(id, version: 2),
        id == 'local-fixture' ? isNull : isNotNull,
      );
      expect(reopened.isEnabled(id), isFalse);
    }
    for (final profile in ['child-a', 'child-b']) {
      ProfileScope.switchTo(profile);
      expect(reopened.isEnabled('local-fixture'), isFalse);
      expect(reopened.isEnabled('kite-in-the-park'), isFalse);
    }
    for (final entry in bytes.entries) {
      expect(await targetImages.readImage(entry.key), entry.value);
    }
  });

  test('无历史引用的本地题删除题图，只有删除标记的备份仍可恢复', () async {
    final repository = PictureStoryRepository(images: images);
    final image = await importImage('unpracticed', 9);
    final prompt = await repository.savePrompt(
      prompt: pictureStoryFixture(image: image),
      profileId: 'default',
    );
    await repository.deletePrompt(prompt: prompt, profileId: 'default');
    expect(await images.imagePath(image.value), isNull);
    expect(repository.catalogState().versions, isEmpty);
    final text = await backup().exportToJson();
    final node = jsonDecode(text)['pictureStoryCatalog'] as Map;
    expect(node['versions'], isEmpty);
    expect(node['images'], isEmpty);
    expect(backup().inspectJson(text).counts['题目图片'], 0);
    await HiveBoxes.settings.delete(PictureStoryRepository.catalogKey);
    await backup().restoreFromJson(text);
    await HiveBoxes.close();
    await HiveBoxes.init();
    final reopened = PictureStoryRepository(images: images);
    expect(reopened.catalogState().deletedIds, {prompt.id});
    expect(reopened.listPrompts(), isEmpty);
    await expectLater(
      reopened.savePrompt(prompt: prompt, profileId: 'default'),
      throwsFormatException,
    );
  });

  test('旧备份保存的题目全部删除后加密恢复仍为空，缺题库段不撤销删除', () async {
    final repository = PictureStoryRepository(images: images);
    await HiveBoxes.settings.put(
      PictureStoryRepository.catalogKey,
      jsonEncode(
        PictureStoryCatalogState(PictureStoryCatalog.prompts).toJson(),
      ),
    );
    for (final prompt in PictureStoryCatalog.prompts) {
      await repository.deletePrompt(prompt: prompt, profileId: 'default');
    }
    final expected = repository.storageSnapshot();
    final text = await backup().exportToJson(
      passphrase: 'picture-delete-passphrase',
      encryptPayload: true,
      includeCredentials: false,
    );
    expect(isEncryptedBackup(text), isTrue);
    await HiveBoxes.settings.delete(PictureStoryRepository.catalogKey);
    await backup().restoreFromJson(
      text,
      passphrase: 'picture-delete-passphrase',
    );
    expect(repository.listPrompts(), isEmpty);
    expect(repository.listPrompts(enabledOnly: true), isEmpty);
    expect(repository.catalogState().deletedIds.length, 3);
    expect(repository.storageSnapshot(), expected);
    await backup().restoreFromJson(jsonEncode({'version': 1}));
    expect(repository.storageSnapshot(), expected);
    for (final prompt in PictureStoryCatalog.prompts) {
      expect(
        repository.findPrompt(prompt.id, version: 1)!.toJson(),
        prompt.toJson(),
      );
    }
  });

  test('题库、表达文字历史进入备份，临时表单和录音文件不迁移', () async {
    await populatedBackup();
    final repository = PictureStoryRepository(images: images);
    final expected = repository.catalogState().toJson();
    final draft = PictureStoryEditorDraft.create(
      id: 'local-unsaved',
      profileId: 'default',
    );
    await HiveBoxes.settings.put(
      PictureStoryEditorService.draftKey,
      jsonEncode(draft.toJson()),
    );
    await repository.save(
      PictureStoryPracticeRecord(
        id: 'keep-record-on-device',
        profileId: 'default',
        promptId: 'local-fixture',
        promptVersion: 1,
        startedAt: DateTime(2026),
        completedAt: DateTime(2026, 1, 1, 0, 5),
        status: 'completed',
        segmentsJson: jsonEncode([
          {
            'answerVersion': 2,
            'id': 'segment-1',
            'position': 0,
            'durationSeconds': 5,
            'audioPath': '/private/device-only.m4a',
            'transcript': '小猫走到窗边。',
            'editedText': '小猫走到窗边看看小鸟。',
            'questionIndex': 1,
            'recognitionMode': 'online',
          },
        ]),
        answerText: '小猫走到窗边看看小鸟。',
      ),
    );
    final plain =
        jsonDecode(await backup().exportToJson()) as Map<String, dynamic>;
    final settings = plain['settings'] as Map;
    expect(settings.containsKey(PictureStoryRepository.catalogKey), isFalse);
    expect(settings.containsKey(PictureStoryEditorService.draftKey), isFalse);
    final practice = (plain['pictureStoryPractice'] as List).single as Map;
    expect(practice['id'], 'keep-record-on-device');
    expect(backup().inspectJson(jsonEncode(plain)).counts['看图表达记录'], 1);
    expect(
      jsonDecode(practice['segmentsJson'] as String),
      everyElement(isNot(contains('audioPath'))),
    );
    expect(
      (jsonDecode(
        practice['segmentsJson'] as String,
      ) as List).single['questionIndex'],
      1,
    );
    expect(jsonEncode(plain), isNot(contains('/private/device-only.m4a')));
    final encrypted = await backup().exportToJson(
      passphrase: 'picture-test-passphrase',
      encryptPayload: true,
      includeCredentials: false,
    );
    expect(isEncryptedBackup(encrypted), isTrue);
    final history = BackupHistoryService(
      backup: backup(),
      directoryProvider: () async => directory,
      keyProvider: () async => List<int>.generate(32, (index) => index),
    );
    final snapshot = await history.create(reason: 'before_restore');
    final saved = await history.read(snapshot.id);
    expect(
      jsonDecode(saved)['pictureStoryCatalog'],
      plain['pictureStoryCatalog'],
    );
    final fileText = await File(
      '${directory.path}/backup_history/${snapshot.id}',
    ).readAsString();
    expect(isEncryptedBackup(fileText), isTrue);
    await HiveBoxes.settings.delete(PictureStoryRepository.catalogKey);
    await backup().restoreFromJson(
      encrypted,
      passphrase: 'picture-test-passphrase',
    );
    expect(
      PictureStoryRepository(images: images).catalogState().toJson(),
      expected,
    );
    expect(
      PictureStoryRepository(images: images)
          .find('keep-record-on-device')
          ?.answerText,
      '小猫走到窗边看看小鸟。',
    );
    final restored = PictureStoryRepository(images: images)
        .find('keep-record-on-device')!;
    expect(restored.answerText, '小猫走到窗边看看小鸟。');
    expect(restored.segments.single.transcript, '小猫走到窗边。');
    expect(restored.segments.single.questionIndex, 1);
    expect(restored.segments.single.audioPath, isEmpty);
    final legacy = Map<String, dynamic>.from(plain)
      ..remove('pictureStoryPractice');
    await backup().restoreFromJson(jsonEncode(legacy));
    expect(
      PictureStoryRepository(images: images).find('keep-record-on-device'),
      isNotNull,
    );
  });

  test('表达备份拒绝录音路径且校验失败前不改本机历史', () async {
    await populatedBackup();
    final repository = PictureStoryRepository(images: images);
    await repository.save(
      PictureStoryPracticeRecord(
        id: 'protected-history',
        profileId: 'default',
        promptId: 'local-fixture',
        promptVersion: 1,
        startedAt: DateTime(2026),
        completedAt: DateTime(2026, 1, 1, 0, 5),
        status: 'completed',
        segmentsJson: jsonEncode([
          {
            'answerVersion': 2,
            'id': 'segment-1',
            'position': 0,
            'durationSeconds': 5,
            'audioPath': '',
            'transcript': '旧的表达内容。',
            'editedText': null,
            'recognitionMode': 'pending',
          },
        ]),
        answerText: '旧的表达内容。',
      ),
    );
    final data =
        jsonDecode(await backup().exportToJson()) as Map<String, dynamic>;
    final practice =
        (data['pictureStoryPractice'] as List).single as Map<String, dynamic>;
    practice['segmentsJson'] = jsonEncode([
      {
        'id': 'segment-1',
        'position': 0,
        'durationSeconds': 5,
        'audioPath': '/private/injected.wav',
        'transcript': '新的表达内容。',
        'editedText': null,
        'recognitionMode': 'pending',
      },
    ]);
    await expectLater(
      backup().restoreFromJson(jsonEncode(data)),
      throwsFormatException,
    );
    expect(repository.find('protected-history')!.answerText, '旧的表达内容。');

    practice['segmentsJson'] = jsonEncode([
      {
        'id': 'segment-1',
        'position': 0,
        'durationSeconds': 5,
        'audioPath': '',
        'transcript': '新的表达内容。',
        'editedText': null,
        'recognitionMode': 'pending',
        'questionIndex': -1,
      },
    ]);
    await expectLater(
      backup().restoreFromJson(jsonEncode(data)),
      throwsFormatException,
    );
    expect(repository.find('protected-history')!.answerText, '旧的表达内容。');
  });

  test('旧备份缺少题库段保留原始键值，坏旧目录也不要求读取图片', () async {
    await HiveBoxes.settings.put(PictureStoryRepository.catalogKey, '损坏的旧目录原值');
    await HiveBoxes.settings.put(
      PictureStoryRepository.enabledKeyFor('child-a'),
      ['原始旧类型'],
    );
    final repository = PictureStoryRepository(images: images);
    final before = repository.storageSnapshot();
    var calls = 0;
    final unavailableImages = PictureStoryImageService(
      directoryProvider: () async {
        calls++;
        throw StateError('不应请求图片目录');
      },
    );
    await backup(imageService: unavailableImages)
        .restoreFromJson(jsonEncode({'version': 1}));
    expect(repository.storageSnapshot(), before);
    expect(calls, 0);
  });

  test('显式空题库段恢复为空，已保存图片与本机临时表单保留', () async {
    await populatedBackup();
    final repository = PictureStoryRepository(images: images);
    final id = repository.catalogState().imageIds.first;
    final beforeBytes = await images.readImage(id);
    await HiveBoxes.settings.put(
      PictureStoryEditorService.draftKey,
      '本机尚未发布的表单',
    );
    await backup().restoreFromJson(
      jsonEncode({
        'version': 1,
        'pictureStoryCatalog': {
          'schemaVersion': 1,
          'versions': <Map<String, Object>>[],
          'enabledByProfile': <String, List<String>>{},
          'images': <String, String>{},
        },
      }),
    );
    expect(repository.storageSnapshot(), isEmpty);
    expect(repository.listPrompts(), isEmpty);
    expect(repository.listPrompts(enabledOnly: true), isEmpty);
    expect(await images.readImage(id), beforeBytes);
    expect(
      HiveBoxes.settings.get(PictureStoryEditorService.draftKey),
      '本机尚未发布的表单',
    );
  });

  test('坏 schema、版本、必填字段、启用类型和图片引用均在数据变更前拒绝', () async {
    final text = await populatedBackup();
    final before = PictureStoryRepository(images: images).storageSnapshot();
    final key = 'default_keep-favorite';
    await HiveBoxes.poemFavorites.put(
      key,
      PoemFavorite(poemId: 'keep-favorite', profileId: 'default'),
    );
    final changes = <void Function(Map<String, dynamic>)>[
      (node) => node['schemaVersion'] = 99,
      (node) =>
          (node['versions'] as List).add((node['versions'] as List).first),
      (node) => (node['versions'] as List).first['version'] = 7,
      (node) => (node['versions'] as List).first['id'] = '../outside',
      (node) => (node['versions'] as List).first['title'] = ' ',
      (node) => (node['versions'] as List).first['questions'] = <String>[],
      (node) => node['enabledByProfile'] = {
        'child-a': <bool>[true],
      },
      (node) => node['enabledByProfile'] = {'': <String>[]},
      (node) {
        node['schemaVersion'] = 2;
        node['deletedIds'] = null;
      },
      (node) {
        node['schemaVersion'] = 2;
        node['deletedIds'] = [true];
      },
      (node) {
        node['schemaVersion'] = 2;
        node['deletedIds'] = ['local-fixture', 'local-fixture'];
      },
      (node) {
        node['schemaVersion'] = 2;
        node['deletedIds'] = ['local-unavailable'];
      },
      (node) => node['deletedIds'] = ['local-fixture'],
      (node) => node['images'] = <String, String>{},
      (node) =>
          (node['images'] as Map)[(node['images'] as Map).keys.first] = '!!!',
      (node) => (node['images'] as Map)[(node['images'] as Map).keys.first] =
          base64Encode(List<int>.filled(33, 0)),
    ];
    for (final change in changes) {
      final data = jsonDecode(text) as Map<String, dynamic>;
      change(data['pictureStoryCatalog'] as Map<String, dynamic>);
      await expectLater(
        backup().restoreFromJson(jsonEncode(data)),
        throwsFormatException,
      );
      expect(PictureStoryRepository(images: images).storageSnapshot(), before);
      expect(HiveBoxes.poemFavorites.get(key)!.poemId, 'keep-favorite');
      expect(HiveBoxes.meta.containsKey('practice_draft_epoch'), isFalse);
    }
  });

  test('图片通过头部与 SHA 检查但完整解码失败时，尚未发布文件或清空数据', () async {
    final png = await pictureStoryPng();
    final broken = Uint8List.fromList(png.sublist(0, 33));
    final id = sha256.convert(broken).toString();
    final node = {
      'schemaVersion': 1,
      'versions': [
        pictureStoryFixture(image: PictureStoryImage.local(id)).toJson(),
      ],
      'enabledByProfile': <String, Object>{},
      'images': {id: base64Encode(broken)},
    };
    PictureStoryCatalogBackup.fromJson(node);
    await HiveBoxes.settings.put(
      PictureStoryRepository.enabledKeyFor('default'),
      '[]',
    );
    final before = PictureStoryRepository(images: images).storageSnapshot();
    final text = jsonEncode({'version': 1, 'pictureStoryCatalog': node});
    await expectLater(
      backup().restoreFromJson(text),
      throwsA(isA<Exception>()),
    );
    expect(PictureStoryRepository(images: images).storageSnapshot(), before);
    expect(HiveBoxes.meta.containsKey('practice_draft_epoch'), isFalse);
    expect(
      await Directory('${directory.path}/picture_story/images').exists(),
      isFalse,
    );
  });

  test('超过 32 MiB 的题图备份可导出、保存加密快照并完整恢复', () async {
    const formerLimit = 32 * 1024 * 1024;
    const imageCount = 13;
    final backupImages = PictureStoryImageService(
      directoryProvider: () async => directory,
      normalizer: (bytes) async => bytes,
      decoder: (_) async {},
    );
    final repository = PictureStoryRepository(images: backupImages);
    final expectedImages = <String, Uint8List>{};
    var encodedImageBytes = 0;
    for (var index = 0; index < imageCount; index++) {
      final bytes = await pictureStoryNoisePng(width: 735 + index, height: 768);
      expect(
        bytes.length,
        lessThanOrEqualTo(PictureStoryImageService.maxStoredBytes),
      );
      encodedImageBytes += ((bytes.length + 2) ~/ 3) * 4;
      final image = await backupImages.importBytes(bytes);
      expectedImages[image.value] = bytes;
      await repository.savePrompt(
        prompt: pictureStoryFixture(
          id: 'local-large-backup-$index',
          image: image,
        ),
        profileId: 'default',
      );
    }
    expect(encodedImageBytes, greaterThan(formerLimit));
    final catalog = repository.catalogState().toJson();
    final enabled = repository.enabledByProfile();
    expect(repository.catalogState().imageIds.length, imageCount);
    final service = backup(imageService: backupImages);
    final history = BackupHistoryService(
      backup: service,
      directoryProvider: () async => directory,
      keyProvider: () async => List.generate(32, (index) => index),
    );
    final snapshot = await history.create();
    final protected = File('${directory.path}/backup_history/${snapshot.id}');
    expect(await protected.length(), greaterThan(formerLimit));
    final encryptedPrefix = await protected
        .openRead(0, 48)
        .transform(utf8.decoder)
        .join();
    expect(encryptedPrefix, startsWith('{"format":"poemath-encrypted-backup"'));
    final recovered = await history.read(snapshot.id);
    // UTF-16 code units never outnumber the UTF-8 bytes stored in the file.
    expect(recovered.length, greaterThan(formerLimit));
    final file = File('${directory.path}/large-backup.json');
    await file.writeAsString(recovered);

    // 恢复到全新的图片目录，避免已有图片让恢复测试假通过。
    final target = Directory('${directory.path}/restored');
    final restoredImages = PictureStoryImageService(
      directoryProvider: () async => target,
      decoder: (_) async {},
    );
    await backup(imageService: restoredImages).restoreFromFile(file.path);
    final restored = PictureStoryRepository(images: restoredImages);
    expect(restored.catalogState().toJson(), catalog);
    expect(restored.catalogState().imageIds.length, imageCount);
    expect(restored.enabledByProfile(), enabled);
    for (final id in restored.catalogState().imageIds) {
      final bytes = await restoredImages.readImage(id);
      expect(bytes, expectedImages[id]);
      expect(sha256.convert(bytes).toString(), id);
    }
    final imageId = restored.catalogState().imageIds.first;
    final storedImage = await restoredImages.readImage(imageId);
    await PictureStoryImageService(directoryProvider: () async => target)
        .validateImageBytes(imageId, storedImage);
  });

  test('备份遇到缺失图片明确失败，不静默省略或修改题库', () async {
    await populatedBackup();
    final repository = PictureStoryRepository(images: images);
    final before = repository.storageSnapshot();
    final id = repository.catalogState().imageIds.first;
    await File('${directory.path}/picture_story/images/$id.png').delete();
    await expectLater(
      backup().exportToJson(),
      throwsA(
        isA<PictureStoryImageException>().having(
          (error) => error.message,
          'message',
          contains('图片缺失'),
        ),
      ),
    );
    expect(repository.storageSnapshot(), before);
  });

  for (final alwaysFail in [false, true]) {
    test('后续 Hive 恢复失败，题库原值与不存在状态独立补偿（持续失败=$alwaysFail）', () async {
      final text = await populatedBackup();
      await HiveBoxes.settings.delete(PictureStoryRepository.catalogKey);
      await HiveBoxes.settings.put(
        PictureStoryRepository.enabledKeyFor('child-a'),
        7,
      );
      await HiveBoxes.settings.delete(
        PictureStoryRepository.enabledKeyFor('child-b'),
      );
      final repository = PictureStoryRepository(images: images);
      final before = repository.storageSnapshot();
      await HiveBoxes.poemFavorites.put(
        'default_old',
        PoemFavorite(poemId: 'old', profileId: 'default'),
      );
      final originalBox = HiveBoxes.poemFavorites;
      final failing = _FailingFavorites(originalBox, alwaysFail: alwaysFail);
      HiveBoxes.poemFavorites = failing;
      try {
        await expectLater(
          backup().restoreFromJson(text),
          alwaysFail
              ? throwsA(
                  isA<BackupRestoreException>().having(
                    (error) => error.rollbackFailed,
                    'rollbackFailed',
                    isTrue,
                  ),
                )
              : throwsA(isA<HiveError>()),
        );
      } finally {
        HiveBoxes.poemFavorites = originalBox;
      }
      expect(failing.clearCalls, 2);
      expect(repository.storageSnapshot(), before);
      expect(
        HiveBoxes.settings.containsKey(PictureStoryRepository.catalogKey),
        isFalse,
      );
      expect(
        HiveBoxes.settings.containsKey(
          PictureStoryRepository.enabledKeyFor('child-b'),
        ),
        isFalse,
      );
      expect(HiveBoxes.meta.containsKey('practice_draft_epoch'), isFalse);
      if (!alwaysFail) {
        expect(HiveBoxes.poemFavorites.get('default_old')!.poemId, 'old');
      }
    });
  }

  test('恢复后统一失效能重新读取先前缓存的缺失图片，题库监听同步更新', () async {
    final bytes = await pictureStoryPng(width: 19, height: 7);
    final id = sha256.convert(bytes).toString();
    final container = ProviderContainer(
      overrides: [pictureStoryImageServiceProvider.overrideWithValue(images)],
    );
    addTearDown(container.dispose);
    final subscription = container.listen(
      pictureStoryImageBytesProvider(id),
      (_, __) {},
    );
    addTearDown(subscription.close);
    await expectLater(
      container.read(pictureStoryImageBytesProvider(id).future),
      throwsA(isA<PictureStoryImageException>()),
    );
    expect(container.read(pictureStoryPromptCountProvider), 0);
    await backup().restoreFromJson(
      jsonEncode({
        'version': 1,
        'pictureStoryCatalog': {
          'schemaVersion': 1,
          'versions': [
            pictureStoryFixture(image: PictureStoryImage.local(id)).toJson(),
          ],
          'enabledByProfile': {
            'default': [
              ...PictureStoryCatalog.prompts.map((prompt) => prompt.id),
              'local-fixture',
            ],
          },
          'images': {id: base64Encode(bytes)},
        },
      }),
    );
    invalidateAllHiveProviders(container.invalidate);
    expect(
      await container.read(pictureStoryImageBytesProvider(id).future),
      bytes,
    );
    expect(container.read(pictureStoryPromptCountProvider), 1);
  });
}
