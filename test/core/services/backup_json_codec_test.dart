import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/services/backup/backup_json_codec.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/picture_story_catalog_backup.dart';
import 'package:poemath/core/services/picture_story_image_service.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/assistant_conversation.dart';
import 'package:poemath/data/models/assistant_message.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/poem_progress.dart';
import 'package:poemath/data/repositories/picture_story_repository.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';
import '../../helpers/picture_story_fixture.dart';

const _time = '2026-12-08T09:00:00.000Z';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('未初始化存储也能解析旧备份，保留缺失字段、未知字段和纯读探测语义', () {
    const json = '{"future":{"enabled":true},"settings":{"theme_mode":"dark"}}';
    final decoded = BackupJsonCodec.decodeAndValidate(json);
    expect(decoded, {
      'future': {'enabled': true},
      'settings': {'theme_mode': 'dark'},
    });
    expect(BackupService.exportedAt(json), isNull);
    expect(BackupService.jsonHasCredentials(json), isFalse);
    expect(BackupJsonCodec.decodeAndValidate('{}'), isEmpty);
    expect(BackupJsonCodec.decodeAndValidate('{"version":0}')['version'], 0);

    const explicitEmpty =
        '{"version":1,"conversations":[],"messages":[],"activitySettlements":[]}';
    expect(BackupJsonCodec.decodeAndValidate(explicitEmpty), {
      'version': 1,
      'conversations': <Object?>[],
      'messages': <Object?>[],
      'activitySettlements': <String>[],
    });
    expect(BackupService.jsonHasCredentials('{"credentials":null}'), isTrue);
    expect(
      () => BackupJsonCodec.decodeAndValidate('{"credentials":null}'),
      throwsFormatException,
    );
  });

  test('顶层与加密信封检查保留失败原因和优先顺序', () {
    for (final entry in {
      '{': '无效的备份文件格式',
      '[]': '备份文件顶层必须是 JSON 对象',
      '{"version":-1}': '备份文件版本号无效',
      '{"version":1.5}': '备份文件版本号无效',
      '{"version":2}': '备份文件版本 (2) 高于当前支持版本',
      '{"format":"unknown","version":2}': '请先验证并解密整包加密备份',
      '{"kdf":null}': '请先验证并解密整包加密备份',
      '{"ciphertext":""}': '请先验证并解密整包加密备份',
      '{"poemProgress":null,"mathSessions":null}':
          '备份字段 poemProgress 无效：必须是 JSON 数组',
    }.entries) {
      expect(
        () => BackupJsonCodec.decodeAndValidate(entry.key),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            entry.value,
          ),
        ),
        reason: entry.key,
      );
    }
  });

  test('数学草稿可选字段验证兼容旧数据并拒绝损坏或未完成数据', () {
    final record = <String, dynamic>{
      'q': '2 + 3 = ?',
      'a': '5',
      'u': '5',
      'c': true,
      'scratchpad': MathScratchpadDocument(
        strokes: [
          MathScratchpadStroke(
            id: 'saved',
            points: const [MathScratchpadPoint(4, 8)],
          ),
        ],
      ).toJson(),
    };
    Map<String, dynamic> backup({
      required bool complete,
      required Map<String, dynamic> problem,
    }) => {
      'mathSessions': [
        {
          'id': 'session',
          'profileId': 'child',
          'grade': 1,
          'problemType': 'addition',
          'totalProblems': 1,
          'isComplete': complete,
          'problemsJson': jsonEncode([problem]),
        },
      ],
    };

    expect(
      BackupJsonCodec.decodeAndValidate(
        jsonEncode(backup(complete: true, problem: record)),
      )['mathSessions'],
      isNotEmpty,
    );
    expect(
      () => BackupJsonCodec.decodeAndValidate(
        jsonEncode(backup(complete: false, problem: record)),
      ),
      throwsFormatException,
    );
    expect(
      () => BackupJsonCodec.decodeAndValidate(
        jsonEncode(
          backup(
            complete: true,
            problem: {
              ...record,
              'scratchpad': {'version': 99},
            },
          ),
        ),
      ),
      throwsFormatException,
    );
    final legacy = Map<String, dynamic>.of(record)..remove('scratchpad');
    expect(
      BackupJsonCodec.decodeAndValidate(
        jsonEncode(backup(complete: true, problem: legacy)),
      )['mathSessions'],
      isNotEmpty,
    );
  });

  group('真实导出、预览与恢复', () {
    late Directory directory;
    late PictureStoryImageService images;
    late BackupService backup;

    setUp(() async {
      ProfileScope.reset();
      ProfileScope.switchTo('child');
      backup = BackupService(); // 构造仍不读取 Hive。
      await setUpHiveForTesting();
      await unlockParentForTesting();
      directory = await Directory.systemTemp.createTemp('backup_codec_');
      images = PictureStoryImageService(
        directoryProvider: () async => directory,
      );
      backup = BackupService(pictureStoryImages: images);
    });

    tearDown(() async {
      lockParentForTesting();
      ProfileScope.reset();
      await tearDownHiveForTesting();
      await directory.delete(recursive: true);
    });

    Future<String> populate() async {
      final now = DateTime.parse(_time);
      await HiveBoxes.poemProgress.put(
        'child_poem',
        PoemProgress(
          poemId: 'poem',
          profileId: 'child',
          studyCount: 4,
          stars: 2,
        ),
      );
      await HiveBoxes.mathSessions.put(
        'child_math',
        MathSession(
          id: 'math',
          profileId: 'child',
          grade: 2,
          problemType: 'addition',
          totalProblems: 5,
          correctCount: 4,
          startedAt: now,
          isComplete: false,
        ),
      );
      await HiveBoxes.conversations.put(
        'child_chat',
        Conversation(
          id: 'chat',
          profileId: 'child',
          title: '保留会话',
          createdAt: now,
          updatedAt: now,
          contextBaseIndex: 1,
        ),
      );
      await HiveBoxes.messages.put(
        'child_message',
        Message(
          id: 'message',
          profileId: 'child',
          conversationId: 'chat',
          role: MessageRole.user,
          content: '保留消息',
          createdAt: now,
        ),
      );
      await HiveBoxes.pictureStoryPractice.put(
        'child_expression',
        PictureStoryPracticeRecord(
          id: 'expression',
          profileId: 'child',
          promptId: 'local-fixture',
          promptVersion: 1,
          startedAt: now,
          completedAt: now,
          status: 'completed',
          segmentsJson: '[]',
          answerText: '小猫坐在窗前。',
        ),
      );
      final bookId = List.filled(64, 'a').join();
      await HiveBoxes.settings.putAll({
        'theme_mode': 'dark',
        'textbook_reading_v1:child:$bookId': jsonEncode({
          'page': 3,
          'match': 'matches',
        }),
      });
      final image = await images.importBytes(await pictureStoryPng());
      await PictureStoryRepository(images: images).savePrompt(
        prompt: pictureStoryFixture(image: image),
        profileId: 'child',
      );
      return backup.exportToJson();
    }

    test('关闭数据库后解析真实导出并保留题图，重新打开后预览与恢复读取同一载荷', () async {
      final exported = await populate();
      final raw = jsonDecode(exported) as Map<String, dynamic>;
      final rawCatalog =
          raw[PictureStoryCatalogBackup.jsonKey] as Map<String, dynamic>;
      final encodedImages = rawCatalog['images'] as Map<String, dynamic>;
      expect(encodedImages.length, 1);

      await HiveBoxes.close();
      try {
        final decoded = BackupJsonCodec.decodeAndValidate(exported);
        final catalog =
            decoded[PictureStoryCatalogBackup.jsonKey]
                as PictureStoryCatalogBackup;
        expect(catalog.promptCount, 1);
        expect(catalog.catalog.toJson(), {
          for (final entry in rawCatalog.entries)
            if (entry.key != 'images' && entry.key != 'enabledByProfile')
              entry.key: entry.value,
        });
        expect(catalog.enabledByProfile, rawCatalog['enabledByProfile']);
        expect(catalog.images.keys, encodedImages.keys);
        final id = encodedImages.keys.single;
        expect(catalog.images[id], base64Decode(encodedImages[id] as String));
        expect(
          Map<String, dynamic>.from(decoded)
            ..remove(PictureStoryCatalogBackup.jsonKey),
          Map<String, dynamic>.from(raw)
            ..remove(PictureStoryCatalogBackup.jsonKey),
        );
        expect(BackupJsonCodec.encode(raw), exported);
        expect(
          BackupService.exportedAt(exported),
          DateTime.parse(raw['exportedAt'] as String),
        );
      } finally {
        await HiveBoxes.init();
        await unlockParentForTesting();
      }

      final preview = backup.inspectJson(exported);
      expect(preview.json, exported);
      expect(preview.counts, {
        '诗词进度': 1,
        '诗词收藏': 0,
        '复习计划': 0,
        '错题': 0,
        '数学练习': 1,
        '数学探险路线': 0,
        '公式收藏': 0,
        '成就': 0,
        '每日记录': 0,
        '用户统计': 0,
        '挑战记录': 0,
        '学习活动': 0,
        '应用题': 0,
        '助手会话': 1,
        '助手消息': 1,
        '看图表达记录': 1,
        '教材学习进度': 1,
        '看图说话题目': 1,
        '题目图片': 1,
      });
      await HiveBoxes.poemProgress.clear();
      await HiveBoxes.mathSessions.clear();
      await backup.restoreFromJson(preview.json);
      final restored =
          jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
      expect(
        restored..remove('exportedAt'),
        Map<String, dynamic>.from(raw)..remove('exportedAt'),
      );
    });

    final invalidSections = <String, Map<String, dynamic>>{
      '基础字段': {'poemProgress': null},
      '学习记录': {
        'mathSessions': [
          {
            'id': 'bad',
            'profileId': 'child',
            'problemType': 'addition',
            'grade': 1,
            'totalProblems': -1,
          },
        ],
      },
      '教材内容': {'mathTextbookProgressVersion': 1},
      '会话关系': {
        'conversations': <Object?>[],
        'messages': [
          {
            'id': 'orphan',
            'profileId': 'child',
            'conversationId': 'missing',
            'role': 'user',
            'content': '无会话',
            'createdAt': _time,
          },
        ],
      },
      '表达内容': {
        'pictureStoryPractice': [
          {
            'id': 'unfinished',
            'profileId': 'child',
            'promptId': 'local-fixture',
            'status': 'recording',
          },
        ],
      },
      '结算标记': {
        'activitySettlements': ['invalid-settlement'],
      },
      '历史云用量': {
        'cloudUsage': {'cloud_usage:2026-12-08:llm': -1},
      },
      '题库图片': {
        PictureStoryCatalogBackup.jsonKey: {
          'schemaVersion': 1,
          'versions': <Object?>[],
          'enabledByProfile': <String, Object?>{},
        },
      },
      '设置对象': {'settings': <Object?>[]},
      '凭据对象': {'credentials': <Object?>[]},
    };
    for (final entry in invalidSections.entries) {
      test('${entry.key}损坏时解析、预览和恢复一致拒绝，存储零写入', () async {
        final before = await populate();
        final metadata = HiveBoxes.meta.toMap();
        final events = <BoxEvent>[];
        final subscriptions = [
          HiveBoxes.poemProgress.watch().listen(events.add),
          HiveBoxes.mathSessions.watch().listen(events.add),
          HiveBoxes.conversations.watch().listen(events.add),
          HiveBoxes.messages.watch().listen(events.add),
          HiveBoxes.pictureStoryPractice.watch().listen(events.add),
          HiveBoxes.settings.watch().listen(events.add),
          HiveBoxes.meta.watch().listen(events.add),
        ];
        final incoming = jsonEncode({'version': 1, ...entry.value});
        String failure(void Function() operation) {
          try {
            operation();
          } on FormatException catch (error) {
            return error.message;
          }
          fail('应在写入前拒绝${entry.key}损坏的备份');
        }

        try {
          final message = failure(
            () => BackupJsonCodec.decodeAndValidate(incoming),
          );
          expect(failure(() => backup.inspectJson(incoming)), message);
          await expectLater(
            backup.restoreFromJson(incoming),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                message,
              ),
            ),
          );
          await Future<void>.delayed(Duration.zero);
          expect(events, isEmpty);
          expect(HiveBoxes.meta.toMap(), metadata);
          final after =
              jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
          final previous = jsonDecode(before) as Map<String, dynamic>;
          expect(after..remove('exportedAt'), previous..remove('exportedAt'));
        } finally {
          for (final subscription in subscriptions) {
            await subscription.cancel();
          }
        }
      });
    }
  });
}
