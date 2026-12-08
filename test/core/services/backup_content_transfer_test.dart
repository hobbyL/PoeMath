import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/hive/hive_value_snapshot.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';
import 'package:poemath/data/models/textbook_course.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

final _at = DateTime(2026, 12, 8, 10);
final _bookId = 'a' * 64;
const _profiles = ['default', 'other'];

String _englishKey(String profile) =>
    '${EnglishProgress.prefix}${textbookTextDigest(jsonEncode([profile, _bookId, 'edition-1']))}';

EnglishProgress _englishProgress(String profile) => EnglishProgress(
  profileId: profile,
  bookId: _bookId,
  editionId: 'edition-1',
  lastLessonId: 'lesson-1',
  lastTargetId: 'target-1',
  attempts: [
    EnglishAttempt(
      id: 'speaking',
      lessonId: 'lesson-1',
      title: '英语跟读',
      kind: 'speaking',
      completedAt: _at,
      durationSeconds: 9,
      spokenTexts: ['A blue bird.'],
      spokenFingerprints: {'target-1': 'b' * 64},
      recordingIds: ['local-recording-$profile'],
    ),
  ],
);

String _audioPath(Directory directory, String profile, String take) =>
    '${directory.path}/$profile-$take.wav';

PictureStorySegment _segment(
  Directory directory,
  String profile,
  String take,
) => PictureStorySegment(
  // 故意让两个档案、两遍口述使用相同片段标识和内容，验证录音不会串用。
  id: 'segment',
  position: 0,
  audioPath: _audioPath(directory, profile, take),
  durationSeconds: 7,
  transcript: '小朋友一起放风筝。',
  editedText: '小朋友在公园一起放风筝。',
  questionIndex: 1,
  recognitionMode: 'manual',
  recognitionError: '本机识别诊断',
);

PictureStoryPracticeRecord _pictureRecord(
  Directory directory,
  String profile, {
  bool unfinished = false,
}) {
  final revisions = jsonEncode([
    PictureStoryAnswerRevision(
      answer: '修改后的表达',
      feedbackJson: '{"text":"对应的点评"}',
      createdAt: _at,
    ).toJson(),
  ]);
  final record = PictureStoryPracticeRecord(
    id: unfinished ? 'unfinished' : 'practice',
    profileId: profile,
    promptId: 'kite-in-the-park',
    promptVersion: 1,
    startedAt: _at,
    completedAt: unfinished ? null : _at.add(const Duration(minutes: 1)),
    status: unfinished ? 'recording' : 'completed',
    segmentsJson: '[]',
    feedbackJson: '{"source":"unavailable","text":"等待点评"}',
    revisionsJson: revisions,
    revisionDraft: '尚未送评的文字修改',
    feedbackRevision: 2,
  )..setSegments([_segment(directory, profile, 'second')]);
  if (!unfinished) {
    record.retellingStateJson = jsonEncode(
      PictureStoryRetellingState(
        archived: [
          PictureStoryTake(
            id: 'practice:first',
            startedAt: _at,
            completedAt: _at.add(const Duration(minutes: 1)),
            segments: [_segment(directory, profile, 'first')],
            answerText: '小朋友在公园一起放风筝。',
            feedbackJson: '{"text":"第一遍点评"}',
            totalDurationSeconds: 7,
            usedHints: true,
            revisionsJson: revisions,
            revisionDraft: '第一遍文字修改',
          ),
        ],
        currentId: 'practice:second',
        currentStartedAt: _at.add(const Duration(minutes: 2)),
        currentCompletedAt: _at.add(const Duration(minutes: 3)),
      ).toJson(),
    );
    record.retellingDraftJson = jsonEncode(
      PictureStoryRetellingDraft(
        id: 'practice:third',
        startedAt: _at.add(const Duration(minutes: 4)),
        segments: [
          _segment(directory, profile, 'draft').copyWith(editedText: '未完成的重讲'),
        ],
        usedHints: true,
        guided: false,
      ).toJson(),
    );
  }
  return record;
}

Future<void> _seedContent(Directory directory) async {
  for (final profile in _profiles) {
    for (final take in ['first', 'second', 'draft']) {
      await File(_audioPath(directory, profile, take)).writeAsBytes([1, 2, 3]);
    }
    // 特意保留不同于便携 JSON 的原始格式，验证回滚恢复原串。
    await HiveBoxes.settings.put(
      _englishKey(profile),
      const JsonEncoder.withIndent('  ')
          .convert(_englishProgress(profile).toJson()),
    );
    for (final unfinished in [false, true]) {
      final record = _pictureRecord(directory, profile, unfinished: unfinished);
      await HiveBoxes.pictureStoryPractice.put(
        '${profile}_picture_story:${record.id}',
        record,
      );
    }
  }
}

Map<dynamic, String> _snapshot(Box<dynamic> box) => {
  for (final entry in box.toMap().entries)
    entry.key: HiveValueSnapshot.encode(entry.value),
};

/// 先落盘再暂停/抛错，覆盖真实部分写入；后续补偿仍落到同一个 Box。
class _PictureWriteBoundary implements Box<PictureStoryPracticeRecord> {
  _PictureWriteBoundary(this.delegate);
  final Box<PictureStoryPracticeRecord> delegate;
  Future<void> Function(PictureStoryPracticeRecord)? afterWrite;

  @override
  Iterable<dynamic> get keys => delegate.keys;
  @override
  Iterable<PictureStoryPracticeRecord> get values => delegate.values;
  @override
  PictureStoryPracticeRecord? get(
    dynamic key, {
    PictureStoryPracticeRecord? defaultValue,
  }) => delegate.get(key, defaultValue: defaultValue);
  @override
  Future<int> clear() => delegate.clear();
  @override
  Future<void> put(dynamic key, PictureStoryPracticeRecord value) async {
    await delegate.put(key, value);
    await afterWrite?.call(value);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('意外的 Box 调用：${invocation.memberName}');
}

void main() {
  late Directory audioDirectory;
  late BackupService backup;
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
    audioDirectory = await Directory.systemTemp.createTemp('backup-content-');
    backup = BackupService();
    await _seedContent(audioDirectory);
  });
  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
    await audioDirectory.delete(recursive: true);
  });

  test('重开 Hive 后同一服务按档案和内容复用录音，内容或题目版本变化时不复用', () async {
    final expectedTakes = {
      for (final profile in _profiles)
        profile: HiveBoxes.pictureStoryPractice
            .get('${profile}_picture_story:practice')!
            .takes
            .map((take) => take.toJson(portable: true))
            .toList(),
    };
    final exported = await backup.exportToJson();
    expect(exported, isNot(contains(audioDirectory.path)));
    expect(exported, isNot(contains('local-recording-')));
    expect(exported, isNot(contains('本机识别诊断')));
    expect(exported, isNot(contains('未完成的重讲')));
    final preview = backup.inspectJson(exported);
    expect(preview.counts['教材学习进度'], 2);
    expect(preview.counts['看图表达记录'], 2);

    final data = jsonDecode(exported) as Map<String, dynamic>;
    final learning = data['textbookLearning'] as Map<String, dynamic>;
    final changed = jsonDecode(learning[_englishKey('other')] as String) as Map;
    ((changed['attempts'] as List).single as Map)['spokenTexts'] = [
      'A red bird.',
    ];
    learning[_englishKey('other')] = jsonEncode(changed);
    for (final item in data['pictureStoryPractice'] as List) {
      if ((item as Map)['profileId'] == 'other') item['promptVersion'] = 2;
    }
    await HiveBoxes.close();
    await HiveBoxes.init();
    await unlockParentForTesting();
    expect(await backup.restoreFromJson(jsonEncode(data)), 4);

    for (final profile in _profiles) {
      final actualEnglish = EnglishProgress.fromJson(
        jsonDecode(HiveBoxes.settings.get(_englishKey(profile)) as String),
      );
      expect(
        actualEnglish.toJson(),
        profile == 'default' ? _englishProgress(profile).toJson() : changed,
      );
      final record = HiveBoxes.pictureStoryPractice.get(
        '${profile}_picture_story:practice',
      )!;
      expect(
        record.takes.map((take) => take.toJson(portable: true)).toList(),
        expectedTakes[profile],
      );
      expect(record.promptVersion, profile == 'default' ? 1 : 2);
      expect(
        record.takes.map((take) => take.segments.single.audioPath),
        profile == 'default'
            ? [
                _audioPath(audioDirectory, profile, 'first'),
                _audioPath(audioDirectory, profile, 'second'),
              ]
            : ['', ''],
      );
      expect(record.retellingDraft, isNull);
      expect(
        record.allSegments.every((segment) => segment.recognitionError == null),
        isTrue,
      );
    }
    expect(HiveBoxes.pictureStoryPractice.length, 2);
  });

  test('表达部分写入失败后精确补偿英语录音与全部表达草稿，重开后仍可重试', () async {
    final settingsBefore = _snapshot(HiveBoxes.settings);
    final picturesBefore = _snapshot(HiveBoxes.pictureStoryPractice);
    final metaBefore = _snapshot(HiveBoxes.meta);
    final data =
        jsonDecode(await backup.exportToJson()) as Map<String, dynamic>;
    data['textbookLearning'] = <String, dynamic>{};
    ((data['pictureStoryPractice'] as List).first as Map)['revisionDraft'] =
        '导入修改草稿';
    final incoming = jsonEncode(data);
    final entered = Completer<void>();
    final release = Completer<void>();
    final failure = HiveError('injected failure after picture write');
    final original = HiveBoxes.pictureStoryPractice;
    final boundary = _PictureWriteBoundary(original);
    boundary.afterWrite = (record) async {
      boundary.afterWrite = null;
      entered.complete();
      await release.future;
      throw failure;
    };
    HiveBoxes.pictureStoryPractice = boundary;
    var completed = false;
    final assertion = expectLater(
      backup.restoreFromJson(incoming).whenComplete(() => completed = true),
      throwsA(same(failure)),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 10));
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      for (final profile in _profiles) {
        expect(HiveBoxes.settings.containsKey(_englishKey(profile)), isFalse);
      }
      expect(original.length, 1);
      expect(
        original.get('default_picture_story:practice')!.revisionDraft,
        '导入修改草稿',
      );
    } finally {
      release.complete();
      try {
        await assertion;
      } finally {
        HiveBoxes.pictureStoryPractice = original;
      }
    }
    expect(_snapshot(HiveBoxes.settings), settingsBefore);
    expect(_snapshot(HiveBoxes.pictureStoryPractice), picturesBefore);
    expect(_snapshot(HiveBoxes.meta), metaBefore);
    await HiveBoxes.close();
    await HiveBoxes.init();
    expect(_snapshot(HiveBoxes.pictureStoryPractice), picturesBefore);
    for (final profile in _profiles) {
      expect(
        HiveValueSnapshot.encode(HiveBoxes.settings.get(_englishKey(profile))),
        settingsBefore[_englishKey(profile)],
      );
    }
    await unlockParentForTesting();
    expect(await backup.restoreFromJson(incoming), 2);
    expect(HiveBoxes.pictureStoryPractice.length, 2);
    expect(
      HiveBoxes.pictureStoryPractice
          .get('default_picture_story:practice')!
          .revisionDraft,
      '导入修改草稿',
    );
    for (final profile in _profiles) {
      expect(HiveBoxes.settings.containsKey(_englishKey(profile)), isFalse);
    }
  });
}
